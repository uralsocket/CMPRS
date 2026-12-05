# 2.1.1

- Fix live compression progress for MOV sources whose mux timestamp stays at zero while video frames are encoded, including files with cover/timecode tracks.
- Prefer the known video frame count; retain the time-based fallback when no total frame count is available. The Windows development engine receives the same correction.
- Compression parameters, output format, dimensions, frame timing and privacy behavior are unchanged.

# 2.1.0

- Automatic video-stream detection and sampled H.264/HEVC quality/size selection.
- Ironclad reference retained for 8-bit SDR; HEVC Main10 for 10-bit and PQ/HLG HDR.
- Preserve dimensions, timing, HDR metadata and AAC packets; automatic VFR retry.
- No manual codec or bit-depth dialogs; existing Finder/Explorer entry points remain.
- Keep smaller validated MOV outputs only; no application logs/history.
- Self-contained macOS 13+ ARM64 FFmpeg/x264/x265 engine and matching source/build recipe.

Validation and platform/signing limits are documented in each platform README.
