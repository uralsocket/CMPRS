# CMPRS for macOS — 2.1.1

A small Finder-first video compressor. Select one video or a batch, right-click, then **CMPRS — Compress video**. An animated ASCII eye watches the progress; each file shows its original and compressed size.

## Install

Apple Silicon (M1 or newer), macOS 13+. Unzip the installer, open **Install CMPRS.app**, and click Install. The installer adds CMPRS to `~/Applications` and registers one automatic Finder service. Recognized older CMPRS workflows are retired with a recoverable backup; unrelated workflows are preserved.

macOS may group the action under **Services**. Enable or disable it in System Settings → Keyboard → Keyboard Shortcuts → Services → Files and Folders. Old Automator actions live in `~/Library/Services`.

The build scripts default to ad hoc signing for local development. Public distribution requires a valid Developer ID identity, notarization and stapling of the app and installer. See BUILD-STATUS.md in the delivered download folder for the status of packaged binaries.

## Automatic compression

CMPRS reads the actual video streams, not just the extension. MP4 and MOV inputs containing H.264 or H.265/HEVC are handled automatically, including 10-bit video and ordinary HDR PQ/HLG. Other decodable inputs such as ProRes are supported too. There are no codec or bit-depth choice dialogs.

For 8-bit SDR, the accepted Ironclad preset (x264 CRF 24 / slow) provides the quality reference. CMPRS compares short clips from different parts of the video with x265 alternatives and chooses the smallest candidate meeting its mean and lower-decile frame SSIM limits in every sample. Ten-bit sources use a conservative HEVC Main10 reference and a smaller Main10 alternative. Sampling estimates a good trade-off; it cannot guarantee a global minimum or visually lossless output.

- Dimensions and frame timing are preserved and validated. No resizing or FPS cap. Irregular VFR receives an automatic retry without frame reordering when necessary.
- Ten-bit stays 10-bit. Higher depths are normalized to compatible 10-bit HEVC; 4:2:2/4:4:4 sources become 4:2:0. HDR transfer, primaries, mastering-display and content-light metadata are retained and checked.
- Alpha and HDR10+ use stream copy to preserve their special data. Dolby Vision encoding falls back to stream copy if encoding or metadata preservation fails. A smaller result may not be possible for these preservation paths. Dolby Vision has not been verified with a real fixture in this development build.
- Always MOV: `CMPRS-name.mov` next to the original, with numbered suffixes on collisions. Originals and existing outputs are never overwritten. Only smaller validated results are kept.
- AAC is copied. Other audio is encoded to AAC while keeping channel count and sample rate. Unsupported MOV subtitle/track combinations and odd dimensions are safely declined.

HEVC output uses the `hvc1` tag. Modern Macs and iPhones support HEVC; Windows recipients need an installed HEVC decoder. CMPRS does not claim universal playback on every device.

## Privacy and language

Processing stays on the computer. No uploads, telemetry, application logs, reports, queue history or retained source-folder permissions. Temporary analysis clips and incomplete output are removed after normal completion or cancellation; forced process termination may interrupt cleanup. The interface follows the system application language: Russian or English, with English fallback. The eye animation, progress, queue and Cancel/Done controls are unchanged.

WebKit uses an ephemeral data store and the local UI blocks network requests and external navigation. Its existing network-client entitlement supports WebKit; the bundled FFmpeg has networking disabled. macOS asks for the exact source folder when needed to save alongside the original.

## Build

Requires Apple Silicon, Xcode command-line tools, Python 3.12+, Node.js and pnpm.

```sh
bash Source/BuildEngines.sh
cd UI
pnpm install --frozen-lockfile
pnpm build
cd ..
python3 Build.py --output-dir Release
python3 Installer/BuildInstaller.py --app Release/CMPRS.app
```

The engine build downloads verified source archives and uses a temporary path without spaces. `CMPRS_ENGINE_WORKDIR` can override that path. For a public build, pass `--identity 'Developer ID Application: Your Name (TEAMID)'` to both build commands, then notarize and staple. The installer checks its payload against the signature requirement captured during packaging. ARM-only engines cannot be labeled universal.

AGPL-3.0-or-later. See [NOTICE.md](NOTICE.md) and `Resources/ThirdPartyLicenses/`. Exact engine sources are in `ThirdPartySources/`. Support: https://gleb.day/cmprs/support/ · uralsocket@gmail.com.

## Progress regression checks

The tests reproduce a stalled mux clock and an audio clock ahead of video. They assert that intermediate video percentages arrive while the encoder process is still running, and check the timestamp fallback for sources without a known frame count.

```sh
mkdir -p Build
xcrun swiftc -swift-version 5 -O -module-cache-path Build/modules Native/Media.swift Native/MemoryProcess.swift Native/AutoCompression.swift Native/Compressor.swift Verification/ProgressChecks.swift -o Build/ProgressChecks
Build/ProgressChecks
```
