# A Quarto project split into derivations along its quarto2nix.lock:
#
# - execute.<document>.<format>: the code of one document, executed for one
#   format; the output is the document's freezer directory (execution
#   results and figures);
# - render.<format>: the project rendered for one format from the frozen
#   results of every document, with neither R nor Python: executing code
#   fails, and so does any rewrite of a frozen result;
# - render.all: every format of the project in one render;
# - profiles.<profile>.render.<format>, profiles.<profile>.render.all: the
#   same with a Quarto profile.
#
# An execute derivation sees only what execution needs: _quarto.yml, the
# project's extensions, the document, the files it includes and the files
# its code reads, as listed in the lockfile. A change elsewhere in the
# project, such as the bibliography or another document, executes nothing
# again.
{ pkgs }:

{
  name,
  # The root of the git repository.
  src,
  # The directory of the project in it, with its _quarto.yml and
  # quarto2nix.lock.
  root ? ".",
  quarto ? import ./quarto.nix { inherit pkgs; } { },
  # The R and Python environments, from mkEnv: by default those of the
  # lockfiles at the root of src.
  env ? import ./env.nix { inherit pkgs; } { inherit src; },
  # Tools quarto calls while rendering (LaTeX, mermaid-cli, ...).
  nativeBuildInputs ? [ ],
  # Environment variables for every derivation.
  variables ? { },
  formats ? null,
  # Quarto profiles (_quarto-<profile>.yml) rendered from the same frozen
  # results.
  profiles ? [ ],
  # The PDF/A flavour of the PDF outputs ("2b", ...), or null. Their format
  # makes them PDF/A (hyperref's pdfa option, ...); images are set not to be
  # interpolated, and veraPDF checks every PDF output.
  pdfa ? null,
}:

let
  inherit (pkgs) lib;
  inherit (lib) fileset;

  inProject = p: if root == "." then src + "/${p}" else src + "/${root}/${p}";

  lock = builtins.fromJSON (builtins.readFile (inProject "quarto2nix.lock"));
  inherit (lock) project;
  isBook = project.type == "book";
  isDefault = project.type == "default";

  # The formats a document renders to: those of the project, or, in a
  # project of documents with formats of their own (decks), its own.
  documentFormats =
    doc:
    let
      own = lock.documents.${doc}.formats or [ ];
    in
    if formats != null then
      formats
    else if project.formats != [ ] then
      project.formats
    else
      own;

  # A project with formats of its own renders to each of them on its own
  # (render.<format>); every project renders all its formats at once
  # (render.all).
  renderFormats = if formats == null then project.formats else formats;

  # Where quarto writes the project: a project of type default writes next to
  # its sources unless told otherwise.
  outputDir =
    if project.output-dir or null != null then
      project.output-dir
    else
      {
        book = "_book";
        website = "_site";
        manuscript = "_manuscript";
      }
      .${project.type} or "_quarto2nix-output";
  # The formats that make a PDF: pdf, beamer and the formats of extensions
  # built on them (kaobook-pdf, ...).
  isPdf =
    format:
    lib.any (base: format == base || lib.hasSuffix "-${base}" format) [
      "pdf"
      "beamer"
    ];

  # The PDF outputs of a render, relative to the output directory: that of a
  # book in its root, that of a document next to where it renders.
  pdfOutputs =
    formatsOf:
    if isBook then
      lib.optional (lib.any isPdf (formatsOf firstDocument)) "*.pdf"
    else
      map (doc: lib.removeSuffix ".qmd" doc + ".pdf") (
        lib.filter (doc: lib.any isPdf (formatsOf doc)) (lib.attrNames lock.documents)
      );

  # PDF/A-2 forbids /Interpolate true on images (ISO 19005-2, 6.2.8), which
  # cairo writes for a raster drawn smoothed. qpdf rewrites the PDF in a
  # form where the key can be edited as text, then compresses it again, with
  # the end of line before `endstream` that PDF/A requires.
  pdfaFix = ''
    for pdf in "$@"; do
      if grep -aq '/Interpolate true' "$pdf"; then
        qpdf --qdf --object-streams=disable "$pdf" $TMPDIR/qdf.pdf
        LC_ALL=C sed 's|/Interpolate true|/Interpolate false|g' $TMPDIR/qdf.pdf > $TMPDIR/edited.pdf
        fix-qdf $TMPDIR/edited.pdf > $TMPDIR/fixed.pdf
        qpdf --deterministic-id --object-streams=generate --compress-streams=y --newline-before-endstream $TMPDIR/fixed.pdf "$pdf"
      fi
    done
    verapdf --flavour ${pdfa} --format text --verbose "$@" > $TMPDIR/verapdf.txt || {
      cat $TMPDIR/verapdf.txt >&2
      echo "quarto2nix: not PDF/A-${pdfa}:" "$@" >&2
      exit 1
    }
  '';

  outputArgs = lib.optionals (project.output-dir or null == null && project.type == "default") [
    "--output-dir"
    outputDir
  ];

  tracked = fileset.gitTracked src;
  existing = p: lib.optional (builtins.pathExists (inProject p)) (inProject p);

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
          map inProject ([ doc ] ++ d.includes ++ d.inputs)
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
    yq -i '.book.chapters = ${
      builtins.toJSON (
        lib.unique [
          firstDocument
          doc
        ]
      )
    } | del(.book.appendices)' _quarto.yml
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
          cd ${root}
          ${lib.optionalString isBook (restrictBook doc)}
          # The bibliography is not here: citeproc is off. Rendering may still
          # fail after execution (a template partial, ...): what counts is the
          # frozen result.
          quarto render ${lib.escapeShellArg doc} --to ${format} -M citeproc:false || true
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

  execute = lib.genAttrs executable (doc: lib.genAttrs (documentFormats doc) (mkExecute doc));

  # The frozen results of every document for every format, laid out as the
  # project's _freeze directory: quarto preview starts from them.
  freeze = pkgs.runCommand "${name}-freeze" { } (
    lib.concatMapStrings (
      doc:
      lib.concatMapStrings (format: ''
        mkdir -p $out/${freezerPath doc}
        cp -r --no-preserve=mode ${execute.${doc}.${format}}/. $out/${freezerPath doc}/
      '') (documentFormats doc)
    ) executable
    + ''
      mkdir -p $out
    ''
  );

  # The project rendered by `quarto render` with the arguments `args`, from
  # the frozen results of each document for the formats `formatsOf` gives;
  # with `document`, the project cut down to that document; with `outputs`,
  # only those files of the output (shell patterns).
  mkRender =
    {
      label,
      formatsOf,
      args,
      document ? null,
      outputs ? null,
    }:
    pkgs.stdenvNoCC.mkDerivation (
      runtime
      // {
        name = "${name}-${label}";
        src = fileset.toSource {
          root = src;
          fileset = tracked;
        };
        nativeBuildInputs = [
          quarto
          pkgs.which
        ]
        ++ lib.optional (document != null) pkgs.yq-go
        ++ lib.optionals (pdfa != null) [
          pkgs.qpdf
          pkgs.verapdf
        ]
        ++ nativeBuildInputs;
        # QUARTO_R and QUARTO_PYTHON point nowhere: executing code fails.
        QUARTO_R = "/quarto2nix/no-execution/R";
        QUARTO_PYTHON = "/quarto2nix/no-execution/python";
        buildPhase = ''
          runHook preBuild
          export HOME=$TMPDIR TEXMFVAR=$TMPDIR/texmf-var
          cd ${root}
          ${lib.optionalString (document != null) ''
            # Quarto renders a file named on the command line without its
            # frozen results: the project renders, with only this document.
            yq -i ${lib.escapeShellArg ".project.render = [${builtins.toJSON document}]"} _quarto.yml
          ''}
          # The frozen results of the formats share the freezer directory of
          # their document: execute-results/<format>.json, figure-<format>/.
          ${lib.concatMapStrings (
            doc:
            lib.concatMapStrings (format: ''
              mkdir -p _freeze/${freezerPath doc}
              cp -r --no-preserve=mode ${execute.${doc}.${format}}/. _freeze/${freezerPath doc}/
            '') (formatsOf doc)
          ) executable}
          touch $TMPDIR/frozen
          quarto render ${lib.escapeShellArgs (args ++ outputArgs)} -M freeze:auto
          # Executing a document rewrites its frozen results. A project
          # without code has no _freeze.
          executed=
          if [ -d _freeze ]; then
            executed=$(find _freeze -name '*.json' -newer $TMPDIR/frozen)
          fi
          if [ -n "$executed" ]; then
            echo "quarto2nix: rendering ${label} executed code again:" $executed >&2
            exit 1
          fi
          ${lib.optionalString (pdfa != null && pdfOutputs formatsOf != [ ]) ''
            (
              cd ${outputDir}
              set -- ${lib.concatStringsSep " " (pdfOutputs formatsOf)}
              ${pdfaFix}
            )
          ''}
          runHook postBuild
        '';
        # The build phase leaves the shell in the project's directory.
        installPhase =
          if outputs == null then
            ''
              cp -r ${outputDir} $out
            ''
          else
            ''
              mkdir -p $out
              (cd ${outputDir} && cp ${lib.concatStringsSep " " outputs} $out/)
            '';
      }
    );
  # Once a document is typeset, quarto removes its supporting files
  # (<document>_files), unless keep-tex is set: rendering a PDF together with
  # other formats then leaves their figures out of the output. A PDF thus
  # renders with other formats only with keep-tex, which also publishes the
  # figures of the PDF.
  keepSupportingFiles =
    let
      all = lib.unique (lib.concatMap documentFormats (lib.attrNames lock.documents) ++ project.formats);
    in
    lib.optionals (lib.any isPdf all && lib.length all > 1) [
      "-M"
      "keep-tex:true"
    ];

  # The renders of the project with `profileArgs` (--profile <profile>, or
  # none for the default profile).
  mkRenders =
    suffix: profileArgs:
    if isDefault then mkDocumentRenders suffix profileArgs else mkProjectRenders suffix profileArgs;

  # The documents of a project of type default share nothing once rendered:
  # each renders on its own for each of its formats, and the renders of the
  # project gather them. A document then changes only its own renders, and
  # PDFs need no keep-tex.
  mkDocumentRenders =
    suffix: profileArgs:
    let
      documents = lib.mapAttrs (
        doc: _:
        lib.genAttrs (documentFormats doc) (
          format:
          mkRender {
            label = "${slug doc}-${format}${suffix}";
            formatsOf = d: lib.optional (d == doc) format;
            args = [
              "--to"
              format
            ]
            ++ profileArgs;
            document = doc;
          }
        )
      ) lock.documents;
      gather =
        label: renders:
        pkgs.runCommand "${name}-${label}" { } (
          ''
            mkdir -p $out
          ''
          + lib.concatMapStrings (render: ''
            cp -r --no-preserve=mode ${render}/. $out/
          '') renders
        );
    in
    lib.genAttrs renderFormats (
      format: gather (format + suffix) (lib.catAttrs format (lib.attrValues documents))
    )
    // {
      all = gather ("all" + suffix) (lib.concatMap lib.attrValues (lib.attrValues documents));
      inherit documents;
    };

  mkProjectRenders =
    suffix: profileArgs:
    lib.genAttrs renderFormats (
      format:
      mkRender {
        label = format + suffix;
        formatsOf = doc: lib.intersectLists [ format ] (documentFormats doc);
        args = [
          "--to"
          format
        ]
        ++ profileArgs;
        # A book in one file is that file: the figures the render leaves next
        # to it (keep-tex keeps some) are in the PDF.
        outputs = if isBook && isPdf format then [ "*.pdf" ] else null;
      }
    )
    // {
      # Every format of the project in one render, as `quarto render` leaves
      # them: the sitemap of a book website lists its PDF.
      all = mkRender {
        label = "all" + suffix;
        formatsOf = documentFormats;
        args = profileArgs ++ keepSupportingFiles;
      };
    };
in
{
  inherit
    execute
    freeze
    lock
    root
    ;
  render = mkRenders "" [ ];
  profiles = lib.genAttrs profiles (profile: {
    render = mkRenders "-${profile}" [
      "--profile"
      profile
    ];
  });
}
