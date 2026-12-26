{
  lib,
  buildNpmPackage,
  fetchurl,
  jq,
}:

# supergateway runs a stdio MCP server over SSE, WebSockets or Streamable
# HTTP. dippet uses it to serve qmd's MCP server (nix/hosts/dippet).
#
# Built from the npm tarball, which ships the compiled dist/. The tarball has
# no lockfile, so package-lock.json here pins every dependency. It was made
# with `npm install --package-lock-only --ignore-scripts` from the tarball's
# package.json with devDependencies and scripts removed, the same edit as
# postPatch below. On a version bump, make it again the same way.
buildNpmPackage rec {
  pname = "supergateway";
  version = "4.4.0";

  src = fetchurl {
    url = "https://registry.npmjs.org/supergateway/-/supergateway-${version}.tgz";
    hash = "sha512-KTCBdUq8W4EHA2Ll8L96XtngpaLqdc1V70BH11dkUD4EcT63hlv/NBjSSyxshH8QxC03vpSufT8rCTSNV3B9uQ==";
  };

  sourceRoot = "package";

  # The scripts need the dev tools (husky, tsc), and dist/ is already built.
  postPatch = ''
    ${lib.getExe jq} 'del(.devDependencies, .scripts)' package.json > package.json.new
    mv package.json.new package.json
    cp ${./package-lock.json} package-lock.json
  '';

  npmDepsHash = "sha256-oglHtRh3GGlve87KftMgVdDmzFdvPV09TBBErTsq3bk=";

  dontNpmBuild = true;

  meta = {
    description = "Run stdio MCP servers over SSE, WebSockets or Streamable HTTP";
    homepage = "https://github.com/supercorp-ai/supergateway";
    license = lib.licenses.mit;
    mainProgram = "supergateway";
    platforms = lib.platforms.unix;
  };
}
