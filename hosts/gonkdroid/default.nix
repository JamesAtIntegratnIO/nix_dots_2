# x86_64 GitHub Actions runner beside pitdroid: VM 121 on pve2, the Dell R710
# at 192.168.0.11 (2x Xeon X5650, 141 GB, spinning SAS disks). VM 121 has 16
# vCPU, 80 GB and two disks: root on the 3x1TB 7.2k array, docker on the
# 2x146GB 10k array, so image builds and checkouts do not queue on the same
# spindles. Plain LAN (vmbr0, untagged, DHCP); pve2 has no VLAN-aware bridge.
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
    ./runners.nix
  ];

  networking.hostName = "gonkdroid";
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
