{ config, pkgs, ... }:
let
  wanif = "eth0";
  gateway = "193.41.250.250";
  wgRoutes = [
    "10.10.0.20/32"
    "fdcd:ad38:cdc5:3:10:10:0:20/128"
    "10.10.2.0/24"
    "fdcd:ad38:cdc5:1::/64"
    "10.10.6.0/24"
    "fdcd:ad38:cdc5:6::/64"
  ];
in
{
  sops.secrets.wgkey.owner = "systemd-network";
  environment.systemPackages = [ pkgs.wireguard-tools ];

  networking = {
    hostName = "lax02";
    useDHCP = false;
    useNetworkd = true;
    # Keep the provider's eth0 name for the single virtio NIC.
    usePredictableInterfaceNames = false;
    tempAddresses = "disabled";
    nameservers = [
      "1.1.1.1"
      "1.0.0.1"
      "2606:4700:4700::1111"
      "2606:4700:4700::1001"
    ];

    nftables.enable = true;
    firewall = {
      enable = true;
      trustedInterfaces = [ "wg0" ];
      allowedTCPPorts = [
        443
        3568
        3569
        8690
      ];
      allowedUDPPorts = [
        2480
        3568
        3569
        8690
      ];
    };

    nat = {
      enable = true;
      enableIPv6 = true;
      externalInterface = wanif;
      internalInterfaces = [ "wg0" ];
    };
  };

  systemd.network = {
    networks."40-${wanif}" = {
      matchConfig.Name = wanif;
      address = [ "179.253.254.26/32" ];
      networkConfig = {
        DHCP = false;
        # NAT enables IPv6 forwarding, so explicitly opt in to SLAAC.
        IPv6AcceptRA = true;
        IPv6PrivacyExtensions = false;
      };
      routes = [
        # The gateway is outside the host's /32.
        {
          Destination = "${gateway}/32";
          Scope = "link";
        }
        {
          Destination = "0.0.0.0/0";
          Gateway = gateway;
          GatewayOnLink = true;
        }
      ];
    };

    networks."75-wg0" = {
      matchConfig.Name = "wg0";
      linkConfig.RequiredForOnline = false;
      address = [
        "10.10.0.22/32"
        "fdcd:ad38:cdc5:3:10:10:0:22/128"
      ];
      routes = map (Destination: { inherit Destination; }) wgRoutes;
      networkConfig = {
        DHCP = false;
        IPv6AcceptRA = false;
      };
    };

    netdevs."20-wg0" = {
      netdevConfig = {
        Name = "wg0";
        Kind = "wireguard";
        MTUBytes = 1408;
      };
      wireguardConfig = {
        ListenPort = 2480;
        PrivateKeyFile = config.sops.secrets.wgkey.path;
        RouteTable = "off";
      };
      wireguardPeers = [
        {
          PublicKey = "1xUgYLXcalz8s224Nfn2SP8/exaL8D8cp7VWTWIp1g0=";
          AllowedIPs = wgRoutes;
        }
      ];
    };
  };
}
