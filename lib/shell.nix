# The development shell of a Quarto project: Quarto, the R and Python of its
# lockfiles, panache with air and ruff, lon, and its pre-commit hooks.
{ pkgs }:

{
  # The R and Python environments, from mkEnv.
  env,
  quarto ? import ./quarto.nix { inherit pkgs; } { },
  # The R on the PATH: that of the render by default, or one with editor
  # packages on top of it.
  R ? env.R,
  # The pre-commit hooks, from mkHooks.
  hooks ? null,
  # The panache, air and ruff settings of the project, as for mkHooks.
  formatting ? { },
  # The project, from mkProject: quarto2nix-preview previews it from the
  # frozen results Nix has.
  project ? null,
  # Tools on top of these.
  packages ? [ ],
  # Environment variables on top of those of env.
  variables ? { },
}:

let
  formatters = import ./formatters.nix { inherit pkgs; } formatting;

  # quarto preview, from the root of the project, with _freeze filled from
  # the frozen results of the project's derivations; freeze:auto makes the
  # preview use them. The derivation is built when the command runs, not when
  # the shell starts.
  preview = pkgs.writeShellScriptBin "quarto2nix-preview" ''
    set -euo pipefail
    freeze=$(nix-store --realise ${builtins.unsafeDiscardOutputDependency project.freeze.drvPath})
    cd "$(git rev-parse --show-toplevel)/${project.root}"
    mkdir -p _freeze
    cp -r --no-preserve=mode "$freeze"/. _freeze/
    exec quarto preview "$@" -M freeze:auto
  '';
in
pkgs.mkShell (
  env.variables
  // variables
  // {
    PANACHE_BIN = pkgs.lib.getExe formatters.panache;
    nativeBuildInputs = [
      quarto
      formatters.panache
      pkgs.air-formatter
      pkgs.ruff
      pkgs.lon
    ]
    ++ pkgs.lib.optional (R != null) R
    ++ pkgs.lib.optional (env.python != null) env.python
    ++ pkgs.lib.optional (project != null) preview
    ++ packages;
    shellHook = pkgs.lib.optionalString (hooks != null) hooks.shellHook;
  }
)
