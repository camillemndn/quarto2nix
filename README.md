# quarto2nix

Build Quarto projects with Nix, one derivation per executed document.

- **R and Python come from the project's lockfiles**: `renv.lock` for R,
  `pyproject.toml` and `uv.lock` for Python.
- **Each document executes in a derivation of its own, for each format.**
  Its output is the document's frozen results (`_freeze`). Of the project's
  files, only the document itself, the files it includes, the files its code
  reads, `_quarto.yml` and the project's extensions make it execute again.
- **Rendering executes nothing.** The project renders from the frozen results,
  with R and Python pointing nowhere; a render that executes code, or rewrites
  a frozen result, fails.
- **No import from derivation.** What Nix needs to know about the project is
  read beforehand into `quarto2nix.lock`, which is committed with it.

## Quick start

From the directory of a Quarto project (its `_quarto.yml`), in a git
repository:

```sh
nix-shell -p '(import (fetchTarball "https://github.com/camillemndn/quarto2nix/archive/main.tar.gz") { }).init' \
  --run quarto2nix-init
```

`quarto2nix-init` writes, at the root of the repository:

- **`nix/lon.nix` and `nix/lon.lock`**, pinning nixpkgs, git-hooks.nix and
  quarto2nix with lon. An existing `lon.lock` is only added the sources it
  lacks.
- **`quarto2nix.lock`**, in the project directory.
- **`renv.lock`**, when the project has R code: the packages its code loads,
  knitr and rmarkdown, as the pinned nixpkgs has them, with their recursive
  dependencies. The packages are found with `renv::dependencies()`, which
  reads the code without running it: it finds `library(pkg)`,
  `require(pkg)`, `pkg::f` and the like, not a package whose name is
  computed, as in `lapply(pkgs, require, character.only = TRUE)`. Those are
  named with `--r-packages pkg1,pkg2`. A package nixpkgs lacks is reported
  and left out.
- **`default.nix`, `shell.nix` and `.envrc`.** `default.nix` holds the
  environment, the hooks, the project and the development shell; LaTeX when
  a format is a PDF, the profiles of the `_quarto-<profile>.yml` files, and
  `root` when the project is in a subdirectory:

  ```nix
  let
    inputs = import ./nix/lon.nix;
    system = builtins.currentSystem;
    pkgs = import inputs.nixpkgs { inherit system; };
    quarto2nix = import inputs.quarto2nix { inherit pkgs; };

    # The R and Python environments, from renv.lock and uv.lock.
    env = quarto2nix.mkEnv { src = ./.; };

    pre-commit-hook = quarto2nix.mkHooks {
      inherit (inputs) git-hooks;
      src = ./.;
    };

    project = quarto2nix.mkProject {
      name = "my-report";
      src = ./.;
      inherit env;
      nativeBuildInputs = [ pkgs.texliveFull ];
    };
  in

  rec {
    devShells.default = quarto2nix.mkShell {
      inherit env project;
      hooks = pre-commit-hook;
      packages = [ pkgs.texliveFull ];
    };

    packages.${system}.default = project.render.all;

    checks = packages.${system};
  }
  ```
- **the entries of `.gitignore`** for `result`, `.direnv`, the generated
  `.pre-commit-config.yaml`, `.quarto`, `_freeze` (written by
  `quarto2nix-preview`) and the output directory. A `_freeze` that git
  already tracks is left as it is, with a warning.

A file that exists is kept, unless `--force` is given. Nothing is committed.

**Python** packages are listed, not locked: the name of a PyPI package can
differ from the name of its module (`sklearn` is `scikit-learn`).
`pyproject.toml` and `uv.lock` go at the root of the repository, written with
`uv init --bare`, `uv add` and `uv lock`.

**`execute: cache: true`** gets a warning: each build starts without knitr's
cache, and mkProject keeps execution results as frozen results instead.

`quarto2nix-lock` writes the lockfile again after a change; the
`quarto2nix-lock` hook of `mkHooks` fails a commit that leaves
`quarto2nix.lock` out of date. Both scripts are in `bin/`, and run with
`nix-shell`; the `init` package of this repository has both, with the Quarto
of quarto2nix.

## quarto2nix.lock

`quarto2nix-lock` reads the project with `quarto inspect` and the files git
tracks, and writes:

- **the project**: its type, output directory, execution directory, the
  documents to render in order, and its formats;
- **each document**: the languages of its code cells, the files it includes,
  the tracked files its code reads, and the formats of its own front matter.

**The files a document reads** are found statically:
- the tracked files and directories named by a string literal in its code
  cells, relative to where the code executes;
- the local Python modules it imports;
- recursively, the files named in the R and Python files found this way.

So `source("../functions.R")` brings in `functions.R`, and `data_dir <-
"../data/"` in `functions.R` brings in `data/`. A path built at run time from
pieces that are not themselves tracked paths is not found: the document's
execution then fails in its sandbox, and naming the file or its directory in
a literal fixes it.

These files may lie anywhere in the repository, outside the project too: a
project in `slides/` reading `"../data/sample.csv"` has `../data/sample.csv`
among its inputs. A tracked symbolic link on the way to a file is followed
and kept: a deck reading `"data/sample.csv"` through a link `data` to
`../../data` has both the link and the file among its inputs, so that the
path of its code leads to the file in its sandbox. The `src` of `mkProject`
is then the repository, which holds them all.

`quarto2nix-lock --check` exits with status 1 when the lockfile is not up to
date.

## Library

`import quarto2nix { inherit pkgs; }` gives the functions below.

### `quarto`, `mkQuarto { patches ? [ ] }`

Quarto 1.10.18 with pandoc 3.10, whatever version nixpkgs provides.
`mkQuarto` gives the same with patches applied to Quarto's own files. The
other functions take a `quarto` argument, which defaults to `quarto`.

### `mkEnv { src, python ? pkgs.python3, rOverrides ? { }, pythonOverrides ? (_: _: { }) }`

The R and Python environments of the lockfiles at the root of `src`.

- **R** (`renv.lock`): a package from a repository comes from `rPackages`,
  and evaluation warns when its version differs from the lockfile's. A
  package from GitHub is built from the recorded commit, with the
  dependencies and system requirements its `DESCRIPTION` names;
  `rOverrides.<name>` adds to its derivation what cannot be read there.
- **Python** (`pyproject.toml` and `uv.lock`): a virtual environment built
  with uv2nix, wheels preferred. `pythonOverrides` is a pyproject.nix overlay
  for the project's own packages.

Returns `{ R, python, variables }`. `R` and `python` are `null` when the
lockfile is missing. `variables` sets `QUARTO_R`, `QUARTO_PYTHON` and
`RETICULATE_PYTHON`.

### `mkProject { ... }`

| Argument | Default | |
|---|---|---|
| `name` | | Prefix of the derivation names. |
| `src` | | The root of the git repository. Only tracked files are used. |
| `root` | `"."` | The directory of the project in `src`, with its `_quarto.yml` and `quarto2nix.lock`. |
| `quarto` | `quarto` | |
| `env` | `mkEnv { inherit src; }` | |
| `nativeBuildInputs` | `[ ]` | Tools Quarto calls (LaTeX, mermaid-cli, ...). |
| `variables` | `{ }` | Environment variables of every derivation. |
| `formats` | the project's | The formats to execute and render. |
| `profiles` | `[ ]` | Quarto profiles (`_quarto-<profile>.yml`) to render. |
| `pdfa` | `null` | The PDF/A flavour of the PDF outputs, such as `"2b"`. |

It returns:

| Attribute | |
|---|---|
| `execute.<document>.<format>` | The frozen results of one document for one format. |
| `render.<format>` | The project rendered for one format. |
| `render.all` | Every format of the project. The output is what `quarto render` leaves: a book website links to its PDF, and its sitemap lists it. |
| `render.documents.<document>.<format>` | In a project of type `default`, one document rendered for one format. |
| `freeze` | The frozen results of every document for every format, laid out as the project's `_freeze` directory. |
| `profiles.<profile>.render.<format>`, `profiles.<profile>.render.all` | The same, rendered with `--profile <profile>` from the same frozen results. |
| `lock` | The parsed `quarto2nix.lock`. |

Notes:
- **A document executes** when one of its cells is not raw output (`=html`,
  `=latex`, ...).
- **A book's single-file formats (PDF, ...) render every chapter**, so a
  chapter executes in a copy of the book cut down to the first chapter and
  itself.
- **A project of documents with formats of their own**, such as a directory
  of slide decks with a `_quarto.yml` that names no format, executes and
  renders each document in the formats of its front matter. A project of type
  `default` without an output directory renders into one of its own; the
  output keeps the layout of the sources.
- **A project of type `default` renders each document on its own**, for
  each of its formats: the project's `_quarto.yml` is cut down to the
  document (`project.render`), since Quarto renders a file named on the
  command line without its frozen results. `render.<format>` and
  `render.all` gather these renders, so a document changes only its own,
  and the renders run in parallel. The other types (book, website, ...)
  render in one piece: their pages share the navigation, the search index
  and the sitemap.
- **Several formats in one render.** Once Quarto 1.10.18 has typeset a
  document, it removes the document's supporting files (`<document>_files`)
  unless `keep-tex` is set; rendering a PDF together with HTML or EPUB then
  leaves the figures of the others out of the output, or the PDF without its
  own. `render.all` of a project of another type than `default` therefore
  passes `-M keep-tex:true` when a PDF format renders with other formats,
  and the figures of the PDF (`figure-pdf/`) are published next to those of
  the HTML. Rendering the formats one after the
  other instead does not work for a book: each render empties the output
  directory.
- **With `pdfa`**, every PDF output is checked by veraPDF after rendering, and
  the build fails, with the failed rules in its log, when one does not
  conform. Before the check, images marked `/Interpolate true` (which cairo
  writes for smoothed rasters, such as ggplot's colour bars) are set to
  `false`, since PDF/A-2 forbids them. The format itself makes the PDF a PDF/A
  (`hyperrefoptions: [pdfa]`, ...).
- **knitr dependencies.** A book in one file can leave knitr dependencies
  (`knit_meta`) in its frozen results, which Quarto would turn into LaTeX
  with R at render time. Empty ones are dropped; a document with non-empty
  ones fails to execute.

### `panache`, `mkPanache { panache ? { }, air ? { }, ruff ? { } }`

[panache] with air for R cells and ruff for Python cells, and their
configuration. The settings of a project are merged into the defaults below,
table by table; a list replaces the list it meets.

```toml
[format]
wrap = "sentence"
math = "single-line"
math-delimiter-style = "dollars"
table-indent = 0
tab-stops = "normalize"
tab-width = 2

[formatters]
r = "air"
python = "ruff"

[linters]
r = "arity"
python = "ruff"

[lint]
ignore = ["undefined-references", "citation-keys", "missing-chunk-labels", "heading-hierarchy"]
```

air runs with its defaults, and ruff ignores `B018` and `I001`: a chunk
reaches ruff alone, where a terminal expression is how Quarto displays a
value, and imports spread over chunks cannot be sorted.

The configuration reaches panache through `PANACHE_CONFIG`, which panache
reads only when it finds no `panache.toml`, `.panache.toml` or
`.config/panache.toml` in the project.
A project configures panache through these arguments, not through a file of
its own.

[panache]: https://panache.bz

### `mkHooks { git-hooks, src, quarto ? quarto, formatting ? { }, projects ? [ "." ], hooks ? { } }`

The pre-commit hooks of a project, from the source of [git-hooks.nix]:

- statix, deadnix and nixfmt on Nix files, with lon's generated `lon.nix`
  (at the root or under `nix/`) left out;
- commitizen on commit messages;
- `panache-format` and `panache-lint` on `.qmd` and `.Rmd` files, configured
  by `formatting = { panache = ...; air = ...; ruff = ...; }` as for
  `mkPanache`;
- `quarto2nix-lock`: `quarto2nix-lock --check` in each directory of
  `projects`.

`hooks` adds hooks, or replaces those of the same name.

[git-hooks.nix]: https://github.com/cachix/git-hooks.nix

### `mkShell { env, quarto ? quarto, R ? env.R, hooks ? null, formatting ? { }, project ? null, packages ? [ ], variables ? { } }`

The development shell of a project:
- Quarto, the R and Python of `env`, panache with air and ruff, and lon;
- `env.variables` and `variables`;
- `PANACHE_BIN`, for editors;
- the shell hook of `hooks`, which installs the pre-commit hooks;
- with `project`, from `mkProject`, the command `quarto2nix-preview`.

`quarto2nix-preview` runs `quarto preview` with its arguments, from the
project's directory, after copying `project.freeze` into `_freeze`, and
passes `-M freeze:auto`. The preview then starts from the frozen results Nix
has, built or fetched when the command runs, and executes no document. A
document saved during the preview executes again with the R and Python of
the shell, as Quarto always does in an incremental render; its new frozen
results stay in the local `_freeze`, outside Nix.

`R` replaces the R of the render, for instance with editor packages on top of
it:

```nix
R = env.R.override (old: {
  packages = old.packages ++ [ pkgs.rPackages.languageserver ];
});
```

### `init`

`quarto2nix-init` and `quarto2nix-lock`, with the Quarto of quarto2nix and
with git and lon. `quarto2nix-init` runs `nix-shell` and `nix-instantiate`
from the `PATH`, with the nixpkgs the project pins, to find and lock its R
packages.

## Planned

- **Files outside the project.** A project in a directory of the repository
  (`root`) often reads shared files of the repository through a tracked
  symbolic link, such as `slides/deck/data -> ../../data`. `quarto2nix-lock`
  records paths relative to the project, and leaves out those that resolve
  outside it, so the document's execution does not see them. The lockfile
  will record them relative to the repository, so that a directory of slide
  decks builds with `root` like any other project.
- **One execution per frozen result.** Frozen results are named after the
  output a format makes, not after the format: `kaobook-pdf` and every other
  PDF format write `execute-results/tex.json` and `figure-pdf/`. Today a
  document executes once per format. It will execute once per kind of output,
  so that a project with several PDF formats executes its code once for all
  of them.
