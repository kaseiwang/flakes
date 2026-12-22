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

  services.qemuGuest.enable = true;

  # This host does not share cone3's tunnel identity.
  services.cloudflared.enable = false;

  services.sing-box = {
    enable = true;
    settings = {
      log.level = "info";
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
        {
          type = "direct";
          tag = "warp";
          bind_interface = "wgcf";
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
