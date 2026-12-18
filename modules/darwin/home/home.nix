{ pkgs, username, lib, inputs, osConfig, ... }:
let
  homePackages = import ./packages.nix { inherit pkgs; };
  opencodeModule = import ./opencode/default.nix { inherit pkgs username lib inputs; };
  hermesModule = import ./hermes/default.nix { inherit pkgs username lib inputs; };
  remoteDevModule = import ./remote-dev.nix { inherit pkgs lib; };
  taildropModule = import ./taildrop.nix { inherit pkgs lib username; };
  dockerModule = import ./docker.nix { inherit pkgs lib username; };
  cyberdeckModule = import ./cyberdeck {
    inherit pkgs lib;
    hostname = osConfig.networking.hostName;
  };
in
lib.mkMerge [
  {
    home.username = username;
    home.homeDirectory = "/Users/${username}";

    # Keep this at the Home Manager version you started with.
    home.stateVersion = "24.11";

    programs.home-manager.enable = true;

    home.packages = homePackages;

    # The docker client's configuration and its CLI plugins: ./docker.nix.

    programs.git = {
      enable = true;
      settings = {
        user.name = "James Dreier";
        user.email = "james@integratn.io";
      };
    };

    programs.zsh = {
      enable = true;
      shellAliases = {
        ll = "eza -la";
        ls = "eza";
        grep = "rg";
      };
      # cq shell completion
      initContent = ''
        source <(cq completion zsh)
      '';
    };

    # Extra directories appended to PATH. nix-darwin's generated /etc/zprofile
    # does not run macOS's path_helper, so /etc/paths.d entries (notably
    # Homebrew's) never reach PATH on their own.
    home.sessionPath = [ "$HOME/.local/bin" "$HOME/go/bin" "/opt/homebrew/bin" ];
    # Environment variables for opencode integrations.
    home.sessionVariables = {
      # Path to the cq knowledge database — shared with the cq MCP server config.
      CQ_LOCAL_DB_PATH = "/Users/${username}/.local/share/cq/knowledge.db";
      # Enable Exa web search integration in opencode. Set to "" or remove to disable.
      OPENCODE_ENABLE_EXA = "1";
    };
  }

  opencodeModule
  hermesModule
  remoteDevModule
  taildropModule
  dockerModule
  # Dell iDRAC6 virtual console launcher (github.com/JamesAtIntegratnIO/idrac6-console).
  { home.packages = [ inputs.idrac6-console.packages.${pkgs.stdenv.hostPlatform.system}.default ]; }
  cyberdeckModule
]
