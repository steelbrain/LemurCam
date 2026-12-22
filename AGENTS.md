# LemurCam Agent Guide

This guide is for agents and contributors working in this repository. Follow it
when changing the app, camera extension, audio driver, helper, tests, scripts, or
website.

## Project Overview

LemurCam is a macOS virtual webcam app. It takes RTSP or ONVIF IP camera feeds,
decodes them in the main app, and writes frames into a Core Media I/O camera
system extension. Other macOS apps see the extension as a virtual camera named
`LemurCam`.

The app also includes an optional virtual microphone. Camera audio is decoded by
the app, converted to the microphone format, written to shared memory, and
consumed by a Core Audio HAL driver installed by a privileged helper.

Minimum deployment is macOS 14.0. The project is generated with XcodeGen from
`project.yml`; treat `project.yml` as the source of truth for targets and build
settings. Do not hand-edit `LemurCam.xcodeproj`.

## Repository Layout

- `App/`: SwiftUI menu bar app. It manages camera sources, settings, previews,
  logs, extension activation, setup, and demand-driven streaming.
- `Extension/`: CMIOExtension system extension. It exposes the source stream
  visible to macOS and a sink stream that the app writes into.
- `Audio/`: Core Audio AudioServerPlugIn driver for the virtual microphone.
- `Helper/`: Privileged SMAppService daemon that installs/removes the audio
  driver and restarts `coreaudiod`.
- `Shared/`: Shared configuration, IPC constants, audio shared-memory types,
  placeholder rendering, tuning, and logging helpers.
  `Shared/DriverInstall/` is the helper's audio-driver install and removal
  pipeline (staging, ownership audit, signature and downgrade checks, atomic
  swap) and its `coreaudiod` restart. It is compiled into `Helper` and into the
  app, which uses only its read-only check of whether the installed driver is
  sealed to root (`DriverInstaller.installedCopyIsSealed`) and otherwise has it
  for the unit tests; `project.yml` excludes it from `Extension`.
- `Tests/`: XCTest coverage for source storage, Keychain behavior, ONVIF,
  RTSP processing, audio decoding/ring behavior, setup decisions, extension
  state, logging, configuration, and boot sanity checks.
- `website/`: Public landing site for `lemur.cam`; a self-contained Next.js app.
- `scripts/`: Local development, CI, cleanup, and fake-camera helpers.

## Required Validation

Before implementing anything, gather context from the current tree:

- Read the files you plan to modify and their direct callers/consumers.
- Search for existing patterns before adding new abstractions.
- Confirm type names, settings keys, bundle identifiers, entitlements, and
  function signatures against the actual code.
- For conventions you are unsure about, find at least two existing examples.

Do not build from memory. This repository has sensitive platform boundaries:
system extensions, app groups, Keychain, XPC, a root helper, HAL plug-ins, and
cross-process shared memory.

For non-trivial work, split the task into small reviewable chunks. After each
chunk, review the diff for behavior, edge cases, style, and tests before moving
on.

## Build And Test

Core commands:

```bash
xcodegen generate       # Regenerate LemurCam.xcodeproj from project.yml
swiftlint lint --strict # Lint only; warnings are errors
bash scripts/ci.sh      # Full local CI: SwiftLint, clean build, unused imports, tests (signed)
bash scripts/ci.sh --unsigned # Same, with CODE_SIGNING_ALLOWED=NO like GitHub CI
scripts/dev-run.sh      # Build Debug, install to /Applications, launch
scripts/dev-camera.sh   # Fake RTSP + ONVIF camera for testing without hardware
scripts/dev-clean.sh    # Dry-run cleanup for local extension/app state
```

Website commands run from `website/`:

```bash
npm install
npm run dev
npm run build
npm run lint
```

`scripts/ci.sh` runs SwiftLint, generates the Xcode project, and builds the app
and test targets from clean. Then it runs the unused-import check on that
build's log (`scripts/check-unused-imports.sh`) in the background while the
tests run on the same build, prints the check's output when both are done, and
fails if either failed. Do not weaken SwiftLint or build settings to make a
change pass; fix the code.

The unused-import check runs `swiftlint analyze --strict --only-rule
unused_import`. Only that rule is enforced; the other `analyzer_rules` in
`.swiftlint.yml` are not run in CI. Analyze reads each file's compiler arguments
from the xcodebuild log and silently skips a file it finds none for, and an
incremental build logs only the files it recompiles. So the build always starts
clean, and the script fails unless analyze covered as many files as
`swiftlint lint` does. Analyze is the longest part of CI, which is why it runs
alongside the tests. It takes about a second a file in one process, so the
script analyzes the Swift files under `.swiftlint.yml`'s `included` paths in
runs of 20, each in a new process, min(physical cores / 2, available memory /
2.5 GB) at a time (at least 1, at most 2 on GitHub; `LEMURCAM_ANALYZE_JOBS`
overrides it). The coverage check adds up the runs' counts.

Start CI as `bash scripts/ci.sh`, not `scripts/ci.sh`. On macOS 27, analyze
processes stop scaling when any of their ancestors was started through a `#!`
line: on a 16-core Mac, 8 processes took 342 s that way and 156 s without,
while a single process is as fast either way. Why is not known; the time goes
to SourceKit's file path lookups (`realpath`). For the same reason, `ci.sh`
starts the check with `bash`, and the check starts its runs with `bash`.

Fix an unused import by removing it, and check that the file still compiles in
every target that builds it (`Shared/` files go into several; `project.yml`
says which). For an import the rule flags but the file needs, add
`// swiftlint:disable:next unused_import` with a one-line reason.

SwiftLint must be exactly the version `.swiftlint.yml` pins with
`swiftlint_version` (0.65.1). Any other version makes `swiftlint lint` exit 2
with only a one-line warning, so `scripts/ci.sh` checks `swiftlint version`
first and stops with an error naming the required version. Homebrew's formula
can be a different version; install the release's `portable_swiftlint.zip` the
way the GitHub workflow does (`.github/actions/install-swiftlint`; steps in
`README.md`). To move to a new
SwiftLint, bump `swiftlint_version` and the workflow's `SWIFTLINT_VERSION`
together, along with the version README.md and this guide name.

The GitHub workflow runs SwiftLint in one job and `bash scripts/ci.sh --unsigned`
in another, on macOS with code signing disabled for CI. Local app runs and
distribution builds require proper Apple signing configuration.

## Running Locally

The app refuses to launch from anywhere but `/Applications`. Xcode's Run button
normally launches from DerivedData, which trips that guard. Use
`scripts/dev-run.sh` for a normal local run.

To debug:

1. Run `scripts/dev-run.sh`.
2. In Xcode, use Debug > Attach to Process.

`scripts/dev-camera.sh` starts a local RTSP stream plus a small ONVIF responder.
It is the preferred way to exercise RTSP, ONVIF discovery, and microphone audio
without physical camera hardware.

`scripts/dev-clean.sh` is intentionally powerful. It defaults to dry-run mode,
but `--execute` can stop LemurCam processes, delete app bundles, remove the HAL
driver, reset camera privacy state, delete app/user state, delete Keychain items
for LemurCam, and touch system-extension state. Read its output before running
with `--execute`.

## Signing And Identifiers

Official LemurCam builds use the `cam.lemur.app` bundle identifier family and
the configured Apple team ID in `project.yml` and shared signing requirements.
These values are part of the app group, XPC validation, helper validation, and
system-extension identity.

If you are building a fork with a different Apple Developer account, expect to
update all related identifiers together:

- `DEVELOPMENT_TEAM` in `project.yml`
- app, extension, helper, test, and audio bundle identifiers in `project.yml`
- app group and team-qualified identifiers in `Shared/LemurCamConfig.swift`
- helper, app, and driver code-signing requirements in
  `Shared/LemurAudioHelper.swift`
- entitlements and LaunchDaemon identifiers when changing the bundle ID family

Changing only one of these usually produces an install, XPC, app-group, or
system-extension failure.

## Architecture Rules

`SetupCoordinator` is the app-lifetime `@Observable` owner of install state for
both the camera system extension and the audio helper/driver. The setup window,
settings sidebar, and popover read this state from the coordinator. Do not
re-infer install state independently in views.

Camera-extension state is ground truth, not inference. `CameraExtensionController`
derives it from `OSSystemExtensionRequest.propertiesRequest`
(`isEnabled`, `isAwaitingUserApproval`, `isUninstalling`) plus
`CoreMediaIOUtil.isLemurCameraLive`. `AppDelegate` refreshes when the app becomes
active because approval happens out of process in System Settings.

`SetupView` is a guided setup window for the camera and optional microphone
approval gates. `SettingsView` is a `NavigationSplitView` sidebar, not a `TabView`.

The Preview settings tab intentionally creates preview demand, and so does the
menu bar popover while it shows the live preview: only when the camera is set up
(`SetupCoordinator.cameraStatus == .ready`); in every other camera state it shows
a setup or issue message instead. `PreviewDemandDecision` and `PopoverView` share
that mapping (`ExtensionState`), and `AppDelegate` re-evaluates demand when the
camera status changes. Showing neither (closing the popover or leaving it on a
setup or issue message, and closing Settings or switching it to another pane)
drops preview demand, so streams can pause when no external app is using the
camera or the microphone.

The Resolution and Frame Rate settings take effect without a restart. The app
stores them in the app group, which only the app can read. The camera extension
offers every resolution at 30 and 60 fps on both of its streams
(`StreamFormatTable`), starting in the default 1080p at 60 fps. The app sets the
chosen format on the sink stream (`SinkStreamFormatWriter`, see Extension And
IPC Rules) each time discovery finds a new device and each time the setting
changes. The extension makes it the source stream's default
(`SourceFormatState`): it applies at once while no app uses the camera, and
otherwise when the last consumer stops, so the app never changes the format
under a running consumer. An app that picks its own format or frame rate on the
source stream gets it at once, and keeps it until the next change. The
extension scales the app's frames to the active resolution, letterboxed, with a
`VTPixelTransferSession` and a pixel buffer pool per format (`SinkFrameScaler`),
passes frames that already match through without a copy, and paces them to the
active frame rate (`ExtensionDeviceRuntime`, `FramePacer`). A camera's pixels need
not be square: take a picture's shape from its size and `PixelAspectRatio`
together. The pacing keeps two frames of credit,
so a camera at the active rate keeps every frame although its frames reach the
extension with jitter, and a faster camera is thinned to the active rate. Its own
placeholder is drawn at the active resolution.

## Streaming And Demand

The app supports direct RTSP URLs and ONVIF cameras. ONVIF discovery uses
WS-Discovery UDP probing. Stream decoding uses `IPCamKit`, VideoToolbox, and a
jitter buffer before frames are converted to sample buffers for the extension.
The jitter buffer drains at the camera's own frame rate, up to 60 fps: the
pipeline measures it from the frames' RTP-derived timestamps
(`VideoFrameRateEstimator`), and the buffer keeps the same windows in time at any
rate (`JitterBufferSizing`). Each new connection starts at 30 fps until its rate is
known. A changed rate is reported only once it held for several frames, and the drain
timer goes on from its last tick: a rate that flips on timestamp jitter must not hold
up or drop frames. When the buffer runs dry it fills up again by sending the last frame
once more on every fourth tick (`JitterRefill`).

Decoded frames are put back in display order before the jitter buffer
(`FrameDisplayOrder`, in the decoder's delivery gate), and only for a stream whose own
bits say it can reorder them (`FrameReordering`). Cameras without B-frames may stamp
frames out of order, so don't sort by timestamp alone.

Demand matters. The RTSP pipeline should run only when an external app is using
the virtual camera or the virtual microphone, or when in-app preview is enabled.
Avoid background work that keeps cameras connected with no consumer.

Camera demand comes from the extension's `consumerStarted` / `consumerStopped`
Darwin notifications, a CMIO probe at launch, and `LemurCamModel`'s
`onExternalConsumerChange` reports: no consumer when the device goes away or is
replaced (the extension posts nothing when it dies), and the probe's answer after
each discovery of a new device. When demand drops, `StreamCoordinator` pauses the
pipeline and shows the active camera as disconnected.

Camera audio is decoded in `App/RTSP/AudioDecoder.swift`:

- G.711 mu-law/a-law and L16 are decoded directly.
- AAC is decoded via an AudioToolbox `AudioConverter`.
- Output is converted to 48 kHz Float32 stereo with `AVAudioConverter`.
- Audio production is owned by `StreamCoordinator` and demand-gated by
  `VirtualMicDemand`: the driver's `audioConsumerStarted` /
  `audioConsumerStopped` notifications, plus a read of the device's running
  state, off the main thread, at launch and after every HAL device-list change
  or `coreaudiod` restart (removing the driver ends a recording app's IO
  without StopIO).

Toggling microphone demand must not reconnect a live video stream.

## Extension And IPC Rules

The camera extension runs sandboxed. Be conservative with IPC.

The extension process runs as the system user `_cmiodalassistants`, not as the
logged-in user (`ps` shows it). App-group `UserDefaults(suiteName:)` is a
per-user domain, so the extension and the app each get their own copy of the
app-group defaults: nothing one writes there is visible to the other. Running
`defaults read <app group ID>` as the user reports "Domain not found" even
though the extension writes to it on every start.

Extension-to-app signaling:

- Use Darwin notifications via `CFNotificationCenterGetDarwinNotifyCenter()` for
  lightweight start/stop signals. They are system-wide and do reach the app.
- Read state from CMIO properties of the LemurCam device. For example,
  `kCMIODevicePropertyDeviceIsRunningSomewhere` tells whether any process is
  using the camera (see `CameraConsumerProbe`). It also counts the app's own
  sink stream, so it means "an external consumer" only before the app starts
  that stream.
- Do not use app-group `UserDefaults(suiteName:)` to share state between the
  extension and the app. `runningExtensionVersion` still goes through it, so it
  does not cross today. The extension can't read the Resolution and Frame Rate
  settings there either; they reach it as described below.
- Do not use `DistributedNotificationCenter` from the extension to the app; it is
  blocked by the extension sandbox in practice.

App-to-extension signaling:

- Set standard CMIO properties of the sink stream, which only the app uses.
  Setting `kCMIOStreamPropertyFormatDescription` (to one of the stream's
  `kCMIOStreamPropertyFormatDescriptions`) and `kCMIOStreamPropertyFrameRate`
  reaches the extension's `setStreamProperties` as the sink's active format
  index and frame duration, which the extension takes as the default format.
  The sink offers the same formats as the source for this; it still accepts the
  app's frames at any size.
- A restarted, re-enabled or repaired extension starts over in its default
  format, so the app sets the format again on every newly discovered device.

Sink stream lifecycle:

- `CMIOStreamCopyBufferQueue` plus `CMIODeviceStartStream` establishes the sink
  connection.
- After `CMIODeviceStopStream`, `CMIODeviceStartStream` can resume polling; the
  queue survives.
- The app discovers the CMIO device and caches device/stream IDs. Deferred
  `startStream` is expected.
- Cached IDs are only valid while the device stays registered. Do not assume
  they survive the extension being disabled, re-enabled, repaired, replaced or
  restarted. The app drops the IDs and all sink-stream state when the CMIO
  device list no longer shows the cached device, rediscovers when it returns,
  and re-runs discovery on every `onCameraReady`.
- In the extension, every sink consume completion is checked against the
  session (generation) it was issued under; completions from a stopped or
  replaced session are dropped (`SinkStreamSession`).
- The sink stream is selected by stream index 1 because the extension creates
  the source stream first and sink stream second, and the CMIO C API does not
  expose stream direction reliably for this lookup.

## Extension Versioning

When changing code that ships in the `Extension` target, including relevant
`Shared/` code, bump `CURRENT_PROJECT_VERSION` in `project.yml`.

The installer compares the extension `bundleVersion`. If it is unchanged, macOS
can keep a stale extension running. Verify the app log shows an update path
such as `Updating camera extension: vN → vM`, not
`Camera extension already up to date (vN)`.

`MARKETING_VERSION` is the user-facing app version. `CURRENT_PROJECT_VERSION` is
the build number that controls extension replacement.

## Source And Credential Storage

Camera sources are stored as JSON by `SourceStorage`. Credentials are stored in
Keychain by `KeychainService`.

Keep credentials out of:

- logs
- persisted source JSON
- screenshots
- UI text that can be copied accidentally
- test fixtures that look like real user data

Connection status is runtime state managed by `SourceManager`; do not persist it
on `CameraSource`.

## ONVIF Connection Security

`ONVIFClient` makes the app's only URL loads, and it enforces per-camera gates. Make a
saved camera's client with `StreamCoordinator.makeONVIFClient`, which passes the
camera's `connectionPolicy`, and don't bypass the gates.

- TLS: a certificate macOS trusts is accepted, and so is exactly the one the
  user trusted for the camera (`ONVIFSourceInfo.pinnedCertificate`, a SHA-256
  fingerprint; see `ONVIFServerTrust`). Any other fails with
  `ONVIFError.certificateNotTrusted`, and the forms ask (`CertificateTrustPrompt`).
- Plain HTTP: `App/Info.plist` sets `NSAllowsArbitraryLoads`, so ATS blocks
  nothing. `ONVIFClient` refuses plain HTTP to a host outside the local network
  (`ONVIFLocalNetwork`) unless the camera's Allow Unencrypted HTTP checkbox is
  on. Any other URL load added to the app must be HTTPS only.
- Redirects: followed only to another path at the same scheme, host and port
  (`ONVIFServerTrustDelegate`), since the checks above see only the first URL. The
  delegate also has to answer the certificate challenge in the task's method:
  `URLSession.bytes(for:)` doesn't call the session's one on macOS 27, and a stub
  `URLProtocol` doesn't show it.
- Identity: before anything signed goes to a camera's saved address, the
  resolve asks the device for its endpoint reference, unsigned. When another
  device answers (`ONVIFError.differentDevice`, see `ONVIFDeviceIdentity`), it
  looks for the camera with a WS-Discovery scan, as after a refused login, and
  saves a move only once the camera answered at the new address.

The certificate and the checkbox belong to one address: a move or an address
edit drops them (`ONVIFSourceInfo.clearAddressDecisions()`). An error only the
user can clear (`ONVIFError.needsUserDecision`) is not retried or answered by
falling back to the stored stream URI. A refused certificate or plain HTTP is
not rescanned for either; another device at the saved address is, and stays the
error when the scan doesn't find the camera elsewhere.

## Tests And Coverage

Any new behavior must land with tests that exercise it. This is especially
important for:

- guided setup completion and resume decisions
- app-version-scoped setup reset behavior
- app-group or `UserDefaults` state
- Keychain or credential-stripping behavior
- camera extension state derivation
- audio demand and stream-coordinator behavior
- jitter buffer, NAL/AVCC, preview downscaling, and decoder behavior

Keep setup decision logic pure where possible, using `SetupLaunchDecision` and
`SetupStateStore` patterns so behavior is testable without AppKit.

## Website

The site in `website/` is independent from the macOS app build. It is a Next.js
16 App Router project on React 19 and TypeScript, styled with Tailwind CSS 4.

Keep links and release references consistent with the canonical public GitHub
repository. The download link should point at a release that actually exists.

## Public Documentation

`CHANGELOG.md` is public-facing. Write for end users, not internal reviewers.
Avoid internal implementation names unless they are necessary to explain a user
visible change.

`ACKNOWLEDGEMENTS.md` carries third-party attribution. Preserve applicable
license notices when changing acknowledgement wording.

Do not commit local machine paths, private planning notes, personal credentials,
provisioning profiles, certificates, build artifacts, or generated Xcode project
files.

## Workflow

- Do not `git push` unless explicitly asked.
- Keep changes small and buildable.
- Commit at logical checkpoints after the chunk is written, reviewed, and
  verified.
- Documentation-only commits must include `[ci skip]` in the commit title.
- Use present-tense, imperative commit messages.
- Preserve the generated-project workflow: change `project.yml`, then regenerate
  with `xcodegen generate`.
- If a change touches platform behavior, prefer Apple's documented APIs and
  verify assumptions against current Apple documentation or local SDK headers.
