{ pkgs, ... }:
let
  # fseventsd keeps every directory's event history in memory, and it grows
  # with file churn: the runners' `npm ci` checkouts, colima's run workspaces
  # and Spotlight. It reached a 45 GB footprint and about 1.7 cores after 34
  # days up (2026-12-15) and swap filled; a week after that restart it was
  # back at 17 GB and about one core (2026-12-22). The `.noindex` work dirs
  # (github-runner.nix) took Spotlight out of the churn but not fseventsd.
  #
  # Restarting it gives the memory back. launchd owns it (com.apple.fseventsd,
  # KeepAlive) and starts a fresh one within a second. What a restart costs:
  # every FSEvents client gets a "must scan subdirectories" / history-dropped
  # event and rescans what it watches. Time Machine does a deeper scan on its
  # next backup, Spotlight rechecks its volumes, and file watchers (editors,
  # Dropbox-style sync, `fswatch`) miss the events of that second and rescan.
  # Nothing is lost, it only costs a rescan, so it runs when nobody is at the
  # Mac: Sunday 03:30, clear of the daily 04:00 docker prune and the 04:30
  # tmp sweep.
  restartFseventsd = pkgs.writeShellScript "fseventsd-restart" ''
    set -u
    before=$(/bin/ps -axo rss=,comm= | /usr/bin/awk '$2 ~ /fseventsd$/ {print $1}')
    /usr/bin/killall fseventsd
    sleep 5
    after=$(/bin/ps -axo pid=,comm= | /usr/bin/awk '$2 ~ /fseventsd$/ {print $1}')
    echo "$(/bin/date -u +%FT%TZ) restarted fseventsd: rss before ''${before:-?} KiB, new pid ''${after:-none}"
  '';
in
{
  launchd.daemons.fseventsd-restart = {
    command = "${restartFseventsd}";
    serviceConfig = {
      Label = "io.integratn.fseventsd-restart";
      StartCalendarInterval = [ { Weekday = 0; Hour = 3; Minute = 30; } ];
      ProcessType = "Background";
      StandardOutPath = "/var/log/fseventsd-restart.log";
      StandardErrorPath = "/var/log/fseventsd-restart.log";
    };
  };
}
