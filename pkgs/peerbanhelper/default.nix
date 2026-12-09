{
  lib,
  stdenvNoCC,
  fetchurl,
  jdk25_headless,
  makeWrapper,
  unzip,
}:

stdenvNoCC.mkDerivation (finalAttrs: {
  pname = "peerbanhelper";
  version = "9.7.0";

  src = fetchurl {
    url = "https://github.com/PBH-BTN/PeerBanHelper/releases/download/v${finalAttrs.version}/PeerBanHelper_${finalAttrs.version}.zip";
    hash = "sha256-dih73orCh379Nlg2A+hZ8wH6venuDSl3LxssPlCiSkc=";
  };

  nativeBuildInputs = [
    makeWrapper
    unzip
  ];

  installPhase = ''
    runHook preInstall

    mkdir -p $out/bin $out/share/peerbanhelper
    cp PeerBanHelper.jar $out/share/peerbanhelper/
    cp -r libraries $out/share/peerbanhelper/

    makeWrapper ${jdk25_headless}/bin/java $out/bin/peerbanhelper \
      --add-flags "-jar $out/share/peerbanhelper/PeerBanHelper.jar"

    runHook postInstall
  '';

  meta = {
    description = "Automatically ban unwanted and anomalous BitTorrent peers";
    homepage = "https://github.com/PBH-BTN/PeerBanHelper";
    changelog = "https://github.com/PBH-BTN/PeerBanHelper/releases/tag/v${finalAttrs.version}";
    license = lib.licenses.gpl3Only;
    mainProgram = "peerbanhelper";
    platforms = lib.platforms.linux;
  };
})
