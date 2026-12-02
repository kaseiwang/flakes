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
  daemon = lib.getExe cfg.package;
  portType = lib.types.ints.between 1024 65535;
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

  serverService =
    _: server:
    lib.recursiveUpdate service {
      description = "Queqiao gateway";
      unitConfig.ConditionPathExists = "${providerDir}/provider.json";
      serviceConfig.ExecStart = utils.escapeSystemdExecArgs (
        [
          daemon
          "server"
          "--state"
          providerDir
          "--listen"
          "[${cfg.serverListenAddress}]:${toString server.port}"
          "--transport=auto"
          "--log-file=none"
        ]
        ++ lib.optional (
          server.outboundSocksPort != null
        ) "--outbound-socks5=127.0.0.1:${toString server.outboundSocksPort}"
        ++ lib.optional (server.metricsListen != null) "--metrics-listen=${server.metricsListen}"
      );
    };

  clientService =
    _: client:
    let
      profile = "${stateDir}/${client.profile}";
    in
    lib.recursiveUpdate service {
      description = "Queqiao SOCKS5 client";
      unitConfig.ConditionPathExists = profile;
      serviceConfig.ExecStart = utils.escapeSystemdExecArgs (
        [
          daemon
          "client"
          "--profile"
          profile
          "--listen=127.0.0.1:${toString client.port}"
          # Let the kernel select the current PPP address instead of binding to IPv4.
          "--local-address="
          "--transport=auto"
          "--log-file=none"
        ]
        ++ lib.optional (client.metricsListen != null) "--metrics-listen=${client.metricsListen}"
      );
    };
in
{
  options.services.queqiao = {
    package = lib.mkPackageOption pkgs "queqiao" { };

    serverListenAddress = lib.mkOption {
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
      description = "Public IPv6 address shared by the Queqiao gateways, without brackets or port.";
    };

    servers = lib.mkOption {
      type = lib.types.attrsOf (
        lib.types.submodule {
          options = {
            port = lib.mkOption {
              type = portType;
              description = "Public TCP and UDP port of the Queqiao gateway.";
            };
            outboundSocksPort = lib.mkOption {
              type = lib.types.nullOr (lib.types.ints.between 1 65535);
              default = null;
              description = "Port of a local SOCKS5 upstream on 127.0.0.1 for gateway destination traffic.";
            };
            metricsListen = metricsListenOption;
          };
        }
      );
      default = { };
      description = "Queqiao gateways keyed by systemd service name.";
    };

    clients = lib.mkOption {
      type = lib.types.attrsOf (
        lib.types.submodule {
          options = {
            port = lib.mkOption {
              type = portType;
              description = "SOCKS5 listener port on 127.0.0.1.";
            };
            profile = lib.mkOption {
              type = lib.types.str;
              description = "Client profile filename under ${stateDir}.";
            };
            metricsListen = metricsListenOption;
          };
        }
      );
      default = { };
      description = "Queqiao SOCKS5 clients keyed by systemd service name.";
    };
  };

  config = lib.mkIf (cfg.servers != { } || cfg.clients != { }) {
    environment.systemPackages = [ cfg.package ];
    users.users.queqiao = {
      isSystemUser = true;
      group = "queqiao";
      home = stateDir;
    };
    users.groups.queqiao = { };
    systemd.tmpfiles.rules = [ "d ${stateDir} 0700 queqiao queqiao - -" ];
    systemd.services = lib.mapAttrs serverService cfg.servers // lib.mapAttrs clientService cfg.clients;
  };
}
