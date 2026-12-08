#!/bin/bash
# Prints the Homebrew cask for a released version: render-cask.sh <version> <zip-sha256>.
# The release workflow writes it to Casks/parley.rb in the tap (github.com/ksarink/homebrew-tap).
set -euo pipefail
VERSION="${1:?version, e.g. 0.2.0}"
SHA256="${2:?sha256 of Parley-<version>.zip}"
[[ "$SHA256" =~ ^[0-9a-f]{64}$ ]] || { echo "Not a sha256: $SHA256" >&2; exit 1; }

cat <<CASK
cask "parley" do
  version "$VERSION"
  sha256 "$SHA256"

  url "https://github.com/ksarink/parley/releases/download/v#{version}/Parley-#{version}.zip"
  name "Parley"
  desc "Native client for Mumble voice chat servers"
  homepage "https://github.com/ksarink/parley"

  livecheck do
    url :url
    strategy :github_latest
  end

  depends_on arch: :arm64
  depends_on macos: ">= :sequoia"

  app "Parley.app"

  # Not signed with a Developer ID yet (PLAN.md, M6): without this, macOS blocks every new
  # version until "Open Anyway" in System Settings › Privacy & Security. Remove once notarized.
  postflight do
    system_command "/usr/bin/xattr",
                   args: ["-dr", "com.apple.quarantine", "#{appdir}/Parley.app"]
  end

  zap trash: [
    "~/Library/Application Support/Parley",
    "~/Library/Caches/de.flyingcodes.parley",
    "~/Library/HTTPStorages/de.flyingcodes.parley",
    "~/Library/Preferences/de.flyingcodes.parley.plist",
    "~/Library/Saved Application State/de.flyingcodes.parley.savedState",
  ]
end
CASK
