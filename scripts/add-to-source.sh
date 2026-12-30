#!/bin/zsh
# Adds a released IPA to source.json, the SideStore and AltStore source, as the newest version.
# The release workflow runs this; everything but the notes is read from the IPA itself.
# Usage: scripts/add-to-source.sh <released .ipa> <release tag> <source.json to change>
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
ipa="$1"; tag="$2"; source="$3"
tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT
unzip -q -o "$ipa" 'Payload/*.app/Info.plist' -d "$tmp"
plists=("$tmp"/Payload/*.app/Info.plist)
info="$tmp/info.json"
plutil -convert json -o "$info" "$plists[1]"
version="$(jq -r .CFBundleShortVersionString "$info")"
[[ "v$version" == "$tag" ]] || { echo "The app is $version but the tag is $tag" >&2; exit 1; }

# This version's part of the changelog, or what's still under "Unreleased". The stores show it as
# plain text, so its headings lose their marks.
section() { awk -v h="$1" '/^## /{on = ($2 == h); next} on' "$root/CHANGELOG.md" | sed -e 's/^### //' -e '/./,$!d'; }
notes="$(section "$version")"
[[ -n "$notes" ]] || notes="$(section Unreleased)"

# AltStore refuses an app whose privacy texts aren't all listed, so they come from the app too.
jq --slurpfile info "$info" --arg notes "$notes" --argjson size "$(stat -f %z "$ipa")" \
   --arg date "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
   --arg url "https://github.com/Ivorisnoob/openstream-apple/releases/download/$tag/$(basename "$ipa")" '
  $info[0] as $i
  | {version: $i.CFBundleShortVersionString, buildVersion: $i.CFBundleVersion, date: $date,
     localizedDescription: $notes, downloadURL: $url, size: $size, minOSVersion: $i.MinimumOSVersion} as $new
  | .apps[0] |= (
      .versions = [$new] + [.versions[] | select(.version != $new.version)]
      | .appPermissions.privacy = ($i | with_entries(select(.key | test("^NS.*UsageDescription$"))))
      # Older clients read the newest version from here.
      | . + {version: $new.version, versionDate: $date, versionDescription: $notes, downloadURL: $url, size: $size})
' "$source" > "$tmp/source.json"
mv "$tmp/source.json" "$source"
echo "source.json: added $version from $tag"
