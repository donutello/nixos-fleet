{
  fetchFromGitHub,
  lib,
  stdenvNoCC,
}:

stdenvNoCC.mkDerivation {
  dontBuild = true;
  dontConfigure = true;

  # The devbox supplies the interpreters at run time, so the sources must not gain build-time interpreter paths.
  dontPatchShebangs = true;

  installPhase = ''
    runHook preInstall

    mkdir -p "$out"
    cp -r "$src"/skills/{docx,pdf,pptx,web-artifacts-builder,xlsx} "$out"/

    runHook postInstall
  '';

  meta = {
    description = "Document and web-page agent skills";
    homepage = "https://github.com/anthropics/skills";
    license = [
      lib.licenses.asl20
      lib.licenses.unfree
    ];
  };

  pname = "anthropic-skills";

  src = fetchFromGitHub {
    hash = "sha256-PRBkTEGNwT73EFCvuTprzIBGiG+UGSYiaCkY7Ji13us=";
    owner = "anthropics";
    repo = "skills";
    # pinned: https://github.com/anthropics/skills/commits
    rev = "8a1541c4a3ffa5a20a5a91de0dcf3f0bab1d1ef4";
  };

  version = "0-unstable-2026-09-29";
}
