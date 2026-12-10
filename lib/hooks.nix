# The pre-commit hooks of a Quarto project, from git-hooks.nix: the Nix files
# linted and formatted, conventional commit messages, the Markdown and the
# code of its cells formatted by panache, and quarto2nix.lock kept up to date.
{ pkgs }:

{
  # The source of git-hooks.nix.
  git-hooks,
  src,
  quarto ? import ./quarto.nix { inherit pkgs; } { },
  # The panache, air and ruff settings of the project:
  # { panache = { ... }; air = { ... }; ruff = { ... }; }.
  formatting ? { },
  # The directories of the projects in src, each with its quarto2nix.lock.
  projects ? [ "." ],
  # Hooks added to these, or replacing those of the same name.
  hooks ? { },
}:

let
  formatters = import ./formatters.nix { inherit pkgs; } formatting;

  lockCheck = pkgs.writeShellScript "quarto2nix-lock-check" ''
    export PATH=${pkgs.lib.makeBinPath [ pkgs.git ]}:$PATH
    status=0
    for project in ${pkgs.lib.escapeShellArgs projects}; do
      (cd "$project" && ${pkgs.python3}/bin/python3 ${../bin/quarto2nix-lock} --quarto ${quarto}/bin/quarto --check) || status=1
    done
    exit $status
  '';

  # lon writes its lockfile and lon.nix at the root or under nix/.
  lonNix = if builtins.pathExists (src + "/nix/lon.nix") then "nix/lon.nix" else "lon.nix";
in
(import git-hooks).run {
  inherit src;

  tools = { inherit (formatters) panache; };

  hooks = {
    statix = {
      enable = true;
      # lon rewrites this generated file on every update.
      args = [
        "--ignore"
        lonNix
      ];
    };
    deadnix.enable = true;
    rfc101 = {
      enable = true;
      name = "RFC-101 formatting";
      entry = pkgs.lib.getExe pkgs.nixfmt;
      files = "\\.nix$";
    };
    commitizen.enable = true;
    # Plain Markdown notes and READMEs are left as written.
    panache-format = {
      enable = true;
      files = "\\.(qmd|Rmd)$";
    };
    panache-lint = {
      enable = true;
      files = "\\.(qmd|Rmd)$";
    };
    # A document, the code it runs or the project configuration changes
    # what quarto2nix.lock records.
    quarto2nix-lock = {
      enable = true;
      name = "quarto2nix.lock is up to date";
      entry = "${lockCheck}";
      files = "\\.(qmd|ipynb|R|py)$|_quarto[^/]*\\.yml$|quarto2nix\\.lock$";
      pass_filenames = false;
    };
  }
  // hooks;
}
