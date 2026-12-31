{
  lib,
  fetchFromGitHub,
  sing-box,
}:

# The masque-client endpoint needs 1.15, which nixpkgs does not have yet. Drop
# this package once nixpkgs ships 1.15.
#
# NaiveProxy is off because 1.15 needs a newer cronet-go than nixpkgs has.
(sing-box.override { withNaiveOutbound = false; }).overrideAttrs (prev: {
  version = "1.15.0-beta.7";

  src = fetchFromGitHub {
    owner = "SagerNet";
    repo = "sing-box";
    tag = "v1.15.0-beta.7";
    hash = "sha256-K5PWDrN845BWNgpkOM5adPvnraOAjLHTvDvY1Fgds4o=";
  };
  vendorHash = "sha256-BWZnW5RvgWmIo2SMJ5B2RNGZjsuxCLChi/Cy5oFwLlU=";

  # Both services were removed upstream.
  tags = lib.subtractLists [
    "with_ccm"
    "with_ocm"
  ] prev.tags;

  # 1.15 no longer ships this file.
  postInstall =
    builtins.replaceStrings
      [
        "install -Dm444 release/config/sing-box.rules $out/share/polkit-1/rules.d/sing-box.rules"
      ]
      [ "" ]
      prev.postInstall;
})
