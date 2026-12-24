{
  config,
  lib,
  pkgs,
  ...
}:
with lib;
let
  cfg = config.services.singbox-client;
  lax02 = "lax02.kasei.im";
  lax02IPv4 = "179.253.254.26";
  lax02IPv6 = "2605:52c0:2:5112:be24:11ff:feae:ad5b";
  cone3IPv4 = "163.47.135.141";
  cone3IPv6 = "2607:f130:0:179::2f6b:52ea";
  shadowsocksOutbound = server: tag: port: {
    inherit server tag;
    type = "shadowsocks";
    server_port = port;
    method = "2022-blake3-aes-128-gcm";
    password._secret = cfg.sercretPath;
    multiplex = {
      enabled = true;
      protocol = "h2mux";
    };
  };
  lax02Outbound =
    port:
    shadowsocksOutbound lax02 "lax02-${toString port}" port
    // {
      domain_resolver = {
        server = "lax02-hosts";
        # Prefer IPv4 because IPv6 takes a different international route.
        strategy = "prefer_ipv4";
      };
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
    directDomains = mkOption {
      type = types.listOf types.str;
      description = "Exact domains that bypass the proxy.";
      default = [
        "bt.kasei.im"
        "yarr.kasei.im"
        "chat.kasei.im"
        "grafana.kasei.im"
        "nextcloud.kasei.im"
      ];
    };
    directDomainSuffixes = mkOption {
      type = types.listOf types.str;
      description = "Domain suffixes that bypass the proxy.";
      default = [
        # steam cdn
        ".clngaa.com"
        ".steamcontent.com"
        ".pphimalayanrt.com"
        # kaspersky
        ".kaspersky.com"
        ".kaspersky-labs.com"
      ];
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
          cache_capacity = 256000;
          servers = [
            {
              tag = "cloudflare";
              type = "tls";
              server = "2606:4700:4700::1111";
              detour = "lax02-3569";
            }
            # Local smartdns; it sends China domains to domestic upstreams.
            {
              tag = "smartdns";
              type = "udp";
              server = "127.0.0.1";
            }
            # Resolve lax02 locally because Cloudflare DNS itself uses lax02-3569.
            {
              tag = "lax02-hosts";
              type = "hosts";
              predefined.${lax02} = [
                lax02IPv4
                lax02IPv6
              ];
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
          (lax02Outbound 3568)
          (lax02Outbound 3569)
          (shadowsocksOutbound cone3IPv6 "cone3-verizon" 8690)
          {
            type = "direct";
            tag = "direct";
            domain_resolver = {
              server = "smartdns";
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
            # Never proxy traffic to the proxy servers themselves, or a client
            # running its own tunnel to them gets proxied twice.
            {
              ip_cidr = [
                "${lax02IPv4}/32"
                "${lax02IPv6}/128"
                "${cone3IPv4}/32"
                "${cone3IPv6}/128"
              ];
              action = "route";
              outbound = "direct";
            }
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
              outbound = "lax02-3569";
            }
            {
              domain = cfg.directDomains;
              domain_suffix = cfg.directDomainSuffixes;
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
              outbound = "lax02-3568";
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
          final = "lax02-3569";
        };
      };
    };
  };
}
