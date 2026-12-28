# Hermes Agent's own SSH key (James, 2026-12-28: "add all of my servers as ssh
# hosts to hermes"). The private half is the 1Password item `hermes-ssh`
# (vault homelab) and only ever sits in the ssh-mcp pod on
# the-cluster (gitops_homelab_2_0, mcp-system/ssh-mcp.yaml), which Hermes
# calls through a read tool (unattended) and a run tool (James approves).
#
# `from=` limits it to the cluster's node network: a pod's traffic to the LAN
# leaves from its node's IP in 10.0.4.0/24, so the key is useless anywhere
# else. The same line is in root's authorized_keys on pve, pve2 and Tower,
# which are not Nix-managed.
#
# Import as data: `(import ../../modules/hermes-ssh-key.nix).authorizedKey`.
{
  publicKey = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIEG6wIxp9eUkXE0ScwONRs0Q4uvQRew/FMJL2jCFHs8S hermes@the-cluster";
  authorizedKey = ''from="10.0.4.0/24",no-agent-forwarding,no-X11-forwarding ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIEG6wIxp9eUkXE0ScwONRs0Q4uvQRew/FMJL2jCFHs8S hermes@the-cluster'';
}
