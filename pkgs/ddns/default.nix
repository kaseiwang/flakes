{ lib, buildGoModule }:

buildGoModule {
  pname = "ddns";
  version = "0.2.0";

  src = lib.fileset.toSource {
    root = ./.;
    fileset = lib.fileset.unions [
      ./go.mod
      # netns_test.go never runs in the build (it needs the netns tag), so
      # leave it out and keep edits to it from changing the package.
      (lib.fileset.fileFilter (file: file.hasExt "go" && file.name != "netns_test.go") ./.)
    ];
  };

  # Standard library only, so hosts that build on target (nas0) need no
  # module downloads.
  vendorHash = null;
  env.CGO_ENABLED = "0";
  ldflags = [
    "-s"
    "-w"
  ];

  meta = {
    description = "Cloudflare AAAA record updater driven by rtnetlink address events";
    platforms = lib.platforms.linux;
    mainProgram = "ddns";
  };
}
