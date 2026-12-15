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
  sops.secrets.singboxpass = { };

  # This host does not share cone3's tunnel identity.
  services.cloudflared.enable = false;

  services.sing-box = {
    enable = true;
    settings = {
      dns = {
        servers = [
          {
            tag = "cloudflare";
            type = "tls";
            server = "1.1.1.1";
          }
        ];
        strategy = "prefer_ipv6";
        final = "cloudflare";
      };
      outbounds = [
        {
          type = "direct";
          tag = "direct";
        }
      ];
      route = {
        default_domain_resolver = "cloudflare";
        final = "direct";
      };
      inbounds = map shadowsocksInbound [
        8688
        8689
        8690
      ];
    };
  };

  services.prometheus.exporters.node = {
    enable = true;
    enabledCollectors = [
      "systemd"
      "ethtool"
      "interrupts"
    ];
  };
}
