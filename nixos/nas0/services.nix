{
  config,
  lib,
  pkgs,
  ...
}:

let
  wpadHost = "wpad.${config.networking.domain}";
  iptvPlaylist = pkgs.fetchurl {
    url = "https://raw.githubusercontent.com/zzzz0317/beijing-unicom-iptv-playlist/f703a1d1219a360943f153cc8419e8631a62f600/iptv-multicast.m3u";
    hash = "sha256-9mcERglGVoQWKRHv17YAl2ysJ5ndcl/nAvRhuoYlZZk=";
  };
  # Public addresses, so pings leave through ppp0 like the WireGuard and
  # sing-box traffic to these hosts.
  smokepingTargets = {
    cone3 = "2607:f130:0:179::2f6b:52ea";
    lax02 = "2605:52c0:2:5112:be24:11ff:feae:ad5b";
  };
in
{
  sops.secrets = {
    nextcloud-admin = {
      owner = config.users.users."nextcloud".name;
    };
    miio-token = { };
    qingping-miio-token = {
      restartUnits = [ "qingping-miio-exporter.service" ];
    };
    heater-ma3-miio-token = {
      restartUnits = [
        "heater-ma3-controller.service"
        "heater-ma3-miio-exporter.service"
      ];
    };
    nginx-basic-auth = {
      owner = config.users.users."nginx".name;
    };
    peerbanhelper-api-token = {
      restartUnits = [ "peerbanhelper.service" ];
    };
    chatgpt-envs = { };
    grafana = {
      owner = config.users.users."grafana".name;
    };
    grafana-envs = {
      owner = config.users.users."grafana".name;
    };
    zfs-key = { };
    #cloudflared = { };
    # Read through systemd LoadCredential, so it can stay root-owned.
    harmonia-sign-key = {
      restartUnits = [ "harmonia.service" ];
    };
  };

  # provide prometheus key
  systemd.services.grafana.serviceConfig.EnvironmentFile = "${config.sops.secrets.grafana-envs.path}";

  systemd.services.peerbanhelper.after = [ "qbittorrent.service" ];

  # smokeping_prober stops probing a target for good if its first ping cannot be
  # sent, which can happen at boot before ppp0 is up. Wait for the route only, not
  # for a reply: an unreachable target must show up as loss. The "+" is required
  # because the exporter's sandbox blocks the netlink socket ip needs.
  systemd.services.prometheus-smokeping-exporter.serviceConfig.ExecStartPre =
    "+${pkgs.writeShellScript "wait-for-ipv6-routes" ''
      for address in ${toString (lib.attrValues smokepingTargets)}; do
        until ${pkgs.iproute2}/bin/ip -6 route get "$address" > /dev/null 2>&1; do
          sleep 1
        done
      done
    ''}";

  services = {
    peerbanhelper = {
      enable = true;
      apiTokenFile = config.sops.secrets.peerbanhelper-api-token.path;
    };
    rtp2httpd = {
      enable = true;
      settings = {
        global = {
          loglevel = 3;
          xff = true;
          # The ONT delivers IPTV multicast untagged on the existing WAN link.
          upstream-interface-multicast = "enp8s0";
          external-m3u = "file://${iptvPlaylist}";
        };
        bind = [ "127.0.0.1 5140" ];
      };
    };
    heater-ma3-controller = {
      enable = true;
      tokenFile = config.sops.secrets.heater-ma3-miio-token.path;
      origin = "https://${config.networking.hostName}.${config.networking.domain}";
    };
    heater-ma3-miio-exporter = {
      enable = true;
      host = "10.10.2.189";
      tokenFile = config.sops.secrets.heater-ma3-miio-token.path;
    };
    zfs = {
      autoScrub = {
        enable = true;
        interval = "monthly";
      };
    };

    btrfs = {
      autoScrub = {
        enable = true;
        fileSystems = [
          "/mnt/bareroot"
          "/mnt/backup_disk"
        ];
        interval = "monthly";
      };
    };

    #undervolt = {
    #  enable = true;
    #  coreOffset = -70;
    #  p1 = {
    #    limit = 25;
    #    window = 28;
    #  };
    #  p2 = {
    #    limit = 35;
    #    window = 0.0025;
    #  };
    #};

    postgresql = {
      enable = true;
      package = pkgs.postgresql_18;
      enableTCPIP = true;
      enableJIT = true;
      dataDir = "/pool0/encrypted/postgresql/${config.services.postgresql.package.psqlSchema}";
      ensureUsers = [
        {
          name = "${config.services.nextcloud.config.dbuser}";
          ensureDBOwnership = true;
        }
        {
          name = "yarr";
          ensureDBOwnership = true;
        }
      ];
      ensureDatabases = [
        "${config.services.nextcloud.config.dbname}"
        "yarr"
      ];
    };

    postgresqlBackup = {
      startAt = "*-*-* 04:30:00"; # every day
      location = "/var/lib/backup/postgresql";
      enable = true;
      compression = "zstd";
    };

    qingping-miio-exporter = {
      enable = true;
      host = "10.10.2.164";
      tokenFile = config.sops.secrets.qingping-miio-token.path;
    };

    prometheus = {
      enable = true;
      retentionTime = "180d";
      webExternalUrl = "https://${config.networking.hostName}.${config.networking.domain}/prometheus";
      globalConfig = {
        scrape_interval = "15s";
        evaluation_interval = "15s";
      };
      exporters = {
        node = {
          enable = true;
          enabledCollectors = [
            "systemd"
            "interrupts"
            "softirqs"
          ];
        };
        zfs.enable = true;
        postgres.enable = true;
        smartctl = {
          enable = true;
          devices = [
            "/dev/sda"
            "/dev/sdb"
            "/dev/sdc"
            "/dev/sdd"
          ];
        };
        smokeping = {
          enable = true;
          listenAddress = "127.0.0.1";
          hosts = lib.attrValues smokepingTargets;
          # 5 ms steps from 100 to 300 ms. Each default bucket is twice as wide as
          # the one before, so both hosts' round trips would fall into the same one.
          buckets = lib.concatMapStringsSep "," (ms: toString (ms / 1000.0)) (
            lib.genList (i: 100 + 5 * i) 41
            ++ [
              400
              500
              750
              1000
              2000
              5000
            ]
          );
        };
      };
      scrapeConfigs = [
        {
          job_name = "node";
          static_configs = [
            {
              targets = [
                "localhost:${toString config.services.prometheus.exporters.node.port}"
                "10.10.0.21:${toString config.services.prometheus.exporters.node.port}"
                "10.10.0.22:${toString config.services.prometheus.exporters.node.port}"
              ];
            }
          ];
        }
        {
          job_name = "zfs";
          static_configs = [
            { targets = [ "localhost:${toString config.services.prometheus.exporters.zfs.port}" ]; }
          ];
        }
        {
          job_name = "smartctl";
          static_configs = [
            { targets = [ "localhost:${toString config.services.prometheus.exporters.smartctl.port}" ]; }
          ];
        }
        {
          job_name = "miio-qingping";
          static_configs = [
            {
              targets = [
                "127.0.0.1:${toString config.services.qingping-miio-exporter.port}"
              ];
            }
          ];
        }
        {
          job_name = "heater-pi-controller";
          static_configs = [
            {
              targets = [
                "127.0.0.1:${toString config.services.heater-ma3-controller.port}"
              ];
            }
          ];
        }
        {
          job_name = "miio-heater-ma3";
          static_configs = [
            {
              targets = [
                "127.0.0.1:${toString config.services.heater-ma3-miio-exporter.port}"
              ];
            }
          ];
        }
        {
          job_name = "ntpd-rs";
          static_configs = [
            { targets = [ "localhost:9975" ]; }
          ];
        }
        {
          job_name = "smokeping";
          static_configs = [
            { targets = [ "127.0.0.1:${toString config.services.prometheus.exporters.smokeping.port}" ]; }
          ];
          # The exporter only knows addresses; add target="cone3" and target="lax02".
          metric_relabel_configs = lib.mapAttrsToList (name: address: {
            source_labels = [ "host" ];
            regex = address;
            target_label = "target";
            replacement = name;
          }) smokepingTargets;
        }
      ];
    };

    redis = {
      servers = {
        "nextcloud" = {
          enable = true;
        };
      };
    };

    nextcloud = {
      enable = true;
      package = pkgs.nextcloud35;
      home = "/pool0/encrypted/nextcloud";
      hostName = "nextcloud.kasei.im";
      https = true;
      maxUploadSize = "16G";
      phpOptions."opcache.interned_strings_buffer" = "32";

      database.createLocally = true;
      appstoreEnable = true;
      config = {
        dbtype = "pgsql";
        dbuser = "nextcloud";
        dbname = "nextcloud";
      };

      settings = {
        defaultPhoneRegion = "CN";
        overwriteProtocol = "https";
        maintenance_window_start = "1";
        logType = "file";
        logLevel = 1; # info
      };

      notify_push = {
        enable = false;
        logLevel = "info";
      };

      caching = {
        redis = true;
        apcu = true;
      };
    };

    grafana = {
      enable = true;
      settings = {
        # Grafana 13.2+ ships Prometheus as a standalone plugin; install it before provisioning.
        plugins.preinstall_sync = "prometheus";
        server = {
          protocol = "socket";
          domain = "grafana.kasei.im";
          root_url = "https://grafana.kasei.im";
        };
        security.secret_key = "$__file{${config.sops.secrets.grafana.path}}";
        users = {
          allow_sign_up = false;
        };
      };
      provision = {
        datasources.settings = {
          apiVersion = 1;
          deleteDatasources = [
            {
              name = "prometheus-nas0";
              orgId = 1;
            }
          ];
          datasources = [
            {
              name = "prometheus-nas0";
              type = "prometheus";
              access = "proxy";
              orgId = 1;
              uid = "cf6dec8c-44e1-4188-a19c-d535c9e966cc";
              url = "https://nas0.i.kasei.im/prometheus";
              basicAuth = true;
              basicAuthUser = "kasei";
              isDefault = true;
              jsonData = {
                httpMethod = "POST";
                prometheusType = "Prometheus";
                manageAlerts = true;
              };
              secureJsonData = {
                basicAuthPassword = "$ENV_BASIC_AUTH_TOKEN";
              };
              editable = false;
            }
          ];
        };
        dashboards.settings = {
          apiVersion = 1;
          providers = [
            {
              name = "qingping-air-monitor-lite";
              orgId = 1;
              folder = "IOT";
              folderUid = "efu9ow8emyigwa";
              disableDeletion = true;
              allowUiUpdates = false;
              options.path = "${./grafana-dashboards/qingping-air-monitor-lite}";
            }
            {
              name = "heater-ma3";
              orgId = 1;
              folder = "IOT";
              folderUid = "efu9ow8emyigwa";
              disableDeletion = true;
              allowUiUpdates = false;
              options.path = "${./grafana-dashboards/heater-ma3}";
            }
            {
              name = "smokeping";
              orgId = 1;
              folder = "Network";
              folderUid = "network";
              disableDeletion = true;
              allowUiUpdates = false;
              options.path = "${./grafana-dashboards/smokeping}";
            }
          ];
        };
      };
    };

    samba = {
      enable = true;
      openFirewall = true;
      settings = {
        global = {
          "server string" = "NAS0 Samba Server";
          security = "user";
          "server role" = "standalone server";
          "server min protocol" = "SMB2";
        };
        nas0 = {
          path = "/pool0/encrypted/media/samba";
          "valid users" = "@nas, kasei";
          public = "no";
          writable = "yes";
          "create mask" = "0765";
        };
        qbittorrent = {
          path = "/pool0/encrypted/media/qbittorrent/downloads";
          "valid users" = "@nas, kasei";
          public = "no";
          "force user" = "qbittorrent";
          "force group" = "nas";
          "read only" = "yes";
          "browseable" = "yes";
        };
      };
    };

    samba-wsdd = {
      enable = true;
      hostname = "${config.networking.hostName}";
    };

    yarr = {
      enable = true;
    };

    vlmcsd = {
      enable = true;
    };

    nginx = {
      enable = true;
      enableQuicBPF = true;
      defaultListen = [
        { addr = "0.0.0.0"; }
        { addr = "[::0]"; }
      ];
      recommendedOptimisation = true;
      recommendedProxySettings = true;
      recommendedGzipSettings = true;
      sslProtocols = "TLSv1.2 TLSv1.3";
      commonHttpConfig = ''
        ssl_session_tickets on;
        ssl_prefer_server_ciphers off;
        ssl_stapling on;
        ssl_stapling_verify on;
        quic_gso on;
      '';
      virtualHosts = {
        "default" = {
          serverName = "_";
          default = true;
          rejectSSL = true;
          # Apply reuseport once to both the shared QUIC and TCP listeners.
          quic = true;
          reuseport = true;
          locations."/" = {
            return = "444";
          };
        };
        "${wpadHost}" = {
          serverAliases = [
            "wpad"
            "10.10.6.1"
          ];
          locations."/".return = "444";
          locations."= /wpad.dat" = {
            alias = pkgs.writeText "wpad.dat" ''
              function FindProxyForURL(url, host) {
                  host = host.toLowerCase().replace(/^\[|\]$/g, "").replace(/\.$/, "");
                  var localName = !/[.:]/.test(host) ||
                      dnsDomainIs(host, ".local") || host === "${config.networking.domain}" ||
                      dnsDomainIs(host, ".${config.networking.domain}");
                  var localIPv4 = /^\d+\.\d+\.\d+\.\d+$/.test(host) &&
                      /^(10\.|127\.|169\.254\.|172\.(1[6-9]|2\d|3[01])\.|192\.168\.)/.test(host);
                  var localIPv6 = /^(::1$|f[cd][\da-f]{2}:|fe[89ab][\da-f]:)/.test(host);
                  if (localName || localIPv4 || localIPv6) {
                      return "DIRECT";
                  }
                  return "PROXY ${wpadHost}:1080; DIRECT";
              }
            '';
            extraConfig = ''
              types { }
              default_type application/x-ns-proxy-autoconfig;
            '';
          };
        };
        # Kept out of the QUIC wrapper below: UDP 443 is open on ppp0, while
        # TCP 443 is not, and Nix fetches over HTTP/1.1 or HTTP/2 anyway.
        "cache-nas0.${config.networking.domain}" = {
          onlySSL = true;
          sslCertificate = "${config.security.acme.certs."kasei.im".directory}/full.pem";
          sslCertificateKey = "${config.security.acme.certs."kasei.im".directory}/full.pem";
          locations."/" = {
            proxyPass = "http://${config.services.harmonia.cache.settings.bind}";
            # Stream NARs instead of spooling them to nginx temp files.
            extraConfig = ''
              proxy_http_version 1.1;
              proxy_buffering off;
            '';
          };
        };
        # Keep IPTV on the same LAN-only TCP HTTPS path as the cache above.
        "iptv.${config.networking.domain}" = {
          onlySSL = true;
          sslCertificate = "${config.security.acme.certs."kasei.im".directory}/full.pem";
          sslCertificateKey = "${config.security.acme.certs."kasei.im".directory}/full.pem";
          locations."= /".return = "302 /player";
          locations."/" = {
            proxyPass = "http://127.0.0.1:5140";
            extraConfig = ''
              proxy_http_version 1.1;
              proxy_buffering off;
            '';
          };
        };
      }
      //
        builtins.mapAttrs
          (
            _: vhost:
            vhost
            // {
              quic = true;
              onlySSL = true;
              sslCertificate = "${config.security.acme.certs."kasei.im".directory}/full.pem";
              sslCertificateKey = "${config.security.acme.certs."kasei.im".directory}/full.pem";
              extraConfig = ''
                add_header Alt-Svc 'h3=":$server_port"; ma=86400';
              '';
            }
          )
          {
            "${config.networking.hostName}.${config.networking.domain}" = {
              basicAuthFile = "${config.sops.secrets.nginx-basic-auth.path}";
              locations = {
                "= /iot/heater_ma3.html" = {
                  proxyPass = "http://127.0.0.1:${toString config.services.heater-ma3-controller.port}";
                };
                "^~ /iot/heater_ma3/api/" = {
                  proxyPass = "http://127.0.0.1:${toString config.services.heater-ma3-controller.port}";
                };
                "~ ^/prometheus" = {
                  proxyPass = "http://localhost:${toString config.services.prometheus.port}";
                };
                "~ ^/peerbanhelper" = {
                  extraConfig = ''
                    rewrite /peerbanhelper/(.*) /$1 break;
                  '';
                  proxyPass = "http://127.0.0.1:${toString config.services.peerbanhelper.port}";
                };
                "/" = {
                  return = 404;
                };
              };
            };
            "nextcloud.kasei.im" = { };
            "grafana.kasei.im" = {
              locations."/" = {
                proxyPass = "http://unix:${config.services.grafana.settings.server.socket}";
                proxyWebsockets = true;
              };
            };
            "bitwarden.kasei.im" = {
              locations."/" = {
                proxyPass = "http://localhost:${toString config.services.vaultwarden.config.rocketPort}";
                proxyWebsockets = true;
              };
            };
            "bt.kasei.im" = {
              basicAuthFile = "${config.sops.secrets.nginx-basic-auth.path}";
              locations."/" = {
                proxyPass = "http://127.0.0.1:${toString config.services.qbittorrent.webuiPort}";
                extraConfig = ''proxy_cookie_path / "/; Secure";'';
              };
            };
            "peerbanhelper.kasei.im" = {
              locations."/" = {
                proxyPass = "http://127.0.0.1:${toString config.services.peerbanhelper.port}";
                proxyWebsockets = true;
              };
            };
            "yarr.kasei.im" = {
              basicAuthFile = "${config.sops.secrets.nginx-basic-auth.path}";
              locations."/" = {
                proxyPass = "http://localhost:${toString config.services.yarr.port}";
              };
            };
          };
    };

    # Serve this host's /nix/store as a LAN binary cache, published through
    # nginx as cache-nas0. Clients enable environment.nas0Cache.
    harmonia.cache = {
      enable = true;
      signKeyPaths = [ config.sops.secrets.harmonia-sign-key.path ];
      settings = {
        # Outside /run/harmonia: RuntimeDirectory cleanup on restart would delete
        # the socket file that harmonia.socket keeps listening on.
        bind = "unix:/run/harmonia.sock";
        # Lower than the upstream caches' 40 so LAN hits are tried first.
        priority = 30;
      };
    };

    vaultwarden = {
      enable = true;
      dbBackend = "sqlite";
      backupDir = "/var/backup/vaultwarden";
      # No ADMIN_TOKEN, so the admin panel is off. To open it, declare the
      # vaultwarden secret (still in secrets.yaml) and use it as environmentFile.
      config = {
        domain = "https://bitwarden.kasei.im/";
        rocketAddress = "127.0.0.1";
        rocketPort = 8000;
        signupsAllowed = false;
        webVaultEnabled = true;
        websocketEnabled = false;
        experimentalClientFeatureFlags = "enable-basic-auth-response";
      };
    };

    btrbk = {
      ioSchedulingClass = "idle";
      instances = {
        "nas0" = {
          onCalendar = "hourly";
          settings = {
            snapshot_preserve = "3h";
            snapshot_preserve_min = "3h";
            target_preserve = "144h 14d 14w";
            target_preserve_min = "no";
            snapshot_dir = "_btrbk_snapshots";
            volume = {
              "/mnt/bareroot" = {
                subvolume = {
                  "nixos_persist" = { };
                };
                target = "/mnt/backup_disk/nas0";
              };
            };
          };
        };
      };
      sshAccess = [
        {
          # public key for ssh access
          key = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIGYS314z/+xrO5qjNWmTDLPo9OSk+mHQYPz8J0WOYbbQ";
          roles = [
            "source"
            "info"
            "target"
            "delete"
            "snapshot"
            "send"
            "receive"
          ];
        }
      ];
    };
  };
}
