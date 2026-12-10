{ pkgs }:

{
  # The R and Python environments of a project, from renv.lock and uv.lock.
  mkEnv = import ./env.nix { inherit pkgs; };

  # A Quarto project split into derivations along its quarto2nix.lock.
  mkProject = import ./project.nix { inherit pkgs; };
}
