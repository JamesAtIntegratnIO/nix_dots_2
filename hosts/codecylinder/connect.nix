# 1Password Connect behind nginx, with a Let's Encrypt cert from DNS-01.
#
# Connect ships only as container images, so connect-api and connect-sync run
# under Podman (the LXC needs nesting=1,keyctl=1). Both use host networking:
# api on 8080, sync on 8081, neither opened in the firewall; nginx on 443 is
# the only way in. Versions are pinned, unlike the old `:latest` Compose file,
# so an upgrade is a commit here.
#
# Out-of-store files (put there by docs/codecylinder/RUNBOOK.md):
#   /var/lib/op-connect/1password-credentials.json
#     The Connect server's credentials, the same file VM 104 uses, so the
#     cluster's existing Connect token (eso-onepassword-token) keeps working.
#     Owned by uid 999 (the images' opuser), mode 0400.
#   /var/lib/secrets/cloudflare.env
#     CLOUDFLARE_DNS_API_TOKEN=<token with Zone.DNS edit on integratn.tech>
{ config, ... }:

let
  domain = "connect.integratn.tech";
  version = "1.8.4";
  stateDir = "/var/lib/op-connect";
  # The images run as opuser, uid/gid 999.
  opUid = "999";

  common = {
    extraOptions = [ "--network=host" ];
    user = "${opUid}:${opUid}";
    volumes = [
      "${stateDir}/1password-credentials.json:/home/opuser/.op/1password-credentials.json:ro"
      "${stateDir}/data:/home/opuser/.op/data"
    ];
  };
in
{
  virtualisation.podman.enable = true;
  virtualisation.oci-containers = {
    backend = "podman";
    containers = {
      op-connect-api = common // {
        image = "docker.io/1password/connect-api:${version}";
        environment.OP_HTTP_PORT = "8080";
      };
      op-connect-sync = common // {
        image = "docker.io/1password/connect-sync:${version}";
        environment.OP_HTTP_PORT = "8081";
      };
    };
  };

  systemd.tmpfiles.rules = [
    "d ${stateDir} 0750 ${opUid} ${opUid} -"
    "d ${stateDir}/data 0700 ${opUid} ${opUid} -"
    "d /var/lib/secrets 0700 root root -"
  ];

  # NixOS's ACME runs lego on a timer and reloads nginx after each renewal:
  # the step the old cron missed.
  security.acme = {
    acceptTerms = true;
    defaults.email = "admin@integratn.tech";
    certs.${domain} = {
      dnsProvider = "cloudflare";
      environmentFile = "/var/lib/secrets/cloudflare.env";
      group = config.services.nginx.group;
    };
  };

  services.nginx = {
    enable = true;
    recommendedProxySettings = true;
    recommendedTlsSettings = true;
    virtualHosts.${domain} = {
      useACMEHost = domain;
      forceSSL = true;
      locations."/".proxyPass = "http://127.0.0.1:8080";
    };
  };

  networking.firewall.allowedTCPPorts = [
    80
    443
  ];
}
