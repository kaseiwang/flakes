{
  lib,
  buildGoModule,
  fetchFromGitHub,
}:

buildGoModule (finalAttrs: {
  pname = "queqiao";
  version = "0.15.2";

  src = fetchFromGitHub {
    owner = "bojieli";
    repo = "queqiao";
    tag = "v${finalAttrs.version}";
    hash = "sha256-4RqT3284TTHpBWR6/be4Bx24kP2ZqrMK+xeYcgXQNP0=";
  };

  vendorHash = "sha256-0twhUP3Nm3AS7aQtfCMtQ3IuKzp9EtGANH39el3u3L8=";
  subPackages = [ "cmd/queqiaod" ];
  env.CGO_ENABLED = 0;
  ldflags = [ "-X=main.version=v${finalAttrs.version}" ];

  meta = {
    description = "Authenticated TCP and UDP proxy transport for long-haul networks";
    homepage = "https://github.com/bojieli/queqiao";
    license = lib.licenses.mit;
    mainProgram = "queqiaod";
    platforms = lib.platforms.linux ++ lib.platforms.darwin;
  };
})
