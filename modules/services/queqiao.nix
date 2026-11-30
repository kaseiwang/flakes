{
  config,
  lib,
  pkgs,
  utils,
  ...
}:
let
  cfg = config.services.queqiao;
  stateDir = "/var/lib/queqiao";
  providerDir = "${stateDir}/provider";
  clientProfile = "${stateDir}/client.json";
  daemon = lib.getExe cfg.package;
  gatewayEndpoint = "[${cfg.server.listenAddress}]:${toString cfg.port}";
  metricsListenOption = lib.mkOption {
    type = lib.types.nullOr lib.types.str;
    default = null;
    description = "Listen address (host:port) for the Prometheus metrics endpoint.";
  };

  service = {
    wantedBy = [ "multi-user.target" ];
    wants = [ "network-online.target" ];
    after = [ "network-online.target" ];
    serviceConfig = {
      User = "queqiao";
      Group = "queqiao";
      UMask = "0077";
      NoNewPrivileges = true;
      PrivateTmp = true;
      ProtectHome = true;
      ProtectSystem = "strict";
      ReadWritePaths = [ stateDir ];
      Restart = "on-failure";
      RestartSec = "2s";
    };
  };
in
{
  options.services.queqiao = {
    package = lib.mkPackageOption pkgs "queqiao" { };

    port = lib.mkOption {
      type = lib.types.ints.between 1024 65535;
      default = 12443;
      description = "Public TCP and UDP port of the Queqiao gateway.";
    };

    server = {
      enable = lib.mkEnableOption "the Queqiao gateway";
      metricsListen = metricsListenOption;
      outboundSocksPort = lib.mkOption {
        type = lib.types.nullOr (lib.types.ints.between 1 65535);
        default = null;
        description = "Port of a local SOCKS5 upstream on 127.0.0.1 for gateway destination traffic.";
      };
      listenAddress = lib.mkOption {
        type = lib.types.addCheck (lib.types.strMatching "[[:xdigit:]:]+") (
          value:
          let
            parsed = builtins.tryEval (lib.network.ipv6.fromString value).address;
          in
          parsed.success
          &&
            builtins.match "(f[cd][[:xdigit:]]{2}|fe[89a-f][[:xdigit:]]|ff[[:xdigit:]]{2}):.*|0:0:0:0:0:0:0:[01]|0:0:0:0:0:ffff:.*" parsed.value
            == null
        );
        description = "Public IPv6 address of the Queqiao gateway, without brackets or port.";
      };
    };

    client = {
      enable = lib.mkEnableOption "the Queqiao loopback SOCKS5 client";
      metricsListen = metricsListenOption;
    };
  };

  config = lib.mkMerge [
    (lib.mkIf (cfg.server.enable || cfg.client.enable) {
      environment.systemPackages = [ cfg.package ];
      users.users.queqiao = {
        isSystemUser = true;
        group = "queqiao";
        home = stateDir;
      };
      users.groups.queqiao = { };
      systemd.tmpfiles.rules = [ "d ${stateDir} 0700 queqiao queqiao - -" ];
    })

    (lib.mkIf cfg.server.enable {
      systemd.services.queqiao-server = lib.recursiveUpdate service {
        description = "Queqiao gateway";
        unitConfig.ConditionPathExists = "${providerDir}/provider.json";
        serviceConfig.ExecStart = utils.escapeSystemdExecArgs (
          [
            daemon
            "server"
            "--state"
            providerDir
            "--listen"
            gatewayEndpoint
            "--transport=auto"
            "--log-file=none"
          ]
          ++ lib.optional (
            cfg.server.outboundSocksPort != null
          ) "--outbound-socks5=127.0.0.1:${toString cfg.server.outboundSocksPort}"
          ++ lib.optional (cfg.server.metricsListen != null) "--metrics-listen=${cfg.server.metricsListen}"
        );
      };
    })

    (lib.mkIf cfg.client.enable {
      systemd.services.queqiao-client = lib.recursiveUpdate service {
        description = "Queqiao SOCKS5 client";
        unitConfig.ConditionPathExists = clientProfile;
        serviceConfig.ExecStart = utils.escapeSystemdExecArgs (
          [
            daemon
            "client"
            "--profile"
            clientProfile
            "--listen=127.0.0.1:12080"
            # Let the kernel select the current PPP address instead of binding to IPv4.
            "--local-address="
            "--transport=auto"
            "--log-file=none"
          ]
          ++ lib.optional (cfg.client.metricsListen != null) "--metrics-listen=${cfg.client.metricsListen}"
        );
      };
    })
  ];
}
