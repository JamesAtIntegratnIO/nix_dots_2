{ pkgs, lib, username, ... }:
let
  logDir = "/Users/${username}/Library/Logs/colima";

  # VM sizing for the Linux guest that hosts the docker daemon.
  cpus = "12";
  memory = "32";
  # GiB. Raised from 100 on 2026-12-09 when specmarshal's width went from 3 to
  # 5: each live sandbox holds 2.5-3.5 GB (most of it gate leftovers in /tmp),
  # and with five at once the 99 GB disk sat at 75-82%. colima can only grow
  # this; it takes effect when the agent restarts colima, which ends every
  # running container.
  disk = "200";

  # Nothing else prunes colima's daemon, and everything on this machine shares
  # it: the specmarshal self-hosted runners (through the ghrunner socket bridge
  # in github-runner.nix), local specmarshal runs, and the kind cluster, which
  # turns off kubelet image GC and so cannot protect itself. CI loads a set of
  # per-commit image tags on every build and never removes them, and a job that
  # is cancelled or killed leaves its buildkit builder running with a ~1.2 GB
  # state volume. On 2026-09-19 that filled the VM's 99 GB data disk to 98% and
  # a clone died on ENOSPC; leaked builders have also exhausted the VM's inotify
  # instances before. specmarshal cleans up after itself in-workflow, but a
  # killed job skips that, so this is the backstop.
  #
  # It deliberately never runs `docker volume prune`: the kind node and
  # specmarshal's credential volume (specmarshal-claude-config) are named
  # volumes that look unused whenever their containers are stopped.
  dockerPrune = pkgs.writeShellScript "docker-prune" ''
    set -u
    # colima ssh shells out to limactl and the system ssh.
    export PATH=${lib.makeBinPath [ pkgs.docker pkgs.colima pkgs.coreutils ]}:/usr/bin:/bin:/usr/sbin:/sbin
    # The daemon's own socket, whatever the current docker context says.
    export DOCKER_HOST=unix:///Users/${username}/.colima/default/docker.sock

    # Measured inside the VM: `docker system df` only sees what docker
    # accounts for, not the disk that actually runs out.
    usage() {
      colima ssh -- df -h /mnt/lima-colima </dev/null || docker system df
    }

    echo "=== docker prune $(date -u +%FT%TZ)"
    if ! docker info >/dev/null 2>&1; then
      echo "docker daemon unreachable at $DOCKER_HOST; is colima running?"
      exit 1
    fi
    usage

    # Stale buildkit builders. A running CI job owns its builder, and no job
    # runs longer than 90 minutes, so anything created over 6 hours ago was
    # left behind by a job that never got to clean up.
    cutoff=$(( $(date +%s) - 6 * 3600 ))
    docker ps -a --filter name=buildx_buildkit_builder- --format '{{.Names}}' |
      while read -r name; do
        created=$(docker inspect -f '{{.Created}}' "$name") || continue
        # Created is RFC 3339 UTC with nanoseconds; GNU date reads it as-is.
        [ "$(date -d "$created" +%s)" -lt "$cutoff" ] || continue
        echo "removing stale builder $name (created $created)"
        docker rm -f -v "$name" >/dev/null
        # The state volume is named, so `rm -v` leaves it behind.
        docker volume rm "''${name}_state" >/dev/null 2>&1 || true
      done

    docker image prune -a -f --filter until=72h
    # --reserved-space is docker 29's name for the old --keep-storage.
    docker builder prune -f --reserved-space 10GB
    docker container prune -f --filter until=72h

    usage
  '';

  # colima mounts the host home into the VM over virtiofs, and Apple's
  # virtiofs server holds a host file descriptor open for every host inode the
  # guest kernel still has cached. A 32 GiB guest never feels enough memory
  # pressure to evict those dentries, so every file a run touches under
  # ~/.specmarshal/runs (whole node_modules trees per workspace) stays open on
  # the host. On 2026-12-08 the VM process reached the system-wide
  # kern.maxfiles (491520) three hours after colima started; WindowServer then
  # died with SIGBUS "FS pagein error: 23 Too many open files in system".
  # Dropping the guest's dentry and inode caches (not the page cache) makes it
  # send FUSE FORGETs, and the host count fell from 211k to 8k in seconds.
  # Normal use sits well under 20k, so this only acts when the VM has piled up.
  #
  # Every one of those fds also pins a vnode, and the vnode table is the
  # smaller limit: kern.maxvnodes is 263168 on this 64 GB Studio. On
  # 2026-12-09 at 14:33 five specmarshal runs held ~177k files that a drop
  # could not release (they were in use), a burst of installs took the rest
  # within 90 s, the kernel logged "vnode: table is full", and loginwindow,
  # syspolicyd and softwareupdated died with the same ENFILE pagein SIGBUS
  # while kern.num_files was nowhere near kern.maxfiles. So this watches the
  # vnodes in use as well and acts earlier; the real headroom comes from the
  # raised kern.maxvnodes below.
  releaseFiles = "60000";
  releaseVnodesPercent = "50";
  colimaFileRelease = pkgs.writeShellScript "colima-file-release" ''
    set -u
    export PATH=${lib.makeBinPath [ pkgs.colima pkgs.coreutils ]}:/usr/bin:/bin:/usr/sbin:/sbin
    state() {
      files=$(sysctl -n kern.num_files)
      maxv=$(sysctl -n kern.maxvnodes)
      busy=$(( $(sysctl -n kern.num_vnodes) - $(sysctl -n kern.free_vnodes) ))
      line="kern.num_files=$files of $(sysctl -n kern.maxfiles), vnodes in use=$busy of $maxv"
    }
    state
    [ "$files" -ge ${releaseFiles} ] || [ $((busy * 100)) -ge $((maxv * ${releaseVnodesPercent})) ] || exit 0
    echo "$(date -u +%FT%TZ) $line; dropping colima guest dentry/inode caches"
    colima ssh -- sudo sh -c 'echo 2 > /proc/sys/vm/drop_caches' </dev/null
    sleep 2
    state
    echo "$(date -u +%FT%TZ) $line"
  '';

  # colima's docker disk (/var/lib/docker in the VM, the --disk above) fills
  # with sandbox images and build cache: on 2026-12-08 it reached 98%, and
  # specmarshal sandboxes, which refuse to start with less than 4 GiB free at
  # /home/agent, failed two runs. This gives it back in steps when it runs
  # low, as pitdroid's prune on pressure does: the build cache first, then
  # stopped containers and images over six hours old, then over an hour old,
  # checking after each. It never takes a volume or an image a container is
  # using, and never one under an hour old, so a job's fresh images survive.
  # fstrim afterwards hands the freed blocks back to the Mac-side disk file.
  diskFloorKiB = toString (20 * 1024 * 1024);
  colimaDiskPrune = pkgs.writeShellScript "colima-disk-prune" ''
    set -u
    export PATH=${lib.makeBinPath [ pkgs.colima pkgs.docker-client pkgs.coreutils ]}:/usr/bin:/bin:/usr/sbin:/sbin
    export DOCKER_HOST=unix:///Users/${username}/.colima/default/docker.sock
    avail() { colima ssh -- df --output=avail -k /var/lib/docker </dev/null | tail -1 | tr -d " "; }
    say() { echo "$(date -u +%FT%TZ) $*"; }
    done_if_enough() {
      if [ "$(avail)" -ge ${diskFloorKiB} ]; then
        say "$(($(avail) / 1024)) MiB free after $1"
        colima ssh -- sudo fstrim /mnt/lima-colima </dev/null || true
        exit 0
      fi
    }
    free=$(avail)
    case "$free" in ""|*[!0-9]*) exit 0 ;; esac
    [ "$free" -ge ${diskFloorKiB} ] && exit 0
    say "colima's /var/lib/docker has $((free / 1024)) MiB free, under the floor; pruning"
    docker builder prune -af
    done_if_enough "the build cache"
    docker container prune -f
    docker image prune -af --filter until=6h
    done_if_enough "images older than six hours"
    docker image prune -af --filter until=1h
    done_if_enough "images older than an hour"
    say "still only $(($(avail) / 1024)) MiB free; images under an hour old are kept"
    colima ssh -- sudo fstrim /mnt/lima-colima </dev/null || true
  '';
in
{
  # Keep the colima log directory writable for the launchd user agent.
  system.activationScripts.colimaDirs.text = ''
    /bin/mkdir -p "${logDir}"
    /usr/sbin/chown -R ${username}:staff "${logDir}"
  '';

  # Colima runs the Linux VM the docker daemon lives in — nixpkgs' docker on
  # darwin is client-only, so without this there is nothing to connect to.
  # `--foreground` keeps the process attached so launchd can supervise it
  # instead of the usual detached background VM.
  launchd.user.agents.colima = {
    serviceConfig = {
      Label = "org.nixos.colima";
      ProgramArguments = [
        "${pkgs.colima}/bin/colima" "start"
        "--foreground"
        "--cpu" cpus
        "--memory" memory
        "--disk" disk
        # amd64 containers run under Rosetta, not colima's qemu 7.0, which
        # crashes Go 1.26 binaries and Chromium. The workstation's runner builds
        # and smoke-tests specmarshal's amd64 images this way.
        "--vm-type" "vz"
        "--vz-rosetta"
      ];
      EnvironmentVariables = {
        HOME = "/Users/${username}";
        # colima shells out to limactl, which needs the system ssh.
        PATH = lib.concatStringsSep ":" [
          "/usr/bin"
          "/bin"
          "/usr/sbin"
          "/sbin"
        ];
      };
      RunAtLoad = true;
      KeepAlive = true;
      StandardOutPath = "${logDir}/colima.log";
      StandardErrorPath = "${logDir}/colima.err";
    };
  };

  # A user agent for the colima owner rather than a daemon as ghrunner: only
  # this user can `colima ssh` into the VM to measure the real disk, and the
  # daemon itself only exists while this user's colima agent runs, so a job
  # that runs when they are logged out would have nothing to prune.
  #
  # `command`, not ProgramArguments, so nix-darwin wraps it in
  # `wait4path /nix/store`; see the docker-socket bridge in github-runner.nix.
  launchd.user.agents.docker-prune = {
    command = "${dockerPrune}";
    serviceConfig = {
      Label = "io.integratn.docker-prune";
      StartCalendarInterval = [ { Hour = 4; Minute = 0; } ];
      ProcessType = "Background";
      LowPriorityIO = true;
      StandardOutPath = "${logDir}/docker-prune.log";
      StandardErrorPath = "${logDir}/docker-prune.log";
    };
  };

  # Every minute: growth peaked near 3k files a minute on 2026-12-08, but on
  # 2026-12-09 it was over 60k a minute while five runs installed at once.
  launchd.user.agents.colima-file-release = {
    command = "${colimaFileRelease}";
    serviceConfig = {
      Label = "io.integratn.colima-file-release";
      StartInterval = 60;
      ProcessType = "Background";
      StandardOutPath = "${logDir}/colima-file-release.log";
      StandardErrorPath = "${logDir}/colima-file-release.log";
    };
  };

  # Every ten minutes: a wave of image builds writes more than ten GB between
  # two fifteen-minute ticks on pitdroid, and this disk is the same kind.
  launchd.user.agents.colima-disk-prune = {
    command = "${colimaDiskPrune}";
    serviceConfig = {
      Label = "io.integratn.colima-disk-prune";
      StartInterval = 600;
      ProcessType = "Background";
      StandardOutPath = "${logDir}/colima-disk-prune.log";
      StandardErrorPath = "${logDir}/colima-disk-prune.log";
    };
  };

  # Backstop: kern.maxfiles and kern.maxvnodes are shared by every process,
  # so a leak anywhere takes down WindowServer and the rest of the GUI with
  # it. The macOS defaults here are 491520 files and 263168 vnodes. A fileglob
  # is a few hundred bytes of kernel memory and a vnode with its APFS node
  # about a kilobyte, so 1M of each is about 1 GB if it ever fills, on 64 GB.
  # The vnode limit is the one that bit on 2026-12-09 (see releaseFiles).
  launchd.daemons.maxfiles = {
    serviceConfig = {
      Label = "io.integratn.maxfiles";
      ProgramArguments = [ "/usr/sbin/sysctl" "-w" "kern.maxfiles=1048576" "kern.maxvnodes=1048576" ];
      RunAtLoad = true;
    };
  };
}
