{ ... }:

{
  environment.baseline_cloud.enable = true;

  sops = {
    defaultSopsFile = ./secrets.yaml;
    age.sshKeyPaths = [ ];
  };

  system.stateVersion = "27.05";
}
