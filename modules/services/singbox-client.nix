{
  config,
  lib,
  pkgs,
  ...
}:
with lib;
let
  cfg = config.services.singbox-client;
  queqiaoClients = config.services.queqiao.clients;
  queqiaoOutbound = tag: client: {
    inherit tag;
    type = "socks";
    server = "127.0.0.1";
    server_port = client.port;
    version = "5";
  };
  shadowsocksOutbound = tag: port: {
    inherit tag;
    type = "shadowsocks";
    # Resolve through direct DNS to avoid a proxy bootstrap dependency.
    server = "cone3.kasei.im";
    domain_resolver = {
      server = "tencent";
      strategy = "prefer_ipv6";
    };
    server_port = port;
    method = "2022-blake3-aes-128-gcm";
    password._secret = cfg.sercretPath;
    multiplex = {
      enabled = true;
      protocol = "h2mux";
    };
  };
  cone3Selector = tag: queqiao: shadowsocks: {
    inherit tag;
    type = "selector";
    default = queqiao;
    outbounds = [
      queqiao
      shadowsocks
    ];
  };
in
{
  options.services.singbox-client = {
    enable = mkOption {
      type = types.bool;
      default = false;
    };
    localRouteMark = mkOption {
      type = types.int;
      default = 200;
    };
    sercretPath = mkOption {
      type = types.path;
    };
  };

  config = mkIf cfg.enable {
    services.sing-box = {
      enable = true;
      settings = {
        log = {
          level = "info";
        };
        dns = {
          servers = [
            {
              tag = "cloudflare";
              type = "tls";
              server = "2606:4700:4700::1111";
              detour = "cone3-warp";
            }
            {
              tag = "tencent";
              type = "tls";
              server = "120.53.53.53";
              detour = "direct";
            }
          ];
          final = "cloudflare";
        };
        inbounds = [
          {
            listen = "::";
            listen_port = 1080;
            type = "mixed";
            tag = "in";
          }
          {
            listen = "::";
            listen_port = 8688;
            type = "shadowsocks";
            tag = "ss-in";
            method = "2022-blake3-aes-128-gcm";
            password = {
              _secret = "${cfg.sercretPath}";
            };
            multiplex = {
              enabled = true;
            };
          }
        ];
        outbounds = [
          (queqiaoOutbound "queqiao" queqiaoClients.queqiao-client)
          (queqiaoOutbound "queqiao-warp" queqiaoClients.queqiao-client-warp)
          (shadowsocksOutbound "ss-cone3" 8688)
          (shadowsocksOutbound "ss-cone3-warp" 8689)
          (cone3Selector "cone3" "queqiao" "ss-cone3")
          (cone3Selector "cone3-warp" "queqiao-warp" "ss-cone3-warp")
          {
            type = "direct";
            tag = "direct";
            domain_resolver = {
              server = "tencent";
            };
            routing_mark = cfg.localRouteMark;
          }
        ];
        route = {
          default_mark = cfg.localRouteMark;
          default_domain_resolver = {
            server = "cloudflare";
          };
          rules = [
            {
              inbound = [
                "in"
                "ss-in"
              ];
              action = "sniff";
              timeout = "3s";
            }
            {
              domain_suffix = [
                "futu.cn"
                "futu.link"
                "futu5.com"
                "futuau.com"
                "futuesop.com"
                "futufin.com"
                "futuhk.com"
                "futuhk1.com"
                "futuhk2.com"
                "futuhkapp.com"
                "futuhn.com"
                "futuholdings.com"
                "futuniuniu.com"
                "futunn.com"
                "futuoa.com"
                "futusg.com"
                "futustatic.com"
                "fututrade.com"
                "fututrustee.com"
                "moomoo.ca"
                "moomoo.com"
                "moomoobull.com"
                "moomooequity.com"
                "moomootrustee.com"
              ];
              action = "route";
              outbound = "cone3-warp";
            }
            {
              domain = [
                "bt.kasei.im"
                "yarr.kasei.im"
                "chat.kasei.im"
                "grafana.kasei.im"
                "nextcloud.kasei.im"
              ];
              domain_suffix = [
                # steam cdn
                ".clngaa.com"
                ".steamcontent.com"
                ".pphimalayanrt.com"
                # kaspersky
                ".kaspersky.com"
                ".kaspersky-labs.com"
              ];
              ip_is_private = true;
              rule_set = [
                "geoip-cn"
                "geosite-cn"
              ];
              outbound = "direct";
            }
            {
              domain_suffix = [ "nyaa.si" ];
              action = "route";
              outbound = "cone3";
            }
          ];
          rule_set = [
            {
              tag = "geoip-cn";
              type = "local";
              format = "binary";
              path = "${pkgs.sing-geoip}/share/sing-box/rule-set/geoip-cn.srs";
            }
            {
              tag = "geosite-cn";
              type = "local";
              format = "binary";
              path = "${pkgs.sing-geosite}/share/sing-box/rule-set/geosite-cn.srs";
            }
          ];
          final = "cone3-warp";
        };
      };
    };
  };
}
