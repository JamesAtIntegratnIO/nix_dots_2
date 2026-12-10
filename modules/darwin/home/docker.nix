{ pkgs, lib, username, ... }:

# The docker client's configuration, kept out of the macOS keychain.
#
# ~/.docker/config.json said credsStore "osxkeychain", so every pull of a
# private image asked docker-credential-osxkeychain for the login. The keychain
# trusts that helper by its code signature, and every nixpkgs bump rebuilds it
# at a new store path, so the first `get` after an update raises a "allow
# access" dialog on the Mac's screen and blocks until somebody clicks it. On
# 2026-12-10 one of those held a specmarshal sandbox pull for four and a half
# hours (01:26 to 05:54) while nobody was at the desk. The service, SSH, tmux
# and Remote Control sessions all hit it: none of them can answer a GUI dialog.
#
# So the client reads a configuration of its own, in dockerConfig, whose logins
# are plain entries in config.json (0600), and the keychain helper is no longer
# installed. docker-registry-login below fills those entries, ghcr.io's from
# 1Password and registry.integratn.io's from the Specmarshal license.
#
# The client only falls back to the keychain when config.json names no
# credential store and holds no auths at all: an empty `{}` still uses
# osxkeychain. The activation below keeps an entry for each registry there, so
# even before the first login nothing reaches for the keychain, and with the
# helper gone a stray credsStore fails at once instead of waiting on a dialog.
let
  home = "/Users/${username}";
  dockerConfig = "${home}/.config/docker";
  legacyConfig = "${home}/.docker";

  # The registries specmarshal pulls from that refuse anonymous pulls, checked
  # on 2026-12-10: registry.integratn.io (the sandbox-internal images) and
  # ghcr.io (the private orchestrator). docker.io is pulled anonymously.
  registries = [ "ghcr.io" "registry.integratn.io" ];

  # The ghcr.io login: a classic PAT with read:packages for this user, kept in
  # the homelab vault.
  ghcrUser = "JamesAtIntegratnIO";
  ghcrToken = "op://homelab/github-packages-token/credential";

  # Enforced on every activation: no credential store or helper, an auths
  # entry for each registry (an entry that already holds a login wins), and
  # the colima context, which lives with the other contexts linked below.
  normalise = pkgs.writeText "docker-config.jq" ''
    del(.credsStore, .credHelpers)
    | .auths = (${builtins.toJSON (lib.genAttrs registries (_: { }))} + (.auths // {}))
    | .currentContext = (.currentContext // "colima")
  '';

  # Run by hand, at the desk, once and again whenever a token rotates. op asks
  # 1Password to approve the read, which is why this is not a launchd job: the
  # desktop integration needs somebody there, and a service account token
  # would be one more credential on disk that can read the whole vault.
  registryLogin = pkgs.writeShellApplication {
    name = "docker-registry-login";
    runtimeInputs = [ pkgs.docker-client ];
    text = ''
      export DOCKER_CONFIG=${dockerConfig}

      if ! command -v op >/dev/null; then
        echo "docker-registry-login: the 1Password CLI (op) is not on PATH" >&2
        exit 1
      fi
      token=$(op read ${lib.escapeShellArg ghcrToken})
      printf '%s' "$token" | docker login ghcr.io --username ${ghcrUser} --password-stdin
      unset token

      # registry.integratn.io takes the Specmarshal license key as its
      # password, and the key lives in ~/.specmarshal/license, not in
      # 1Password. specmarshal logs the client in with it itself.
      if command -v specmarshal >/dev/null; then
        specmarshal license login
      else
        echo "docker-registry-login: specmarshal is not on PATH; run \`specmarshal license login\` once it is" >&2
        exit 1
      fi
    '';
  };
in
{
  home.packages = [ registryLogin ];

  # Every zsh, login or not, sources the session variables, so the service a
  # session starts with nohup, SSH and Remote Control sessions and tmux all get
  # it. A shell that was already running keeps the old value until it is
  # restarted.
  home.sessionVariables.DOCKER_CONFIG = dockerConfig;

  # The client looks for subcommands like `docker compose` in
  # $DOCKER_CONFIG/cli-plugins, not on PATH. The ~/.docker copies stay for
  # anything that still runs without DOCKER_CONFIG.
  home.file = lib.genAttrs
    (lib.concatMap (dir: [ "${dir}/cli-plugins/docker-compose" "${dir}/cli-plugins/docker-buildx" ]) [ ".config/docker" ".docker" ])
    (path: {
      force = true;
      source =
        if lib.hasSuffix "docker-compose" path
        then "${pkgs.docker-compose}/libexec/docker/cli-plugins/docker-compose"
        else "${pkgs.docker-buildx}/libexec/docker/cli-plugins/docker-buildx";
    });

  # config.json is the client's to write (docker login rewrites it), so it is
  # kept up here rather than linked from the store. contexts (colima's
  # endpoint) and buildx (the talos-bx and multi builders) are shared with
  # ~/.docker by link, so moving the configuration loses neither.
  home.activation.dockerConfig = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
    run mkdir -p ${dockerConfig}
    run chmod 0700 ${dockerConfig}
    for shared in contexts buildx; do
      if [ ! -e ${dockerConfig}/$shared ] && [ -d ${legacyConfig}/$shared ]; then
        run ln -s ${legacyConfig}/$shared ${dockerConfig}/$shared
      fi
    done
    config=${dockerConfig}/config.json
    if [ -z "''${DRY_RUN:-}" ]; then
      [ -s "$config" ] || echo '{}' > "$config"
      tmp=$(mktemp ${dockerConfig}/.config.json.XXXXXX)
      if ${pkgs.jq}/bin/jq -f ${normalise} "$config" > "$tmp"; then
        chmod 0600 "$tmp"
        mv "$tmp" "$config"
      else
        rm -f "$tmp"
        echo "docker config: $config is not JSON; left as it is" >&2
      fi
    fi
  '';
}
