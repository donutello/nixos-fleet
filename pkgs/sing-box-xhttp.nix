{
  buildGo126Module,
  fetchFromGitHub,
  lib,
}:

# The CDN client needs XHTTP: SagerNet/sing-box#3550 was deleted and #4326 was closed unmerged. Drop the fork if XHTTP
# support reaches the release channel.
#
# Match the Go toolchain the fork uses for its own release builds.
buildGo126Module rec {
  env.CGO_ENABLED = 0;

  ldflags = [
    "-X=github.com/sagernet/sing-box/constant.Version=${version}"
    # Go otherwise rejects the crypto/tls linkname aliases used by the compatibility tags.
    "-checklinkname=0"
  ];

  meta = {
    description = "Universal proxy platform";
    homepage = "https://github.com/Leadaxe/sing-box-lx";
    license = lib.licenses.gpl3Plus;
    mainProgram = "sing-box";
  };

  pname = "sing-box-xhttp";

  # The fork replaces four Go modules with its own Git submodules.
  src = fetchFromGitHub {
    fetchSubmodules = true;
    hash = "sha256-ntEcBWiLses126Ikag3UA3XWVN7mGuEIgW7c7W4ID0c=";
    owner = "Leadaxe";
    repo = "sing-box-lx";
    tag = "v${version}";
  };

  subPackages = [ "cmd/sing-box" ];

  tags = [
    "badlinkname"
    "tfogo_checklinkname0"
    "with_utls"
    "with_xhttp"
  ];

  vendorHash = "sha256-8L1qGy7sZu/mkLnCo1jLbo6fbbxiKjUYATKdogmqbCM=";

  # pinned: https://github.com/Leadaxe/sing-box-lx/tags
  version = "1.14.7-lx.50";
}
