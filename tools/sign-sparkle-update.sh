#!/bin/bash
# Sign a packaged DMG and emit its appcast only after verification against the app's public key.
set +x
set -euo pipefail

sign_update=$1
plist=$2
dmg=$3
appcast=$4
key=${SPARKLE_PRIVATE_KEY:-}
unset SPARKLE_PRIVATE_KEY
tools_dir=$(cd "$(dirname "$0")" && pwd)

version=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$plist")
build=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$plist")
public_key=$(/usr/libexec/PlistBuddy -c 'Print :SUPublicEDKey' "$plist")
if [[ ! $version =~ ^[0-9]+\.[0-9]+\.[0-9]+$ || ! $build =~ ^[0-9]+$ ]]; then
  echo "Invalid app version or build number." >&2
  exit 1
fi

key=$(printf '%s' "$key" | LC_ALL=C tr -d '[:space:]')
if [[ ! $key =~ ^([A-Za-z0-9+/]{43}=|[A-Za-z0-9+/]{128})$ ]]; then
  echo "Missing or malformed Sparkle signing key." >&2
  exit 1
fi

umask 077
key_file=$(mktemp "${RUNNER_TEMP:-${TMPDIR:-/tmp}}/stickyside-sparkle-key.XXXXXX")
trap 'rm -f -- "$key_file"' EXIT
printf '%s' "$key" > "$key_file"
unset key

# Sparkle can include invalid key material in errors. Keep signer diagnostics out of CI logs.
if ! signature=$("$sign_update" --ed-key-file "$key_file" -p "$dmg" 2>/dev/null); then
  echo "Sparkle could not sign the DMG." >&2
  exit 1
fi
if ! "$sign_update" --ed-key-file "$key_file" --verify "$dmg" "$signature" >/dev/null 2>&1; then
  echo "Sparkle could not verify the DMG with the signing key." >&2
  exit 1
fi
rm -f -- "$key_file"

# Sparkle's CLI verifies with the signing key's own public key. Check what users actually have.
swift "$tools_dir/verify-sparkle-signature.swift" "$dmg" "$public_key" "$signature"
length=$(stat -f%z "$dmg")
pubdate=$(LC_ALL=C date -u '+%a, %d %b %Y %H:%M:%S GMT')
cat > "$appcast" <<XML
<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
  <channel>
    <title>随手贴 · StickySide 更新</title>
    <link>https://github.com/DeepCarry/dc-stickyside/releases</link>
    <description>随手贴 macOS 更新</description>
    <language>zh-CN</language>
    <item>
      <title>随手贴 $version</title>
      <sparkle:releaseNotesLink>https://github.com/DeepCarry/dc-stickyside/releases/tag/v$version</sparkle:releaseNotesLink>
      <pubDate>$pubdate</pubDate>
      <enclosure url="https://github.com/DeepCarry/dc-stickyside/releases/download/v$version/StickySide-$version.dmg" sparkle:version="$build" sparkle:shortVersionString="$version" sparkle:edSignature="$signature" length="$length" type="application/octet-stream" />
    </item>
  </channel>
</rss>
XML
