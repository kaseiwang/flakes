{ config, ... }:
let
  warpPort = 52408;
  warpTable = 201;
  warpPeerAddress = "162.159.192.1";
  warpPeerPort = "2408";
  # WARP client_id: the reserved bytes 0xd3, 0xe3, 0x35 of every message header.
  warpClientId = "0xd3e335";
in
{
  sops.secrets.wgcf-key.owner = "systemd-network";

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
    netdevs."20-wgcf" = {
      netdevConfig = {
        Name = "wgcf";
        Kind = "wireguard";
        MTUBytes = 1400;
      };
      wireguardConfig = {
        PrivateKeyFile = config.sops.secrets.wgcf-key.path;
        ListenPort = warpPort;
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

    networks."75-wgcf" = {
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
      # Only sockets bound to wgcf should use these default routes.
      routes = [
        {
          Destination = "0.0.0.0/0";
          Table = warpTable;
        }
        {
          Destination = "::/0";
          Table = warpTable;
        }
      ];
      routingPolicyRules = [
        {
          Family = "both";
          OutgoingInterface = "wgcf";
          Priority = 201;
          Table = warpTable;
        }
      ];
    };
  };
}
