{ ... }:
let
  swapSize = "1G";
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
    devices = {
      disk.vda = {
        device = "/dev/vda";
        type = "disk";
        imageName = "lax02";
        # Match the provider's 41943040 sectors, including the backup GPT.
        imageSize = "20G";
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
              end = "-${swapSize}";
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
            swap = {
              label = "SWAP";
              size = swapSize;
              priority = 3;
              content = {
                type = "swap";
                randomEncryption = true;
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
