{ pkgs }:

{
  # Quarto 1.10.18 with pandoc 3.10, and the same with patches to Quarto.
  quarto = import ./quarto.nix { inherit pkgs; } { };
  mkQuarto = import ./quarto.nix { inherit pkgs; };

  # The R and Python environments of a project, from renv.lock and uv.lock.
  mkEnv = import ./env.nix { inherit pkgs; };

  # A Quarto project split into derivations along its quarto2nix.lock.
  mkProject = import ./project.nix { inherit pkgs; };

  # Panache with air and ruff, configured by quarto2nix, and the same with
  # the settings of a project merged in.
  inherit (import ./formatters.nix { inherit pkgs; } { }) panache;
  mkPanache = settings: (import ./formatters.nix { inherit pkgs; } settings).panache;

  # The pre-commit hooks of a project, from git-hooks.nix.
  mkHooks = import ./hooks.nix { inherit pkgs; };

  # The development shell of a project.
  mkShell = import ./shell.nix { inherit pkgs; };

  # quarto2nix-init and quarto2nix-lock, with the Quarto above.
  init = import ./init.nix { inherit pkgs; };
}
