# Quarto 1.10.18 with pandoc 3.10: every project renders with the same
# tools, whatever nixpkgs provides.
{ pkgs }:

{
  # Patches to Quarto's own files (share/filters/main.lua, ...).
  patches ? [ ],
}:

(pkgs.quarto.override {
  pandoc = pkgs.stdenvNoCC.mkDerivation (finalAttrs: {
    pname = "pandoc-cli";
    version = "3.10";
    src = pkgs.fetchurl {
      url = "https://github.com/jgm/pandoc/releases/download/${finalAttrs.version}/pandoc-${finalAttrs.version}-linux-amd64.tar.gz";
      hash = "sha256-4PivYtDyZ9IrqlvO/m1d2joJfMxg3nlLdZ/gMVmSMkQ=";
    };
    nativeBuildInputs = [ pkgs.autoPatchelfHook ];
    buildInputs = [
      pkgs.stdenv.cc.cc.lib
      pkgs.zlib
    ];
    installPhase = ''
      install -Dm755 bin/pandoc $out/bin/pandoc
      ln -s pandoc $out/bin/pandoc-cli
    '';
    meta.mainProgram = "pandoc";
  });
}).overrideAttrs
  (
    finalAttrs: old: {
      version = "1.10.18";
      src = pkgs.fetchurl {
        url = "https://github.com/quarto-dev/quarto-cli/releases/download/v${finalAttrs.version}/quarto-${finalAttrs.version}-linux-amd64.tar.gz";
        hash = "sha256-r60HG1vSLALy0wBpV0MYnTZQ4FN6Uwc+ZUtjDP8rDHM=";
      };
      patches = (old.patches or [ ]) ++ patches;
    }
  )
