# MicroSIPMac

A lightweight, native macOS SIP softphone written in Swift 6 (`SwiftUI` + `AppKit`) on top of statically linked `PJSIP` (`pjsua`). Built for daily internal VoIP calls, headset audio routing, and live SIP/RTP diagnostics.

## Features

- **Native macOS Experience:** Compact floating window, Menu Bar status icon (`NSStatusItem`) with live status colors and quick menu, non-activating floating incoming-call panel (`NSPanel`), and macOS notification actions.
- **Flexible SIP & Transports (IPv4):**
  - Multiple saved SIP accounts with one-click switching (single active registered account) plus an optional concurrent **Local Account** for direct `sip:user@ip:port` calling without a registrar.
  - UDP, TCP, and full **TLS / mTLS** support: server certificate verification toggle (off by default for self-signed lab PBXs), system/Homebrew or custom CA certificate (`.pem`/`.crt`), client certificate & private key with Keychain-stored passphrase, selectable TLS version (`Auto`, `TLS 1.2`, `TLS 1.3`), and SNI.
  - SRTP (`Disabled`, `Optional SDES`, `Mandatory SDES`, `DTLS-SRTP`, `DTLS + SDES`), ICE/STUN, DNS SRV, outbound proxy, Auth ID, custom ports, RTP port range, NAT rewrite, Keep-Alive, Register Refresh, and Session Timers toggle.
- **Call Controls:** Multi-line calls with automatic hold, Mute, Hold/Resume, Blind & Attended Transfer, Call Pickup prefix (default `**`), 4 DTMF modes (`Auto`, `RFC 2833`, `SIP INFO`, `In-Band`), Do Not Disturb (auto-reject `486`), Auto-Answer with configurable delay, and Call Waiting.
- **Headset & CoreAudio Routing:** Independent selection of **Ringtone**, **Speaker / Output**, and **Microphone / Input** devices with live hot-plug recovery. Automatically releases the microphone when idle (`snd_auto_close_time = 1`) so Bluetooth headsets (e.g., AirPods) remain in high-quality A2DP mode outside calls. Includes **Test Mic** and **Test Ringtone** checks in Settings.
- **Built-in VoIP Diagnostics:**
  - **Live SIP Log** (embedded tab + pop-out window): real-time TX/RX SIP signaling and SDP packets with color coding, filtering (`All`, `SIP Only`, `INVITE/Calls`, `REGISTER`, `Errors`), search, pause/resume, packet copy, and `.log` export.
  - **Active Call Telemetry:** live codec, sample rate, SRTP indicator, remote RTP endpoint, RX/TX packet counts, packet loss %, jitter, RTT, and E-model MOS score.
- **Local Storage & Security:** Call history (SQLite, automatically pruned to the latest 1,000 calls) and contacts stored under `~/Library/Application Support/MicroSIPMac/`; SIP passwords and TLS private-key passphrases stored in macOS Login Keychain.

---

## Requirements

- **OS:** macOS 15.0 (Sequoia) or newer
- **Architecture:** Apple Silicon (`arm64`)

For building from source, you also need:
- **Toolchain:** Xcode 16+ (with Command Line Tools installed)
- **Package Manager:** [Homebrew](https://brew.sh)

---

## Install & First Launch (DMG)

Prebuilt releases are published for **Apple Silicon (`arm64`) only**, and are **ad-hoc signed** (not notarized with Apple), so macOS Gatekeeper will block the app on first launch. If you are on an Intel Mac or want to customize the build, you can [build from source](#build-from-source) yourself (adjusting `ARCHS` / `-arch` in `project.yml` and `scripts/build-pjsip.sh` as needed).

### 1. Install
1. Download `MicroSIPMac.dmg` from the [Releases](../../releases) page.
2. Open the `.dmg` file and drag **MicroSIPMac.app** into **Applications**.

### 2. Bypass Gatekeeper (choose one option)

#### Option A: Terminal (fastest)
Remove the macOS quarantine attribute:

```bash
xattr -dr com.apple.quarantine /Applications/MicroSIPMac.app
```

Then open **MicroSIPMac** from Applications or Spotlight.

#### Option B: System Settings (no Terminal)
1. Try opening **MicroSIPMac** from **Applications** — click **Done** on the warning dialog.
2. Open **System Settings → Privacy & Security**.
3. Scroll down to the **Security** section and click **Open Anyway** next to the MicroSIPMac notice.
4. Confirm with your password or Touch ID.

### 3. Permissions & Updates
- On first launch / call, allow **Microphone**, **Local Network**, and (optionally) **Notifications** access.
- Because builds are ad-hoc signed, macOS may occasionally re-prompt for **Microphone** or **Login Keychain** access after updating to a new version.
- To verify a downloaded `.dmg`, compare its checksum against the release notes:

  ```bash
  shasum -a 256 MicroSIPMac.dmg
  ```

---

## Build from Source

### 1. Install Dependencies

Install `xcodegen`, `openssl@3`, and `opus` via Homebrew:

```bash
brew install xcodegen openssl@3 opus
```

Verify Xcode Command Line Tools are selected:

```bash
xcode-select -p
# Expected: /Applications/Xcode.app/Contents/Developer
```

If needed, select Xcode:

```bash
sudo xcode-select -s /Applications/Xcode.app/Contents/Developer
```

---

### 2. Build Static PJSIP (`pjproject 2.15.1`)

The project statically links `pjproject`, `OpenSSL 3`, and `Opus` so the resulting `.app` bundle has no external `.dylib` runtime dependencies.

Run the build script from the repository root:

```bash
./scripts/build-pjsip.sh
```

What this script does:
1. Downloads `pjproject-2.15.1.tar.gz` into `.build-cache/` (cached across rebuilds).
2. Writes `config_site.h` configured for audio-only macOS CoreAudio, OpenSSL 3 TLS, SRTP/DTLS, Opus, and IPv4.
3. Compiles static `.a` libraries for `arm64` (`-mmacosx-version-min=15.0`).
4. Installs headers, normalized static libraries, and `vendor/pjsip/pjsip.xcconfig` into `vendor/pjsip/`.

> You only need to run `./scripts/build-pjsip.sh` once (or after updating PJSIP/Homebrew libraries).

---

### 3. Generate the Xcode Project

The `.xcodeproj` file is generated from `project.yml` using XcodeGen:

```bash
xcodegen generate
```

---

### 4. Build and Run

#### Option A: Build from the Command Line (Debug)

```bash
xcodebuild \
  -project MicroSIPMac.xcodeproj \
  -scheme MicroSIPMac \
  -destination 'platform=macOS,arch=arm64' \
  -derivedDataPath .build/DerivedData \
  build
```

Launch the built app:

```bash
open .build/DerivedData/Build/Products/Debug/MicroSIPMac.app
```

#### Option B: Build Release & Install to `/Applications`

```bash
xcodebuild \
  -project MicroSIPMac.xcodeproj \
  -scheme MicroSIPMac \
  -configuration Release \
  -destination 'platform=macOS,arch=arm64' \
  -derivedDataPath .build/DerivedData \
  build

cp -R .build/DerivedData/Build/Products/Release/MicroSIPMac.app /Applications/
open /Applications/MicroSIPMac.app
```

#### Option C: Open in Xcode

```bash
open MicroSIPMac.xcodeproj
```

Select the **MicroSIPMac** scheme (`My Mac`) and press `⌘R` to build and run.

---

### 5. Run Tests

The test target (`MicroSIPMacTests`) uses Swift Testing and covers SIP URI formatting, E-model MOS calculation, SIP log parsing/filtering, SQLite/Keychain persistence, CoreAudio hot-plug fallback, `PhoneState` call state transitions, and live PJSIP engine smoke tests (including codec enumeration, TLS/CA validation, and a local loopback SIP call).

#### From Xcode
Press `⌘U` with the `MicroSIPMac` scheme selected.

#### From the Command Line

```bash
xcodebuild \
  -project MicroSIPMac.xcodeproj \
  -scheme MicroSIPMac \
  -destination 'platform=macOS,arch=arm64' \
  -derivedDataPath .build/DerivedData \
  test
```

Or run the compiled test bundle headlessly via `xctest`:

```bash
xcodebuild \
  -project MicroSIPMac.xcodeproj \
  -scheme MicroSIPMac \
  -destination 'platform=macOS,arch=arm64' \
  -derivedDataPath .build/DerivedData \
  build-for-testing

DYLD_FRAMEWORK_PATH=.build/DerivedData/Build/Products/Debug \
  xcrun xctest .build/DerivedData/Build/Products/Debug/MicroSIPMacTests.xctest
```

---

## Code Signing & macOS Permissions

- By default, `project.yml` uses local ad-hoc signing (`CODE_SIGN_IDENTITY: "-"`), which requires no Apple Developer account.
- **Optional stable signing:** Because ad-hoc builds change binary hash on every rebuild, macOS may occasionally re-prompt for Microphone or Login Keychain access after rebuilding. If you have an Apple Development certificate, set `CODE_SIGN_STYLE: Automatic` and `DEVELOPMENT_TEAM: <YOUR_TEAM_ID>` in `project.yml` and re-run `xcodegen generate`.
- On first launch / call, macOS will prompt for:
  - **Microphone access** (`NSMicrophoneUsageDescription`) — required for voice calls and Settings → Audio → Test Mic.
  - **Local Network access** (`NSLocalNetworkUsageDescription`) — required for communicating with internal PBXs and direct local SIP calls.

---

## Project Structure

```text
.
├── project.yml                         # XcodeGen project specification
├── scripts/
│   └── build-pjsip.sh                  # Downloads & compiles static pjproject 2.15.1
├── Resources/
│   ├── Info.plist                      # Generated/maintained bundle metadata & privacy keys
│   └── Assets.xcassets/                # AppIcon asset catalog
├── Sources/
│   ├── PJBridge/                       # C shim over pjsua-lib (modulemap + C bridge)
│   └── MicroSIPMac/
│       ├── App/                        # App entry, AppContainer, AppDelegate (Menu Bar & NSPanel)
│       ├── Core/
│       │   ├── SIP/                    # SipModels, SipEngineProtocol, PjsipEngine, URI/MOS utils
│       │   ├── Audio/                  # CoreAudio AudioDeviceManager & RingtonePlayer
│       │   ├── System/                 # KeychainService, NetworkMonitor, NotificationService
│       │   └── Persistence/            # AccountStore, SettingsStore, CallHistoryStore, ContactsStore
│       ├── Diagnostics/                # SipLogStore (ring buffer + SIP/SDP parser)
│       ├── State/                      # @Observable @MainActor PhoneState coordinator
│       └── UI/                         # SwiftUI views (Main, Call, Diagnostics, Settings)
└── Tests/
    └── MicroSIPMacTests/               # Swift Testing unit & PJSIP integration tests
```

---

## Troubleshooting

- **Build fails with missing `vendor/pjsip/pjsip.xcconfig`:** Run `./scripts/build-pjsip.sh` before `xcodegen generate`.
- **TLS verification fails with a self-signed internal PBX certificate:** Open **Settings → Accounts**, select the account, expand **TLS / mTLS**, and disable **Verify Server Certificate** (or provide your internal CA `.pem`/`.crt` file).
- **Dock icon does not update after rebuilding:** Quit the app (`⌘Q`), run `killall Dock`, and relaunch.
- **Clean rebuild from scratch:**
  ```bash
  rm -rf .build .build-cache vendor/pjsip MicroSIPMac.xcodeproj
  ./scripts/build-pjsip.sh
  xcodegen generate
  ```
