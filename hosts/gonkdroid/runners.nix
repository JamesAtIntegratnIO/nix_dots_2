# What makes gonkdroid's runners its own, against the pitdroid defaults in
# modules/nixos/github-runner.nix.
#
# The host's weak point is disk, worse than pitdroid's: RAID 0 of spinning SAS
# behind a PERC 6/i. Its strong point is RAM. So whatever is temporary lives
# in RAM: every runner's /tmp (the host's /tmp is a tmpfs, and each runner's
# PrivateTmp is a directory in it), and the gate's own /tmp at twice
# pitdroid's cap. Docker gets the second disk to itself.
#
# Its CPUs are Westmere (X5650): about half an i9-9900KF's speed per core and
# no AVX2 (x86-64-v2). It had one gate on eight vCPU until 2026-12-28, then a
# second gate sharing vCPU 8-15 with the plain instances and dockerd. On that
# shared set the core's timing test in src/worker/knowledge.test.ts missed its
# 4 s bound twice (4.7 s and 4.45 s, 2026-12-29), so each gate now has six
# vCPU (three cores and their hyperthreads) of its own: 0-5 and 6-11. Two
# plain instances and dockerd share 12-15; specmarshal-3 went to make room.
# runwright stays on pitdroid.
{ ... }:
{
  integratn.githubRunners = {
    # Registered names must not collide with pitdroid's (replace = true).
    namePrefix = "gonkdroid-";
    specmarshalInstanceNumbers = [
      1
      2
      7
      8
    ];
    runwright = false;
    gateCpus = {
      "specmarshal-7" = "0-5";
      "specmarshal-8" = "6-11";
    };
    gateCpuCount = "6";
    sharedCpus = "12-15";
    gateTmpSize = "16G";
    dockerFilesystem = "/var/lib/docker";
  };

  # A changed CPU set would make a switch restart dockerd, which kills every
  # build and every gate's test containers in flight. Without the restart the
  # new AllowedCPUs still reaches the running daemon: daemon-reload realizes a
  # unit's cgroup settings. Check with `cat /sys/fs/cgroup/system.slice/
  # docker.service/cpuset.cpus` after a switch, and restart docker by hand
  # when idle if a daemon setting has to change.
  systemd.services.docker.restartIfChanged = false;

  # Runner /tmp in RAM. The sweep in the runner module still clears what
  # finished jobs leave after two hours. nix-daemon's builds would land here
  # too and can be large, so they build under /var/tmp on the disk instead.
  boot.tmp = {
    useTmpfs = true;
    tmpfsSize = "24G";
  };
  systemd.services.nix-daemon.environment.TMPDIR = "/var/tmp";

  # Let writes collect in RAM longer before they go to the spinning disks, so
  # bursts (npm ci, image layer unpacks) are written back in larger runs.
  boot.kernel.sysctl = {
    "vm.dirty_background_ratio" = 10;
    "vm.dirty_ratio" = 40;
  };
}
