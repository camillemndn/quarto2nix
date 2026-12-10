# The Python environment of a uv workspace (pyproject.toml and uv.lock),
# built with uv2nix: a virtual environment with the packages of the
# workspace's default dependency group, wheels preferred.
#
# python-overrides.nix supplies what common PyPI packages need beyond their
# metadata. `overrides` is a pyproject.nix overlay (final: prev: { ... }),
# applied after it, for the project's own packages.
{ pkgs }:

{
  workspaceRoot,
  python ? pkgs.python3,
  overrides ? (_: _: { }),
  name ? "quarto2nix-python-env",
}:

let
  inherit (pkgs) lib;

  fetch =
    repo: rev:
    builtins.fetchGit {
      url = "https://github.com/pyproject-nix/${repo}";
      inherit rev;
    };

  pyproject-nix = import (fetch "pyproject.nix" "d43f0e74444c1f266c640fc49ce6ce6fb69d33c3") {
    inherit lib;
  };
  uv2nix = import (fetch "uv2nix" "c361746c7d630d98b972378290547c8d35542a7a") {
    inherit lib pyproject-nix;
  };
  build-systems = import (fetch "build-system-pkgs" "bdbc5f8dd2ad6136bb2ccecb14f6ec343965b194") {
    inherit lib pyproject-nix uv2nix;
  };

  workspace = uv2nix.lib.workspace.loadWorkspace { inherit workspaceRoot; };

  pythonSet =
    (pkgs.callPackage pyproject-nix.build.packages {
      inherit python;
    }).overrideScope
      (
        lib.composeManyExtensions [
          build-systems.overlays.wheel
          (workspace.mkPyprojectOverlay { sourcePreference = "wheel"; })
          (import ./python-overrides.nix { inherit pkgs; })
          overrides
        ]
      );
in
pythonSet.mkVirtualEnv name workspace.deps.default
