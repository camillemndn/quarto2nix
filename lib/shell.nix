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
  # Tools on top of these.
  packages ? [ ],
  # Environment variables on top of those of env.
  variables ? { },
}:

let
  formatters = import ./formatters.nix { inherit pkgs; } formatting;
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
    ++ packages;
    shellHook = pkgs.lib.optionalString (hooks != null) hooks.shellHook;
  }
)
