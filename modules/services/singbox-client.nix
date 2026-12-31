{
  config,
  lib,
  pkgs,
  ...
}:
with lib;
let
  cfg = config.services.singbox-client;
  lax02IPv4 = "179.253.254.26";
  lax02IPv6 = "2605:52c0:2:5112:be24:11ff:feae:ad5b";
  cone3IPv4 = "163.47.135.141";
  cone3IPv6 = "2607:f130:0:179::2f6b:52ea";
  # This host has no IPv4 address. Port 8689 exits through WARP and reaches both
  # families; port 8688 exits directly and reaches IPv6 only.
  lax03IPv6 = "2402:1920:fc:3b5::2";
  shadowsocksOutbound = server: tag: port: {
    inherit server tag;
    type = "shadowsocks";
    server_port = port;
    method = "2022-blake3-aes-128-gcm";
    password._secret = cfg.sercretPath;
  };
  # IPv4 comes first because IPv6 takes a different international route. The
  # group moves to IPv6 when IPv4 fails, including connections that open and
  # then stall. It stays there until IPv6 fails or sing-box restarts.
  lax02Outbounds =
    port:
    let
      tag = "lax02-${toString port}";
    in
    [
      {
        type = "urltest";
        inherit tag;
        outbounds = [
          "${tag}-v4"
          "${tag}-v6"
        ];
        # Plain HTTP keeps one check near 7 KB; HTTPS needs about 42 KB.
        url = "http://www.gstatic.com/generate_204";
        # sing-box checks a healthy outbound only on every second tick.
        interval = "1m";
        idle_timeout = "5m";
        # Switch on failures, not on small latency differences.
        tolerance = 200;
        interrupt_exist_connections = true;
      }
      (shadowsocksOutbound lax02IPv4 "${tag}-v4" port)
      (shadowsocksOutbound lax02IPv6 "${tag}-v6" port)
    ];
in
{
  options.services.singbox-client = {
    enable = mkOption {
      type = types.bool;
      default = false;
    };
    sercretPath = mkOption {
      type = types.path;
    };
    masqueKeyPath = mkOption {
      type = types.path;
      description = "Private key (PEM) of the WARP device used by the MASQUE endpoint.";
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
      # The masque-client endpoint needs 1.15.
      package = pkgs.sing-box-beta;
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
              detour = "lax03-8689";
            }
            # Local smartdns; it sends China domains to domestic upstreams.
            {
              tag = "smartdns";
              type = "udp";
              server = "127.0.0.1";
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
        outbounds =
          lax02Outbounds 3568
          ++ lax02Outbounds 3569
          ++ [
            (shadowsocksOutbound cone3IPv6 "cone3-8688" 8688)
            (shadowsocksOutbound cone3IPv6 "cone3-verizon" 8690)
            (shadowsocksOutbound lax03IPv6 "lax03-8689" 8689)
            {
              type = "direct";
              tag = "direct";
              domain_resolver = {
                server = "smartdns";
              };
            }
          ];
        endpoints = [
          # Cloudflare WARP over HTTP/3, registered with usque.
          {
            type = "masque-client";
            tag = "warp-masque";
            server = "2606:4700:103::2";
            server_port = 443;
            protocol = "cf-connect-ip";
            path = "/";
            headers = {
              Host = "cloudflareaccess.com";
              User-Agent = "";
            };
            version = 3;
            disable_version_fallback = true;
            tls = {
              enabled = true;
              server_name = "consumer-masque.cloudflareclient.com";
              # Self-signed from the device key; WARP identifies the device by it.
              client_certificate = [
                "-----BEGIN CERTIFICATE-----"
                "MIIBVTCB+6ADAgECAhRR0NYNIzM6P2xEIi3uFkdbsLghRDAKBggqhkjOPQQDAjAA"
                "MB4XDTI2MTIzMTA0MDA0MFoXDTM2MTIyODA0MDA0MFowADBZMBMGByqGSM49AgEG"
                "CCqGSM49AwEHA0IABAz+WQ9Iq7OXd9B1NydB4bt48tedQSVcx7qM64TCOMhdQETm"
                "lRjT495CKtW8lRfdxD/OYiD695sI90p+pZrGsqKjUzBRMB0GA1UdDgQWBBSjaUFl"
                "VY5vVOb9CLQzs+0VqnsDkjAfBgNVHSMEGDAWgBSjaUFlVY5vVOb9CLQzs+0VqnsD"
                "kjAPBgNVHRMBAf8EBTADAQH/MAoGCCqGSM49BAMCA0kAMEYCIQDM0oNNa8UHQBbK"
                "7XPqbjNWfgjNUo+S9lJJRa0nuXSWUQIhALuBqN7BG6WVIPwEX/4C7NmWmrsjsHJI"
                "nFBUQTe7E3dU"
                "-----END CERTIFICATE-----"
              ];
              client_key._secret = cfg.masqueKeyPath;
              # The server certificate comes from a private Cloudflare CA, so pin
              # its public key. If Cloudflare changes the key, the log says
              # "unrecognized peer certificate"; get the new one with `usque enroll`.
              certificate_public_key_sha256 = [ "61kbNqsmumF+mDcZGMELzerjdC2252VD+UvlJNzh1VU=" ];
            };
            address = [
              "172.16.0.2/32"
              "2606:4700:110:8cf0:1c43:3671:4d30:2c0a/128"
            ];
          }
        ];
        route = {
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
                "${lax03IPv6}/128"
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
              rule_set = [ "geosite-futu" ];
              action = "route";
              outbound = "lax03-8689";
            }
            {
              domain_suffix = [ "uhdnow.com" ];
              action = "route";
              outbound = "warp-masque";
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
              rule_set = [ "geosite-nyaa" ];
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
            {
              tag = "geosite-futu";
              type = "local";
              format = "binary";
              path = "${pkgs.sing-geosite}/share/sing-box/rule-set/geosite-futu.srs";
            }
            {
              tag = "geosite-nyaa";
              type = "local";
              format = "binary";
              path = "${pkgs.sing-geosite}/share/sing-box/rule-set/geosite-nyaa.srs";
            }
          ];
          final = "lax03-8689";
        };
      };
    };
  };
}
