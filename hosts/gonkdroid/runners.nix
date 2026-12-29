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
# second gate sharing vCPU 8-15 with the plain instances and dockerd, where the
# core's timing test in src/worker/knowledge.test.ts missed its 4 s bound
# twice (2026-12-29). Since then the VM has 20 vCPU, two sockets of ten (VM
# 121, numa on), and each gate keeps eight of its own, one per socket: 0-7 and
# 10-17. The three plain instances, dockerd and its containers share the last
# two of each socket. runwright stays on pitdroid.
{ ... }:
{
  integratn.githubRunners = {
    # Registered names must not collide with pitdroid's (replace = true).
    namePrefix = "gonkdroid-";
    specmarshalInstanceNumbers = [
      1
      2
      3
      7
      8
    ];
    runwright = false;
    gateCpus = {
      "specmarshal-7" = "0-7";
      "specmarshal-8" = "10-17";
    };
    gateCpuCount = "8";
    sharedCpus = "8-9,18-19";
    gateTmpSize = "16G";
    dockerFilesystem = "/var/lib/docker";
  };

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
