#!/usr/bin/env bash
# Archive, export, and upload a Sonde build to TestFlight (Internal group).
# Usage: scripts/ship-tf.sh <build-number>
#
# Configure signing/App Store Connect IDs via env vars or a gitignored
# `scripts/signing.local.env` file:
#   TUIST_DEVELOPMENT_TEAM=<Apple Team ID>
#   SONDE_ASC_APP_ID=<App Store Connect App ID>
#   SONDE_TF_GROUP_ID=<TestFlight Beta Group UUID>
#   SONDE_BUNDLE_ID=<optional bundle id, default: com.misotofu.sonde>
#   SONDE_PROVISIONING_PROFILE=<optional profile name, default: Sonde AppStore>
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="$(cd "$here/.." && pwd)"
if [[ -f "$here/signing.local.env" ]]; then
  # shellcheck disable=SC1091
  source "$here/signing.local.env"
fi

TEAM_ID="${TUIST_DEVELOPMENT_TEAM:-${SONDE_DEVELOPMENT_TEAM:-}}"
APP_ID="${SONDE_ASC_APP_ID:-}"
INTERNAL_GROUP="${SONDE_TF_GROUP_ID:-}"
BUNDLE_ID="${TUIST_BUNDLE_ID:-${SONDE_BUNDLE_ID:-com.misotofu.sonde}}"
PROFILE_NAME="${SONDE_PROVISIONING_PROFILE:-Sonde AppStore}"
SCHEME="Sonde"
WORKSPACE="Sonde.xcworkspace"

[[ -n "$TEAM_ID" ]] || { echo "missing TUIST_DEVELOPMENT_TEAM (set env or scripts/signing.local.env)" >&2; exit 64; }
[[ -n "$APP_ID" ]] || { echo "missing SONDE_ASC_APP_ID (set env or scripts/signing.local.env)" >&2; exit 64; }
[[ -n "$INTERNAL_GROUP" ]] || { echo "missing SONDE_TF_GROUP_ID (set env or scripts/signing.local.env)" >&2; exit 64; }
export TUIST_DEVELOPMENT_TEAM="$TEAM_ID"
export TUIST_BUNDLE_ID="$BUNDLE_ID"

build="${1:-}"
[[ "$build" =~ ^[0-9]+$ ]] || { echo "usage: scripts/ship-tf.sh <build-number>" >&2; exit 64; }

out="${TMPDIR:-/tmp}/sonde-tf-$build"
archive="$out/Sonde.xcarchive"
export_dir="$out/export"
export_options="$out/ExportOptions.plist"

cd "$repo"
project_build="$(sed -n 's/.*"CURRENT_PROJECT_VERSION": "\([0-9]*\)".*/\1/p' Project.swift)"
[[ "$project_build" == "$build" ]] || { echo "Project.swift has build $project_build, expected $build" >&2; exit 1; }

mkdir -p "$out"
sed \
  -e "s/YOUR_TEAM_ID/${TEAM_ID}/g" \
  -e "s/com.misotofu.sonde/${BUNDLE_ID}/g" \
  -e "s/Sonde AppStore/${PROFILE_NAME}/g" \
  "$here/ExportOptions.plist" > "$export_options"

tuist generate --no-open
rm -rf "$archive" "$export_dir"

xcodebuild archive \
  -workspace "$WORKSPACE" \
  -scheme "$SCHEME" \
  -configuration Release \
  -destination 'generic/platform=iOS' \
  -archivePath "$archive" \
  -skipPackagePluginValidation

xcodebuild -exportArchive \
  -archivePath "$archive" \
  -exportPath "$export_dir" \
  -exportOptionsPlist "$export_options"

asc publish testflight \
  --app "$APP_ID" \
  --ipa "$export_dir/Sonde.ipa" \
  --group "$INTERNAL_GROUP" \
  --wait \
  --output json | tee "$out/publish.json"
