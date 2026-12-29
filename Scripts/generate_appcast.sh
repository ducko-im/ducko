#!/usr/bin/env bash
# Add the zip that release.sh built to appcast.xml, with its release notes from CHANGELOG.md.
set -euo pipefail

ROOT=$(cd "$(dirname "$0")/.." && pwd)
source "$ROOT/version.env"

KEY_FILE=${1:?usage: generate_appcast.sh <sparkle-private-key-file>}
export MARKETING_VERSION=${MARKETING_VERSION:-$(git describe --tags --abbrev=0 2>/dev/null || echo "0.0.0")}

RELEASE_DIR=$(mktemp -d "${TMPDIR:-/tmp}/ducko-appcast-XXXXXX")
trap 'rm -rf "$RELEASE_DIR"' EXIT

# generate_appcast finds the notes by the zip's name.
cp "$ROOT/${APP_NAME}-${MARKETING_VERSION}.zip" "$RELEASE_DIR/"
"$ROOT/Scripts/release_notes.sh" "$MARKETING_VERSION" > "$RELEASE_DIR/${APP_NAME}-${MARKETING_VERSION}.md"

# `-o` pins the output name (otherwise Sparkle derives it from SUFeedURL.lastPathComponent)
# and updates the checked-out appcast.xml in place. `--maximum-versions 0` keeps every earlier
# release in the feed, where the default keeps three.
"$ROOT/.build/artifacts/sparkle/Sparkle/bin/generate_appcast" \
  --ed-key-file "$KEY_FILE" \
  --maximum-versions 0 \
  --embed-release-notes \
  --download-url-prefix "https://github.com/ducko-im/ducko/releases/download/${MARKETING_VERSION}/" \
  -o "$ROOT/appcast.xml" \
  "$RELEASE_DIR"

python3 - "$ROOT/appcast.xml" <<'PY'
import os
import sys
import xml.etree.ElementTree as ET
ns = {"sparkle": "http://www.andymatuschak.org/xml-namespaces/sparkle"}
items = ET.parse(sys.argv[1]).findall("channel/item")
current = [item for item in items if item.findtext("sparkle:shortVersionString", namespaces=ns) == os.environ["MARKETING_VERSION"]]
assert len(current) == 1, "Expected one new release item"
# Sparkle infers hardware requirements from the packaged Mach-O.
assert current[0].findtext("sparkle:hardwareRequirements", namespaces=ns) == "arm64", "Missing Apple Silicon update requirement"
assert current[0].findtext("description", "").strip(), "Missing release notes"
# With a key that doesn't match the app's SUPublicEDKey, generate_appcast only warns and leaves the signature out.
assert current[0].find("enclosure").get(f"{{{ns['sparkle']}}}edSignature"), "Missing signature: the private key does not match SUPublicEDKey"
PY
