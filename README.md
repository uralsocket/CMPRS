# CMPRS 2.1.1

A compact video compressor for sharing. Select videos in Finder or File Explorer, choose **CMPRS — Compress video**, and send the lighter copies. A blinking ASCII eye follows the progress; the queue shows before/after sizes. There are no codec settings to manage on Mac 2.1.

## Downloads

- **macOS 2.1.1** — [Apple Silicon installer](https://github.com/uralsocket/CMPRS/releases/download/v2.1.1/CMPRS-2.1.1-macOS-Installer.zip). macOS 13+, M1 or newer. App and installer are Developer ID signed and notarized by Apple.
- **Windows 2.0.1** — [tested x64 installer](https://github.com/uralsocket/CMPRS/releases/download/v2.0.1/CMPRS-2.0.1-Windows-x64-Setup.exe). Windows 10 22H2 / 11, .NET Framework 4.8. Unsigned. This remains the previous Ironclad release; adaptive Windows 2.1 source is available but its new native build has not yet been verified on Windows.
- [Full 2.1 source archive and exact macOS engine sources](https://github.com/uralsocket/CMPRS/releases/download/v2.1.1/CMPRS-Source-2.1.1.zip)

[Website](https://gleb.day/cmprs/) · [Support](https://gleb.day/cmprs/support/) · [Privacy](https://gleb.day/cmprs/privacy/)

## Automatic compression on Mac 2.1

CMPRS reads the video streams inside MP4, MOV and other decodable sources, including H.264, H.265/HEVC and ProRes. It compares short full-resolution clips using Ironclad x264 CRF 24 / slow as the 8-bit quality reference, then chooses the smallest suitable H.264/HEVC candidate. Ten-bit video stays 10-bit in HEVC Main10; ordinary HDR PQ/HLG metadata is retained and checked. Quality sampling estimates a useful trade-off, not a mathematical minimum or visually lossless output.

Dimensions and frame timing stay unchanged. Outputs are always MOV, next to the original as `CMPRS-name.mov`; existing names receive numbered suffixes. Originals are never overwritten, and only smaller validated copies are kept. AAC is copied; other audio is converted to AAC with channel count and sample rate preserved.

Alpha and HDR10+ use a preservation path; Dolby Vision can fall back to stream copy. These sources may stay unchanged when a smaller safe copy is unavailable. Real Dolby Vision has not yet been fixture-tested. Unsupported MOV tracks and odd dimensions may be declined. HEVC playback on Windows needs a compatible decoder.

## Install and use

On Mac, unzip the installer, open **Install CMPRS.app**, then click Install. Select videos in Finder → **CMPRS — Compress video**; macOS may group it under **Services**. On Windows, run the setup EXE and use Explorer's context menu; Windows 11 may require **Show more options** (Shift+F10). The Windows installer adds WebView2 if absent, requiring internet for that step.

The interface follows the system language (English or Russian). Processing stays local: no uploads, analytics, application logs or history. Analysis clips and unfinished output are temporary and cleaned up after normal completion/cancellation.

## Source and validation

See [macOS build instructions](README-macOS.md) and [Windows build instructions](Windows/README.md) in the full source archive. The GitHub repository keeps macOS files at its root and Windows files under Windows/. The archive groups the two platforms in macOS/ and Windows/.

Mac validation covered H.264, 8/10-bit HEVC, ProRes, PQ/HLG, full range, VFR, 4K, 120 FPS, rotation, multichannel audio, smaller-only output and cancellation. Native UI and Apple AVFoundation decoding were checked. The updated C# engine passed tests on macOS using native FFmpeg; a native Windows 2.1 end-to-end run is still pending.

AGPL-3.0-or-later. FFmpeg/x264/x265 and other third-party licenses are included per platform. See NOTICE.md for exact engine versions, corresponding sources and build recipes.
