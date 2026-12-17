# MacPanda performance notes

Measured on the author's MacBook (Apple silicon, macOS 27.0.1). The figures come from the `com.macpanda.app` log (`footprint` = `task_vm_info.phys_footprint`) and from `make test`.

| What | Result | Source |
|---|---|---|
| Idle memory after launch | 12–15 MB | app log at launch, installed build |
| Self-test baseline | 10 MB | `make test` |
| App bundle size | 1.2 MB | `install.sh` |
| Hotkey → selection overlay on screen | ~51 ms | earlier Clipshot build (same capture code) |
| Full-screen capture → editor shown | 83–95 ms | earlier Clipshot build (same capture code) |
| ScreenCaptureKit full-display grab | ~16 ms | `tools/bench-capture.swift` |
| Short video → MP3/M4A/WAV/GIF/HEVC | < 0.3 s each | `make test` (synthetic clip) |

Known open item: after OCR (Apple's document engine) and media conversions have run in-process, the self-test measured 250–260 MB resident. That is the system models and frameworks staying loaded. A planned change will run OCR in a short-lived helper process so the memory is returned.

## v1.1 (File Tools compression, measured on the same Mac)

| What | Result | Source |
|---|---|---|
| HEIC (3000×2250) → PNG, Finder one-click | 0.3 s | installed app log |
| 11.4 MB PNG photo → under 500 KB JPEG | 0.4 s (490 KB, quality 37%, 2616×1962) | installed app log |
| 11.4 MB PNG → under 2 MB, keeping PNG | 0.6 s (1.6 MB, 1167×875) | `make test` |
| 2.9 MB HEIC → under 100 KB | 96 KB JPEG, 1202×902 | `make test` |
| 7.5 MB image PDF (2 pages of pure noise, worst case) → under 1 MB | 898 KB in 2.9 s | `make test` |
| Memory: idle → during a quick action → after | 15 MB → 39 MB → 32 MB | app log, `footprint` |
| Menu-bar panel open | 16 MB | panel footer |

## v1.3 (Clipboard, AI Usage, always-on agent; same Mac, 2026-12-17)

| What | Result | Source |
|---|---|---|
| Idle memory with clipboard monitor + AI icon running | 13–23 MB | installed app log, `footprint` |
| Clipboard: 6 plain-words searches (rules + SQLite FTS5) | 4 ms total | `make test` |
| Clipboard: on-device AI reading of a query (Apple Foundation Models) | 1–3 s (first call slowest); rules answer instantly meanwhile | `make test` |
| Clipboard capture of a copied Python snippet | recorded as Code · Python within one poll (0.35 s) | installed app, `pbcopy` probe (then deleted) |
| Status-line bridge run (Claude Code → MacPanda, chained command) | 309 ms incl. process start | `make test` |
| Crash restart by the login agent | new process within ~10 s (launchd throttle) | `kill -9`, installed app |
| Self-test | 64 PASS, 0 FAIL | `make test` |
