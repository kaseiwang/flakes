# The kaseinetover ("over") network: nas0's Wi-Fi subnet and devbox reach the
# Internet only through wgverizon. It shares this host but not its routing:
#   - Everything entering from wgover/wgverizon, and every host packet marked
#     with overMark, is routed by table overTable only. That table has no path
#     to ens3, wg0 or wgcf and ends in a blackhole, so a down wgverizon fails
#     closed. The main table has no over routes at all.
#   - Host-local addresses stay reachable from over (the local table comes
#     first), so the over table below drops all input except the TCP proxy and
#     devbox's SSH.
#   - Forwarded TCP to public destinations is split by sing-box-over.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  overPort = 2481;
  overMTU = 1408;
  overTable = 203;
  overMark = 203; # 0xcb
  underlayMark = 200; # 0xc8; WireGuard's outer UDP transport
  proxyPort = 12345;
  proxyUser = "sing-box-over";
  devbox = "10.203.1.2";
  clients = "{ 10.10.10.0/24, ${devbox} }";
  ipv4Mss = toString (overMTU - 40);
  overIfaces = ''{ "wgover", "wgverizon" }'';
  verizonAddress = "10.7.0.2";
  verizonPeer = "jOe62jDrCrtnliHT9foTN930/19Rtlc7UMNdcCE51ho=";
  verizonEndpoint = "i.i1j.net:33329";

  # Use the original destination IP; no sniffing or DNS rewriting.
  proxyConfig = (pkgs.formats.json { }).generate "sing-box-over.json" {
    log.level = "warn";
    inbounds = [
      {
        type = "redirect";
        tag = "tcp-in";
        listen = "0.0.0.0";
        listen_port = proxyPort;
      }
    ];
    outbounds = [
      {
        type = "direct";
        tag = "verizon";
        bind_interface = "wgverizon";
        routing_mark = overMark;
      }
    ];
    route.final = "verizon";
  };
in
{
  sops.secrets = {
    wgover-key.owner = "systemd-network";
    wgverizon-key.owner = "systemd-network";
  };

  networking.firewall = {
    allowedUDPPorts = [ overPort ];
    # The over table below cannot accept on behalf of nixos-fw.
    extraInputRules = ''
      iifname "wgover" ip saddr ${clients} ct status dnat tcp dport ${toString proxyPort} accept comment "over TCP proxy"
    '';
    # Replies to proxied TCP for this host's own public address come back
    # through wgverizon with that address as the source.
    extraReversePathFilterRules = ''
      iifname "wgverizon" ip daddr ${verizonAddress} fib saddr type local accept comment "over hairpin"
    '';
  };

  systemd.network = {
    netdevs = {
      "20-wgover" = {
        netdevConfig = {
          Name = "wgover";
          Kind = "wireguard";
          MTUBytes = overMTU;
        };
        wireguardConfig = {
          PrivateKeyFile = config.sops.secrets.wgover-key.path;
          ListenPort = overPort;
          FirewallMark = underlayMark;
          RouteTable = "off";
        };
        wireguardPeers = [
          {
            PublicKey = "zBK0adI3l1SpGo/hP8+7esMbxJ8UhgXeP1sQnuDj4mc=";
            AllowedIPs = [
              "10.10.10.0/24"
              "10.203.0.1/32"
            ];
          }
          {
            # devbox initiates the connection using its existing wgover key.
            PublicKey = "H05j10qr+RXFULmdU/yqZIAtHutMMrN7Et4x+P7bBmo=";
            AllowedIPs = [ "${devbox}/32" ];
          }
        ];
      };
      "20-wgverizon" = {
        netdevConfig = {
          Name = "wgverizon";
          Kind = "wireguard";
          MTUBytes = overMTU;
        };
        wireguardConfig = {
          PrivateKeyFile = config.sops.secrets.wgverizon-key.path;
          FirewallMark = underlayMark;
          RouteTable = "off";
        };
        wireguardPeers = [
          {
            PublicKey = verizonPeer;
            Endpoint = verizonEndpoint;
            AllowedIPs = [ "0.0.0.0/0" ];
            PersistentKeepalive = 25;
          }
        ];
      };
    };

    networks =
      let
        overLink = {
          linkConfig.RequiredForOnline = false;
          networkConfig = {
            DHCP = false;
            IPv6AcceptRA = false;
            LinkLocalAddressing = "no";
          };
        };
      in
      {
        # Routes and rules live with wgover: they matter only while over
        # clients can send, and the blackhole outlives a missing wgverizon.
        "40-wgover" = lib.recursiveUpdate overLink {
          matchConfig.Name = "wgover";
          addresses = [
            {
              Address = "10.203.0.2/30";
              AddPrefixRoute = false;
            }
          ];
          routes = [
            {
              Destination = "10.10.10.0/24";
              Table = overTable;
            }
            {
              Destination = "10.203.0.0/30";
              PreferredSource = "10.203.0.2";
              Table = overTable;
            }
            {
              Destination = "${devbox}/32";
              PreferredSource = "10.203.0.2";
              Table = overTable;
            }
            {
              Destination = "0.0.0.0/0";
              Type = "blackhole";
              Metric = 32760;
              Table = overTable;
            }
          ];
          routingPolicyRules = [
            {
              IncomingInterface = "wgover";
              Priority = 203;
              Table = overTable;
            }
            {
              FirewallMark = overMark;
              Priority = 205;
              Table = overTable;
            }
          ];
        };
        "40-wgverizon" = lib.recursiveUpdate overLink {
          matchConfig.Name = "wgverizon";
          # See extraReversePathFilterRules: hairpin replies have a local source.
          networkConfig.IPv4AcceptLocal = true;
          addresses = [
            {
              Address = "${verizonAddress}/32";
              AddPrefixRoute = false;
            }
          ];
          routes = [
            {
              Destination = "0.0.0.0/0";
              Metric = 10;
              Table = overTable;
            }
          ];
          routingPolicyRules = [
            {
              # Replies for forwarded over traffic must not use the main table.
              IncomingInterface = "wgverizon";
              Priority = 204;
              Table = overTable;
            }
          ];
        };
      };
  };

  networking.nftables = {
    tables.over = {
      family = "ip";
      content = ''
        chain prerouting {
          type filter hook prerouting priority mangle; policy accept;
          # Host replies (proxy, SSH, ICMP errors) to these connections must
          # route back through the over table; see route-output.
          iifname "wgover" ct state new ct mark set ${toString overMark}
          # Redirected TCP no longer traverses the forward hook.
          iifname "wgover" ip saddr ${clients} tcp flags & (syn | rst) == syn tcp option maxseg size > ${ipv4Mss} tcp option maxseg size set ${ipv4Mss}
        }

        chain route-output {
          type route hook output priority mangle; policy accept;
          ct mark ${toString overMark} meta mark set ${toString overMark}
        }

        chain input {
          type filter hook input priority filter - 10; policy accept;
          tcp dport ${toString proxyPort} jump proxy-input
          iifname ${overIfaces} jump over-input
        }

        chain proxy-input {
          iifname "wgover" ip saddr ${clients} ct status dnat accept
          drop
        }

        chain over-input {
          ct state established,related accept
          iifname "wgover" ip saddr ${clients} ct status dnat tcp dport ${toString proxyPort} accept
          iifname "wgover" ip saddr ${devbox} fib daddr type local tcp dport 22 accept comment "devbox SSH"
          drop
        }

        chain forward {
          type filter hook forward priority filter - 10; policy accept;
          iifname ${overIfaces} jump over-forward
          oifname ${overIfaces} jump over-forward
        }

        chain over-forward {
          ct state invalid drop
          iifname "wgover" oifname "wgverizon" ip saddr ${clients} accept
          iifname "wgverizon" oifname "wgover" ip daddr ${clients} ct state established,related accept
          drop
        }

        # Match the egress device here, not in output: output still sees the
        # device chosen before route-output rerouted the packet.
        chain postrouting {
          type filter hook postrouting priority filter - 10; policy accept;
          # Over interfaces carry only over traffic (host or forwarded), and
          # over traffic only leaves through them.
          oifname ${overIfaces} meta mark != ${toString overMark} ct mark != ${toString overMark} drop
          meta mark ${toString overMark} oifname != ${overIfaces} drop
          ct mark ${toString overMark} oifname != ${overIfaces} drop
          # WireGuard's outer UDP packet can retain the proxy socket's UID.
          # It must leave on the underlay after the inner packet passed the
          # over guards. Match its tunnel ingress as well as its transport
          # mark so ordinary proxy sockets still cannot use ens3 directly.
          iifname ${overIfaces} oifname "ens3" meta mark ${toString underlayMark} meta l4proto udp counter accept comment "over WireGuard underlay"
          meta skuid "${proxyUser}" oifname != ${overIfaces} drop
        }

        chain postrouting-mss {
          type filter hook postrouting priority mangle; policy accept;
          oifname ${overIfaces} tcp flags & (syn | rst) == syn tcp option maxseg size > ${ipv4Mss} tcp option maxseg size set ${ipv4Mss}
        }

        chain tcp-proxy {
          ip saddr ${devbox} fib daddr type local tcp dport 22 return
          ip daddr { 0.0.0.0/8, 10.0.0.0/8, 100.64.0.0/10, 127.0.0.0/8, 169.254.0.0/16, 172.16.0.0/12, 192.168.0.0/16, 224.0.0.0/3 } return
          # Includes this host's public address: TCP to it goes out wgverizon
          # and comes back from the Internet, as from any other client.
          meta l4proto tcp redirect to :${toString proxyPort}
        }

        chain nat-prerouting {
          type nat hook prerouting priority dstnat; policy accept;
          iifname "wgover" ip saddr ${clients} meta l4proto tcp jump tcp-proxy
        }

        chain nat-postrouting {
          type nat hook postrouting priority srcnat; policy accept;
          oifname "wgverizon" ip saddr ${clients} snat to ${verizonAddress}
        }
      '';
    };
    # The build sandbox has no such user.
    preCheckRuleset = ''
      sed -i 's/skuid "${proxyUser}"/skuid root/' ruleset.conf
    '';
    # The container-era guard dropped all traffic on these interfaces and has
    # no ExecStop. Drop this once every host has booted without it.
    extraDeletions = ''
      table inet kaseinetover_host_guard
      delete table inet kaseinetover_host_guard
    '';
  };

  users.users.${proxyUser} = {
    isSystemUser = true;
    group = proxyUser;
  };
  users.groups.${proxyUser} = { };

  systemd.services.sing-box-over = {
    description = "TCP proxy from the over network to wgverizon";
    wantedBy = [ "multi-user.target" ];
    # Never proxy without the over firewall and routing in place.
    requires = [ "nftables.service" ];
    after = [
      "nftables.service"
      "systemd-networkd.service"
    ];
    serviceConfig = {
      User = proxyUser;
      Group = proxyUser;
      ExecStart = "${lib.getExe pkgs.sing-box} -D \${STATE_DIRECTORY} -c ${proxyConfig} run";
      StateDirectory = "sing-box-over";
      # SO_MARK and SO_BINDTODEVICE.
      AmbientCapabilities = [
        "CAP_NET_ADMIN"
        "CAP_NET_RAW"
      ];
      CapabilityBoundingSet = [
        "CAP_NET_ADMIN"
        "CAP_NET_RAW"
      ];
      NoNewPrivileges = true;
      ProtectSystem = "strict";
      ProtectHome = true;
      PrivateTmp = true;
      Restart = "on-failure";
      RestartSec = 3;
    };
  };

  # Resolve the endpoint again and change only this peer's endpoint. A DNS
  # failure exits before the netlink update, preserving the working endpoint.
  # Do not touch the .netdev: networkd reload would replace the entire peer.
  systemd.services.wireguard-endpoint-refresh-wgverizon = {
    description = "Refresh the wgverizon endpoint";
    requires = [ "systemd-networkd.service" ];
    after = [ "systemd-networkd.service" ];
    environment.WG_ENDPOINT_RESOLUTION_RETRIES = "0";
    serviceConfig = {
      Type = "oneshot";
      ExecStart = "${pkgs.wireguard-tools}/bin/wg set wgverizon peer ${verizonPeer} endpoint ${verizonEndpoint}";
      TimeoutStartSec = "30s";
    };
  };
  systemd.timers.wireguard-endpoint-refresh-wgverizon = {
    wantedBy = [ "timers.target" ];
    timerConfig = {
      OnBootSec = "1min";
      OnUnitActiveSec = "1min";
      AccuracySec = "1s";
    };
  };
}
