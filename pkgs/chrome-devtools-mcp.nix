{
  fetchurl,
  lib,
  makeWrapper,
  nodejs,
  stdenvNoCC,
}:

stdenvNoCC.mkDerivation (finalAttrs: {
  pname = "chrome-devtools-mcp";
  # pinned: https://github.com/ChromeDevTools/chrome-devtools-mcp/releases
  version = "1.17.0";

  # The published archive holds the bundled build with every dependency in it.
  src = fetchurl {
    hash = "sha256-wdc528GzNFveQIXM5tke1N5Md8wIDQIBln7tlBvZoAM=";
    url = "https://registry.npmjs.org/chrome-devtools-mcp/-/chrome-devtools-mcp-${finalAttrs.version}.tgz";
  };

  installPhase = ''
    runHook preInstall

    mkdir -p "$out/lib/chrome-devtools-mcp"
    cp -r out package.json "$out/lib/chrome-devtools-mcp/"
    makeWrapper ${nodejs}/bin/node "$out/bin/chrome-devtools-mcp" \
      --add-flags "$out/lib/chrome-devtools-mcp/out/Default/gen/src/bin/chrome-devtools-mcp.js"

    runHook postInstall
  '';

  meta = {
    description = "Chrome DevTools for coding agents, as a tool server";
    homepage = "https://github.com/ChromeDevTools/chrome-devtools-mcp";
    license = lib.licenses.bsd3;
    mainProgram = "chrome-devtools-mcp";
  };

  nativeBuildInputs = [ makeWrapper ];
})
