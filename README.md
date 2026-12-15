# 🐼 MacPanda

A small, free, open-source toolbox for macOS that lives in your menu bar. It has three tools so far:

- **Screenshot**: a Shottr-style capture and annotation tool with an area editor, OCR, a color picker and pinned screenshots.
- **File Tools**: right-click files or folders in Finder to convert (HEIC → PNG in one click), compress under an upload limit, split, merge or archive them in bulk. Results land next to the originals, already selected in Finder.
- **Battery**: charge, health, cycles and macOS's own charge limit at a glance.

Click 🐼 in the menu bar for a panel with the tools you pinned; right-click it for the classic menu. Each tool can be switched on or off from the Dashboard, and every shortcut and pinned tile can be changed there.

---

## Install (one line)

```bash
curl -fsSL https://raw.githubusercontent.com/darshparsanawork/macpanda/main/install.sh | bash
```

This downloads the latest release and puts `MacPanda.app` in `/Applications`. It also registers the app with Spotlight and the Finder right-click menu, then launches it. No Xcode is needed.

**Other ways to install:**

- **DMG:** download `MacPanda.dmg` from [Releases](https://github.com/darshparsanawork/macpanda/releases) and drag the app to Applications. Builds are not notarized, so the first launch needs **right-click → Open**, or run `xattr -dr com.apple.quarantine /Applications/MacPanda.app`.
- **From source:** needs the Xcode Command Line Tools (`xcode-select --install`).

  ```bash
  git clone https://github.com/darshparsanawork/macpanda && cd macpanda && ./install.sh
  ```

  A source install signs the app with a local self-signed identity (created once). Your Screen Recording permission then survives rebuilds.

**First run:**

1. The Dashboard opens. Grant **Screen Recording** when macOS asks (System Settings → Privacy & Security → Screen & System Audio Recording).
2. To give **⌘⇧3 / ⌘⇧4 / ⌘⇧5** to MacPanda, click **Hand to MacPanda** under Dashboard → Screenshot. **Give back to macOS** undoes it.

Requirements: macOS 14 Sonoma or later, on Apple silicon or Intel. OCR uses Apple's newer document-reading engine on macOS 26 and later, and the classic Vision text engine on older versions.

---

## Screenshot tool

| Shortcut | Action |
|---|---|
| **⌘⇧3** | Area capture → editor (crop, annotate, copy, save) |
| **⌘⇧2** | OCR: select an area and the text (and any QR or barcode) is copied |
| **⌘⇧1** | Color picker: click a pixel and its hex code is copied |
| **⌘⇧4** | Full-screen capture → editor |
| **⌘⇧5** | Repeat the last area |

All shortcuts can be remapped in **Dashboard → Screenshot**. A conflict with macOS or another app is flagged next to the shortcut.

**Selection overlay:**

- Crosshair with a magnifier and a live pixel size readout.
- Click a window to capture just that window.
- `Space` + drag moves the selection; `Return` takes the full screen.
- `Esc` cancels.

**Editor (Shottr-style toolbar):**

- **Output buttons:** Copy · Save · Pin, plus a backdrop menu.
- **Tools:**
  - Select, Arrow, Rectangle, Text, Step counter, Pen, Pixelate/Blur and Measure.
  - More in the `•••` menu: Crop, Line, Oval, Highlighter, Blur, Eraser, Spotlight, Magnifier and Color Picker.
- **Style popover:** 8 colors, three stroke widths, and fill.
- **Status readouts:** hovered pixel color (`Tab` copies it), image size, zoom, OCR, and a drag-out handle that drops the image into any app.
- **Keys:**
  - `⌘C` copy, `⌘S` save to Downloads, `⇧⌘S` save as.
  - `⌘Z` / `⇧⌘Z` undo/redo, `⇧⌘C` copy text (OCR), `⌘P` pin.
  - Single-letter keys switch tools (for example `A` arrow, `R` rectangle, `T` text, `P` pen).
  - `Esc` closes the editor.

After a capture, MacPanda can copy, save, open the editor, or any combination; you choose in the Dashboard. Images are saved to `~/Downloads` by default.

## File Tools (Finder right-click)

Right-click one or many files or folders in Finder → **Quick Actions / Services**:

- **Convert to PNG with MacPanda**: one click, no window. HEIC, WebP, TIFF and other images become PNGs next to the originals.
- **Compress with MacPanda**: one click, no window. Images and PDFs are shrunk under your size limit (500 KB by default).
- **Convert & Split with MacPanda**: opens the File Tools window with every action. Photos start on *Convert to PNG*, PNGs and PDFs start on *Compress to size*. Press Return to run.

When a run finishes, Finder comes forward with the new files selected.

**Compress to size** has presets for common upload limits: 100 KB, 200 KB, 500 KB (GST registration documents), 1 MB, 2 MB, 5 MB (GST refund documents) and 10 MB, or any custom size. Limits count 1 KB as 1,000 bytes, so files fit portals that count either way.

- **Images:** the highest JPEG quality that fits is chosen; if even low quality is too big, the image is scaled down just enough. Location and other metadata are removed. "Keep original format" keeps PNGs as PNG, which can only shrink by resizing.
- **PDFs:** first re-saved with optimised images so the text stays selectable. If that isn't enough, pages are rebuilt as JPEG images at falling resolution until the file fits.

You can also drag files onto the File Tools window, or set a shortcut that acts on the current Finder selection.

| Group | Actions |
|---|---|
| **Compress** | Images and PDFs under a size limit (see above) |
| **Convert** | Video/audio → MP3 · M4A · WAV; video → MP4 (H.264) · HEVC · GIF; images → JPG · PNG · HEIC, resize; images → PDF; PDF → PNG pages |
| **Split** | CSV by size (MB) or by rows, with the header repeated in every part and quoted fields kept intact · text/log by size or lines · PDF by pages · folder/ZIP into several ZIPs of at most N MB · split ZIP volumes (`.z01`…) · raw byte chunks (`.001`, `.002`, …) |
| **Merge & join** | PDFs → one PDF · CSVs → one CSV, with the header kept once · `.001`… chunks → the original file |
| **Archive** | Compress to ZIP · extract ZIP/TAR/GZ/BZ2 |

Engines:

- Apple frameworks: AVFoundation, ImageIO and PDFKit.
- [ffmpeg](https://ffmpeg.org) for MP3, WAV and GIF. If ffmpeg isn't installed, the Dashboard offers a one-click `brew install ffmpeg`.
- Large CSV and text files are streamed in 4 MB chunks, so memory stays flat on multi-GB files.

## Battery

Shows charge, whether the Mac is charging or running straight from the adapter, maximum capacity vs. new, cycle count, adapter wattage, and the charge limit macOS is holding.

To keep a mostly-plugged-in MacBook at 80%, use the charge limit built into **macOS 26.4 and later** (System Settings → Battery → ⓘ next to Charging, 80–100%). The Battery page links straight to it. When the limit is reached, the Mac stops charging and runs from the adapter. MacPanda only reads battery data; it doesn't write to the battery controller.

## Automation (URL scheme)

```bash
open "macpanda://area"          # also: fullscreen, text, color, repeat, delayed, last
open "macpanda://files?path=/Users/me/Downloads/big.csv"
open "macpanda://finder"        # File Tools on the current Finder selection
open "macpanda://png?path=/Users/me/Desktop/IMG_0001.heic"
open "macpanda://compress?path=/Users/me/Desktop/scan.pdf"
open "macpanda://panel"         # the menu-bar panel
open "macpanda://dashboard/screenshot"
```

---

## Development

```bash
make dev        # debug build, run in the terminal with logs
make test       # headless self-test: capture/editor/OCR/file tools/memory → build/selftest/
make install    # build, sign, install to /Applications, launch
make release    # build/MacPanda.zip + build/MacPanda.dmg
make uninstall  # remove the app and its settings, and give ⌘⇧3/4/5 back to macOS
```

- **Stack:** Swift + AppKit, built with Swift Package Manager. No Xcode project and no third-party dependencies.
- **Hotkeys:** Carbon `RegisterEventHotKey`, so no Accessibility permission is needed.
- **Capture:** ScreenCaptureKit.
- **Logs:** `/usr/bin/log stream --predicate 'subsystem == "com.macpanda.app"'`.

```
Sources/MacPanda/
  App/          app delegate, modules, shortcuts, hotkeys, prefs, system shortcut toggling
  Battery/      battery status (IOKit) and macOS charge-limit reading
  Dashboard/    the Dashboard window and its pages
  UI/           small AppKit kit (cards, tiles, toggles, shortcut recorder) and the menu-bar panel
  Screenshot/   capture, overlay, OCR, output, editor (canvas, annotations, renderer)
  FileTools/    action catalog, job implementations, compression, the File Tools panel
  SelfTest.swift
```

**Adding a new tool:** add a case to `ModuleID` (App/Modules.swift), its actions to `Action` (App/Shortcuts.swift), and a Dashboard page. The module switch, shortcut registration and menu-bar section come for free.

**Releases:** pushing a `v*` tag makes the [workflow](.github/workflows/release.yml) build a universal binary (arm64 + x86_64), run the self-test, and attach `MacPanda.zip` and `MacPanda.dmg` to a GitHub Release. To give release builds a stable signature, set the repository secrets `MACPANDA_P12_BASE64` and `MACPANDA_P12_PASSWORD`. Without them, builds are signed ad hoc.

## Uninstall

```bash
curl -fsSL https://raw.githubusercontent.com/darshparsanawork/macpanda/main/uninstall.sh | bash
```

## License

MIT. MacPanda is an independent project, inspired by Shottr's workflow, and is not affiliated with it.
