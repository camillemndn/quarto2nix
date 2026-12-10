# pyproject.nix overrides for PyPI packages whose wheels or sources need
# more than their metadata declares to build under Nix. Each one applies
# only when the package is in the lockfile.
{ pkgs }:

final: prev:
let
  inherit (pkgs) lib;
  when = name: f: lib.optionalAttrs (prev ? ${name}) { ${name} = f prev.${name}; };
in
# The numba wheel ships a threading layer linked against oneTBB.
when "numba" (
  p:
  p.overrideAttrs (old: {
    buildInputs = (old.buildInputs or [ ]) ++ [ pkgs.tbb ];
  })
)
