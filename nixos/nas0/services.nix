{
  config,
  lib,
  pkgs,
  ...
}:

let
  wpadHost = "wpad.${config.networking.domain}";
  queqiaoClients = config.services.queqiao.clients;
in
{
  services.queqiao.clients = {
    queqiao-client = {
      port = 12080;
      profile = "client.json";
      metricsListen = "127.0.0.1:12090";
    };
    queqiao-client-warp = {
      port = 12083;
      profile = "client-warp.json";
      metricsListen = "127.0.0.1:12091";
    };
  };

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
    chatgpt-envs = { };
    grafana = {
      owner = config.users.users."grafana".name;
    };
    grafana-envs = {
      owner = config.users.users."grafana".name;
    };
    zfs-key = { };
    #cloudflared = { };
    vaultwarden = {
      owner = config.users.users."vaultwarden".name;
    };
    # Read through systemd LoadCredential, so it can stay root-owned.
    harmonia-sign-key = {
      restartUnits = [ "harmonia.service" ];
    };
  };

  # provide prometheus key
  systemd.services.grafana.serviceConfig.EnvironmentFile = "${config.sops.secrets.grafana-envs.path}";

  # Provisioning reuses a folder UID but does not rename an existing folder.
  systemd.services.grafana-iot-folder = {
    description = "Rename the existing Grafana Qingping folder to IOT";
    wantedBy = [ "multi-user.target" ];
    after = [ "grafana.service" ];
    requires = [ "grafana.service" ];
    partOf = [ "grafana.service" ];
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
      User = "grafana";
      Group = "grafana";
      LoadCredential = "grafana-envs:${config.sops.secrets.grafana-envs.path}";
      ExecStart = lib.escapeShellArgs [
        "${pkgs.python3}/bin/python"
        ./grafana-dashboards/ensure-iot-folder.py
        "--credential"
        "%d/grafana-envs"
        "--socket"
        config.services.grafana.settings.server.socket
        "--uid"
        "efu9ow8emyigwa"
      ];
      TimeoutStartSec = 180;
      NoNewPrivileges = true;
      ProtectSystem = "strict";
      ProtectHome = true;
      PrivateTmp = true;
      RestrictAddressFamilies = [ "AF_UNIX" ];
      UMask = "0077";
    };
  };

  services = {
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
      };
      scrapeConfigs = [
        {
          job_name = "node";
          static_configs = [
            {
              targets = [
                "localhost:${toString config.services.prometheus.exporters.node.port}"
                "10.10.0.21:${toString config.services.prometheus.exporters.node.port}"
              ];
            }
          ];
        }
        {
          job_name = "queqiao";
          static_configs = [
            {
              targets = [ queqiaoClients.queqiao-client.metricsListen ];
              labels = {
                instance = "nas0";
                send_direction = "nas0 → cone3";
              };
            }
            {
              targets = [ "[fdcd:ad38:cdc5:3:10:10:0:21]:19090" ];
              labels = {
                instance = "cone3";
                send_direction = "cone3 → nas0";
              };
            }
            {
              targets = [ queqiaoClients.queqiao-client-warp.metricsListen ];
              labels = {
                instance = "nas0-warp";
                send_direction = "nas0 → cone3-warp";
              };
            }
            {
              targets = [ "[fdcd:ad38:cdc5:3:10:10:0:21]:19091" ];
              labels = {
                instance = "cone3-warp";
                send_direction = "cone3-warp → nas0";
              };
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
              name = "queqiao";
              orgId = 1;
              disableDeletion = true;
              allowUiUpdates = false;
              options.path = "${./grafana-dashboards/queqiao}";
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
                  proxyPass = "http://localhost:9898";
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
                proxyPass = "http://localhost:${toString config.services.qbittorrent.webuiPort}";
                extraConfig = ''proxy_cookie_path / "/; Secure";'';
              };
            };
            "peerbanhelper.kasei.im" = {
              locations."/" = {
                proxyPass = "http://localhost:9898";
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
      environmentFile = "${config.sops.secrets.vaultwarden.path}";
      config = {
        domain = "https://bitwarden.kasei.im/";
        rocketAddress = "127.0.0.1";
        rocketPort = 8000;
        signupsAllowed = false;
        webVaultEnabled = true;
        websocketEnabled = false;
      };
    };

    qbittorrent = {
      enable = true;
      package = pkgs.qbittorrent-enhanced-nox;
      group = "nas";
      profileDir = "/var/lib/qbittorrent/.config";
      #openFilesLimit = 65535;
      # TODO: use module to manage qbittorrent settings
      #dataDir = "/pool0/media/qbittorrent";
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
