{
  config,
  ...
}:
let
  shadowsocksInbound = tag: port: {
    inherit tag;
    type = "shadowsocks";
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
    cloudflared = {
      #owner = config.users.users."cloudflared".name;
    };
  };

  services = {
    cloudflared = {
      enable = true;
      tunnels."5beeeed9-80a2-4b40-92b5-b15e54fd8c7b" = {
        ingress = {
          "bitwarden.kasei.im" = "https://nas0.i.kasei.im:443";
          "grafana.kasei.im" = "https://nas0.i.kasei.im:443";
        };
        default = "http_status:404";
        credentialsFile = "${config.sops.secrets.cloudflared.path}";
      };
    };

    sing-box = {
      enable = true;
      settings = {
        dns = {
          servers = [
            {
              tag = "cloudflare";
              type = "tls";
              server = "2606:4700:4700::1111";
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
              inbound = [ "ss-verizon-in" ];
              ip_version = 6;
              action = "reject";
            }
            {
              inbound = [ "ss-verizon-in" ];
              action = "route";
              outbound = "verizon";
            }
            {
              inbound = [ "ss-warp-in" ];
              action = "route";
              outbound = "warp";
            }
          ];
          final = "direct";
        };
        inbounds = [
          (shadowsocksInbound "ss-in" 8688)
          (shadowsocksInbound "ss-warp-in" 8689)
          (shadowsocksInbound "ss-verizon-in" 8690)
        ];
      };
    };

    prometheus = {
      exporters = {
        node = {
          enable = true;
          enabledCollectors = [
            "systemd"
            "ethtool"
            "interrupts"
          ];
        };
      };
    };
  };
}
