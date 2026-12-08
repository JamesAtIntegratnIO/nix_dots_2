_: prev:

{
  # Preserve the Mac's workaround for the a2a-sdk test failure on Darwin.
  a2a-sdk = prev.a2a-sdk.overrideAttrs (old: {
    postPatch = ''
      rm -f tests/e2e/push_notifications/test_default_push_notification_support.py
    ''
    + (old.postPatch or "");
  });

  # docker-sbx 0.55 ships as a signed Sbx.app, and its version check runs the
  # bundled `sbx version`. Once macOS has run a signed bundle it tags it with
  # com.apple.macl and App Management protects it, so the Nix daemon cannot
  # reset the bundle's metadata when it registers $out and the build fails
  # with "clearing flags of path …/Sbx.app: Operation not permitted" (an App
  # Management grant for determinate-nixd does not help). Run the check
  # against a copy in the build dir instead, so the bundle in $out is never
  # executed before it is in the store.
  docker-sbx = prev.docker-sbx.overrideAttrs (old: {
    preVersionCheck = (old.preVersionCheck or "") + ''
      mkdir -p "$TMPDIR/check"
      cp -R "$out/Applications/Sbx.app" "$TMPDIR/check/"
      versionCheckProgram="$TMPDIR/check/Sbx.app/Contents/MacOS/sbx"
    '';
  });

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
