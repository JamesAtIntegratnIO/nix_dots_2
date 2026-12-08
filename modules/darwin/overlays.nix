_: prev:

{
  # Preserve the Mac's workaround for the a2a-sdk test failure on Darwin.
  a2a-sdk = prev.a2a-sdk.overrideAttrs (old: {
    postPatch = ''
      rm -f tests/e2e/push_notifications/test_default_push_notification_support.py
    ''
    + (old.postPatch or "");
  });

  # docker-sbx 0.55 ships as a signed Sbx.app. Its install check runs the
  # bundled `sbx --version`, and once macOS has run a signed bundle it tags
  # it with com.apple.macl and App Management protects it. The Nix daemon
  # then cannot reset the bundle's metadata when it registers the output,
  # and the build fails with "clearing flags of path …/Sbx.app: Operation
  # not permitted", even when determinate-nixd holds App Management.
  # Skipping the check leaves the bundle untouched until it is in the store.
  docker-sbx = prev.docker-sbx.overrideAttrs { doInstallCheck = false; };

  lmstudio = prev.lmstudio.overrideAttrs (
    _:
    let
      version = "0.4.25-1";
    in
    {
      inherit version;

      src = prev.fetchurl {
        url = "https://installers.lmstudio.ai/darwin/arm64/${version}/LM-Studio-${version}-arm64.dmg";
        sha256 = "sha256-i6uFfD0pAOFKtGQ18NFHHeBo8WXnYbucF3CT6KJeF3Q=";
      };
    }
  );
}
