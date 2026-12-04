# CMPRS for Windows — 2.1.0

The compact Finder-first compressor, adapted for File Explorer. Same eye, queue and automatic compression policy as macOS.

## Install and use

Open **CMPRS-2.1.0-Windows-x64-Setup.exe** and click Install. No administrator rights or scripts are needed. The installer adds CMPRS to Start, Explorer's context menu, Send to and Installed apps. Microsoft's WebView2 Runtime is installed if missing; that step requires internet access.

Requires Windows 10 22H2 / Windows 11 x64 and .NET Framework 4.8. Native ARM64 is not included. The installer is unsigned; no Windows signing certificate is configured.

Select videos → right-click → **CMPRS — Compress video**. Windows 11 may place it under **Show more options** (Shift+F10). **Send to → CMPRS** also accepts batches. Starting from the Start menu opens a file picker.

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

WebView2 uses a temporary InPrivate profile, cleaned up on normal exit. Operating-system/runtime diagnostics are outside the application's control.

## Update and remove

Close CMPRS before updating. The installer replaces a recognized prior package and rolls back on failure. Remove it via Settings → Apps → Installed apps → CMPRS → Uninstall. User videos are outside the installation folder and are preserved.

## Validation and build

Version 2.1 was cross-compiled on macOS. C# engine tests passed for H.264, VFR, 10-bit ProRes, 8/10-bit HEVC, PQ/HLG, smaller-only output and cancellation, using native macOS FFmpeg. This is not a Windows end-to-end test; the installer, Explorer registration and runtime must still be checked on Windows. See `Verification/WINDOWS-CHECK.md`.

Install .NET SDK 8.0.427+, Node.js, Python 3.9+ and pnpm. Run `pnpm install --frozen-lockfile` in UI, fetch pinned Windows dependencies with `fetch-dependencies.py`, then run `python build.py`. NuGet dependencies and UI packages are pinned. See [NOTICE.md](NOTICE.md) for dependency licenses and the corresponding-source status of the upstream FFmpeg binary.
