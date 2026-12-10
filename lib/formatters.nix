# Panache for the Markdown of a project and the code of its cells, with air
# for R and ruff for Python, configured below. The settings of a project are
# merged into these, table by table; a list replaces the list it meets.
{ pkgs }:

{
  # panache.toml, air.toml and ruff.toml settings.
  panache ? { },
  air ? { },
  ruff ? { },
}:

let
  inherit (pkgs) lib;
  toml = pkgs.formats.toml { };

  # air reads air.toml from the directory of --stdin-file-path upwards.
  airDirectory = pkgs.linkFarm "air-config" [
    {
      name = "air.toml";
      path = toml.generate "air.toml" air;
    }
  ];

  ruffConfig = toml.generate "ruff.toml" (
    lib.recursiveUpdate {
      # Panache passes a chunk alone to ruff: a terminal expression is how
      # Quarto displays a value, and imports spread over chunks cannot be
      # sorted.
      lint.ignore = [
        "B018"
        "I001"
      ];
    } ruff
  );

  config = toml.generate "panache.toml" (
    lib.recursiveUpdate {
      format = {
        wrap = "sentence";
        math = "single-line";
        math-delimiter-style = "dollars";
        table-indent = 0;
        tab-stops = "normalize";
        tab-width = 2;
      };
      formatters = {
        r = "air";
        python = "ruff";
        air = {
          args = [
            "format"
            "--stdin-file-path"
            "${airDirectory}/chunk.R"
          ];
          stdin = true;
        };
        ruff.args = [
          "format"
          "--config"
          "${ruffConfig}"
          "--stdin-filename"
          "stdin.py"
          "-"
        ];
      };
      linters = {
        r = "arity";
        python = "ruff";
        ruff.args = [
          "check"
          "--config"
          "${ruffConfig}"
          "--output-format"
          "json"
        ];
      };
      lint.ignore = [
        # Pandoc resolves references and citations, out of panache's sight.
        "undefined-references"
        "citation-keys"
        "missing-chunk-labels"
        "heading-hierarchy"
      ];
    } panache
  );
in
{
  inherit config;

  panache = pkgs.symlinkJoin {
    name = "panache-quarto2nix";
    paths = [ pkgs.panache ];
    nativeBuildInputs = [ pkgs.makeWrapper ];
    postBuild = ''
      wrapProgram $out/bin/panache \
        --set-default PANACHE_CONFIG ${config} \
        --prefix PATH : ${
          lib.makeBinPath [
            pkgs.air-formatter
            pkgs.ruff
          ]
        }
    '';
    meta.mainProgram = "panache";
  };
}
