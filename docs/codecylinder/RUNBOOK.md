# codecylinder: building it and moving 1Password Connect onto it

codecylinder replaces VM 104 "ubuntu-test" (10.0.1.139), a hand-built Ubuntu
VM that ran 1Password Connect in Docker Compose behind nginx + certbot, and
was the tailnet's subnet router. It was configured by
[ansible-tailscale-op-connect-server](https://github.com/JamesAtIntegratnIO/ansible-tailscale-op-connect-server),
run from James's WSL checkout on GameRig.

Why: on 2026-12-16 certbot renewed the cert but cron's
`docker-compose exec nginx nginx -s reload` failed without a TTY, nginx kept
serving the old cert until it expired, and every ExternalSecret on the-cluster
and vcluster-media failed (24 Argo apps Degraded).

Everything the cluster reads from 1Password goes through this box, so build
it beside the old VM, check it, then move the address. Steps 1 to 5 change
nothing live.

## What actually happened (2026-12-19)

- CT 105 created from the tarball and started beside VM 104 at 10.0.1.140.
- VM 104's guest agent had stopped answering after an Ansible run, so step 4
  ran from James's WSL on GameRig instead of holocron: credentials copied
  `ssh boboysdadda@10.0.1.139 cat … | ssh root@10.0.1.140 install …`, the
  Cloudflare token from `op.exe document get`. GameRig's key was added by hand
  to /root/.ssh/authorized_keys on the container (not in Nix).
- Tailscale was logged in with an interactive login link, not an auth key;
  the four routes were approved and codecylinder became primary for all of
  them while ubuntu-test was still up.
- Cutover: `qm set 104 --onboot 0; qm shutdown 104`, then
  `ip addr add 10.0.1.139/9 dev eth0` on the container, then this commit made
  it declarative. ESO recovered on a force-sync: 59 + 6 ExternalSecrets and
  both PushSecrets synced, 79 Argo apps Healthy.

## 0. Secrets in 1Password

The old host's `secrets.env` (TAILSCALE_KEY, CLOUDFLARE_API_TOKEN) lives in
the **Private** vault as the document `op-connect-server secrets.env`. Not
in `homelab`: that vault is the one Connect serves, so every Connect token
could read it.

The Connect server credentials are the file VM 104 already uses,
`/home/boboysdadda/1password-credentials.json`. Reusing it keeps the
cluster's Connect token (`eso-onepassword-token`) valid; a new Connect
server would need a new token in Terraform.

## 1. Merge to main

Hosts deploy from main, never a branch.

## 2. Build the LXC tarball (on pitdroid, x86_64)

```bash
cd ~/Projects/nix_dots_2
out=$(nix build --eval-store auto --store ssh-ng://root@10.0.1.31 \
  .#nixosConfigurations.codecylinder.config.system.build.tarball \
  --no-link --print-out-paths)
ssh root@10.0.1.31 "cat $out/tarball/*.tar.xz" | \
  ssh root@192.168.0.10 'cat > /var/lib/vz/template/cache/codecylinder.tar.xz'
```

## 3. Create the container (CT 105)

Check 10.0.1.140 is free first (`ping`, UniFi client list).

```bash
ssh root@192.168.0.10
pct create 105 local:vztmpl/codecylinder.tar.xz --hostname codecylinder \
  --ostype nixos --unprivileged 1 --features nesting=1,keyctl=1 \
  --cores 2 --memory 1024 --swap 512 --rootfs local-zfs:8 \
  --net0 name=eth0,bridge=vmbr0,firewall=1,tag=25,ip=manual \
  --onboot 1 --cmode console
# Tailscale needs /dev/net/tun
cat >> /etc/pve/lxc/105.conf <<'EOF'
lxc.cgroup2.devices.allow: c 10:200 rwm
lxc.mount.entry: /dev/net/tun dev/net/tun none bind,create=file
EOF
```

## 4. Put the secrets on it, then start it

From holocron (the Private vault is readable there). Nothing is printed.

```bash
ssh root@192.168.0.10 'pct start 105'
# Connect credentials: straight from the old VM to the new container
ssh root@192.168.0.10 'qm guest exec 104 -- cat /home/boboysdadda/1password-credentials.json | jq -r ".\"out-data\"" > /tmp/c.json \
  && pct push 105 /tmp/c.json /var/lib/op-connect/1password-credentials.json --user 999 --group 999 --perms 0400 && shred -u /tmp/c.json'
# Cloudflare + Tailscale from the secrets.env document
op document get "op-connect-server secrets.env" --vault Private | \
  awk -F= '/CLOUDFLARE_API_TOKEN/{sub(/^export /,"");print "CLOUDFLARE_DNS_API_TOKEN="$2}' | \
  ssh root@10.0.1.140 'umask 077; cat > /var/lib/secrets/cloudflare.env'
op document get "op-connect-server secrets.env" --vault Private | \
  awk -F= '/TAILSCALE_KEY/{print $2}' | tr -d '"' | \
  ssh root@10.0.1.140 'umask 077; cat > /var/lib/secrets/tailscale-authkey'
ssh root@10.0.1.140 'systemctl restart acme-connect.integratn.tech podman-op-connect-api podman-op-connect-sync tailscaled-autoconnect'
```

If the Tailscale key in secrets.env has expired, make a new one-off key in
the admin console. Approve the four advertised routes for codecylinder
(ubuntu-test keeps advertising them too, which Tailscale treats as HA
failover, so there is no gap).

## 5. Check it beside the old one

```bash
ssh root@10.0.1.140 'systemctl --failed; podman ps; tailscale status --self'
curl -s --resolve connect.integratn.tech:443:10.0.1.140 https://connect.integratn.tech/health
echo | openssl s_client -connect 10.0.1.140:443 -servername connect.integratn.tech 2>/dev/null | openssl x509 -noout -enddate
```

`/health` must answer with a valid cert before going on.

## 6. Cutover (James's go-ahead; ~1 min of ESO errors)

1. Stop the old stack and free the address:
   `ssh root@192.168.0.10 'qm shutdown 104'` (keep it, onboot 0, for rollback).
2. Add `"10.0.1.139"` to `addresses` in `hosts/codecylinder/default.nix`,
   commit to main, deploy:
   `nix run nixpkgs#nixos-rebuild -- switch --flake .#codecylinder --target-host root@10.0.1.140 --build-host root@10.0.1.31`
3. Force ESO to retry and check:
   ```bash
   kubectl --context admin@the-cluster annotate clustersecretstore onepassword-store force-sync=$(date +%s) --overwrite
   kubectl --context admin@the-cluster get clustersecretstore onepassword-store
   ```
4. Subnet routes: in the Tailscale console, check codecylinder is the
   primary router for each route once ubuntu-test is offline.

Rollback: remove 10.0.1.139 from the list and deploy, `qm start 104`.

## 7. Retire the old host

After a week: remove ubuntu-test from the tailnet and its stale route
approvals, `qm destroy 104`, archive the Ansible repo, and rotate the
Cloudflare token (it sat in plain text in VM 104's crontab).
