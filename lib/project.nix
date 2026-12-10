# A Quarto project split into derivations along its quarto2nix.lock:
#
# - execute.<document>.<format>: the code of one document, executed for one
#   format; the output is the document's freezer directory (execution
#   results and figures);
# - render.<format>: the project rendered for one format from the frozen
#   results of every document, with neither R nor Python: executing code
#   fails, and so does any rewrite of a frozen result.
#
# An execute derivation sees only what execution needs: _quarto.yml, the
# project's extensions, the document, the files it includes and the files
# its code reads, as listed in the lockfile. A change elsewhere in the
# project, such as the bibliography or another document, executes nothing
# again.
{ pkgs }:

{
  name,
  src,
  quarto ? pkgs.quarto,
  # The R and Python environments, from mkEnv: by default those of the
  # lockfiles at the root of src.
  env ? import ./env.nix { inherit pkgs; } { inherit src; },
  # Tools quarto calls while rendering (LaTeX, mermaid-cli, ...).
  nativeBuildInputs ? [ ],
  # Environment variables for every derivation.
  variables ? { },
  formats ? null,
}:

let
  inherit (pkgs) lib;
  inherit (lib) fileset;

  lock = builtins.fromJSON (builtins.readFile (src + "/quarto2nix.lock"));
  project = lock.project;
  isBook = project.type == "book";
  renderFormats = if formats == null then project.formats else formats;

  tracked = fileset.gitTracked src;
  existing = p: lib.optional (builtins.pathExists (src + "/${p}")) (src + "/${p}");

  # A document executes code when one of its cells is not raw output
  # (=html, =latex, ...).
  executes = doc: lib.any (l: !(lib.hasPrefix "=" l)) lock.documents.${doc}.languages;
  executable = lib.filter executes (lib.attrNames lock.documents);

  slug = lib.replaceStrings [ "/" "." ] [ "-" "-" ];

  # Where quarto keeps the frozen results of a document, relative to the
  # project: <freezer>/<directory>/<basename without extension>.
  freezerPath =
    doc:
    let
      dir = dirOf doc;
      base = lib.removeSuffix ".qmd" (baseNameOf doc);
    in
    if dir == "." then base else "${dir}/${base}";

  runtime = {
    LOCALE_ARCHIVE = "${pkgs.glibcLocales}/lib/locale/locale-archive";
    LC_ALL = "en_US.UTF-8";
  }
  // variables;

  # The first document of the book, which a book needs to render.
  firstDocument = lib.head project.render;

  executeSource =
    doc:
    let
      d = lock.documents.${doc};
    in
    fileset.toSource {
      root = src;
      fileset = fileset.intersection tracked (
        fileset.unions (
          map (p: src + "/${p}") ([ doc ] ++ d.includes ++ d.inputs)
          ++ existing "_quarto.yml"
          ++ existing "_extensions"
          ++ lib.optionals isBook (existing firstDocument)
        )
      );
    };

  # Book formats that make one file (pdf, ...) render every chapter whatever
  # the files given on the command line: the book is cut down to its first
  # document and this one.
  restrictBook = doc: ''
    yq -i '.book.chapters = ${builtins.toJSON (lib.unique [ firstDocument doc ])} | del(.book.appendices)' _quarto.yml
  '';

  mkExecute =
    doc: format:
    pkgs.stdenvNoCC.mkDerivation (
      runtime
      // env.variables
      // {
        name = "${name}-execute-${slug doc}-${format}";
        src = executeSource doc;
        nativeBuildInputs = [
          quarto
          pkgs.jq
          pkgs.which
          pkgs.yq-go
        ]
        ++ nativeBuildInputs;
        buildPhase = ''
          runHook preBuild
          export HOME=$TMPDIR TEXMFVAR=$TMPDIR/texmf-var
          ${lib.optionalString isBook (restrictBook doc)}
          # Rendering may fail after execution (a missing bibliography, ...):
          # what counts is the frozen result.
          quarto render ${lib.escapeShellArg doc} --to ${format} || true
          results=.quarto/_freeze/${freezerPath doc}
          if ! ls $results/execute-results/*.json > /dev/null 2>&1; then
            echo "quarto2nix: executing ${doc} for ${format} left no frozen result" >&2
            exit 1
          fi
          # A book in one file (pdf, ...) leaves knitr's dependencies as
          # knit_meta, which quarto turns into header includes with R at
          # render time. An empty knit_meta yields nothing: dropping it keeps
          # R out of the render.
          for json in $results/execute-results/*.json; do
            jq -e '.result.engineDependencies.knitr' $json > /dev/null || continue
            if ! "$(dirname "$QUARTO_R")/Rscript" -e '
              meta <- jsonlite::fromJSON(commandArgs(TRUE), simplifyVector = FALSE)$result$engineDependencies$knitr
              quit(status = length(unlist(lapply(meta, jsonlite::unserializeJSON), recursive = FALSE)) > 0)
            ' $json; then
              echo "quarto2nix: ${doc} records knitr dependencies (knit_meta) for ${format}, which quarto2nix does not render" >&2
              exit 1
            fi
            jq 'del(.result.engineDependencies.knitr)' $json > $TMPDIR/frozen.json
            mv $TMPDIR/frozen.json $json
          done
          runHook postBuild
        '';
        installPhase = ''
          mkdir -p $out
          cp -r .quarto/_freeze/${freezerPath doc}/. $out/
        '';
      }
    );

  execute = lib.genAttrs executable (doc: lib.genAttrs renderFormats (mkExecute doc));

  mkRender =
    format:
    pkgs.stdenvNoCC.mkDerivation (
      runtime
      // {
        name = "${name}-${format}";
        src = fileset.toSource {
          root = src;
          fileset = tracked;
        };
        nativeBuildInputs = [
          quarto
          pkgs.which
        ]
        ++ nativeBuildInputs;
        # QUARTO_R and QUARTO_PYTHON point nowhere: executing code fails.
        QUARTO_R = "/quarto2nix/no-execution/R";
        QUARTO_PYTHON = "/quarto2nix/no-execution/python";
        buildPhase = ''
          runHook preBuild
          export HOME=$TMPDIR TEXMFVAR=$TMPDIR/texmf-var
          ${lib.concatMapStrings (doc: ''
            mkdir -p _freeze/${freezerPath doc}
            cp -r --no-preserve=mode ${execute.${doc}.${format}}/. _freeze/${freezerPath doc}/
          '') executable}
          touch $TMPDIR/frozen
          quarto render --to ${format} -M freeze:auto
          # Executing a document rewrites its frozen results.
          executed=$(find _freeze -name '*.json' -newer $TMPDIR/frozen)
          if [ -n "$executed" ]; then
            echo "quarto2nix: rendering ${format} executed code again:" $executed >&2
            exit 1
          fi
          runHook postBuild
        '';
        installPhase = ''
          cp -r ${project.output-dir or "_site"} $out
        '';
      }
    );
in
{
  inherit execute lock;
  render = lib.genAttrs renderFormats mkRender;
}
