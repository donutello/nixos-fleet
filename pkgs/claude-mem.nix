{
  bun,
  cacert,
  curl,
  fetchurl,
  git,
  gzip,
  lib,
  makeWrapper,
  nodejs,
  stdenvNoCC,
  uv,
  which,
}:

let
  # pinned: https://github.com/thedotmack/claude-mem/releases
  version = "17.2.6";

  # The published archive carries the built CLI and hooks; building the Git tag would need an unlocked development install.
  src = fetchurl {
    sha256 = "sha256-lSwU5kDPGcG8pFusSWs02nyr5a8H5zbVyZa/YeVeDRo=";
    url = "https://registry.npmjs.org/claude-mem/-/claude-mem-${version}.tgz";
  };

  # The plugin has only a Bun lockfile, so its production dependency tree is fetched separately from the release.
  pluginDependencies = stdenvNoCC.mkDerivation {
    buildPhase = ''
      runHook preBuild
      cd plugin
      bun install --frozen-lockfile --ignore-scripts --production --filter claude-mem-plugin
      runHook postBuild
    '';
    dontConfigure = true;
    HOME = "/tmp";
    installPhase = ''
      runHook preInstall
      mkdir -p "$out"
      cp -aR node_modules "$out/"
      rm -rf "$out/node_modules/tree-sitter-swift/scripts"
      runHook postInstall
    '';
    name = "claude-mem-plugin-node-modules";
    nativeBuildInputs = [ bun ];
    outputHash = "sha256-cGOA26LYYjgxbD0ogdkROLFYLnlM89+g04q2JKYyySs=";
    outputHashMode = "recursive";
    inherit src;
  };

  # pinned: https://github.com/tree-sitter/tree-sitter/releases
  treeSitterCliVersion = "0.26.9";

  # Disabled dependency scripts would otherwise leave smart file-read without its locked CLI.
  # The checksum covers the decompressed executable, so that executable is the fixed output.
  treeSitterCli = stdenvNoCC.mkDerivation {
    buildCommand = ''
      curl --fail --location --silent --show-error \
        --output "$TMPDIR/tree-sitter-linux-x64.gz" \
        "https://github.com/tree-sitter/tree-sitter/releases/download/v${treeSitterCliVersion}/tree-sitter-linux-x64.gz"
      gzip --decompress --stdout "$TMPDIR/tree-sitter-linux-x64.gz" > "$out"
    '';
    dontFixup = true;
    name = "tree-sitter-cli-${treeSitterCliVersion}";
    nativeBuildInputs = [
      cacert
      curl
      gzip
    ];
    outputHash = "ca9a7bf542473e956aab7d69e2154a60e4b4ac9f8eaf56f248692fc6d340efa4";
    outputHashAlgo = "sha256";
    outputHashMode = "flat";
  };
in
stdenvNoCC.mkDerivation {
  dontBuild = true;
  dontConfigure = true;

  installPhase = ''
    runHook preInstall

    mkdir -p "$out/bin" "$out/lib/claude-mem"
    cp -a ./. "$out/lib/claude-mem/"
    cp -a ${pluginDependencies}/node_modules "$out/lib/claude-mem/plugin/node_modules"

    chmod -R u+w "$out/lib/claude-mem/plugin/node_modules/tree-sitter-cli"

    # The setup hook otherwise tries to install dependencies into its read-only plugin directory.
    printf '%s\n' "${version}" > "$out/lib/claude-mem/plugin/.install-version"
    install -m 0755 ${treeSitterCli} \
      "$out/lib/claude-mem/plugin/node_modules/tree-sitter-cli/tree-sitter"

    # Unlike the other agents' hooks, opencode's plugin sends every tool call to be noted, whatever the switch says.
    substituteInPlace "$out/lib/claude-mem/dist/opencode-plugin/index.js" \
      --replace-fail 'await Vo("/api/sessions/observations"' \
        'process.env.CLAUDE_MEM_DISABLE_OBSERVATION||await Vo("/api/sessions/observations"'

    # The hooks call the packaged command by name, so it shadowing the launcher the installer compiles is as meant, and
    # no sign that memory is off.
    substituteInPlace "$out/lib/claude-mem/plugin/scripts/ensure-launcher.cjs" \
      --replace-fail 'Lr(n,t)?null:{reason:' \
        "Lr(n,t)||(0,y.realpathSync)(n)===\"$out/bin/claude-mem\"?null:{reason:"

    # Background replacement would bypass the package pin, and local memory needs no anonymous reporting.
    makeWrapper ${nodejs}/bin/node "$out/bin/claude-mem" \
      --add-flags "$out/lib/claude-mem/dist/npx-cli/index.js" \
      --prefix PATH : ${
        lib.makeBinPath [
          bun
          git
          nodejs
          uv
          which
        ]
      } \
      --set CLAUDE_MEM_AUTO_UPDATE false \
      --set DO_NOT_TRACK 1

    runHook postInstall
  '';

  meta = {
    description = "Session memory for coding agents";
    homepage = "https://github.com/thedotmack/claude-mem";
    license = lib.licenses.asl20;
    mainProgram = "claude-mem";
    platforms = [ "x86_64-linux" ];
  };

  nativeBuildInputs = [ makeWrapper ];
  pname = "claude-mem";
  sourceRoot = "package";
  inherit src version;
}
