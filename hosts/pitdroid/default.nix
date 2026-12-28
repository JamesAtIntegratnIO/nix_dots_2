# x86_64 GitHub Actions runner: VM 120 on the Proxmox host at 192.168.0.10,
# on the Homelab VLAN (tag 25) with a DHCP reservation for 10.0.1.31.
{
  inputs,
  modulesPath,
  ...
}:

let
  sshKey = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIESq1wdY7diOloASvawJgjjThP6kzDWC/J3NIzZu5QVe james@integratn.io";
in
{
  imports = [
    (modulesPath + "/profiles/qemu-guest.nix")
    inputs.disko.nixosModules.disko
    ./disko.nix
    ../../modules/nixos/core/locale.nix
    ../../modules/nixos/core/nix.nix
    ../../modules/nixos/github-runner.nix
    ../../modules/nixos/host-metrics.nix
  ];

  networking.hostName = "pitdroid";
  networking.useDHCP = true;

  boot.loader = {
    systemd-boot.enable = true;
    efi.canTouchEfiVariables = true;
  };

  services.qemuGuest.enable = true;

  services.openssh = {
    enable = true;
    settings = {
      PasswordAuthentication = false;
      PermitRootLogin = "prohibit-password";
    };
  };

  # Hermes Agent, from the cluster only (modules/hermes-ssh-key.nix).
  users.users.root.openssh.authorizedKeys.keys = [
    sshKey
    (import ../../modules/hermes-ssh-key.nix).authorizedKey
  ];
  users.users.jdreier = {
    isNormalUser = true;
    extraGroups = [
      "wheel"
      "docker"
    ];
    openssh.authorizedKeys.keys = [ sshKey ];
  };
  security.sudo.wheelNeedsPassword = false;

  # Lets `nixos-rebuild --target-host` push closures built elsewhere.
  nix.settings.trusted-users = [
    "root"
    "@wheel"
  ];

  # Keep this at the release used for the initial installation.
  system.stateVersion = "26.05";
}
