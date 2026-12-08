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

libopus and speexdsp are BSD-licensed (see `COPYING` in their source dirs).
The Mumble protocol definitions are BSD-3-Clause (© The Mumble Developers).
