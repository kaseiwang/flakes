{ config, ... }:
let
  shadowsocksInbound = port: {
    type = "shadowsocks";
    tag = "ss-in-${toString port}";
    listen = "::";
    listen_port = port;
    method = "2022-blake3-aes-128-gcm";
    password._secret = config.sops.secrets.singboxpass.path;
    multiplex.enabled = true;
  };
in
{
  sops.secrets = {
    singboxpass = { };
    warp-key = { };
  };

  services.qemuGuest.enable = true;

  # Port 8688 exits directly and reaches IPv6 only. Port 8689 exits through
  # WARP and reaches both families.
  services.sing-box = {
    enable = true;
    settings = {
      log.level = "info";
      dns = {
        servers = [
          {
            tag = "cloudflare";
            type = "tls";
            server = "2606:4700:4700::1111";
          }
        ];
        # The WARP endpoint resolves names with this global strategy only, so
        # IPv4 must stay allowed here.
        strategy = "prefer_ipv6";
        final = "cloudflare";
      };
      endpoints = [
        {
          type = "wireguard";
          tag = "warp";
          # Larger MTUs stalled full page loads through WARP on another host
          # at this provider.
          mtu = 1280;
          # Keep this source port fixed. The port decides which Cloudflare server
          # gets the packets, and some answer "port unreachable": 14 of 32 ports
          # tried with this peer. sing-box picks a random one by default.
          listen_port = 52408;
          address = [
            "172.16.0.2/32"
            "2606:4700:110:825d:8d82:519f:ba08:28ea/128"
          ];
          private_key._secret = config.sops.secrets.warp-key.path;
          peers = [
            {
              address = "2606:4700:d0::a29f:c003";
              port = 2408;
              public_key = "bmXOC+F1FxEMF9dyiK2H5/1SUtzH0JuVo51h2wPfgyo=";
              allowed_ips = [
                "0.0.0.0/0"
                "::/0"
              ];
              # WARP client_id of this key.
              reserved = [
                247
                160
                116
              ];
            }
          ];
        }
      ];
      outbounds = [
        {
          type = "direct";
          tag = "direct";
          domain_resolver = {
            server = "cloudflare";
            strategy = "ipv6_only";
          };
        }
      ];
      route = {
        default_domain_resolver = "cloudflare";
        rules = [
          {
            inbound = [ "ss-in-8689" ];
            action = "route";
            outbound = "warp";
          }
        ];
        final = "direct";
      };
      inbounds = map shadowsocksInbound [
        8688
        8689
      ];
    };
  };
}
