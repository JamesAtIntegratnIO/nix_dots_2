# Specmarshal on holocron: the host deployment (as of 2026-12-12)

This records how Specmarshal ran on holocron until it was stopped on
2026-12-12 03:15Z to move into colima's k3s. If the k3s install fails, the
"Put it back" section returns to exactly this setup. No secret values are in
this file: only where they live.

## What ran

| | |
|---|---|
| Version | `specmarshal v0.2.0-rc.32-2-gc81301d-internal-core.c5e8d7304f99` |
| Built from | `~/Projects/integratnio/specmarshal-pro` at `c81301d6f7dee27c297f64ae4f120f35d018c15e` (main, clean), submodule `core` at `c5e8d7304f994358b45477297c16fdbffdf7f8da`, with `make install` (PREFIX `~/.local`) |
| Installed bundle | `~/.local/lib/specmarshal` (69 MB: `dist/main.js`, `node_modules`, `practices`, `branding`) |
| Launcher | `~/.local/bin/specmarshal`, a shell stub that execs Node 24+ on `~/.local/lib/specmarshal/dist/main.js` |
| Node | v24.22.3 (`/etc/profiles/per-user/jdreier/bin/node`) |
| Process | `node ~/.local/lib/specmarshal/dist/main.js serve --web 8080`, cwd `$HOME`, parent pid 1 (nohup, detached) |
| Started by | `~/.local/bin/specmarshal-service start` (copy: [`scripts/specmarshal/specmarshal-service`](../../scripts/specmarshal/specmarshal-service)). There is no launchd plist, so nothing restarts it after a reboot or a `make install` |
| Surface | http://127.0.0.1:8080/ (loopback only), health at `/healthz`. There is no sign-in: the operator capability URL is printed in the log |
| Log | `~/Library/Logs/specmarshal/serve.log` (appended), pid in `~/.specmarshal/serve.pid`, `~/.specmarshal/service.json` = `{url, pid}` |
| Last pid | 17569, started 2026-12-11 07:04 MST, stopped by a single SIGINT (wind-down) with no runs in flight |

### Environment the process had (names only)

`specmarshal-service` sets `CLAUDE_CODE_OAUTH_TOKEN` (read from
`~/.specmarshal/CLAUDE_CODE_OAUTH_TOKEN`) and `KUBECONFIG=~/.specmarshal/kubeconfig-colima`,
and unsets `ANTHROPIC_API_KEY`. The shell supplied
`NODE_OPTIONS=--max-old-space-size=8192`. Set it explicitly when restarting from a
shell that lacks it. It had no `DOCKER_CONFIG`, `GITHUB_TOKEN` or other
`SPECMARSHAL_*` variables.

`~/.bashrc` carries the installer's PATH block:

```sh
# >>> specmarshal-orchestrator >>>
case ":$PATH:" in
  *":/Users/jdreier/.local/bin:"*) ;;
  *) export PATH="/Users/jdreier/.local/bin:$PATH" ;;
esac
# <<< specmarshal-orchestrator <<<
```

`~/.zshrc` line 44 exports a *different* `CLAUDE_CODE_OAUTH_TOKEN`. The service
does not use it, because the service script overrides it from the file.

### The home: `~/.specmarshal`

| Path | What |
|---|---|
| `settings.json` | machine settings (below) |
| `license` | the license (JSON with `key`, `machine`, `answer`, `attempt`), mode 600. The store mirrors it as record `pro/license/file` |
| `machine` | the machine id (`3ee2…`) that holds a license slot |
| `capability` | the operator capability, mode 600 |
| `github-app.json` | `appId` 4924067 (slug `specmarshal`), `installationId` 161223526 |
| `github-app-key.pem` | the App's RSA private key (PKCS#1), mode 600 |
| `sign-in-client-id`, `sign-in-client-secret` | the same App's OAuth client, copied from the homelab 2026-12-12 for the k3s move (the host service did not use them) |
| `CLAUDE_CODE_OAUTH_TOKEN` | a bare token, mode 600 |
| `kubeconfig-colima` | kubeconfig for colima's k3s, context `colima` |
| `projects/*.yaml` | five Project resources: specmarshal, specmarshal-pro, specmarshal-registry, testing-backend, testing-frontend |
| `measurements.db` | the store, about 1.6 GB, SQLite in WAL mode. Older copies: `measurements-backup-20261209.db` and `*.before-*` |
| `runs/` (23 GB), `clones/` (434 MB), `setups/`, `practices/`, `engagement-clones/` | run artifacts, managed clones and their setups |

`settings.json` as it ran:

```json
{
  "implementModel": "opus",
  "implementEffort": "high",
  "reviewModel": "opus",
  "reviewEffort": "medium",
  "answerModel": "auto",
  "attemptCap": 3,
  "iterationBudget": 300,
  "spendCeiling": "off",
  "width": 5,
  "sandbox": "on",
  "baseUrl": "",
  "launcher": "kubernetes",
  "kubernetesNamespace": "specmarshal-agents",
  "kubernetesPullSecret": "sandbox-pull",
  "kubernetesEphemeralStorageLimit": "20Gi",
  "agent": "claude",
  "provider": "anthropic",
  "notify": "osascript desktop notification (Specmarshal: <spec> / <ending>: <reason>)",
  "silenceTimeout": "20m",
  "iterationTimeout": "3h",
  "repairContext": "cold",
  "artifacts": "",
  "collisionIgnore": "docs/**"
}
```

The `notify` value is abbreviated here. The exact file is in the snapshot
`~/.specmarshal/settings.json.host-20261212`.

### What it depends on in colima

Each iteration ran as a Job in colima's k3s, not in Docker directly.

- colima 0.10.3, profile `default`: 12 CPU, 32 GiB, 200 GiB disk, vz with
  virtiofs, docker runtime. Kubernetes is enabled at `v1.35.0+k3s1`, and
  `k3sArgs` in `~/.colima/default/colima.yaml` moves the kubelet root dir to
  `/var/lib/rancher/kubelet` on the data disk, which gives about 200 GB
  allocatable ephemeral storage.
- Namespace `specmarshal-agents`:
  - `secret/sandbox-pull` (dockerconfigjson for `registry.integratn.io`, user
    `license`, password = the license key)
  - `networkpolicy/specmarshal-iteration-egress` (written by Specmarshal
    itself: DNS to kube-dns/node-local-dns/192.168.0.1, and any public address
    with every private range excluded)
  - `serviceaccount/default`
- Default StorageClass: `local-path`.
- `specmarshal-service start` waits for node `colima` to be Ready and refuses
  to start without the namespace and `sandbox-pull`.

## Snapshots taken on 2026-12-12 (for rollback without rebuilding)

| Snapshot | Of |
|---|---|
| `~/.local/lib/specmarshal.host-rc32-20261212` | the installed bundle (checked identical with `diff -rq`) |
| `~/.local/bin/specmarshal.host-rc32-20261212` | the launcher stub |
| `~/.local/bin/specmarshal-service.host-20261212` | the service script |
| `~/.specmarshal/settings.json.host-20261212` | settings |

The store (`measurements.db`) was not copied. It stays in place, and the k3s
install keeps its own home on a PVC, so it does not touch this one.

## Put it back

All kubectl and helm commands name the colima context. The default context on
holocron is a GKE production cluster, so never let a command fall back to it.

1. **Stop the k3s orchestrator**, if it is running, so that two orchestrators
   don't claim the same specs:

   ```sh
   export KUBECONFIG=~/.kube/config:~/.specmarshal/kubeconfig-colima
   nix shell nixpkgs#kubernetes-helm -c helm uninstall specmarshal --kube-context colima -n specmarshal
   kubectl --context colima -n specmarshal get pods,jobs   # wait until empty
   ```

   To keep its home for a second try, run
   `kubectl --context colima -n specmarshal scale deploy/specmarshal --replicas=0`
   instead of uninstalling. Leave namespace `specmarshal-agents` alone, because
   the host service uses it.

2. **Check the bundle is the recorded one**:

   ```sh
   specmarshal --version
   # want: specmarshal v0.2.0-rc.32-2-gc81301d-internal-core.c5e8d7304f99
   ```

   If it differs, for example because a `make install` replaced it, restore the
   snapshot:

   ```sh
   mv ~/.local/lib/specmarshal ~/.local/lib/specmarshal.replaced-$(date +%Y%m%d%H%M)
   cp -a ~/.local/lib/specmarshal.host-rc32-20261212 ~/.local/lib/specmarshal
   cp -p ~/.local/bin/specmarshal.host-rc32-20261212 ~/.local/bin/specmarshal
   ```

   Also restore `settings.json` and the service script from their snapshots
   if they were changed.

3. **Check colima** is up and has what the service needs:

   ```sh
   colima status
   kubectl --kubeconfig ~/.specmarshal/kubeconfig-colima --context colima -n specmarshal-agents get secret sandbox-pull
   ```

   If `sandbox-pull` is gone, recreate it from the license with
   `scripts/specmarshal/specmarshal-k8s-bootstrap --context colima -n specmarshal-agents --apply`
   and copy its `specmarshal-registry` Secret to the name `sandbox-pull`, or
   run `kubectl create secret docker-registry sandbox-pull --docker-server=registry.integratn.io --docker-username=license --docker-password="$(jq -r .key ~/.specmarshal/license)"`.
   The second form puts the key on the command line briefly.

4. **Start it**:

   ```sh
   NODE_OPTIONS=--max-old-space-size=8192 ~/.local/bin/specmarshal-service start
   curl -s -o /dev/null -w '%{http_code}\n' http://127.0.0.1:8080/healthz   # want 200
   ~/.local/bin/specmarshal-service status
   ```

5. **Verify**: `specmarshal --version` prints the recorded string,
   `specmarshal license status` answers VALID, `specmarshal projects` lists
   five projects, and the log shows the poll picking up ready specs. The
   capability URL to open the surface is in
   `~/Library/Logs/specmarshal/serve.log`. Don't paste it anywhere.
