#!/bin/bash
set -euo pipefail

signer=$1
tools_dir=$(cd "$(dirname "$0")" && pwd)
fixture=$(mktemp -d)
trap 'rm -rf -- "$fixture"' EXIT
export RUNNER_TEMP="$fixture"

# Public RFC 8032 test vector 1. This key is only for the regression test.
seed=$(printf '%s' 9d61b19deffd5a60ba844af492ec2cc44449c5697b326919703bac031cae7f60 | xxd -r -p | base64)
public_key=$(printf '%s' d75a980182b10ab7d54bfed3c964073a0ee172f3daa62325af021a68f707511a | xxd -r -p | base64)
dmg="$fixture/StickySide-1.2.3.dmg"
plist="$fixture/Info.plist"
appcast="$fixture/appcast.xml"
printf 'Sparkle signing test archive\n' > "$dmg"
cat > "$plist" <<PLIST
<plist version="1.0">
<dict>
  <key>CFBundleShortVersionString</key><string>1.2.3</string>
  <key>CFBundleVersion</key><string>42</string>
  <key>SUPublicEDKey</key><string>$public_key</string>
</dict>
</plist>
PLIST

SPARKLE_PRIVATE_KEY="$seed" bash "$tools_dir/sign-sparkle-update.sh" "$signer" "$plist" "$dmg" "$appcast"
signature=$(python3 - "$appcast" "$dmg" <<'PY'
import os
import sys
import xml.etree.ElementTree as ET

appcast, dmg = sys.argv[1:]
item = ET.parse(appcast).find("./channel/item")
assert item.findtext("description") == "随手贴 1.2.3 更新已准备就绪。"
assert item.find("{*}releaseNotesLink") is None
enclosure = item.find("enclosure")
namespace = "{http://www.andymatuschak.org/xml-namespaces/sparkle}"
assert enclosure.get("url").endswith("/v1.2.3/StickySide-1.2.3.dmg")
assert enclosure.get(namespace + "version") == "42"
assert enclosure.get(namespace + "shortVersionString") == "1.2.3"
assert int(enclosure.get("length")) == os.path.getsize(dmg)
print(enclosure.attrib[namespace + "edSignature"])
PY
)

swift "$tools_dir/verify-sparkle-signature.swift" "$dmg" "$public_key" "$signature"

printf 'changed\n' >> "$dmg"
if swift "$tools_dir/verify-sparkle-signature.swift" "$dmg" "$public_key" "$signature" >/dev/null 2>&1; then
  echo "A modified DMG unexpectedly passed signature verification." >&2
  exit 1
fi

# A public key accidentally entered in the secret looks exactly like a seed in base64.
if SPARKLE_PRIVATE_KEY="$public_key" bash "$tools_dir/sign-sparkle-update.sh" \
    "$signer" "$plist" "$dmg" "$fixture/wrong-key.xml"; then
  echo "A mismatched signing key unexpectedly passed." >&2
  exit 1
fi
test ! -e "$fixture/wrong-key.xml"
if compgen -G "$fixture/stickyside-sparkle-key.*" >/dev/null; then
  echo "A temporary signing key was left behind." >&2
  exit 1
fi
echo "Sparkle signing regression checks passed."
