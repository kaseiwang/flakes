{ self, specialArgs, ... }:
{
  imports = with specialArgs; [
    self.nixosModules.default
    ./configuration.nix
    ./hardware.nix
    ./networking.nix
    ./qbittorrent.nix
    ./services.nix
    inputs.sops-nix.nixosModules.sops
    inputs.home-manager.nixosModules.home-manager
    inputs.impermanence.nixosModules.impermanence
    {
      nixpkgs.overlays = [ self.overlays.default ];
    }
  ];
}
