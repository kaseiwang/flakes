{
  config,
  lib,
  pkgs,
  utils,
  ...
}:
let
  cfg = config.services.ddns;
in
{
  options.services.ddns = {
    enable = lib.mkEnableOption "the Cloudflare AAAA record updater";

    package = lib.mkPackageOption pkgs "ddns" { };

    configFile = lib.mkOption {
      type = lib.types.path;
      default = "/etc/ddns.conf";
      description = ''
        Flat YAML file with `interface`, `apiurl` (the record's API URL),
        `apikey` and an optional `proxy`. It is passed in as a systemd
        credential, so it may stay root-only.
      '';
    };

    recordName = lib.mkOption {
      type = lib.types.str;
      example = "home.example.com";
      description = "DNS name sent with each record update.";
    };

    ttl = lib.mkOption {
      type = lib.types.ints.positive;
      default = 60;
    };

    pollInterval = lib.mkOption {
      type = lib.types.str;
      default = "60s";
      description = "Fallback rescan interval as a Go duration; netlink events trigger rescans sooner.";
    };
  };

  config = lib.mkIf cfg.enable {
    systemd.services.ddns = {
      description = "Cloudflare AAAA record updater";
      after = [ "network.target" ];
      wantedBy = [ "multi-user.target" ];
      serviceConfig = {
        ExecStart =
          utils.escapeSystemdExecArgs [
            (lib.getExe cfg.package)
            "-record"
            cfg.recordName
            "-ttl"
            (toString cfg.ttl)
            "-poll"
            cfg.pollInterval
          ]
          # %d is the credentials directory; escaping would turn it into %%d.
          + " -config %d/config";
        LoadCredential = "config:${cfg.configFile}";
        Restart = "always";
        RestartSec = 3;

        DynamicUser = true;
        UMask = "0077";
        CapabilityBoundingSet = "";
        LockPersonality = true;
        MemoryDenyWriteExecute = true;
        NoNewPrivileges = true;
        PrivateDevices = true;
        PrivateMounts = true;
        PrivateTmp = true;
        ProcSubset = "pid";
        ProtectClock = true;
        ProtectHome = true;
        ProtectHostname = true;
        ProtectKernelLogs = true;
        ProtectProc = "invisible";
        ProtectSystem = "strict";
        ProtectKernelTunables = true;
        ProtectKernelModules = true;
        ProtectControlGroups = true;
        RestrictAddressFamilies = [
          "AF_INET"
          "AF_INET6"
          # Address dumps and change notifications.
          "AF_NETLINK"
        ];
        RestrictNamespaces = true;
        RestrictRealtime = true;
        RestrictSUIDSGID = true;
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
