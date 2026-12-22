{ pkgs, lib, username, ... }:
let
  runnerUser = "ghrunner";
  runnerHome = "/Users/${runnerUser}";

  # A job's checkout and its temporary files, per instance. The `.noindex`
  # suffix is what keeps Spotlight out of them: an `npm ci` writes tens of
  # thousands of files a run, and indexing that churn grew fseventsd to 45 GB
  # on 2026-12-15. A `.metadata_never_index` file does not do this on current
  # macOS: tested that day, a folder holding one was still indexed while a
  # `.noindex` folder beside it was not. The suffix is on the directory itself,
  # so it survives the wipe before every job, which the file would not.
  workDir = "_work.noindex";
  tmpDir = "_tmp.noindex";

  # The instance's tool cache (RUNNER_TOOL_CACHE), beside the work dir rather
  # than in it. Its default is ${workDir}/_tool, which the wrapper empties
  # before every job, so every job that ran actions/setup-node fetched Node's
  # 53 MB tarball from GitHub's release-asset CDN again. Since about 2026-12-19
  # roughly one connection in six to that CDN from the house trickles at
  # ~15 KB/s (reproduced from here and from pitdroid; nodejs.org stays fast),
  # and setup-node has no speed floor, so the step sat for up to 25 minutes
  # and the v0.2.0 Version run stalled twice on 2026-12-22. Kept, an instance
  # fetches each version once. One per instance, so two jobs never extract into
  # the same directory at once. It holds one Node per major the workflows ask
  # for (`node-version: '24'` resolves to the cached 24.x without asking the
  # network) and one Go per go.mod pin, ~200 MB and ~250 MB. `.noindex` for
  # the same reason as the work dir: an extraction is ~16k files.
  toolDir = "_tool.noindex";

  # Each registered runner instance, as a directory under
  # ${runnerHome}/actions-runner. A runner's scope is fixed when it is
  # registered and no workflow can widen it. The specmarshal instances are
  # registered to the IntegratnIO organization, so they take jobs from every
  # IntegratnIO repository (the core, specmarshal-registry, specmarshal-pro);
  # runwright is a personal-account repository and keeps an instance of its
  # own. Registration itself stays manual, because it mints a credential; this
  # only supervises what exists (scripts/register-runner.sh).
  #
  # specmarshal has four, because an instance takes one job at a time and its
  # image matrix fans out to five arm64 builds. On one instance those queue
  # behind each other and the run takes longer in wall clock than it did on
  # hosted runners, even though it now costs nothing.
  instances = [
    "runwright"
    "specmarshal"
    "specmarshal-2"
    "specmarshal-3"
    "specmarshal-4"
  ];

  # Where each instance registers: runwright to its personal-account
  # repository, the rest to the IntegratnIO organization.
  scopeOf = instance: if instance == "runwright" then "JamesAtIntegratnIO/runwright" else "IntegratnIO";

  # Ephemeral instances, as on pitdroid (modules/nixos/github-runner.nix): one
  # job, then the runner de-registers and exits, launchd's KeepAlive starts it
  # again, and the wrapper below wipes the work dir, the docker config and the
  # instance's own TMPDIR before registering afresh. The same GitHub App serves
  # both hosts; its key must be readable by ${runnerUser} here (0600, owned by
  # it), because the wrapper runs as that account. While runnerApp is null the
  # instances run runsvc.sh with their one-time registration, as before.
  # integratn-runners, a public App owned by JamesAtIntegratnIO and installed
  # on IntegratnIO and on JamesAtIntegratnIO (2026-12-08). Set this to null to
  # go back to one-time registrations from a token.
  runnerApp = {
    id = 6110468; # the App's numeric App ID, not its client ID
    privateKeyFile = "${runnerHome}/.github-app/private-key.pem";
  };

  # ephemeralRunner registers one instance for one job and runs it. It mints a
  # JWT from the App's key, trades it for an installation token on the scope's
  # account, asks for a registration token, configures with --ephemeral and
  # --replace (which takes the name over from the old registration), and execs
  # run.sh. Any failure exits non-zero, and launchd tries again after its
  # throttle interval.
  # The labels an instance registers with. Only `specmarshal` carries `gate`,
  # so a repository's GATE_RUNNER that names `gate` runs one gate at a time on
  # this Mac, beside the service; the other instances keep the image legs and
  # the light jobs. An ephemeral runner re-registers for every job, so a label
  # added through the API would be gone after one job: it has to be here.
  labelsFor = instance: if instance == "specmarshal" then "nix,gate" else "nix";

  # How many cores a Specmarshal gate on this Mac sizes its test workers to
  # (gate-budget.ts reads SPECMARSHAL_GATE_CPUS). Without it the gate takes
  # every core Node reports, all 16, while the specs in colima's 12-CPU VM
  # want the same cores: on 2026-12-21 the two together held 14-15 of 16
  # cores busy for six hours, load peaked at 114, and four core gates were cut
  # at 45 minutes. pitdroid's gate runners get 4 each (modules/nixos); this
  # host gets 6 because it runs one gate at a time. Every specmarshal instance
  # carries it, so a gate that lands on an unlabelled instance is capped too.
  gateCpus = 6;

  ephemeralRunner = instance:
    let
      dir = "${runnerHome}/actions-runner/${instance}";
      scope = scopeOf instance;
      login = builtins.head (lib.splitString "/" scope);
      # An org's installation and registration endpoints, or a repository's.
      installationPath = if lib.hasInfix "/" scope then "repos/${scope}/installation" else "orgs/${scope}/installation";
      registrationPath = if lib.hasInfix "/" scope then "repos/${scope}/actions/runners/registration-token" else "orgs/${scope}/actions/runners/registration-token";
    in
    pkgs.writeShellScript "ephemeral-runner-${instance}" ''
      set -euo pipefail
      export PATH=${lib.makeBinPath [ pkgs.coreutils pkgs.findutils pkgs.curl pkgs.jq pkgs.openssl ]}:$PATH
      cd ${dir}

      # What the last job left: its checkout, its buildx state and logins, its
      # temporary files, and the last registration's local config, which
      # config.sh refuses to overwrite. Runner 2.33x also keeps
      # .runner_migrated and .credentials_migrated copies, and config.sh
      # counts either one as "already configured".
      # _work and _tmp are what the instances used before ${workDir} and
      # ${tmpDir}; removing them is a no-op once they are gone. ${toolDir}
      # stays: it is the tool cache jobs share across runs.
      find ${workDir} -mindepth 1 -delete 2>/dev/null || true
      rm -rf .docker ${tmpDir} _work _tmp .runner .credentials .credentials_rsaparams \
        .runner_migrated .credentials_migrated
      mkdir -p ${workDir} .docker ${tmpDir} ${toolDir}

      b64url() { openssl base64 -A | tr '+/' '-_' | tr -d '='; }
      now=$(date +%s)
      header=$(printf '{"alg":"RS256","typ":"JWT"}' | b64url)
      payload=$(printf '{"iat":%d,"exp":%d,"iss":%d}' $((now - 60)) $((now + 540)) ${toString runnerApp.id} | b64url)
      signature=$(printf '%s.%s' "$header" "$payload" | openssl dgst -sha256 -sign ${runnerApp.privateKeyFile} | b64url)
      jwt="$header.$payload.$signature"

      api() { curl -fsS -H "Accept: application/vnd.github+json" -H "X-GitHub-Api-Version: 2022-11-28" "$@"; }
      installation=$(api -H "Authorization: Bearer $jwt" https://api.github.com/${installationPath} | jq -r .id)
      access=$(api -X POST -H "Authorization: Bearer $jwt" "https://api.github.com/app/installations/$installation/access_tokens" | jq -r .token)
      registration=$(api -X POST -H "Authorization: Bearer $access" https://api.github.com/${registrationPath} | jq -r .token)

      ./config.sh --unattended --ephemeral --replace \
        --url https://github.com/${scope} \
        --token "$registration" \
        --name holocron-${instance} \
        --labels ${labelsFor instance} \
        --work ${workDir}
      exec ./run.sh
    '';

  # colima publishes the docker socket into the owning user's home as 0600 and
  # recreates it on every start, so it cannot simply be chmod'd once. socat
  # relays it instead: root can open colima's socket, and the copy it publishes
  # is owned by the runner account alone.
  colimaSocket = "/Users/${username}/.colima/default/docker.sock";
  runnerSocket = "/var/run/docker-${runnerUser}.sock";

  # What a job on this runner gets on PATH. /run/current-system/sw/bin carries
  # the docker CLI — nixpkgs' docker on darwin is client-only, which is what
  # colima's daemon is for — and the nix profile carries nix itself, which a
  # project whose gate runs in a dev shell needs.
  runnerPath = lib.concatStringsSep ":" [
    "/usr/local/bin"
    "/usr/bin"
    "/bin"
    "/usr/sbin"
    "/sbin"
    "/run/current-system/sw/bin"
    "/nix/var/nix/profiles/default/bin"
    "/opt/homebrew/bin"
    "${runnerHome}/.local/bin"
    "${runnerHome}/go/bin"
  ];

  # nix-darwin names a plist after its Label, so these adopt the
  # /Library/LaunchDaemons files the instances were first installed with by
  # hand rather than running a second copy of each alongside them.
  runnerDaemon = instance:
    let dir = "${runnerHome}/actions-runner/${instance}";
    in {
      name = instance;
      value.serviceConfig = {
        Label = "io.integratn.${runnerUser}.${instance}";
        UserName = runnerUser;
        WorkingDirectory = dir;
        ProgramArguments =
          if runnerApp == null then [ "${dir}/bin/runsvc.sh" ]
          # The wrapper lives in the store, so wait for the Nix volume first, as
          # nix-darwin's `command` does (see docker-runner-socket below).
          else [ "/bin/sh" "-c" "/bin/wait4path /nix/store && exec ${ephemeralRunner instance}" ];
        KeepAlive = true;
        RunAtLoad = true;
        SessionCreate = true;
        ProcessType = "Standard";
        StandardOutPath = "${dir}/_diag/daemon.out.log";
        StandardErrorPath = "${dir}/_diag/daemon.err.log";
        EnvironmentVariables = {
          PATH = runnerPath;
          HOME = runnerHome;
          DOCKER_HOST = "unix://${runnerSocket}";
          # Every instance runs as the same account, so they would otherwise
          # share one ~/.docker: a single buildx state directory and a single
          # config.json holding the registry login. Concurrent jobs then create
          # and remove builders in each other's state, which surfaces as a build
          # that completes every layer and then loses its builder while loading
          # the image. One config directory per instance keeps them apart.
          DOCKER_CONFIG = "${dir}/.docker";
          # A stalled transfer from github.com gives up after 30 s below 1 KB/s, so
          # actions/checkout's own retries (and Specmarshal's next attempt) take
          # over. Since 2026-12-18 github.com's front end has been stalling some
          # connections from the house (TCP connects, TLS or the transfer never
          # finishes, while api/codeload/objects stay clean); without a speed
          # floor git waits for the OS timeout and the job fails ("Recv failure:
          # Operation timed out", "SSL connection timeout"). Set through
          # GIT_CONFIG_* so it reaches every git a job runs without a gitconfig.
          GIT_CONFIG_COUNT = "2";
          GIT_CONFIG_KEY_0 = "http.lowSpeedLimit";
          GIT_CONFIG_VALUE_0 = "1000";
          GIT_CONFIG_KEY_1 = "http.lowSpeedTime";
          GIT_CONFIG_VALUE_1 = "30";
        }
        # The instance's own temporary directory, emptied before every job,
        # rather than the account's /var/folders one all instances share.
        // lib.optionalAttrs (runnerApp != null) {
          TMPDIR = "${dir}/${tmpDir}";
          RUNNER_TOOL_CACHE = "${dir}/${toolDir}";
          AGENT_TOOLSDIRECTORY = "${dir}/${toolDir}";
        }
        // lib.optionalAttrs (instance != "runwright") { SPECMARSHAL_GATE_CPUS = toString gateCpus; };
      };
    };
  # github_runner_up (the instance's daemon is running) and github_runner_busy
  # (it has a job: a Runner.Worker under its directory is alive), every
  # minute, into host-metrics.nix's textfile directory. The cluster alerts on
  # an instance that is down and the landing page shows both. Written to a
  # temporary name and moved, so node_exporter never reads half a file.
  runnerMetrics = pkgs.writeShellScript "runner-metrics" ''
    set -u
    dir=/var/db/node-exporter-textfile
    mkdir -p "$dir"
    tmp=$(/usr/bin/mktemp "$dir/.github_runners.XXXXXX")
    {
      echo '# HELP github_runner_up Whether the runner instance is running.'
      echo '# TYPE github_runner_up gauge'
      for i in ${lib.escapeShellArgs instances}; do
        if /bin/launchctl print "system/io.integratn.${runnerUser}.$i" 2>/dev/null | /usr/bin/grep -q 'state = running'; then up=1; else up=0; fi
        echo "github_runner_up{runner=\"$i\"} $up"
      done
      echo '# HELP github_runner_busy Whether the runner instance is running a job.'
      echo '# TYPE github_runner_busy gauge'
      for i in ${lib.escapeShellArgs instances}; do
        if /usr/bin/pgrep -f "${runnerHome}/actions-runner/$i/bin/Runner.Worker" >/dev/null; then busy=1; else busy=0; fi
        echo "github_runner_busy{runner=\"$i\"} $busy"
      done
    } > "$tmp"
    /bin/chmod 0644 "$tmp"
    /bin/mv "$tmp" "$dir/github_runners.prom"
  '';
in
{
  # The account the runners run as: no shell and no password, because nothing
  # ever logs into it. It predates this module, so uid and gid restate what it
  # was created with rather than choosing anything.
  users.knownUsers = [ runnerUser ];
  users.users.${runnerUser} = {
    uid = 502;
    gid = 20;
    home = runnerHome;
    shell = "/usr/bin/false";
    ignoreShellProgramCheck = true;
    isHidden = true;
    description = "GitHub Actions self-hosted runner";
  };

  launchd.daemons = {
    # unlink-early clears a socket left behind by an unclean stop. KeepAlive
    # covers the ordering: this starts before colima's user agent has a socket
    # to connect to, and simply retries until it does.
    #
    # It is a `command`, not ProgramArguments, so nix-darwin wraps it in
    # `/bin/wait4path /nix/store`. At boot launchd starts system daemons before
    # the Nix volume is mounted; given socat's store path directly it logged
    # "Missing executable detected", marked the job inactive (exit 78,
    # EX_CONFIG) and never retried it — KeepAlive does not cover a job launchd
    # thinks has no program. The runners then had no docker socket until someone
    # booted the job out and back in. The runner daemons below need no such
    # guard: their program lives in the runner's home, not the store.
    #
    # -t 3600: by default socat closes a connection 0.5 s after either side
    # half-closes it. A non-interactive `docker run` half-closes its attach
    # stream at once (it has no stdin to send), so socat cut every such
    # connection at 0.5 s and anything the container printed later was lost,
    # while the exit code, fetched separately, still said 0. `docker run IMG
    # claude --version` came back empty on 2026-12-08. The daemon closes its
    # side when the container exits, so the long timeout holds nothing open.
    docker-runner-socket = {
      command = lib.escapeShellArgs [
        "${pkgs.socat}/bin/socat"
        "-t"
        "3600"
        "UNIX-LISTEN:${runnerSocket},fork,unlink-early,user=${runnerUser},group=staff,mode=0600"
        "UNIX-CONNECT:${colimaSocket}"
      ];
      serviceConfig = {
        Label = "io.integratn.${runnerUser}.docker-socket";
        KeepAlive = true;
        RunAtLoad = true;
        ProcessType = "Background";
        StandardOutPath = "/var/log/docker-${runnerUser}-socket.log";
        StandardErrorPath = "/var/log/docker-${runnerUser}-socket.err";
      };
    };

    runner-metrics = {
      command = "${runnerMetrics}";
      serviceConfig = {
        Label = "io.integratn.${runnerUser}.metrics";
        StartInterval = 60;
        RunAtLoad = true;
        ProcessType = "Background";
        StandardErrorPath = "/var/log/${runnerUser}-metrics.err";
      };
    };
  } // builtins.listToAttrs (map runnerDaemon instances);
}
