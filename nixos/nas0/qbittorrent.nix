{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.services.qbittorrent;
in
{
  services.qbittorrent = {
    enable = true;
    package = pkgs.qbittorrent-enhanced-nox;
    group = "nas";
    profileDir = "/var/lib/qbittorrent/.config";
    torrentingPort = 12526;

    # Installed over qBittorrent.conf on every start: WebUI changes last only
    # until the next restart. Torrents, categories.json and RSS stay as state
    # in profileDir. Settings left at qBittorrent's defaults are omitted.
    serverConfig = {
      LegalNotice.Accepted = true;
      # Pinned so the settings migrations do not rerun on every start; bump it
      # when a qBittorrent upgrade writes a newer value.
      Meta.MigrationVersion = 8;

      Application.FileLogger.MaxSizeBytes = 1048576;

      BitTorrent = {
        MergeTrackersEnabled = true;
        Session = {
          AddExtensionToIncompleteFiles = true;
          AddTrackersFromURLEnabled = true;
          AdditionalTrackersURL = "https://cdn.jsdelivr.net/gh/ngosang/trackerslist/trackers_best.txt";
          AlternativeGlobalDLSpeedLimit = 50000;
          AlternativeGlobalUPSpeedLimit = 2048;
          AutoBanBTPlayerPeer = true;
          AutoBanUnknownPeer = true;
          CheckingMemUsageSize = 128;
          ChokingAlgorithm = "RateBased";
          # Automatically managed torrents derive their location from these
          # paths and categories.json; changing them relocates those torrents.
          DefaultSavePath = "/pool0/encrypted/media/qbittorrent/downloads";
          DisableAutoTMMByDefault = false;
          GlobalDLSpeedLimit = 50000;
          GlobalMaxRatio = 2;
          GlobalMaxSeedingMinutes = 1440;
          GlobalUPSpeedLimit = 2048;
          IgnoreSlowTorrentsForQueueing = true;
          IncludeOverheadInLimits = true;
          Interface = "ppp0";
          InterfaceName = "ppp0";
          MaxActiveCheckingTorrents = 50;
          MaxActiveDownloads = 5;
          MaxActiveTorrents = 10;
          MaxActiveUploads = 5;
          MaxConnections = 10000;
          MaxConnectionsPerTorrent = 500;
          MaxUploads = 80;
          MaxUploadsPerTorrent = 6;
          # PeerBanHelper's progress checks aggregate connections by torrent/IP.
          MultiConnectionsPerIp = false;
          PerformanceWarning = true;
          Preallocation = true;
          # Keep explicit: for an existing profile, qBittorrent fills a missing
          # key with the legacy default (true), which would enable queueing.
          QueueingSystemEnabled = false;
          RefreshInterval = 1000;
          SSL.Port = 17251;
          SeedChokingAlgorithm = "AntiLeech";
          ShareLimitAction = "EnableSuperSeeding";
          SlowTorrentsDownloadRate = 30;
          SlowTorrentsUploadRate = 30;
          SocketBacklogSize = 512;
          TempPath = "/pool0/encrypted/qbtemp";
          TempPathEnabled = true;
          TorrentContentLayout = "Subfolder";
          UseAlternativeGlobalSpeedLimit = true;
        };
      };

      Network.PortForwardingEnabled = false;

      Preferences = {
        General.Locale = "zh_CN";
        WebUI = {
          # Only nginx reaches the WebUI (bt.kasei.im, behind basic auth), so
          # loopback clients skip qBittorrent's own login and no password is
          # set. This relies on ReverseProxySupportEnabled staying at its
          # default (false), so X-Forwarded-For never replaces the loopback peer.
          Address = "127.0.0.1";
          LocalHostAuth = false;
          ServerDomains = "bt.kasei.im";
        };
      };

      RSS = {
        AutoDownloader.EnableProcessing = true;
        Session.EnableProcessing = true;
      };
    };
  };

  # Resume data is saved within seconds of SIGTERM, but the process sometimes
  # never exits. The module's 30 min matches reboot.target's job timeout, so a
  # hung stop stalled the whole reboot until it was forced.
  systemd.services.qbittorrent.serviceConfig.TimeoutStopSec = lib.mkForce "5min";

  # Older torrents keep save paths under these profile symlinks.
  systemd.tmpfiles.settings.qbittorrent = {
    "${cfg.profileDir}/qBittorrent/downloads"."L".argument =
      "/pool0/encrypted/media/qbittorrent/downloads";
    "${cfg.profileDir}/qBittorrent/downloads_temp"."L".argument = "/pool0/encrypted/qbtemp";
  };
}
