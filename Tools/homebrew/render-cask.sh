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
  depends_on macos: :sequoia

  app "Parley.app"

  zap trash: [
    "~/Library/Application Support/Parley",
    "~/Library/Caches/de.flyingcodes.parley",
    "~/Library/HTTPStorages/de.flyingcodes.parley",
    "~/Library/Preferences/de.flyingcodes.parley.plist",
    "~/Library/Saved Application State/de.flyingcodes.parley.savedState",
  ]

  # Signed with a fixed, self-signed certificate (no Developer ID yet, PLAN.md, M6): macOS asks
  # once. Upgrades keep that approval, as Homebrew checks the new version has the same signer.
  caveats <<~EOS
    Parley isn't notarized yet. The first time, macOS blocks it: open
    System Settings › Privacy & Security and click "Open Anyway".
    Later upgrades keep that approval.
  EOS
end
CASK
