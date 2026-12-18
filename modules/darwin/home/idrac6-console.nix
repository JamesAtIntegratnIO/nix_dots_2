{ pkgs, lib, ... }:

# iDRAC6 (Dell 11th-gen PowerEdge, e.g. the R710) only offers its virtual
# console as a Java Web Start file (viewer.jnlp…), and macOS has no javaws.
# This opens the newest one from ~/Downloads directly: it fetches the viewer
# jar from the iDRAC and runs it on Java 8 with the old TLS and certificate
# algorithms re-allowed, because iDRAC6 firmware speaks nothing newer.
# The .jnlp carries a short-lived login token, so click "Launch Virtual
# Console" first and run this straight after.
let
  java = "${pkgs.zulu8}/bin/java";
  weakSecurity = pkgs.writeText "idrac6-weak.security" ''
    jdk.tls.disabledAlgorithms=
    jdk.certpath.disabledAlgorithms=
    jdk.jar.disabledAlgorithms=
  '';
  parseJnlp = pkgs.writeText "idrac6-parse-jnlp.py" ''
    import json, ssl, sys, urllib.request
    import xml.etree.ElementTree as ET

    jnlp, jar_out = sys.argv[1], sys.argv[2]
    root = ET.parse(jnlp).getroot()
    base = (root.get("codebase") or "").rstrip("/")
    href = next(e.get("href") for e in root.iter("jar"))
    url = href if href.startswith("http") else base + "/" + href.lstrip("/")

    ctx = ssl.create_default_context()
    ctx.check_hostname = False
    ctx.verify_mode = ssl.CERT_NONE
    ctx.set_ciphers("DEFAULT:@SECLEVEL=0")
    with open(jar_out, "wb") as f:
        f.write(urllib.request.urlopen(url, context=ctx).read())

    app = next(root.iter("application-desc"))
    print(app.get("main-class"))
    for a in app.iter("argument"):
        print(a.text)
  '';
  idrac6Console = pkgs.writeShellApplication {
    name = "idrac6-console";
    runtimeInputs = [ pkgs.python3 pkgs.coreutils ];
    text = ''
      if [[ $# -gt 1 ]]; then
        echo "Usage: idrac6-console [viewer.jnlp] (default: newest ~/Downloads/viewer.jnlp*)" >&2
        exit 2
      fi
      jnlp="''${1:-}"
      if [[ -z $jnlp ]]; then
        jnlp="$(/bin/ls -t "$HOME"/Downloads/viewer.jnlp* 2>/dev/null | head -1 || true)"
      fi
      if [[ -z $jnlp || ! -f $jnlp ]]; then
        echo "No viewer.jnlp found; click Launch Virtual Console in the iDRAC web UI first." >&2
        exit 1
      fi
      work="$(mktemp -d)"
      trap 'rm -rf "$work"' EXIT
      mapfile -t launch < <(python3 -I ${parseJnlp} "$jnlp" "$work/avctKVM.jar")
      ${java} -Djava.security.properties=${weakSecurity} \
        -cp "$work/avctKVM.jar" "''${launch[0]}" "''${launch[@]:1}"
    '';
  };
in
{
  home.packages = [ idrac6Console ];
}
