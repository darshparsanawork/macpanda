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
