# The R and Python environments of a Quarto project, from its lockfiles:
# renv.lock for R, pyproject.toml and uv.lock for Python.
#
# `variables` points quarto at them: the nixpkgs quarto wrapper sets
# QUARTO_R, QUARTO_PYTHON and RETICULATE_PYTHON only when they are unset,
# so a derivation that exports these uses the project's environments with
# an unchanged quarto.
{ pkgs }:

{
  src,
  python ? pkgs.python3,
  rOverrides ? { },
  pythonOverrides ? (_: _: { }),
}:

let
  inherit (pkgs) lib;

  hasR = builtins.pathExists (src + "/renv.lock");
  hasPython = builtins.pathExists (src + "/uv.lock");

  R =
    if hasR then
      pkgs.rWrapper.override {
        packages = import ./renv.nix { inherit pkgs; } {
          lockfile = src + "/renv.lock";
          overrides = rOverrides;
        };
      }
    else
      null;

  # uv2nix reads only pyproject.toml and uv.lock from the workspace root.
  workspaceRoot = lib.fileset.toSource {
    root = src;
    fileset = lib.fileset.unions [
      (src + "/pyproject.toml")
      (src + "/uv.lock")
    ];
  };

  pythonEnv =
    if hasPython then
      import ./uv.nix { inherit pkgs; } {
        inherit workspaceRoot python;
        overrides = pythonOverrides;
      }
    else
      null;
in
{
  inherit R;
  python = pythonEnv;
  variables =
    lib.optionalAttrs hasR { QUARTO_R = "${R}/bin/R"; }
    // lib.optionalAttrs hasPython {
      QUARTO_PYTHON = "${pythonEnv}/bin/python";
      RETICULATE_PYTHON = "${pythonEnv}/bin/python";
    };
}
