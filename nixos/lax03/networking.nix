{ ... }:
let
  wanif = "eth0";
in
{
  networking = {
    hostName = "lax03";
    useDHCP = false;
    useNetworkd = true;
    # Keep the provider's eth0 name for the single virtio NIC.
    usePredictableInterfaceNames = false;
    tempAddresses = "disabled";
    # This host has no IPv4 address.
    nameservers = [
      "2606:4700:4700::1111"
      "2606:4700:4700::1001"
    ];
    # Shadowsocks 2022 rejects clocks more than 30 s apart. Of the default NTP
    # pool names, only the "2." one has IPv6 addresses.
    timeServers = [
      "2.nixos.pool.ntp.org"
      "time.cloudflare.com"
    ];

    nftables.enable = true;
    firewall = {
      enable = true;
      allowedTCPPorts = [
        8688
        8689
      ];
      allowedUDPPorts = [
        8688
        8689
      ];
    };
  };

  systemd.network.networks."40-${wanif}" = {
    matchConfig.Name = wanif;
    address = [ "2402:1920:fc:3cf::2/64" ];
    networkConfig = {
      DHCP = false;
      IPv6AcceptRA = false;
      IPv6PrivacyExtensions = false;
    };
    routes = [ { Gateway = "2402:1920:fc:3cf::1"; } ];
  };
}
