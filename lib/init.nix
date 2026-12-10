# quarto2nix-init, which sets up quarto2nix in a Quarto project, and
# quarto2nix-lock, which writes its lockfile, both with the Quarto of
# quarto2nix. quarto2nix-init runs nix-shell and nix-instantiate from the
# PATH.
{ pkgs }:

let
  quarto = import ./quarto.nix { inherit pkgs; } { };
  path = pkgs.lib.makeBinPath [
    pkgs.git
    pkgs.lon
  ];
in
pkgs.runCommand "quarto2nix-init"
  {
    nativeBuildInputs = [ pkgs.makeWrapper ];
    meta.mainProgram = "quarto2nix-init";
  }
  ''
    for script in quarto2nix-init quarto2nix-lock; do
      install -Dm755 ${../bin}/$script $out/libexec/$script
      makeWrapper ${pkgs.python3}/bin/python3 $out/bin/$script \
        --add-flags $out/libexec/$script \
        --add-flags "--quarto ${quarto}/bin/quarto" \
        --prefix PATH : ${path}
    done
  ''
