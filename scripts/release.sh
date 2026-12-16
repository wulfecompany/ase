#!/bin/bash
# Publishes a new version that installed copies of Ase will auto-update to.
#
#   1. Add a "## x.y.z — date" section at the top of CHANGELOG.md and commit everything.
#   2. scripts/release.sh x.y.z
#
# Steps: bump the version in Info.plist → build & sign → privacy check → zip → sign the zip with
# the Sparkle key in this Mac's keychain → write appcast.xml (notes from CHANGELOG.md) → rebuild
# docs/changelog.html → commit + tag → upload the zip as a GitHub Release → push main (which makes
# the new appcast and help pages live).
set -euo pipefail
cd "$(dirname "$0")/.."

VERSION="${1:?usage: scripts/release.sh <version>}"
REPO="wulfecompany/ase"
PLIST="Resources/Info.plist"
# Pushes and releases go to the wulfecompany account, whichever gh account is active.
export GH_TOKEN="$(gh auth token --user wulfecompany)"

if [[ -n "$(git status --porcelain)" ]]; then
  echo "error: commit or stash your changes first." >&2
  exit 1
fi
if git rev-parse -q --verify "refs/tags/v$VERSION" >/dev/null; then
  echo "error: v$VERSION already exists." >&2
  exit 1
fi
NOTES_HTML=$(scripts/build-docs.py --notes "$VERSION") # fails if CHANGELOG.md has no section for it

./scripts/setup-sparkle-tools.sh

BUILD=$(( $(/usr/libexec/PlistBuddy -c "Print CFBundleVersion" "$PLIST") + 1 ))
/usr/libexec/PlistBuddy -c "Set CFBundleShortVersionString $VERSION" "$PLIST"
/usr/libexec/PlistBuddy -c "Set CFBundleVersion $BUILD" "$PLIST"

./build.sh

# Privacy check: refuse to publish if the app contains anything identifying this Mac.
LEAKS=$(find build/Ase.app -type f -print0 | xargs -0 strings -a 2>/dev/null \
  | grep -F -i -e "$HOME" -e "/Users/$(whoami)" -e "$(scutil --get LocalHostName)" \
              -e "$(scutil --get ComputerName)" | head -5 || true)
if [[ -n "$LEAKS" ]]; then
  echo "error: the built app contains identifying text, not publishing:" >&2
  echo "$LEAKS" >&2
  git checkout -- "$PLIST"
  exit 1
fi

mkdir -p releases
ZIP="releases/Ase-$VERSION.zip"
rm -f "$ZIP"
# No extended attributes / resource forks: they can carry download-origin metadata.
ditto -c -k --norsrc --noextattr --noqtn --keepParent build/Ase.app "$ZIP"

# Prints: sparkle:edSignature="…" length="…"
SIGNATURE=$(./tools/sparkle/bin/sign_update "$ZIP")
URL="https://github.com/$REPO/releases/download/v$VERSION/Ase-$VERSION.zip"
PUBDATE=$(LC_ALL=C date -u "+%a, %d %b %Y %H:%M:%S +0000")

cat > appcast.xml <<XML
<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
  <channel>
    <title>Ase</title>
    <item>
      <title>Version $VERSION</title>
      <pubDate>$PUBDATE</pubDate>
      <sparkle:version>$BUILD</sparkle:version>
      <sparkle:shortVersionString>$VERSION</sparkle:shortVersionString>
      <sparkle:minimumSystemVersion>14.0</sparkle:minimumSystemVersion>
      <sparkle:fullReleaseNotesLink>https://wulfecompany.github.io/ase/changelog.html</sparkle:fullReleaseNotesLink>
      <description><![CDATA[$NOTES_HTML]]></description>
      <enclosure url="$URL" $SIGNATURE type="application/octet-stream"/>
    </item>
  </channel>
</rss>
XML

scripts/build-docs.py
git add "$PLIST" appcast.xml docs/changelog.html
git commit -q -m "Release $VERSION"
git tag "v$VERSION"

# Upload the zip before the appcast goes live, so updaters never see a missing file.
git push -q origin "v$VERSION"
RELEASE_NOTES=$(awk -v v="$VERSION" '$0 ~ "^## "v" " {f=1; next} /^## / {f=0} f' CHANGELOG.md)
gh release create "v$VERSION" "$ZIP" --repo "$REPO" --verify-tag \
  --title "Ase $VERSION" --notes "$RELEASE_NOTES

**Install:** download Ase-$VERSION.zip below, unzip, drag Ase to Applications. First time only: see [Install](https://wulfecompany.github.io/ase/#install). Already installed? Ase updates itself."
git push -q origin main

echo "Released $VERSION (build $BUILD). Installed copies will pick it up on their next update check."
