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
# no AVX2 (x86-64-v2), so each gate gets eight vCPU (four cores and their
# hyperthreads). It had one gate until 2026-12-28, when checks queued behind
# the three Linux gate runners. The second gate shares vCPU 8-15 with the
# three plain instances and dockerd: those averaged about half a runner busy
# over the first three days (2026-12-18 to 21), and a full core gate took
# ~26 min on eight vCPU of its own, well inside the 45-minute limit, so the
# overlap costs the second gate some speed but not the limit. The first gate
# keeps 0-7 to itself. runwright stays on pitdroid.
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
      "specmarshal-8" = "8-15";
    };
    gateCpuCount = "8";
    sharedCpus = "8-15";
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
