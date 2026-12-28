# codecylinder: 1Password Connect for the homelab and the tailnet's subnet
# router. A NixOS LXC on the Proxmox host at 192.168.0.10, on the Homelab VLAN
# (tag 25), replacing VM 104 "ubuntu-test", which was built by hand with an
# Ansible playbook and Docker Compose. The runbook for building it and moving
# Connect over is docs/codecylinder/RUNBOOK.md.
#
# Everything the cluster depends on hangs off this box: every ExternalSecret
# on the-cluster and vcluster-media reads 1Password through Connect here. On
# 2026-12-16 the old VM's certbot renewed but its nginx never reloaded, the
# cert expired and 24 Argo apps went Degraded. ./connect.nix uses NixOS's ACME
# module, which reloads nginx after every renewal.
#
# Secrets never enter the Nix store. Three files are put on the box by the
# runbook, from 1Password on holocron (see ./connect.nix for each):
#   /var/lib/op-connect/1password-credentials.json   Connect's server identity
#   /var/lib/secrets/cloudflare.env                  DNS-01 token for ACME
#   /var/lib/secrets/tailscale-authkey               first login only
{
  lib,
  modulesPath,
  ...
}:

let
  sshKey = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIESq1wdY7diOloASvawJgjjThP6kzDWC/J3NIzZu5QVe james@integratn.io";

  # 10.0.1.140 is the admin address and stays first. 10.0.1.139 is the
  # address connect.integratn.tech resolves to and the cluster's
  # external-secrets egress policy allows (10.0.1.139/32). It moved here from
  # VM 104 at the cutover on 2026-12-19 (VM 104 stopped, onboot 0), so
  # nothing on the cluster changed.
  addresses = [
    "10.0.1.140"
    "10.0.1.139"
  ];

  # What ubuntu-test advertises today; every route is already approved in
  # the Tailscale admin console for that node and needs approving once more
  # for this one (or an autoApprovers entry).
  subnetRoutes = [
    "10.0.0.0/9"
    "192.168.0.0/24"
    "192.168.1.0/24"
    "192.168.8.0/23"
  ];
in
{
  imports = [
    (modulesPath + "/virtualisation/proxmox-lxc.nix")
    ./connect.nix
    ../../modules/nixos/core/locale.nix
    ../../modules/nixos/core/nix.nix
    ../../modules/nixos/host-metrics.nix
    ../../modules/nixos/profiles/tailscale.nix
  ];

  # The host names and addresses itself, like datacron, instead of taking
  # them from the Proxmox container config.
  proxmoxLXC = {
    manageNetwork = true;
    manageHostName = true;
  };

  networking.hostName = "codecylinder";

  # Static: the cluster's egress policy and DNS name the address. VLAN 25 is
  # one /9 (10.0.0.0/9) with the UniFi gateway at 10.0.0.1.
  networking.useDHCP = false;
  networking.useNetworkd = true;
  # The LXC profile defaults to the host's resolv.conf, which clashes with
  # systemd-resolved under networkd; DNS comes from the network below.
  networking.useHostResolvConf = lib.mkForce false;
  systemd.network.networks."10-lan" = {
    matchConfig.Name = "eth0";
    address = map (a: "${a}/9") addresses;
    gateway = [ "10.0.0.1" ];
    dns = [ "10.0.0.1" ];
  };

  # Subnet router. useRoutingFeatures turns on IP forwarding; the LXC needs
  # /dev/net/tun passed through (the runbook's pct config lines).
  services.tailscale = {
    useRoutingFeatures = "server";
    authKeyFile = "/var/lib/secrets/tailscale-authkey";
    extraSetFlags = [ "--advertise-routes=${builtins.concatStringsSep "," subnetRoutes}" ];
  };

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
    extraGroups = [ "wheel" ];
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
