# Native macOS Mumble Client — Implementation Plan

Working name: **Parley** (placeholder — rename before release; avoid "Mumble" in the product name to stay clear of trademark issues).

Goal: a **small, stable, native** Mumble client for macOS. Do fewer things than the official client, but do them flawlessly.

Reference sources (local):
- `mumble/src/Mumble.proto`, `mumble/src/MumbleUDP.proto` — wire protocol
- `mumble/src/MumbleProtocol.{h,cpp}` — voice packet encode/decode, legacy vs. protobuf
- `mumble/src/crypto/CryptStateOCB2.cpp` — UDP encryption
- `mumble/src/mumble/AudioOutputSpeech.cpp` — jitter buffer + decode pipeline
- `mumble/src/mumble/ServerHandler.cpp` — connection lifecycle, UDP/TCP fallback
- `mumblekit/` — Obj-C reference only; **not** used as a dependency

---

## 1. Scope

### In scope (v1.0)
- Server list (favourites, stored locally), connect with username/password, optional access tokens
- Client certificate: generate self-signed, or import `.p12` from desktop Mumble; stored as an owner-only `.p12` in Application Support, loaded memory-only (the login keychain refuses ad-hoc signed builds the key)
- Channel tree with users, live talking indicators, mute/deaf/self-mute/self-deaf state, comments (plain text)
- Join channel (click / drag self)
- Voice: Opus, push-to-talk (global hotkey) **or** voice activity detection, continuous mode
- Self mute / self deafen; per-user local volume & local mute
- Channel text chat (plain text + basic HTML stripped/sanitised rendering)
- UDP voice with encrypted OCB2-AES128, automatic fallback to TCP tunnel
- Reconnect on network change / sleep-wake
- Input/output device selection, follows system default, handles hot-plug (AirPods etc.)
- Menu bar extra (status + mute/deafen)
- Server certificate trust-on-first-use (TOFU) with fingerprint prompt

### Explicitly out of scope (maybe later)
- ACL / group editing, ban list editing, registration management beyond self-register
  (kick/ban and simple channel passwords are in M4.5)
- Plugins, positional audio, overlay
- Reordering channels by drag and drop (moving *into* a channel works). Work in progress on
  branch `wip/channel-reorder`: SwiftUI's List re-installs a row's drop target on every
  redraw, so drops get lost; probably needs an AppKit outline view or List's own `onMove`
- Whisper/shout targets (VoiceTarget) — v1.1 candidate
- Channel listeners — v1.1 candidate
- CELT / Speex codecs, deliberately: Opus only, like desktop Mumble 1.5 and later, which
  (reportedly) dropped CELT. Old codecs only matter when a client from before 1.2.4 (2013)
  without Opus joins: the server then asks everyone to switch to CELT, which only clients up
  to 1.4 follow. CELT 0.7.1 is an unmaintained experimental codec (licence fine: BSD, Xiph)
  that would decode audio from strangers; not worth it. Parley shows a warning when the
  server switches away from Opus; admins can prevent it with `opusthreshold=0`
- File sending, recording (rich text and images in chat are done)
- iOS/iPadOS (architecture keeps it possible: core package is platform-agnostic)

### Compatibility target
- Servers: Mumble/murmur **1.4.x and 1.5+/1.6** (both voice formats). 1.3 likely works via legacy path but not a target.
- macOS **15 Sequoia+** (Observation, modern SwiftUI, `MenuBarExtra`, `Synchronization` atomics for the lock-free audio path).
- Apple Silicon. Intel (universal binary): undecided, later.

---

## 2. Architecture

```
┌─────────────────────────────── App (SwiftUI) ───────────────────────────────┐
│ ServerListView · ChannelTreeView · ChatView · SettingsView · MenuBarExtra   │
│                 ▲ @Observable view models (MainActor)                       │
└─────────────────┼───────────────────────────────────────────────────────────┘
                  │ AsyncStream<ServerEvent> / snapshots
┌─────────────────┴──────────── MumbleCore (Swift package) ────────────────────┐
│ Session (actor) ── orchestrates everything for one server connection        │
│   ├─ ControlChannel   TLS/TCP via Network.framework, framing, protobuf      │
│   ├─ VoiceTransport   UDP (NWConnection) + CryptStateOCB2, TCP-tunnel fallback│
│   ├─ ServerModel      channels/users/permissions; pure value types          │
│   ├─ VoiceCodec       legacy + protobuf voice packet encode/decode          │
│   └─ PingScheduler    TCP + UDP pings, UDP health → fallback decisions      │
├──────────────────────────── MumbleAudio (Swift package) ─────────────────────┤
│ AudioEngine: AVAudioEngine + voice processing IO (AEC, NS, AGC)             │
│   ├─ CapturePipeline  48 kHz mono → 10/20 ms frames → VAD/PTT gate → Opus  │
│   └─ PlaybackMixer    per-user JitterBuffer → Opus decode → mix → output    │
├──────────────────────────── C dependencies (SwiftPM binary/targets) ─────────┤
│ libopus · speexdsp (jitter buffer only)                                     │
└──────────────────────────────────────────────────────────────────────────────┘
```

### Design rules (these are what make it "stable")
1. **Swift 6 strict concurrency on** from day one. Every mutable state lives in an actor or on MainActor. No locks except inside the real-time audio path.
2. **Real-time audio thread never allocates, locks or calls Swift async.** Communication with it goes through lock-free SPSC ring buffers (preallocated).
3. **Pure, testable core.** `ServerModel`, `VoiceCodec`, `CryptStateOCB2`, framing — pure functions/value types with unit tests. Network and audio are thin shells around them.
4. **Every failure path is a state transition, never a crash.** No `!` force unwraps / `try!` in core (enforced by SwiftLint rule). Malformed server data → log + ignore/disconnect.
5. **Fuzz the parsers** (framing, voice packets, protobuf input) — a server can send garbage.
6. Minimal dependencies: `swift-protobuf`, `swift-certificates` + `swift-crypto` (Apple), libopus, speexdsp. Nothing else.

---

## 3. Protocol details to implement

### 3.1 Control channel (TCP/TLS, default port 64738)
- `NWConnection` with `NWProtocolTLS.Options`: client identity (`sec_identity_t`, from the memory-only `.p12` import), custom verify block for TOFU (accept self-signed; compare SHA-1/SHA-256 fingerprint with stored value; prompt on first use/change).
- Framing: `[UInt16 BE type][UInt32 BE length][protobuf payload]`. Message type IDs = order of messages in `Mumble.proto` (Version=0, UDPTunnel=1, Authenticate=2, Ping=3, Reject=4, ServerSync=5, …). Max length guard (e.g. 8 MiB) → disconnect.
- Handshake:
  1. Send `Version` with **both** `version_v1` (legacy `major<<16 | minor<<8 | patch`) and `version_v2` (`major<<48 | minor<<32 | patch<<16`), `release`, `os`, `os_version`.
  2. Send `Authenticate` (username, password, tokens, `opus = true`).
  3. Receive `CryptSetup` (key, client_nonce, server_nonce) → init OCB2.
  4. Receive `ChannelState`* / `UserState`* → build model. `ServerSync` (our session id, welcome text, max bandwidth) → connected.
  5. `CodecVersion` (ensure opus), `ServerConfig`, `PermissionQuery` handled; `SuggestConfig` ignored or shown.
- Negotiated protocol version = min(ours, server's) → choose legacy vs protobuf voice format (cutoff **1.5.0**).
- TCP `Ping` every 5 s (include good/late/lost/resync stats from crypt state). Server disconnects after ~30 s silence.
- `CryptSetup` with empty fields from server = resync request → reply with our `client_nonce`; we send empty `CryptSetup` when decrypt failures pile up.
- `Reject` → map to user-facing errors (wrong password, username in use, server full, wrong cert…).

### 3.2 Voice transport
- **UDP**: `NWConnection(.udp)` to same host/port. Each datagram = OCB2-encrypted (4-byte header: 1 byte IV + 3 byte tag).
- **TCP tunnel**: unencrypted (TLS already) voice packet inside `UDPTunnel` message.
- Strategy: start on TCP tunnel; send UDP pings; once a UDP ping reply arrives → switch voice to UDP. If no UDP reply for ~X s → fall back to tunnel. Always accept incoming voice from both.
- **Voice packet formats**
  - Protobuf (≥1.5.0): first byte = type (0 = Audio, 1 = Ping), rest = `MumbleUDP.Audio` / `MumbleUDP.Ping`. Use `is_terminator`, `frame_number`, `sender_session`, `context`, `volume_adjustment`.
  - Legacy (<1.5.0): header byte `type<<5 | target`; type 4 = Opus; then varint (Mumble's own varint encoding, **not** protobuf varint) session, sequence, Opus length (bit 13 = terminator), payload, optional positional floats. Ping type 1 = varint timestamp.
  - Port `PacketDataStream` varint encoding exactly; unit-test against bytes produced by `MumbleProtocol.cpp`.

### 3.3 CryptStateOCB2
- Port `crypto/CryptStateOCB2.cpp` to Swift using CommonCrypto AES-128-ECB single-block encrypt/decrypt as primitive.
- Must reproduce: IV increment/rollback logic, `decrypt_history` replay window (256), good/late/lost counters, and the **XEX\* attack mitigation** (`flipABit` / last-block handling in `ocb_encrypt`/`ocb_decrypt`).
- Test vectors: build a tiny C++ harness against the original `CryptStateOCB2.cpp` (OpenSSL) to generate encrypt/decrypt vectors + IV-wrap scenarios; assert Swift output byte-identical.

### 3.4 Certificates
- Generate: P-256 or RSA-2048 key (desktop Mumble uses RSA-2048 — use RSA for maximum server compatibility), self-signed X.509 with `swift-certificates`, CN = username, 20y validity. Store as `.p12` (PBES2/AES-256 key bag; macOS ignores plain key bags) in `~/Library/Application Support/Parley/identity.p12`, mode 0600.
- Import: `.p12` from Mumble desktop (Settings → Certificate → export) via `SecPKCS12Import`.
- Export: `.p12` so the user can move identity back.
- Certificate hash is how servers recognise registered users → losing it = losing registration. Back it up prominently.

---

## 4. Audio design

### 4.1 Engine
- `AVAudioEngine`, `inputNode.setVoiceProcessingEnabled(true)` → Apple AEC + noise suppression + AGC (replaces speexdsp preprocess). Toggle in settings ("Voice processing", default on; off for audiophile/headset users).
- Note: voice processing ducks other audio by default → set `voiceProcessingOtherAudioDuckingConfiguration` to minimal.
- Format: 48 kHz mono Float32 internally; convert with `AVAudioConverter` if hardware differs.
- Device selection via CoreAudio `AudioObject` APIs (list devices, set on engine's `AUAudioUnit`), observe `kAudioHardwarePropertyDevices` + `AVAudioEngineConfigurationChange` → rebuild graph gracefully.

### 4.2 Capture
- Tap input → ring buffer → encoder task assembles **10 ms frames (480 samples)**; Opus packet = 2 frames (20 ms default, configurable 10/20/40/60).
- Opus encoder: `OPUS_APPLICATION_VOIP`, bitrate from settings clamped to server `max_bandwidth`, in-band FEC off (Mumble doesn't use it), DTX off.
- Transmit modes: PTT, VAD (energy-based with hysteresis + 200 ms hold; Apple VP doesn't expose speech probability — RMS dBFS threshold with level meter UI is enough), continuous.
- On transmit stop: send a terminator packet.
- Sequence/frame_number increments per 10 ms frame.

### 4.3 Playback
- Per remote user: `UserVoiceStream` = speexdsp `JitterBuffer` (keyed by frame_number, timestamp in 10 ms units) + Opus decoder (+ PLC on missing packet via `opus_decode(NULL)`).
- One `AVAudioSourceNode` render callback pulls 10 ms chunks from every active stream, mixes, applies per-user volume and server `volume_adjustment`, soft-clips.
- Jitter buffer access from render thread: speexdsp jitter buffer isn't lock-free → feed packets via SPSC ring buffer per user, the render thread is the only one touching the jitter buffer. (This is exactly where many client crashes originate — design it carefully.)
- Streams with no data for N ms → marked "not talking" (drives UI indicator through a lock-free flag read at 30 Hz by UI).
- Global deafen = render silence + tell server (`UserState.self_deaf`).

### 4.4 Bluetooth caveat
- Using an AirPods mic forces HFP (low quality output). Show a hint; allow "use built-in mic, AirPods for output" quick option.

---

## 5. App / UI

- **Main window** (NavigationSplitView): sidebar = channel tree (OutlineGroup), detail = chat + channel description. Toolbar: mute, deafen, PTT indicator, connection quality (ping ms, UDP/TCP badge).
- **Server list** sheet/window: add/edit/delete favourites, live ping + user count via UDP ping (protobuf ping with `request_extended_information`, legacy 12-byte ping fallback).
- **Menu bar extra**: connected server, talking users, mute/deafen toggles, disconnect.
- **Settings** (Settings scene): Audio (devices, transmit mode, VAD threshold with live meter, quality, voice processing toggle), Shortcuts (PTT, toggle mute, toggle deafen), Certificate (generate/import/export), Notifications.
- **Global shortcuts**: PTT needs key-down/key-up while app is in background → `CGEventTap` listen-only (requires Input Monitoring permission). Onboarding screen explaining the permission. Alternative non-permission mode: Carbon `RegisterEventHotKey` for toggle-style shortcuts (mute/deafen) — no key-up so not usable for PTT, but works without permissions.
- Sounds: short system-like sounds for user join/leave, PTT on/off (optional).
- Notifications (`UserNotifications`) for private messages / mentions when app not focused.
- Accessibility: VoiceOver labels on tree, keyboard navigation.

---

## 6. Project setup

```
Parley/
├─ project.yml                    (xcodegen → Parley.xcodeproj, not committed)
├─ App/                           SwiftUI app, view models
├─ Packages/ParleyKit/            one local SwiftPM package, several targets:
│  ├─ Protos/                     Mumble.proto, MumbleUDP.proto (verbatim upstream)
│  ├─ Sources/MumbleProto/        generated swift-protobuf code (committed)
│  ├─ Sources/MumbleCore/         protocol, model, crypto, transport (no AppKit)
│  ├─ Sources/MumbleAudio/        engine, codec, jitter, mixer
│  ├─ Sources/COpus, COpusShim    libopus 1.5.2 (vendored source) + ctl wrappers
│  ├─ Sources/CSpeexJitter/       speexdsp 1.2.1 jitter buffer only
│  └─ Tests/
├─ Tools/
│  ├─ vendor-c-libs.sh, generate-proto.sh
│  └─ test-server/                docker compose: mumble-server 1.4 + latest
└─ PLAN.md
```
- Opus & speexdsp built from source as SwiftPM C targets (no prebuilt binaries → universal + reproducible).
- CI: GitHub Actions macOS runner — build, unit tests, integration tests against dockerised server (or a self-hosted runner), SwiftLint.
- Distribution: **Developer ID + notarization, direct download** with Sparkle for updates. (Mac App Store sandbox would block the CGEventTap PTT approach — revisit later.)
- Crash reporting: rely on MetricKit / Apple crash reports + optional opt-in log export. A local rolling log (`OSLog`) with a "Copy diagnostics" button.

---

## 7. Milestones

Each milestone ends with something runnable and tested.

### M0 — Foundations (2–3 days)
- Repo, packages, SwiftLint, CI, Swift 6 strict concurrency
- swift-protobuf codegen for both `.proto` files
- Opus + speexdsp compiling as C targets
- Local dockerised test servers (1.4 + latest)
- ✅ Exit: CI green, `opus_encoder_create` callable from a test

### M1 — Control connection (1 week)
- Framing encoder/decoder + fuzz tests
- `ControlChannel` (TLS, client cert, TOFU verify)
- Handshake, `ServerModel` built from Channel/UserState/Remove messages, TCP pings
- Certificate generation + `.p12` file storage + p12 import
- Tiny debug UI: connect form + flat channel/user list
- ✅ Exit: connect to both test servers and a real public server, see live user joins/leaves, stays connected > 1 h

### M2 — Voice over TCP tunnel (1–1.5 weeks)
- `VoiceCodec` legacy + protobuf, unit-tested against bytes from upstream code
- `AudioEngine` capture → Opus → `UDPTunnel`
- Playback: per-user jitter buffer + decoder + mixer
- PTT (in-app key only for now) + continuous; self mute/deaf
- ✅ Exit: two-way conversation with desktop Mumble user on 1.4 and 1.5+ servers, clean audio, talking indicators

### M3 — UDP + crypto (1 week)
- `CryptStateOCB2` port + vector tests (incl. XEX\* mitigation, IV wrap, replay, resync)
- UDP transport, UDP pings, TCP↔UDP switching, crypt resync
- Stats (good/late/lost) in TCP pings
- ✅ Exit: voice on UDP verified (server shows UDP), packet-loss simulation (Network Link Conditioner) → stays intelligible, fallback to TCP when UDP blocked
- Status (2026-12-07): implemented. Crypto ported from upstream with its TestCrypt cases
  (draft-krovetz-ocb-00 vectors, XEX\* attack, replay, IV recovery, tampering), so no C++
  harness was needed. Route logic (`VoiceTransport`): start on TCP, switch to UDP when the
  server answers an encrypted UDP ping, back to TCP after 6 s without valid UDP (UDP pings
  every 2 s), and a ping through the TCP tunnel then makes the server answer over TCP too.
  UDP binds to the TCP connection's local address (the server matches UDP by source IP).
  Integration tests pass on 1.4 and latest. Real server (2026-12-08): both clients showed
  voice over UDP, audio as clear as over TCP. Postponed: packet-loss run with Network Link
  Conditioner, blocked-UDP fallback check.

### M4 — Real app UI (1.5–2 weeks)
- Server list with live ping/user count
- Channel tree, drag-to-move, user context menu (local volume, local mute, view comment)
- Chat, welcome message, notifications
- Settings (audio, shortcuts, certificate)
- Voice activation transmit mode (level threshold with hysteresis + hold, threshold slider with live meter)
- Menu bar extra
- ✅ Exit: daily-driveable by the team

### M4.5 — More of desktop Mumble (1–1.5 weeks)
- Private messages: to one user (from the user's context menu, shown as its own conversation
  in the chat) and to a channel including its subchannels ("tree" message)
- Channels: create (also temporary, where the server allows it), rename, edit description,
  set or remove a password (the access-token ACL, like desktop Mumble), delete, move by drag
  - Only offer what the server permits: `PermissionQuery` per channel, hide or disable the rest
- Moderation (when permitted): kick and ban with a reason, server-mute / -deafen others,
  priority speaker, reset someone's comment or avatar
- Local nicknames: your own name for someone, only on this Mac, kept per server by the user's
  certificate hash (falling back to the name). Shown next to the real name in a different
  style (italic, tinted), in the tree and in the chat
- Server info: server version and OS, connection (TLS version, cipher, certificate),
  UDP or TCP voice, ping and packet loss, bandwidth, max users; per user: client version,
  OS and ping (`UserStats`)
- Avatars: shown as a small round picture in the tree (green ring while talking) and in the
  user information; set your own from an image file (cropped square, scaled down and
  compressed to the server's image size limit), remembered per identity and sent again on
  every connect (the server only keeps avatars of registered users)
- ✅ Exit: the team doesn't need desktop Mumble for these anymore

### M5 — Robustness (1–1.5 weeks)
- Reconnect with backoff; sleep/wake; Wi-Fi ↔ Ethernet switching (`NWPathMonitor`)
  - Must respect server autoban: by default **every** connection (also successful ones) counts,
    and >10 connections from one IP within 120 s → 5 min ban (`murmur/Meta.cpp` `banCheck`).
    Cap reconnects well below that (e.g. backoff 2 s → 60 s, max ~6 attempts per 2 min).
  - A banned client just sees the socket close without a Reject message; when that happens
    right after connecting, mention a possible temporary ban in the error.
- Device hot-plug, default-device following, AirPods handling
- Long-run soak test (8 h connected, talking), Instruments: leaks, allocations on audio thread, Thread Sanitizer runs
- Fuzzing pass on all parsers
- Choosable PTT key via `CGEventTap` + permission onboarding (moved from M4: the `NSEvent`
  monitor on Right Option already works in the background; a tap is only needed to swallow
  non-modifier keys such as F13 or letters)
- ✅ Exit: zero crashes in a week of team dogfooding

### M6 — Release (3–5 days)
- App icon, name, About, licence notices (done: THIRD_PARTY_NOTICES.txt, Help › Acknowledgements)
- Developer ID signing, notarization, Sparkle appcast, DMG
- Paid Apple Developer Program needed from here ($99/year). Before that, a free Personal Team
  in Xcode would already keep TCC permissions (Accessibility) across rebuilds on one Mac
  - Cheaper options: one membership covers the whole team (only the publisher needs it);
    fee waiver for nonprofits, accredited schools and government bodies; until release,
    share unsigned builds (each user: System Settings › Privacy & Security › Open Anyway,
    again after every update, no Sparkle) or let developers build from source
- Certificate into the keychain (data-protection keychain, possible once signing is stable),
  optionally synced via iCloud Keychain (`kSecAttrSynchronizable`); migrate the current
  `identity.p12` from Application Support and keep Export/Import
- ✅ Exit: v1.0 download

**Total: ~7–9 weeks for one developer** (faster with AI pairing on M1–M4; M5 dogfooding time doesn't compress much).

---

## 8. Testing strategy
| Layer | How |
|---|---|
| Framing, varint, voice packets | Unit tests with byte fixtures from upstream C++; fuzz (libFuzzer-style via `swift test` + random inputs) |
| CryptStateOCB2 | Byte-identical vectors from upstream harness |
| ServerModel | Replay recorded message sequences (record from real sessions → fixtures) |
| Session/transport | Integration tests vs. dockerised servers (1.4, latest) in CI |
| Audio | Loopback test: server loopback target (`target = 31`) → measure round-trip and check decoded signal correlates with input; manual listening tests |
| Network adversity | Network Link Conditioner profiles (3G, lossy, high latency), blocked UDP |
| Stability | TSan + ASan builds, 8 h soak, dogfooding |

---

## 9. Risks & mitigations
| Risk | Mitigation |
|---|---|
| Jitter/mixing sounds bad | Reuse proven speexdsp jitter buffer; tune with upstream defaults; loss simulation early (M3) |
| Audio thread crashes/glitches | Strict RT rules, preallocated ring buffers, TSan, no Swift concurrency on render thread |
| OCB2 subtly wrong | Byte-identical test vectors from upstream; TCP tunnel keeps the app usable meanwhile |
| Voice processing side effects (ducking, HFP) | Ducking config, toggle in settings, Bluetooth hint |
| PTT permission friction | Clear onboarding; toggle-mode hotkeys without permission as fallback |
| Server quirks (old versions, custom servers like Grumble) | Test matrix; degrade gracefully, never crash on unknown messages |
| Trademark | Don't use "Mumble" in app name/icon; describe as "a client for Mumble servers" |

---

## 10. Open decisions (defaults chosen, change if needed)
1. **App name** — placeholder "Parley".
2. **Min macOS** — 15 Sequoia (raised from 14 in M2: `Synchronization.Atomic`/`Mutex` for the real-time audio path without extra dependencies).
3. **Distribution** — Developer ID + Sparkle, not App Store.
4. **Licence** — open source? (Mumble protocol is fine to implement; if reusing ported code from upstream `CryptStateOCB2.cpp`, it's BSD-3 — keep notice.) Suggest BSD-3 or MIT.
5. **Whisper/shout + channel listeners** — v1.1, unless your team relies on them.
