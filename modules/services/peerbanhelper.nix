{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.services.peerbanhelper;
in
{
  options.services.peerbanhelper = {
    enable = lib.mkEnableOption "PeerBanHelper";
    package = lib.mkPackageOption pkgs "peerbanhelper" { };
    listenAddress = lib.mkOption {
      type = lib.types.str;
      default = "127.0.0.1";
      description = "HTTP listen address. Use a numeric address; upstream treats localhost as a wildcard.";
    };
    port = lib.mkOption {
      type = lib.types.port;
      default = 9898;
    };
    apiTokenFile = lib.mkOption {
      type = lib.types.str;
      description = "Runtime file containing the WebUI/API token, loaded through systemd credentials.";
    };
  };

  config = lib.mkIf cfg.enable {
    systemd.services.peerbanhelper = {
      description = "PeerBanHelper";
      wantedBy = [ "multi-user.target" ];
      wants = [ "network-online.target" ];
      after = [ "network-online.target" ];
      enableDefaultPath = false;
      environment = {
        PBH_DATADIR = "/var/lib/peerbanhelper";
        PBH_SERVERADDRESS = cfg.listenAddress;
        PBH_PORT = toString cfg.port;
        JAVA_TOOL_OPTIONS = "-Djava.awt.headless=true -XX:+DisableAttachMechanism";
      };
      script = ''
        export PBH_APITOKEN="$( ${pkgs.coreutils}/bin/cat "$CREDENTIALS_DIRECTORY/api-token" )"
        # An empty token would expose the initial setup API without authentication.
        test -n "$PBH_APITOKEN"
        exec ${lib.getExe cfg.package} nogui
      '';

      # Expose only the runtime closure and the files needed for DNS, TLS and
      # local time. StateDirectory and credentials are mounted by systemd.
      confinement = {
        enable = true;
        binSh = null;
        packages = [ config.security.pki.caBundle ];
      };
      serviceConfig = {
        Type = "simple";
        Restart = "on-failure";
        RestartSec = 5;
        # HotSpot exits with 128 + SIGTERM after its shutdown hooks complete.
        SuccessExitStatus = [ 143 ];
        DynamicUser = true;
        StateDirectory = "peerbanhelper";
        StateDirectoryMode = "0700";
        WorkingDirectory = "/var/lib/peerbanhelper";
        LoadCredential = "api-token:${cfg.apiTokenFile}";
        UMask = "0077";
        LimitCORE = 0;

        BindReadOnlyPaths = [
          "/etc/resolv.conf"
          "/etc/hosts"
          "/etc/nsswitch.conf"
          "/etc/localtime"
          "${config.security.pki.caBundle}:/etc/ssl/certs/ca-certificates.crt"
        ];
        AmbientCapabilities = "";
        CapabilityBoundingSet = "";
        NoNewPrivileges = true;
        PrivateDevices = true;
        PrivateMounts = true;
        PrivateTmp = true;
        PrivateUsers = true;
        ProtectSystem = "strict";
        ProtectHome = true;
        ProtectClock = true;
        ProtectControlGroups = true;
        ProtectHostname = true;
        ProtectKernelLogs = true;
        ProtectKernelModules = true;
        ProtectKernelTunables = true;
        ProtectProc = "invisible";
        ProcSubset = "pid";
        RemoveIPC = true;
        LockPersonality = true;
        # HotSpot JIT and the embedded native libraries need executable memory.
        MemoryDenyWriteExecute = false;
        RestrictAddressFamilies = [
          "AF_UNIX"
          "AF_INET"
          "AF_INET6"
        ];
        RestrictNamespaces = true;
        RestrictRealtime = true;
        RestrictSUIDSGID = true;
        SocketBindDeny = "any";
        SocketBindAllow = [
          "ipv4:tcp:${toString cfg.port}"
          "ipv6:tcp:${toString cfg.port}"
          # The built-in NAT check uses Netty's UDP bind(0).
          "ipv4:udp:0"
          "ipv6:udp:0"
        ];
        SystemCallArchitectures = "native";
        SystemCallErrorNumber = "EPERM";
        SystemCallFilter = [
          "@system-service"
          "~@clock @cpu-emulation @debug @module @mount @obsolete @privileged @raw-io @reboot @swap"
        ];
      };
    };
  };
}
