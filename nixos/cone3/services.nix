{
  config,
  pkgs,
  self,
  ...
}:
let
  queqiaoInbound = tag: server: {
    inherit tag;
    type = "socks";
    listen = "127.0.0.1";
    listen_port = server.outboundSocksPort;
  };
  shadowsocksInbound = tag: port: {
    inherit tag;
    type = "shadowsocks";
    listen = "::";
    listen_port = port;
    method = "2022-blake3-aes-128-gcm";
    password._secret = config.sops.secrets.singboxpass.path;
    multiplex.enabled = true;
  };
  queqiaoServers = config.services.queqiao.servers;
in
{
  sops.secrets = {
    singboxpass = { };
    cloudflared = {
      #owner = config.users.users."cloudflared".name;
    };
  };

  services = {
    queqiao = {
      package = self.packages.${pkgs.stdenv.hostPlatform.system}.queqiao;
      servers = {
        queqiao-server = {
          port = 12443;
          outboundSocksPort = 12081;
          metricsListen = "[fdcd:ad38:cdc5:3:10:10:0:21]:19090";
        };
        queqiao-server-warp = {
          port = 12444;
          outboundSocksPort = 12082;
          metricsListen = "[fdcd:ad38:cdc5:3:10:10:0:21]:19091";
        };
      };
    };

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
          rules = [
            {
              inbound = [
                "ss-warp-in"
                "queqiao-warp-in"
              ];
              action = "route";
              outbound = "warp";
            }
          ];
          final = "direct";
        };
        inbounds = [
          (queqiaoInbound "queqiao-in" queqiaoServers.queqiao-server)
          (queqiaoInbound "queqiao-warp-in" queqiaoServers.queqiao-server-warp)
          (shadowsocksInbound "ss-in" 8688)
          (shadowsocksInbound "ss-warp-in" 8689)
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
