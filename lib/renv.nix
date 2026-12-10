# The R packages of a renv.lock, built with nixpkgs.
#
# A package from a repository is taken from `rPackages`; when its version
# differs from the one in the lockfile, evaluation warns. A package from
# GitHub is built from the commit the lockfile records, with the packages of
# its Depends, Imports and LinkingTo fields and the system tools and
# libraries its SystemRequirements names; `overrides.<name>` adds to its
# derivation what quarto2nix cannot read there.
#
# The result is the list of every package of the lockfile, for
# `quarto.override { extraRPackages = ...; }` or `rWrapper.override`.
{ pkgs }:

{
  lockfile,
  overrides ? { },
}:

let
  inherit (pkgs) lib;

  lock = builtins.fromJSON (builtins.readFile lockfile);
  records = lock.Packages;

  attrName = lib.replaceStrings [ "." ] [ "_" ];

  # "dplyr (>= 1.0)" -> "dplyr"
  depName = s: lib.head (builtins.match "[[:space:]]*([A-Za-z][A-Za-z0-9.]*).*" s);
  asList = v: if v == null then [ ] else if builtins.isList v then v else lib.splitString "," v;
  deps =
    record:
    lib.filter (n: records ? ${n}) (
      map depName (lib.concatMap (f: asList (record.${f} or null)) [
        "Depends"
        "Imports"
        "LinkingTo"
      ])
    );

  # SystemRequirements is free text ("Cargo (>= 1.78), rustc", "GDAL (>=
  # 2.0.1)", ...): each keyword found in it, case aside, brings the nixpkgs
  # packages it names, as build tools or as libraries.
  systemTools = {
    cargo = [ pkgs.cargo ];
    rustc = [ pkgs.rustc ];
    cmake = [ pkgs.cmake ];
    "pkg-config" = [ pkgs.pkg-config ];
  };
  systemLibraries = {
    abseil = [ pkgs.abseil-cpp ];
    fontconfig = [ pkgs.fontconfig ];
    freetype = [ pkgs.freetype ];
    fribidi = [ pkgs.fribidi ];
    gdal = [ pkgs.gdal ];
    geos = [ pkgs.geos ];
    "gnu scientific library" = [ pkgs.gsl ];
    gsl = [ pkgs.gsl ];
    harfbuzz = [ pkgs.harfbuzz ];
    icu = [ pkgs.icu ];
    libcurl = [ pkgs.curl ];
    libjpeg = [ pkgs.libjpeg ];
    libpng = [ pkgs.libpng ];
    libtiff = [ pkgs.libtiff ];
    libuv = [ pkgs.libuv ];
    libwebp = [ pkgs.libwebp ];
    libxml2 = [ pkgs.libxml2 ];
    netcdf = [ pkgs.netcdf ];
    openssl = [ pkgs.openssl ];
    proj = [ pkgs.proj ];
    sqlite = [ pkgs.sqlite ];
    zlib = [ pkgs.zlib ];
  };
  hasWord = word: text: builtins.match "(.*[^a-z0-9])?${lib.escapeRegex word}([^a-z0-9].*)?" text != null;
  found =
    table: text: lib.concatLists (lib.mapAttrsToList (k: v: lib.optionals (hasWord k text) v) table);

  fromGitHub =
    rPackages: name: record:
    let
      requirements = lib.toLower (record.SystemRequirements or "");
      tools = found systemTools requirements;
      libraries = found systemLibraries requirements;
      base = rPackages.buildRPackage {
        name = "${name}-${record.Version}";
        pname = name;
        version = record.Version;
        src = builtins.fetchGit {
          url = "https://${
            if (record.RemoteHost or "api.github.com") == "api.github.com" then
              "github.com"
            else
              record.RemoteHost
          }/${record.RemoteUsername}/${record.RemoteRepo}";
          rev = record.RemoteSha;
          allRefs = true;
        };
        propagatedBuildInputs = map (d: rPackages.${attrName d}) (deps record);
        nativeBuildInputs = tools;
        buildInputs = libraries;
      };
    in
    lib.warnIf (requirements != "" && tools ++ libraries == [ ] && !(overrides ? ${name}))
      "quarto2nix: R package ${name} requires \"${record.SystemRequirements}\", which quarto2nix does not recognise; pass what it needs in overrides.${name}"
      (if overrides ? ${name} then base.overrideAttrs overrides.${name} else base);

  fromRepository =
    rPackages: name: record:
    let
      p =
        rPackages.${attrName name}
          or (throw "quarto2nix: R package ${name} ${record.Version} from ${record.Repository or "a repository"} is not in nixpkgs");
      base = if overrides ? ${name} then p.overrideAttrs overrides.${name} else p;
    in
    lib.warnIf (
      (p.version or null) != null && p.version != record.Version
    ) "quarto2nix: R package ${name} is ${p.version} in nixpkgs, ${record.Version} in ${baseNameOf lockfile}" base;

  # rPackages with the GitHub packages in place, so that the packages of a
  # repository that depend on one of them use it.
  rPackages = pkgs.rPackages.override {
    overrides = lib.mapAttrs' (
      name: record: lib.nameValuePair (attrName name) (fromGitHub rPackages name record)
    ) (lib.filterAttrs (_: r: r.Source == "GitHub") records);
  };
in
lib.mapAttrsToList (
  name: record:
  if record.Source == "GitHub" then
    rPackages.${attrName name}
  else if record.Source == "Repository" then
    fromRepository rPackages name record
  else
    throw "quarto2nix: R package ${name} has source ${record.Source}, which quarto2nix cannot build"
) records
