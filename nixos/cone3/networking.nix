{ config, pkgs, ... }:
let
  wanif = "ens3";
  wanIPv6 = "2607:f130:0:179::2f6b:52ea";
  warpPort = 52408;
  warpIPv6RouteTable = 201;
  warpPeerAddress = "162.159.192.1";
  warpPeerPort = toString 2408;
  # WARP client_id: the reserved bytes 0xd3, 0xe3, 0x35 of every message header.
  warpClientId = "0xd3e335";
in
with pkgs.lib;
{
  sops.secrets = {
    wgcf-key = {
      owner = "systemd-network";
    };
    wgkey = {
      owner = "systemd-network";
    };
  };

  # networkd configures the tunnels; wg is for inspecting them.
  environment.systemPackages = [ pkgs.wireguard-tools ];

  networking = {
    hostName = "cone3";
    useDHCP = false;
    useNetworkd = true;
    tempAddresses = "disabled";

    # Firewall and NAT use the nftables backend.
    nftables.enable = true;

    firewall = {
      enable = true;
      trustedInterfaces = [ "wg0" ];
      allowedTCPPorts = [
        443
        8688
        8689
        8690
      ];
      allowedUDPPorts = [ 2480 ];
    };

    defaultGateway = {
      interface = "${wanif}";
      address = "163.47.135.1";
    };
    defaultGateway6 = {
      interface = "${wanif}";
      address = "2607:f130:0:179::1";
    };

    nat = {
      enable = true;
      enableIPv6 = true;
      externalInterface = "${wanif}";
      internalInterfaces = [ "wg0" ];
    };

    nameservers = [
      "2606:4700:4700::1111"
      "2606:4700:4700::1001"
      "1.1.1.1"
      "1.0.0.1"
    ];

    interfaces."${wanif}" = {
      useDHCP = false;
      mtu = 1500;
      ipv4 = {
        addresses = [
          {
            address = "163.47.135.141";
            prefixLength = 24;
          }
        ];
      };
      ipv6 = {
        addresses = [
          #{ address = "2607:f130:0:179::47ec:e8aa"; prefixLength = 64; }
          #{ address = "2607:f130:0:179::84dc:6698"; prefixLength = 64; }
          {
            address = wanIPv6;
            prefixLength = 64;
          }
        ];
      };
    };
  };

  # WARP's reserved bytes must be inserted on egress and cleared on ingress.
  # output/input only see this host's own WireGuard traffic, never forwarded
  # packets. @th offsets are bits from the UDP header: 48 is the UDP checksum,
  # 64 the WireGuard message type, 72 the three reserved bytes.
  networking.nftables.tables.wgcf-reserved = {
    family = "ip";
    content = ''
      chain egress {
        type filter hook output priority mangle; policy accept;
        # The UDP checksum is still CHECKSUM_PARTIAL here and is finished
        # after this hook, so it covers the rewritten bytes.
        ip daddr ${warpPeerAddress} udp dport ${warpPeerPort} @th,64,8 1-4 @th,72,24 set ${warpClientId}
      }

      chain ingress {
        type filter hook input priority mangle; policy accept;
        # A zero UDP checksum means "none" for IPv4; WireGuard authenticates
        # the payload anyway. This avoids a stale checksum after the rewrite.
        ip saddr ${warpPeerAddress} udp sport ${warpPeerPort} @th,64,8 1-4 @th,48,16 set 0 @th,72,24 set 0
      }
    '';
  };

  systemd.network = {
    networks = {
      "75-wgcf" = {
        matchConfig.Name = "wgcf";
        linkConfig.RequiredForOnline = false;
        networkConfig = {
          DHCP = false;
          IPv6AcceptRA = false;
          LinkLocalAddressing = "no";
        };
        addresses =
          map
            (address: {
              Address = address;
              AddPrefixRoute = false;
            })
            [
              "172.16.0.2/32"
              "2606:4700:110:81d1:c1ab:267f:778c:4501/128"
            ];
        routes = [
          {
            Destination = "::/0";
            Table = warpIPv6RouteTable;
          }
        ];
        # Use the tunnel route for IPv6 sockets bound to wgcf.
        routingPolicyRules = [
          {
            Family = "ipv6";
            OutgoingInterface = "wgcf";
            Priority = 201;
            Table = warpIPv6RouteTable;
          }
        ];
      };
      "40-${wanif}" = {
        matchConfig.Name = "${wanif}";
        networkConfig = {
          DHCP = "no";
          # required to use the static IP
          IPv6AcceptRA = false;
          IPv6PrivacyExtensions = pkgs.lib.mkForce false;
        };
        routes = [
          {
            Gateway = "163.47.135.1";
            Table = 200;
          }
          {
            Gateway = "2607:f130:0:179::1";
            Table = 200;
          }
        ];

        routingPolicyRules = [
          {
            Family = "both";
            FirewallMark = 200;
            Priority = 200;
            Table = 200;
          }
        ];
      };
      "75-wg0" = {
        matchConfig = {
          Name = "wg0";
        };
        address = [
          "10.10.0.21/32"
          "fdcd:ad38:cdc5:3:10:10:0:21"
        ];
        routes = [
          { Destination = "10.10.0.20/32"; }
          { Destination = "fdcd:ad38:cdc5:3:10:10:0:20"; }
          { Destination = "10.10.2.0/24"; }
          { Destination = "fdcd:ad38:cdc5:1::/64"; }
          { Destination = "10.10.6.0/24"; }
          { Destination = "fdcd:ad38:cdc5:6::/64"; }
        ];
        networkConfig = {
          DHCP = false;
        };
      };
    };

    netdevs = {
      "20-wgcf" = {
        netdevConfig = {
          Name = "wgcf";
          Kind = "wireguard";
          MTUBytes = 1400;
        };
        wireguardConfig = {
          PrivateKeyFile = config.sops.secrets.wgcf-key.path;
          ListenPort = warpPort;
          FirewallMark = 200;
          RouteTable = "off";
        };
        wireguardPeers = [
          {
            PublicKey = "bmXOC+F1FxEMF9dyiK2H5/1SUtzH0JuVo51h2wPfgyo=";
            Endpoint = "${warpPeerAddress}:${warpPeerPort}";
            AllowedIPs = [
              "0.0.0.0/0"
              "::/0"
            ];
            PersistentKeepalive = 60;
            RouteTable = "off";
          }
        ];
      };
      "20-wg0" = {
        netdevConfig = {
          Name = "wg0";
          Kind = "wireguard";
          MTUBytes = 1408; # round down to 16bytes
        };
        wireguardConfig = {
          ListenPort = 2480;
          FirewallMark = 200; # go underlay
          PrivateKeyFile = "${config.sops.secrets.wgkey.path}";
        };
        wireguardPeers = [
          {
            PublicKey = "1xUgYLXcalz8s224Nfn2SP8/exaL8D8cp7VWTWIp1g0=";
            AllowedIPs = [
              "10.10.0.20/32"
              "fdcd:ad38:cdc5:3:10:10:0:20"
              "10.10.2.0/24"
              "fdcd:ad38:cdc5:1::/64"
              "10.10.6.0/24"
              "fdcd:ad38:cdc5:6::/64"
            ];
          }
        ];
      };
    };
  };
}
