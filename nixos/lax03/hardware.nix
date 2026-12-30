{ ... }:
let
  rootopts = [
    "relatime"
    "compress-force=zstd:1"
  ];
in
{
  boot = {
    loader.grub.enable = true;
    kernelParams = [
      "console=tty0"
      "console=ttyS0,115200n8"
    ];
  };

  disko = {
    enableConfig = true;
    # The image build VM cannot autoload modules: nixpkgs' kmod ignores the
    # MODULE_DIR that vmTools sets. Load what the filesystems below need.
    imageBuilder.extraRootModules = [
      "btrfs"
      "crc32c"
      "vfat"
      "nls_cp437"
      "nls_iso8859-1"
    ];
    devices = {
      disk.sda = {
        device = "/dev/sda";
        type = "disk";
        imageName = "lax03";
        # Match the provider's 31457280 sectors, including the backup GPT.
        imageSize = "15G";
        content = {
          type = "gpt";
          partitions = {
            boot = {
              type = "EF02";
              priority = 0;
              size = "1M";
            };
            ESP = {
              name = "ESP";
              size = "300M";
              type = "EF00";
              priority = 1;
              content = {
                type = "filesystem";
                format = "vfat";
                mountpoint = "/boot";
                mountOptions = [
                  "fmask=0077"
                  "dmask=0077"
                ];
              };
            };
            root = {
              label = "NIXOS_ROOT";
              size = "100%";
              priority = 2;
              content = {
                type = "btrfs";
                extraArgs = [ "-f" ];
                subvolumes = {
                  "nix" = {
                    mountpoint = "/nix";
                    mountOptions = rootopts;
                  };
                  "persist" = {
                    mountpoint = "/persist";
                    mountOptions = rootopts;
                  };
                };
              };
            };
          };
        };
      };
      nodev = {
        "/" = {
          fsType = "tmpfs";
          mountOptions = [
            "defaults"
            "mode=755"
          ];
        };
      };
    };
  };

  fileSystems."/persist".neededForBoot = true;
}
