{
  config,
  pkgs,
  lib,
  ...
}:
let
  # What differs between the hosts that import this module. The defaults are
  # pitdroid's, so pitdroid sets nothing; see the options at the bottom.
  cfg = config.integratn.githubRunners;

  runnerUser = "ghrunner";

  # Scope is fixed at registration and one instance takes one job at a time.
  # The specmarshal instances are registered to the IntegratnIO organization
  # rather than to one repository, so the org's default runner group hands them
  # jobs from every IntegratnIO repository — the core, specmarshal-registry and
  # specmarshal-pro — without an instance per repository. They keep their names
  # so their state directories stay put. runwright is a personal-account
  # repository and cannot be served by an org runner, so it keeps its own.
  #
  # specmarshal has five, by number so the ones that stay keep their names,
  # their state directories and their registrations. There were eight, one per
  # vCPU when the VM had eight, so a pull request's five amd64 image builds ran
  # as one wave. That stopped working once the verification gates moved here:
  # a gate beside a wave of builds ran eighteen minutes instead of eight and
  # timed its slowest tests out (2026-10-07, with twelve vCPU and 32G). Five
  # instances cap what runs at once: at worst both gate instances and three
  # builds, and the rest of a wave queues behind them.
  specmarshalInstanceNumbers = cfg.specmarshalInstanceNumbers;

  # The verification gates of the core, pro and the registry run here rather
  # than on the Mac, which also runs the service and its sandboxes and timed
  # the gates' tests out under that load. A gate fills the machine by itself,
  # so only these instances carry the `gate` label the gate jobs ask for, and
  # GitHub queues a third gate behind them rather than starting it beside them
  # (a workflow concurrency group cannot do this: it cancels what is waiting).
  # They still take any other Linux job when no gate is waiting.
  gateInstances = builtins.attrNames gateCpus;

  # Even two gates alone overran the twelve vCPU: each starts a test worker per
  # core it sees, and an image build beside them made it several processes per
  # core. On 2026-10-20 core main went red twice that way with every assertion
  # passing (IntegratnIO/specmarshal#817). So each gate gets four cores of its
  # own and everything else shares the last four, with no overlap: a gate alone
  # runs on four cores rather than twelve, slower but never starved. Node sizes
  # its workers to the set through os.availableParallelism(), and the gate also
  # reads SPECMARSHAL_GATE_CPUS and prints it in its log.
  gateCpus = cfg.gateCpus;
  gateCpuCount = cfg.gateCpuCount;
  # The image jobs, runwright, dockerd and every container. Builds run in
  # buildkit containers and the gates' tests start containers of their own;
  # docker puts those in scopes of their own beside docker.service, not in it
  # or in the runner that asked for them, so they get a slice (dockerSlice).
  sharedCpus = cfg.sharedCpus;
  dockerSlice = "docker-containers";

  instances =
    lib.optionalAttrs cfg.runwright {
      runwright = "JamesAtIntegratnIO/runwright";
    }
    // builtins.listToAttrs (
      map (n: {
        name = if n == 1 then "specmarshal" else "specmarshal-${toString n}";
        value = "IntegratnIO";
      }) specmarshalInstanceNumbers
    );

  # The registration token each instance consumes on first start. It expires
  # within the hour, but the module only needs it once: the credential it mints
  # lives in the instance's state directory afterwards. scripts/register-runner-nixos.sh
  # writes these.
  tokenDir = "/var/lib/github-runner-tokens";

  # Ephemeral runners: an instance takes one job, de-registers, and its service
  # stops and starts again. On every start the module wipes the state
  # directory and the work dir, and systemd drops the service's PrivateTmp, so
  # nothing one job wrote is there for the next (on 2026-12-07 weeks of jobs'
  # leavings filled the root filesystem's inodes and failed every build).
  #
  # A one-time registration token cannot re-register an instance after every
  # job, so ephemeral instances authenticate as a GitHub App instead: the
  # module mints an installation token from the App's private key on each
  # start and fetches a fresh registration token with it. While runnerApp is
  # null the instances stay as they were, registered once from tokenDir.
  #
  # To turn it on: create a GitHub App with Organization permission
  # "Self-hosted runners: read and write" (for runwright, which is a personal
  # repository, Repository permission "Administration: read and write"),
  # install it on IntegratnIO and on JamesAtIntegratnIO (runwright only), put
  # its private key at privateKeyFile (root-owned, 0600; the original in
  # 1Password), and set id below.
  # integratn-runners, a public App owned by JamesAtIntegratnIO and installed
  # on IntegratnIO and on JamesAtIntegratnIO (2026-12-08). Set this to null to
  # go back to one-time registrations from a token.
  runnerApp = {
    id = 6110468; # the App's numeric App ID, not its client ID
    privateKeyFile = "/var/lib/github-runner-app/private-key.pem";
  };

  # What a job downloads every time is worth keeping across jobs once the work
  # dir (which is also HOME) is wiped after each one: Playwright's Chromium for
  # the gates' stories and npm's tarball cache. Kept per instance, outside the
  # work dir, and bounded by what those tools keep, not by job count.
  cacheRoot = "/var/cache/github-runner";

  # Where each instance checks out and builds. The module's default is its
  # RuntimeDirectory under /run, a tmpfs capped at a quarter of RAM (5.9G here)
  # and shared by every instance; eight checkouts with their node_modules filled
  # it and jobs died with "No space left on device". This puts them on the disk.
  # HOME is the work dir too, so toolchain caches land here as well. Changing it
  # re-registers every instance: run scripts/register-runner-nixos.sh after.
  workRoot = "/var/lib/github-runner-work";

  # Each runner service has PrivateTmp, so a job's /tmp is a directory of its
  # own under the host's /tmp that lasts as long as the service does, and the
  # services run for weeks. `nix develop -c` leaves a nix-shell.XXXXXX there on
  # every job, with whatever the gate wrote under TMPDIR, and the tests leave
  # their own. The same leak filled the Mac's disk on 2026-10-07 (the darwin
  # tmp-sweep module); here it is slower only because a rebuild that restarts
  # the runners empties it.
  #
  # The gate instances are the exception since 2026-12-11: their /tmp is a
  # tmpfs of their own (see TemporaryFileSystem below), so they leave nothing
  # here and the sweep covers the other instances.
  #
  # No job lasts longer than 90 minutes, so anything at the top of a runner's
  # /tmp that has sat for two hours belongs to a job that is over. It was six
  # hours until 2026-12-07: a core gate leaves ~110k inodes (~1G) in its
  # nix-shell.XXXXXX, and six hours of gates on the two gate runners filled the
  # root filesystem's inodes (95%) before the sweep reached them, failing builds
  # with "No space left on device" while df -h still showed 20G free.
  tmpSweep = pkgs.writeShellScript "runner-tmp-sweep" ''
    set -u
    export PATH=${
      lib.makeBinPath [
        pkgs.coreutils
        pkgs.findutils
      ]
    }
    echo "=== runner tmp sweep $(date -u +%FT%TZ)"
    df -h /tmp | tail -1
    for private in /tmp/systemd-private-*-github-runner-*/tmp; do
      [ -d "$private" ] || continue
      count=$(find "$private" -mindepth 1 -maxdepth 1 -mmin +120 -print | wc -l)
      find "$private" -mindepth 1 -maxdepth 1 -mmin +120 -exec rm -rf -- {} +
      echo "$count removed from $private"
    done
    df -h /tmp | tail -1
  '';

  # github_runner_up (the instance's unit is active) and github_runner_busy (a
  # Runner.Worker is alive in its cgroup), every minute, into host-metrics.nix's
  # textfile directory. The same two series the Mac writes, so one alert and
  # one landing-page row cover both hosts.
  runnerMetrics = pkgs.writeShellScript "runner-metrics" ''
    set -u
    export PATH=${
      lib.makeBinPath [
        pkgs.coreutils
        pkgs.systemd
        pkgs.procps
        pkgs.gnugrep
      ]
    }
    dir=/var/lib/node-exporter-textfile
    mkdir -p "$dir"
    tmp=$(mktemp "$dir/.github_runners.XXXXXX")
    {
      echo '# HELP github_runner_up Whether the runner instance is running.'
      echo '# TYPE github_runner_up gauge'
      for i in ${lib.escapeShellArgs (builtins.attrNames instances)}; do
        if systemctl is-active --quiet "github-runner-$i.service"; then up=1; else up=0; fi
        echo "github_runner_up{runner=\"$i\"} $up"
      done
      echo '# HELP github_runner_busy Whether the runner instance is running a job.'
      echo '# TYPE github_runner_busy gauge'
      for i in ${lib.escapeShellArgs (builtins.attrNames instances)}; do
        busy=0
        procs=/sys/fs/cgroup/system.slice/github-runner-$i.service/cgroup.procs
        # cgroupfs files report a size of 0 whatever they hold, so test -s
        # was always false and this read 0 for every runner. Read the pids.
        pids=$(paste -sd, "$procs" 2>/dev/null)
        if [ -n "$pids" ] && ps -o comm= -p "$pids" | grep -qx 'Runner.Worker'; then busy=1; fi
        echo "github_runner_busy{runner=\"$i\"} $busy"
      done
    } > "$tmp"
    chmod 0644 "$tmp"
    mv "$tmp" "$dir/github_runners.prom"
  '';

  runner = instance: repo: {
    name = instance;
    # recursiveUpdate, not //: all three parts set serviceOverrides.
    value =
      lib.recursiveUpdate
        (lib.recursiveUpdate
          {
            enable = true;
            url = "https://github.com/${repo}";
            name = "${cfg.namePrefix}${instance}";
            extraLabels = [ "nix" ] ++ lib.optional (builtins.elem instance gateInstances) "gate";
            replace = true;
            workDir = "${workRoot}/${instance}";
            user = runnerUser;
            group = runnerUser;
            # What a job's steps reach for outside a dev shell. The first six are what
            # the image jobs need. jq, perl (for shasum) and gh came with the jobs
            # that moved here from the Mac, where Homebrew and the system supplied
            # them: the workflows are written once and run on either host, so this
            # host carries the tools rather than each workflow working around them.
            extraPackages = with pkgs; [
              docker
              docker-buildx
              nix
              gnutar
              gzip
              curl
              jq
              perl
              gh
            ];
            # One docker config per instance, so concurrent jobs don't share buildx
            # state or registry logins. See the darwin module for the failure this
            # avoids.
            extraEnvironment = {
              DOCKER_CONFIG = "/var/lib/github-runner/${instance}/.docker";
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
              #
              # The floor was 1 KB/s for 30 s until 2026-12-29. That catches a
              # dead transfer but not a crawling one: at 02:09Z that day a Pro
              # gate's checkout took 28.5 minutes to clone the core submodule on
              # gonkdroid, about 103 MiB, so ~60 KB/s on average, and the gate hit
              # its 45-minute limit. The same clone takes ~5 s from holocron and
              # 6-14 s on these runners (several MB/s). 256 KB/s over 60 s catches
              # the crawl; a healthy transfer that lasts a minute moves far more,
              # and one that finishes sooner is never checked.
              GIT_CONFIG_VALUE_0 = "262144";
              GIT_CONFIG_KEY_1 = "http.lowSpeedTime";
              GIT_CONFIG_VALUE_1 = "60";
            }
            // lib.optionalAttrs (gateCpus ? ${instance}) { SPECMARSHAL_GATE_CPUS = gateCpuCount; }
            # Go's build and module caches default to HOME, the work dir, which the
            # module wipes before every job, so each core gate compiled the Go
            # standard library and golangci-lint from nothing: ~330 s of its three
            # slowest test files (278 s cold against 64 s warm when timed by hand,
            # 2026-12-11; the caches come to ~1.1 GB). Under cacheRoot they outlive
            # the job like npm's cache. Each gate instance has its own, so two gates
            # never share one. -modcacherw leaves the module cache writable, so a
            # plain rm -rf can clear it.
            // lib.optionalAttrs (runnerApp != null && builtins.elem instance gateInstances) {
              GOCACHE = "${cacheRoot}/${instance}/go-build";
              GOMODCACHE = "${cacheRoot}/${instance}/go-mod";
              GOFLAGS = "-modcacherw";
              # The same for XDG_CACHE_HOME, where nix keeps its flake evaluation
              # cache and pip its downloads (HOME/.cache otherwise, wiped likewise).
              XDG_CACHE_HOME = "${cacheRoot}/${instance}/xdg";
            }
            // lib.optionalAttrs (runnerApp != null) {
              PLAYWRIGHT_BROWSERS_PATH = "${cacheRoot}/${instance}/ms-playwright";
              npm_config_cache = "${cacheRoot}/${instance}/npm";
              # The runner's tool cache, where actions/setup-node and setup-go
              # unpack their toolchains. Its default is _work/_tool, wiped with
              # the work dir, so every job fetched them again: the Go toolchain
              # cost a gate ~20 s, and Node's tarball comes from GitHub's
              # release-asset CDN, where since about 2026-12-19 roughly one
              # connection in six from the house trickles at ~15 KB/s and
              # setup-node, with no speed floor, waits it out (gonkdroid's
              # specmarshal-3 sat 978 s on 2026-12-19 and 894 s on 2026-12-21).
              # Gate instances only until 2026-12-22; every instance fetches
              # Node, so every instance keeps it. One Node per major the
              # workflows name and one Go per go.mod pin, ~200 MB and ~250 MB.
              RUNNER_TOOL_CACHE = "${cacheRoot}/${instance}/tool-cache";
              AGENT_TOOLSDIRECTORY = "${cacheRoot}/${instance}/tool-cache";
            };
            serviceOverrides.AllowedCPUs = gateCpus.${instance} or sharedCpus;
            # The module's system-call filter refuses capset, and the kernel kills
            # what calls it. Chromium's page processes call it to drop what they
            # hold, so every page the gates' stories opened died at once ("Target
            # crashed"; the kernel's audit line names syscall 126 from
            # chrome-headless-shell). This is the module's filter with that one
            # entry taken out. The service has no capabilities to raise
            # (CapabilityBoundingSet is empty and NoNewPrivileges is set), so
            # capset can only ever lower them.
            serviceOverrides.SystemCallFilter = lib.mkForce [
              "~@clock"
              "~@cpu-emulation"
              "~@module"
              "~@mount"
              "~@obsolete"
              "~@raw-io"
              "~@reboot"
              "~setdomainname"
              "~sethostname"
            ];
            # The gates run their stories in a network of their own (the core's
            # scripts/private-network.mjs, `unshare -rn`): Chromium aborts every
            # request in flight, localhost included, with ERR_NETWORK_CHANGED when
            # an address comes or goes on the host, and the builds and sandbox
            # tests here add and remove container interfaces all the time, so a
            # story file failed to load and the run stalled
            # (IntegratnIO/specmarshal#827). The module's RestrictNamespaces
            # refuses the unshare, and the story run falls back to the host's
            # network. This lets the gate instances make a user namespace and a
            # network namespace and nothing else; the rest stay as the module
            # sets them.
            serviceOverrides.RestrictNamespaces =
              if builtins.elem instance gateInstances then "user net" else true;
          }
          (
            lib.optionalAttrs (builtins.elem instance gateInstances) {
              # The gates' /tmp and /var/tmp are RAM, not the root disk. TMPDIR is
              # unset, so `nix develop` makes its nix-shell.XXXXXX under /tmp and
              # everything the gate writes to TMPDIR lands there. On the disk, which
              # pitdroid shares with every VM on pve's SATA mirror, that write load
              # stalls behind the image builds: the same six core test files took
              # 81 s and 110 s with TMPDIR on disk and 57 s and 68 s with TMPDIR on
              # tmpfs, run beside live jobs (2026-12-11). Moving the checkout and
              # node_modules to RAM as well bought nothing more (70 s, 63 s), so only
              # the temporary directories move.
              #
              # PrivateTmp is off because these mounts take its place: each is the
              # service's own and is gone when the service stops, which an ephemeral
              # runner does after every job, so runner-tmp-sweep has nothing to sweep
              # here. A gate leaves about 1 GiB there; 8 GiB caps a runaway at a
              # quarter of RAM per gate, and the pages count against the service's
              # cgroup like any other memory it uses.
              serviceOverrides.PrivateTmp = lib.mkForce false;
              serviceOverrides.TemporaryFileSystem = [
                "/tmp:size=${cfg.gateTmpSize},mode=1777,nosuid,nodev"
                "/var/tmp:size=2G,mode=1777,nosuid,nodev"
              ];
            }
          )
        )
        (
          if runnerApp == null then
            { tokenFile = "${tokenDir}/${instance}"; }
          else
            {
              ephemeral = true;
              githubApp = {
                inherit (runnerApp) id privateKeyFile;
                # The account the App is installed on: the org for the specmarshal
                # instances, the personal account for runwright.
                login = builtins.head (lib.splitString "/" repo);
              };
              # The cache lives outside the work dir the module wipes, and outside
              # the service's sandboxing, which makes everything read-only but
              # the state, logs and work dirs.
              serviceOverrides = {
                ReadWritePaths = [ "${cacheRoot}/${instance}" ];
                # The module restarts only on success, so one failed start left a
                # runner dead for hours (2026-12-08: two start-pre timeouts and
                # one "registration has been deleted" exit in 185 starts). Start-pre
                # mints an App token, registers, and empties the last job's work
                # dir, which can take more than the default 90 s on a busy disk.
                # Retry every exit, 30 s apart: at most 120 App token mints an
                # hour per runner, and the 10 s start limit is never reached.
                Restart = lib.mkForce "always";
                RestartSec = "30s";
                TimeoutStartSec = "10min";
              };
            }
        );
  };
in
{
  options.integratn.githubRunners = with lib; {
    namePrefix = mkOption {
      type = types.str;
      default = "ghrunner-";
      description = ''
        What each instance's registered name starts with. It has to differ
        between hosts: an instance registers with replace = true, so a second
        host using pitdroid's names would take over pitdroid's registrations.
      '';
    };
    specmarshalInstanceNumbers = mkOption {
      type = types.listOf types.int;
      default = [
        1
        2
        3
        7
        8
      ];
      description = "The IntegratnIO instances: 1 is `specmarshal`, n is `specmarshal-n`.";
    };
    runwright = mkOption {
      type = types.bool;
      default = true;
      description = "Whether this host runs an instance for JamesAtIntegratnIO/runwright.";
    };
    gateCpus = mkOption {
      type = types.attrsOf types.str;
      default = {
        "specmarshal-7" = "0-3";
        "specmarshal-8" = "4-7";
      };
      description = "The instances that carry the `gate` label, each with its own cores.";
    };
    gateCpuCount = mkOption {
      type = types.str;
      default = "4";
      description = "SPECMARSHAL_GATE_CPUS: how many cores each gateCpus entry holds.";
    };
    sharedCpus = mkOption {
      type = types.str;
      default = "8-11";
      description = "The cores every other instance, dockerd and the containers share.";
    };
    gateTmpSize = mkOption {
      type = types.str;
      default = "8G";
      description = "The size cap of each gate instance's RAM /tmp.";
    };
    dockerFilesystem = mkOption {
      type = types.str;
      default = "/";
      description = ''
        Where docker-prune-on-pressure measures free space: the filesystem
        that holds /var/lib/docker.
      '';
    };
  };

  config = lib.mkMerge [
    {
      # Actions that provision a toolchain — actions/setup-node above all — download
      # a generic linux-x86_64 tarball and run it. Those binaries expect an
      # interpreter at /lib64/ld-linux-x86-64.so.2, which NixOS does not have, so
      # every such step dies with "Could not start dynamically linked executable".
      # nix-ld supplies the interpreter and the libraries the tarballs link against,
      # which keeps the workflows arch-agnostic: they run the same steps here as on
      # the Mac rather than branching on which host took the job.
      programs.nix-ld = {
        enable = true;
        libraries = with pkgs; [
          stdenv.cc.cc.lib
          zlib
          openssl

          # What the Chromium that Playwright downloads links against. The
          # verification gates run their Storybook stories in it, and on this host
          # it starts through nix-ld like any other generic binary; without these
          # it dies on libglib-2.0.so.0 before it opens a page.
          glib
          nspr
          nss
          atk
          at-spi2-atk
          at-spi2-core
          dbus
          expat
          cups
          pango
          cairo
          libdrm
          libgbm
          libxkbcommon
          alsa-lib
          systemd
          xorg.libX11
          xorg.libXcomposite
          xorg.libXdamage
          xorg.libXext
          xorg.libXfixes
          xorg.libXrandr
          xorg.libxcb
        ];
      };

      # The module's default prune is a weekly `docker system prune -f`, which
      # removes only dangling images and leaves every per-commit tag CI loads and
      # all the build cache that is not dangling: 773 images and 48 GB of cache on
      # 2026-10-07, 66 GB of a 125 GB disk. Daily, and everything unused for a day.
      #
      # It was three days, the window the Mac's prune keeps (modules/darwin/
      # docker.nix). On 2026-10-08 a day of deliveries built image sets for six
      # pull requests and their re-runs, 35 GB of images all younger than the
      # window, and the gates started failing on a sandbox with 4 GiB free while
      # the midnight prune had kept every one of them. A per-commit image is used
      # by the run that built it and never again, so a day is already generous.
      virtualisation.docker = {
        enable = true;
        # New containers go under the slice below rather than straight under
        # system.slice. Running ones keep their cgroup until they restart, which a
        # rebuild that changes this file does (live-restore is off).
        daemon.settings.cgroup-parent = "${dockerSlice}.slice";
        # BuildKit collects its own cache as it goes, between the daily prune and
        # the prune on pressure: it keeps at most 40 GB, starts collecting when the
        # disk has less than 20 GB free, and never collects below 10 GB, so a busy
        # afternoon of image builds no longer waits for a timer to notice. Docker
        # 29 (moby 29.9.1 here) reads these names; `dockerd --validate` does not
        # check keys below the top level, so they were checked against the binary.
        daemon.settings.builder.gc = {
          enabled = true;
          defaultReservedSpace = "10GB";
          defaultMaxUsedSpace = "40GB";
          defaultMinFreeSpace = "20GB";
        };
        autoPrune = {
          enable = true;
          dates = "daily";
          flags = [
            "--all"
            "--filter"
            "until=24h"
          ];
        };
      };

      # dockerd and its containers stay off the gates' cores (see gateCpus).
      systemd.services.docker.serviceConfig.AllowedCPUs = sharedCpus;

      # Keep retrying a failed dockerd start instead of giving up. After the
      # 2026-12-29 power cycle of gonkdroid, dockerd's managed containerd timed
      # out loading its metadata, dockerd failed three times inside the
      # default 3-starts-a-minute limit and systemd stopped trying, so the
      # host's runners took jobs with no docker until it was started by hand.
      # A 15 s wait between starts and no start limit let it recover alone.
      systemd.services.docker.startLimitIntervalSec = 0;
      systemd.services.docker.serviceConfig.RestartSec = "15s";
      systemd.sockets.docker.startLimitIntervalSec = 0;

      # A switch never restarts dockerd: that kills every build and test
      # container in flight. Unit settings such as the ones above, and the
      # cgroup CPU set, reach the running daemon through daemon-reload. Restart
      # docker by hand when idle if a daemon setting has to change.
      systemd.services.docker.restartIfChanged = false;
      systemd.slices.${dockerSlice} = {
        description = "Docker containers, held off the gate runners' cores";
        sliceConfig.AllowedCPUs = sharedCpus;
      };

      # A day of cache from the runners is still most of the disk, so the cache is
      # also held to a size. --reserved-space is docker 29's name for the old
      # --keep-storage.
      systemd.services.docker-prune.serviceConfig.ExecStartPost =
        "${pkgs.docker}/bin/docker builder prune -f --reserved-space 10GB";

      # And a prune on pressure, because a calendar cannot see a busy day coming:
      # every fifteen minutes, when the root filesystem has less than the floor
      # free, Docker gives disk back in steps, checking again after each. The floor
      # is 20 GiB: a sandbox refuses to start an iteration with less than 4 GiB
      # free at /home/agent, and a wave of five image builds writes more than ten
      # between two ticks.
      #
      # It never deletes a fresh image. It used to run `system prune --all`, which
      # takes every image no container is running, and on 2026-12-08 that deleted
      # the run-<id> images a Pro Version run had built a minute before and was
      # about to test, failing two legs.
      #
      # It prunes only between jobs, and only dangling images. On 2026-12-09 it
      # fired in the middle of two sandbox image builds (23:21Z and 02:06Z) and
      # broke both: the build cache it took held the builds' leases and
      # snapshots ("lease does not exist", "parent snapshot ... does not exist"),
      # and `image prune -a --filter until=6h` deleted a tag the job had just
      # built, because `until` reads an image's Created time and an image built
      # from cache keeps the old one. So it skips any tick on which a runner job
      # or an image build is in flight (the next quiet tick prunes), and it takes
      # dangling images only; the daily prune takes the rest.
      #
      # Skipping every busy tick was its own outage. On 2026-12-17 core and Pro
      # gates ran back to back, so no tick was quiet: the disk ran out mid-job at
      # 06:22Z and 06:56Z, the runners died writing their own logs ("No space left
      # on device", Runner.Worker core dumps), and docker held 113G of untagged
      # images and 34G of build cache that no job was using. So a busy tick now
      # takes what cannot belong to a job in flight: dangling images (a build
      # tags what it makes, and a running container's image is never dangling)
      # and build cache no build has used for two hours (a build in flight is
      # using its records now, so `until` leaves its leases alone). The full
      # builder prune and container prune still wait for a quiet tick.
      systemd.services.docker-prune-on-pressure = {
        description = "Give Docker's disk back in steps when the disk runs low";
        after = [ "docker.service" ];
        requires = [ "docker.service" ];
        path = [
          pkgs.docker
          pkgs.coreutils
          pkgs.gnugrep
        ];
        serviceConfig.Type = "oneshot";
        script = ''
          floor=$((20 * 1024 * 1024))
          avail() { df --output=avail -k ${cfg.dockerFilesystem} | tail -1; }
          enough() {
            if [ "$(avail)" -ge "$floor" ]; then
              echo "root has $(($(avail) / 1024)) MiB free after $1"
              exit 0
            fi
          }
          # A job in flight: a runner's worker, or an image build. Read from /proc,
          # so it needs nothing but coreutils and grep. buildkitd itself runs all
          # the time in the buildx builders' containers, so it is not a sign.
          # grep -q stops reading at the first match, so the loop's later writes
          # hit a closed pipe; those "write error" lines were noise in the journal.
          busy() {
            for cmdline in /proc/[0-9]*/cmdline; do
              tr '\0' ' ' 2>/dev/null < "$cmdline"
              echo
            done 2>/dev/null | grep -qE 'Runner\.Worker|docker(-buildx)? (buildx )?build |buildx build '
          }
          if [ "$(avail)" -ge "$floor" ]; then
            exit 0
          fi
          if busy; then
            echo "root has $(($(avail) / 1024)) MiB free, under the $((floor / 1024)) MiB floor; job in flight, so only what no job holds"
            docker image prune -f --filter dangling=true
            enough "dangling images"
            docker builder prune -f --filter until=2h
            enough "build cache idle for two hours"
            echo "root still has only $(($(avail) / 1024)) MiB free; the rest waits for a quiet tick"
            exit 0
          fi
          echo "root has $(($(avail) / 1024)) MiB free, under the $((floor / 1024)) MiB floor; pruning"
          docker builder prune -af
          enough "the build cache"
          docker container prune -f
          docker image prune -f --filter dangling=true
          enough "dangling images"
          echo "root still has only $(($(avail) / 1024)) MiB free; tagged images wait for the daily prune"
        '';
      };
      systemd.timers.docker-prune-on-pressure = {
        wantedBy = [ "timers.target" ];
        timerConfig = {
          OnBootSec = "5min";
          OnUnitActiveSec = "15min";
        };
      };

      systemd.services.runner-metrics = {
        description = "Write the runner instances' state for node_exporter";
        serviceConfig = {
          Type = "oneshot";
          ExecStart = runnerMetrics;
        };
      };
      systemd.timers.runner-metrics = {
        wantedBy = [ "timers.target" ];
        timerConfig = {
          OnBootSec = "1min";
          OnUnitActiveSec = "1min";
        };
      };

      systemd.services.runner-tmp-sweep = {
        description = "Remove what finished jobs left in the runners' private /tmp";
        serviceConfig = {
          Type = "oneshot";
          ExecStart = tmpSweep;
        };
      };
      systemd.timers.runner-tmp-sweep = {
        wantedBy = [ "timers.target" ];
        timerConfig = {
          # Every quarter hour: a sweep of two hours' leavings takes minutes, and a
          # oneshot is not started again while one is still running.
          OnCalendar = "*:0/15";
          Persistent = true;
        };
      };

      users.groups.${runnerUser} = { };
      users.users.${runnerUser} = {
        isSystemUser = true;
        group = runnerUser;
        extraGroups = [ "docker" ];
        description = "GitHub Actions self-hosted runner";
      };

      nix.settings.trusted-users = [ runnerUser ];

      systemd.tmpfiles.rules = [
        "d ${tokenDir} 0700 root root -"
      ]
      ++ map (instance: "d ${workRoot}/${instance} 0750 ${runnerUser} ${runnerUser} -") (
        builtins.attrNames instances
      )
      ++ lib.optionals (runnerApp != null) (
        [ "d ${builtins.dirOf runnerApp.privateKeyFile} 0700 root root -" ]
        ++ map (instance: "d ${cacheRoot}/${instance} 0750 ${runnerUser} ${runnerUser} -") (
          builtins.attrNames instances
        )
      );

      services.github-runners = lib.mapAttrs' runner instances;

    }
    {
      # A switch never restarts a runner. Each one is ephemeral: it exits after
      # its job and systemd starts it again, and that start reads the new unit,
      # so a changed runner picks up the change after the job it is running.
      # Restarting them on a switch cancelled gates in flight (2026-10-20,
      # 2026-12-11). A runner sitting idle keeps its old unit until its next job
      # ends; restart it by hand if a change must reach it sooner.
      # (A second mkMerge part because this module also sets systemd.services.docker
      # by path above, and one attribute set cannot hold both.)
      systemd.services = lib.mapAttrs' (
        instance: _: lib.nameValuePair "github-runner-${instance}" { restartIfChanged = false; }
      ) instances;
    }
  ];
}
