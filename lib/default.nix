{ pkgs }:

let
  inherit (pkgs) lib;

  parseQmd = import ./parse.nix { inherit lib; };

  # Metadata that changes what knitr evaluates, what it prints while
  # evaluating (and stores in the cache), or the cache key it computes:
  # `execute` (eval, warning, message, error, cache), `knitr` (opts_chunk,
  # opts_knit) and `df-print`. It is read from _quarto.yml and the document
  # front matter, top level and `format.<name>`. The rest of the metadata
  # stays out of the cells' inputs.
  execKeys = [
    "execute"
    "knitr"
    "df-print"
  ];

  yamlToJSON =
    name: file:
    builtins.fromJSON (
      builtins.readFile (
        pkgs.runCommand "${name}.json" { nativeBuildInputs = [ pkgs.yq-go ]; } ''
          yq -o=json '. // {}' ${file} > $out
        ''
      )
    );

  splitFrontMatter =
    text:
    let
      lines = lib.splitString "\n" text;
      closing = lib.lists.findFirstIndex (l: l == "---") null (lib.drop 1 lines);
    in
    if lines != [ ] && lib.head lines == "---" && closing != null then
      {
        yaml = lib.concatStringsSep "\n" (lib.sublist 1 closing lines);
        body = lib.concatStringsSep "\n" (lib.drop (closing + 2) lines);
      }
    else
      {
        yaml = "";
        body = text;
      };

  rString = s: "\"" + lib.escape [ "\\" "\"" ] s + "\"";

  # An R profile (R_PROFILE_USER) for every R session quarto2nix starts.
  #
  # - Cached chunks use knitr cache level 1: the cache key is the code plus
  #   the options that change evaluation (eval, message, warning, error,
  #   cache.*). The cache holds what evaluate() recorded (source, printed
  #   output, plots); at each render knitr passes it through the current
  #   hooks, so captions apply and plots are redrawn at the current size.
  # - The chunks listed in `uncached` are never cached: they are evaluated
  #   in every session.
  # - evaluate::evaluate, which knitr calls only for a chunk it does not read
  #   from the cache, fails for the chunks listed in `forbidden`.
  guardProfile =
    {
      forbidden,
      uncached,
    }:
    builtins.toFile "q2n-guard.R" ''
      local({
        forbidden <- c(${lib.concatMapStringsSep ", " rString forbidden})
        uncached <- c(${lib.concatMapStringsSep ", " rString uncached})
        setHook(packageEvent("knitr", "onLoad"), function(...) {
          knitr::opts_hooks$set(cache = function(options) {
            if (options$label %in% uncached) options$cache <- FALSE
            else if (isTRUE(options$cache)) options$cache <- 1
            options
          })
        })
        setHook(packageEvent("evaluate", "onLoad"), function(...) {
          ns <- asNamespace("evaluate")
          original <- get("evaluate", envir = ns)
          guarded <- function(...) {
            label <- knitr::opts_current$get("label")
            if (!is.null(label) && label %in% forbidden)
              stop("quarto2nix: chunk '", label, "' was evaluated instead of read from the cache")
            original(...)
          }
          unlockBinding("evaluate", ns)
          assign("evaluate", guarded, envir = ns)
          lockBinding("evaluate", ns)
        })
      })
    '';

  # Chunk options that enter knitr's level-1 cache key or change evaluation.
  # Every other option (captions, figure sizes, echo, ...) is left out of the
  # reduced documents, so changing it rebuilds no cell.
  evalOptionKeys = [
    "label"
    "dependson"
    "eval"
    "cache"
    "cache-path"
    "cache.path"
    "cache-globals"
    "cache.globals"
    "cache-lazy"
    "cache.lazy"
    "message"
    "warning"
    "error"
    "R.options"
  ];

  # Keep the option lines whose key is in evalOptionKeys, with their
  # continuation lines.
  evalOptions =
    optionLines:
    (lib.foldl' (
      acc: l:
      let
        key = builtins.match "#\\|[[:space:]]*([A-Za-z.-]+):.*" l;
        keep = if key == null then acc.keep else lib.elem (lib.head key) evalOptionKeys;
      in
      {
        inherit keep;
        lines = acc.lines ++ lib.optional keep l;
      }
    ) { keep = false; lines = [ ]; } optionLines).lines;


  # knitr keeps one `__packages` file per cache directory; merge them.
  mergeCaches = dest: caches: ''
    mkdir -p ${dest}
    for c in ${lib.escapeShellArgs caches}; do
      for f in $c/cache/*; do
        case "$(basename $f)" in
          __packages) cat $f >> ${dest}/__packages.all ;;
          *) cp $f ${dest}/ ;;
        esac
      done
    done
    if [ -f ${dest}/__packages.all ]; then
      awk '!seen[$0]++' ${dest}/__packages.all > ${dest}/__packages
      rm ${dest}/__packages.all
    fi
    chmod -R u+w ${dest}
  '';
in
rec {
  inherit parseQmd;

  # The R and Python environments of a project, from renv.lock and uv.lock.
  mkEnv = import ./env.nix { inherit pkgs; };

  # Build a Quarto project for one format, with each cached R chunk of the
  # listed documents evaluated in its own derivation (a cell).
  #
  # In each document:
  # - setup chunks (`isSetup label`) are never cached and are evaluated in
  #   every cell and in the format;
  # - chunks with `cache: false` are evaluated in the format, and in the
  #   cells that depend on them;
  # - every other R chunk is a cell.
  #
  # A cell derivation renders a reduced document, placed at the document's
  # path in a minimal project: the setup chunks, the packages that the
  # chunks before the cell attach, the cell's `dependson` ancestors and the
  # cell itself. Ancestors that are cells are read from the knitr cache that
  # their own derivations produced; the cell's knitr cache entry is the
  # output. The format derivation renders the project with every cache entry
  # in place and fails if a cell is evaluated.
  #
  #   src        : the project root, a path (the git-tracked files are used)
  #   docs       : the documents whose chunks become cells, relative to src
  #   quarto     : quarto with the R packages the documents need
  #   format     : the Quarto format to render
  #   outputDir  : the directory quarto renders into, relative to src
  #   execInputs : files the R code reads, relative to src (git-tracked
  #                ones): a list for all documents, or an attribute set from
  #                document to list
  #   isSetup    : which labels are setup chunks
  mkProject =
    {
      name,
      src,
      docs,
      quarto,
      format ? "html",
      outputDir,
      execInputs ? [ ],
      isSetup ? lib.hasPrefix "setup",
      nativeBuildInputs ? [ ],
      env ? { },
    }:
    let
      projectMeta =
        if builtins.pathExists (src + "/_quarto.yml") then
          yamlToJSON "${name}-project-meta" (src + "/_quarto.yml")
        else
          { };

      pick = lib.filterAttrs (n: _: lib.elem n execKeys);
      formatPart =
        m:
        let
          f = (m.format or { }).${format} or { };
        in
        if builtins.isAttrs f then pick f else { };

      # The minimal project the reduced documents are rendered in.
      miniProject = builtins.toFile "_quarto.yml" (
        builtins.toJSON {
          project = {
            type = "default";
          }
          // lib.optionalAttrs (projectMeta.project ? execute-dir) {
            inherit (projectMeta.project) execute-dir;
          };
        }
      );

      runtime = {
        nativeBuildInputs = [ quarto ] ++ nativeBuildInputs;
        LOCALE_ARCHIVE = "${pkgs.glibcLocales}/lib/locale/locale-archive";
        LC_ALL = "en_US.UTF-8";
      }
      // env;

      isUncached =
        c:
        lib.any (
          l: builtins.match "#\\|[[:space:]]*cache:[[:space:]]*(false|FALSE)[[:space:]]*" l != null
        ) c.optionLines
        || builtins.match ".*[ ,]cache[[:space:]]*=[[:space:]]*(FALSE|F)[[:space:]]*[,}].*" c.header != null;

      docInfo =
        doc:
        let
          text = builtins.readFile (src + "/${doc}");
          parsed = parseQmd text;
          fm = splitFrontMatter text;
          slug = lib.replaceStrings [ "/" "." ] [ "-" "-" ] doc;
          docMeta = yamlToJSON "${name}-${slug}-meta" (builtins.toFile "front-matter.yml" fm.yaml);
          execMeta = lib.foldl' lib.recursiveUpdate { } [
            (pick projectMeta)
            (formatPart projectMeta)
            (pick docMeta)
            (formatPart docMeta)
          ];

          dir = dirOf doc;
          base = lib.removeSuffix ".qmd" (baseNameOf doc);
          # The cache directory knitr uses under quarto for this format.
          cacheDir = lib.optionalString (dir != ".") "${dir}/" + "${base}_cache/${format}";

          chunks = parsed.cells;
          setupLabels = lib.filter isSetup parsed.order;
          uncached = lib.filter (l: isSetup l || isUncached chunks.${l}) parsed.order;
          cellOrder = lib.filter (l: !(lib.elem l uncached)) parsed.order;

          # dependson closure, setup chunks left out (every cell has them).
          ancestors =
            label:
            let
              direct = lib.filter (d: !(isSetup d)) chunks.${label}.deps;
              missing = lib.filter (d: !(chunks ? ${d})) direct;
            in
            if missing != [ ] then
              throw "quarto2nix: ${doc}: chunk ${label} depends on unknown chunk(s) ${toString missing}"
            else
              lib.unique (lib.concatMap (d: [ d ] ++ ancestors d) direct);

          inDocOrder = labels: lib.filter (l: lib.elem l labels) parsed.order;

          # Packages attached by library() or require() in the chunks before
          # `label`, in document order: a cell sees them attached, as it would
          # in a render of the whole document.
          packagesBefore =
            label:
            lib.unique (
              lib.concatMap (
                l:
                lib.concatMap (
                  line:
                  let
                    m = builtins.match ".*(library|require)\\(([A-Za-z][A-Za-z0-9.]*)\\).*" line;
                  in
                  lib.optional (m != null) (lib.elemAt m 1)
                ) chunks.${l}.codeLines
              ) (lib.filter (l: !(isSetup l)) (lib.take (lib.lists.findFirstIndex (l: l == label) 0 parsed.order) parsed.order))
            );

          chunkText =
            c:
            lib.concatStringsSep "\n" (
              [ c.header ] ++ evalOptions c.optionLines ++ c.codeLines ++ [ "```" ]
            );

          packagesChunk =
            packages:
            lib.concatStringsSep "\n" (
              [
                "```{r q2n-packages}"
                "#| include: false"
                "#| cache: false"
              ]
              ++ map (p: "suppressPackageStartupMessages(library(${p}))") packages
              ++ [ "```" ]
            );

          miniDoc =
            label:
            lib.concatStringsSep "\n" (
              [
                "---"
                (builtins.toJSON (
                  execMeta
                  // {
                    execute = (execMeta.execute or { }) // {
                      cache = true;
                    };
                  }
                ))
                "---"
                ""
              ]
              ++ map (l: chunkText chunks.${l} + "\n") setupLabels
              ++ lib.optional (packagesBefore label != [ ]) (packagesChunk (packagesBefore label) + "\n")
              ++ map (l: chunkText chunks.${l} + "\n") (inDocOrder (ancestors label) ++ [ label ])
            );

          inputs = if builtins.isList execInputs then execInputs else execInputs.${doc} or [ ];
          execSrc = lib.fileset.toSource {
            root = src;
            fileset = lib.fileset.intersection (lib.fileset.gitTracked src) (
              lib.fileset.unions (map (p: src + "/${p}") inputs)
            );
          };

          cells = lib.genAttrs cellOrder (
            label:
            let
              parents = map (l: cells.${l}) (lib.filter (l: lib.elem l cellOrder) (inDocOrder (ancestors label)));
            in
            pkgs.stdenvNoCC.mkDerivation (
              runtime
              // {
                name = "${name}-cell-${label}";
                dontUnpack = true;
                miniDoc = miniDoc label;
                passAsFile = [ "miniDoc" ];
                R_PROFILE_USER = guardProfile {
                  forbidden = lib.remove label allCells;
                  inherit uncached;
                };
                buildPhase = ''
                  runHook preBuild
                  export HOME=$TMPDIR
                  mkdir work
                  ${lib.optionalString (inputs != [ ]) "cp -r ${execSrc}/. work/"}
                  chmod -R u+w work
                  cp ${miniProject} work/_quarto.yml
                  mkdir -p work/${dir}
                  cp $miniDocPath work/${doc}
                  cd work
                  ${mergeCaches cacheDir parents}
                  quarto render ${doc} --to ${format}
                  mkdir -p $out/cache
                  cp ${cacheDir}/${label}_* $out/cache/
                  if [ -f ${cacheDir}/__packages ]; then
                    cp ${cacheDir}/__packages $out/cache/
                  fi
                  runHook postBuild
                '';
                dontInstall = true;
              }
            )
          );
        in
        {
          inherit
            parsed
            execMeta
            cacheDir
            cellOrder
            uncached
            cells
            ;
        };

      infos = lib.genAttrs docs docInfo;
      allCells = lib.concatMap (d: infos.${d}.cellOrder) docs;
      allUncached = lib.concatMap (d: infos.${d}.uncached) docs;
      cells = lib.foldl' (acc: d: acc // infos.${d}.cells) { } docs;
    in
    assert lib.assertMsg (
      lib.length allCells == lib.length (lib.unique allCells)
    ) "quarto2nix: the same chunk label appears in two documents";
    pkgs.stdenvNoCC.mkDerivation (
      runtime
      // {
        inherit name;
        # manuscript projects call `which` while rendering their notebooks
        nativeBuildInputs = runtime.nativeBuildInputs ++ [ pkgs.which ];
        src = lib.fileset.toSource {
          root = src;
          fileset = lib.fileset.gitTracked src;
        };
        R_PROFILE_USER = guardProfile {
          forbidden = allCells;
          uncached = allUncached;
        };
        # Every cell must be read from the cache. The guard in the R profile
        # stops an evaluation; independently, knitr writes a new cache entry
        # for each chunk it evaluates, so a new entry for a cell also fails
        # the build. Chunks of other knitr engines (mermaid, dot) run no R
        # code and are cached by knitr as usual.
        buildPhase = ''
          runHook preBuild
          export HOME=$TMPDIR
          ${lib.concatMapStrings (d: mergeCaches infos.${d}.cacheDir (lib.attrValues infos.${d}.cells)) docs}
          cacheEntries() {
            ${lib.concatMapStrings (
              d:
              lib.optionalString (infos.${d}.cellOrder != [ ]) ''
                ls ${infos.${d}.cacheDir} | grep -E ${
                  lib.escapeShellArg "^(${
                    lib.concatMapStringsSep "|" (l: lib.escapeRegex l) infos.${d}.cellOrder
                  })_[0-9a-f]{32}\\."
                } | sed 's|^|${infos.${d}.cacheDir}/|'
              ''
            ) docs}
          }
          cacheEntries | sort > $TMPDIR/cache-before
          quarto render --to ${format}
          cacheEntries | sort > $TMPDIR/cache-after
          if ! cmp -s $TMPDIR/cache-before $TMPDIR/cache-after; then
            echo "quarto2nix: knitr wrote new cache entries, so chunks were evaluated:" >&2
            comm -13 $TMPDIR/cache-before $TMPDIR/cache-after >&2
            exit 1
          fi
          runHook postBuild
        '';
        installPhase = ''
          runHook preInstall
          cp -r ${outputDir} $out
          runHook postInstall
        '';
        passthru = {
          inherit cells infos;
        };
      }
    );

  # mkProject for a single document whose setup chunk is `setupLabel`.
  mkDocument =
    {
      doc ? "index.qmd",
      setupLabel ? "setup",
      ...
    }@args:
    mkProject (
      removeAttrs args [
        "doc"
        "setupLabel"
      ]
      // {
        docs = [ doc ];
        isSetup = l: l == setupLabel;
      }
    );
}
