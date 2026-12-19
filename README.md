# Parley

A small, stable, native macOS client for [Mumble](https://www.mumble.info) servers.
(Working name — see `PLAN.md` §10.)

See **[PLAN.md](PLAN.md)** for scope, architecture and milestones.

## Layout

```
App/                      SwiftUI app (thin)
Packages/ParleyKit/
  Protos/                 Mumble.proto, MumbleUDP.proto (verbatim from upstream)
  Sources/MumbleProto/    generated Swift (committed) — Tools/generate-proto.sh
  Sources/MumbleCore/     protocol, server model, crypto, transport
  Sources/MumbleAudio/    audio engine, Opus, jitter buffer, mixer
  Sources/COpus/          libopus 1.5.2 (vendored) — Tools/vendor-c-libs.sh
  Sources/COpusShim/      Swift-callable wrappers for opus ctl calls
  Sources/CSpeexJitter/   speexdsp 1.2.1 jitter buffer (vendored)
Tools/
  test-server/            docker compose: Mumble 1.4 (:64738) + latest (:64739)
    bots/                 sound-quality bots (profile `bots`)
project.yml               xcodegen project definition (the .xcodeproj is generated)
```

## Getting started

```sh
brew install xcodegen swiftlint            # swift-protobuf only needed to regenerate protos

# Core packages: build + tests
cd Packages/ParleyKit && swift test && cd -

# App
xcodegen generate
open Parley.xcodeproj

# Test servers (superuser password: parley-dev)
docker compose -f Tools/test-server/docker-compose.yml up -d

# Sound-quality bots: one per Opus bitrate (8–128 kbps), each looping the same
# audio in its own channel under "Sound quality". Plays the files in
# Tools/test-server/bots/audio/ (make-samples.sh adds a speech clip plus
# full-band public-domain piano and orchestra recordings), or a synthetic
# sweep/chord/noise track when that folder is empty.
Tools/test-server/bots/make-samples.sh
docker compose -f Tools/test-server/docker-compose.yml --profile bots up -d --build

# Integration tests against those servers (also adds + removes a temporary
# test certificate in the login keychain)
cd Packages/ParleyKit && PARLEY_INTEGRATION=1 swift test
```

## Logs

Parley writes to the macOS unified log under the subsystem `Parley` (categories `Session`,
`Network`, `Audio`): connects, disconnects with reason, timeouts, network path changes, audio
start/stop. Use the full path — in zsh, `log` is a shell builtin:

```sh
/usr/bin/log show --last 1h --predicate 'subsystem == "Parley"' --info   # past hour
/usr/bin/log stream --predicate 'subsystem == "Parley"' --info           # live
```

Add `--debug` to also see ping round-trip times (only while streaming).

## Updating dependencies

- **Protocol**: copy `src/Mumble.proto` + `src/MumbleUDP.proto` from upstream mumble into
  `Packages/ParleyKit/Protos/`, run `Tools/generate-proto.sh`. Keep the `swift-protobuf`
  package version ≥ the `protoc-gen-swift` version used. (Current protos: mumble `8a8c095a8`.)
- **Opus / speexdsp**: download release tarballs from downloads.xiph.org, verify SHA-256,
  run `Tools/vendor-c-libs.sh <opus-dir> <speexdsp-dir>`.

## Rules

- Swift 6 strict concurrency. No force unwraps / `try!` / `as!` (SwiftLint errors).
- The real-time audio thread never allocates, locks, or awaits.
- Parsers of server input must never crash on malformed data.

## Licences

Parley is licensed under the BSD 3-Clause licence, like Mumble itself. See `LICENSE`.

Third-party components and their licences:

| Component | Licence | Licence file |
|---|---|---|
| Opus 1.5.2 | BSD 3-Clause | `Packages/ParleyKit/Sources/COpus/COPYING` |
| Speex DSP 1.2.1 (jitter buffer) | BSD 3-Clause | `Packages/ParleyKit/Sources/CSpeexJitter/COPYING` |
| Mumble protocol definitions, ports of `PacketDataStream` and `CryptStateOCB2` | BSD 3-Clause | `Packages/ParleyKit/Protos/LICENSE` |
| swift-protobuf, swift-crypto (with BoringSSL), swift-certificates, swift-asn1 | Apache 2.0 | in each package |

`THIRD_PARTY_NOTICES.txt` collects all of them. The app bundles it (Help › Acknowledgements),
and the About window lists the components. After vendoring C libraries or updating Swift
packages, regenerate it with `Tools/generate-notices.sh`.

## Releasing

Push a tag: `git tag v0.2.0 && git push origin v0.2.0` (`v0.2.0-beta.1` makes a pre-release).
`.github/workflows/release.yml` tests, builds and signs Parley, publishes `Parley-<version>.zip`
as a GitHub release and updates the cask in [ksarink/homebrew-tap](https://github.com/ksarink/homebrew-tap):

```sh
brew install --cask ksarink/tap/parley
```

Each release zip carries a signed build-provenance attestation (Sigstore, via `actions/attest`),
so anyone can check it was built by this repository's release workflow from the tagged commit:

```sh
gh attestation verify Parley-0.2.0.zip --repo ksarink/parley \
  --signer-workflow ksarink/parley/.github/workflows/release.yml
```

Secrets, in the `release` environment (tags `v*` only):

| Secret | What |
|---|---|
| `SIGNING_P12_BASE64` | `base64 -i parley-signing.p12`: the self-signed "Parley Release Signing" certificate |
| `SIGNING_P12_PASSWORD` | its password |
| `HOMEBREW_TAP_DEPLOY_KEY` or `HOMEBREW_TAP_TOKEN` | write access to ksarink/homebrew-tap |

The fixed certificate keeps granted permissions (microphone, Accessibility) across updates; it
doesn't satisfy Gatekeeper, which needs a Developer ID (PLAN.md, M6): until then macOS asks
once ("Open Anyway"), and Homebrew carries that approval over to upgrades with the same signer. Locally, `Tools/make-dist.sh` signs with the certificate when it
is in your keychain (double-click the .p12), otherwise ad hoc.
To sign your Xcode builds with it too (permissions then survive rebuilds), copy
`Config/Signing.local.xcconfig.example` to `Config/Signing.local.xcconfig` and run `xcodegen generate`.
Allow `codesign` to use the key once ("Always Allow").
