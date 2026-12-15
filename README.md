<p align="center">
  <img src="docs/images/banner.png" alt="MacPanda — the free, open-source toolbox in your Mac's menu bar" width="100%">
</p>

<p align="center">
  <a href="https://github.com/darshparsanawork/macpanda/releases/latest"><img alt="Latest release" src="https://img.shields.io/github/v/release/darshparsanawork/macpanda?style=flat-square&color=4f46e5"></a>
  <img alt="macOS 14+" src="https://img.shields.io/badge/macOS-14%2B-111?style=flat-square&logo=apple">
  <img alt="Apple silicon and Intel" src="https://img.shields.io/badge/Apple%20silicon%20%2B%20Intel-universal-0ea5e9?style=flat-square">
  <img alt="Swift" src="https://img.shields.io/badge/Swift-AppKit-f97316?style=flat-square&logo=swift&logoColor=white">
  <a href="LICENSE"><img alt="MIT license" src="https://img.shields.io/badge/license-MIT-22c55e?style=flat-square"></a>
</p>

<p align="center">
  <b>Screenshots like Shottr</b> · <b>Finder file tools</b> · <b>Clean links</b> · <b>Battery charge limit</b><br>
  One small menu-bar app. No account, no analytics, nothing uploaded. ~15 MB of memory when idle.
</p>

---

## ⚡️ Install in one line

```bash
curl -fsSL https://raw.githubusercontent.com/darshparsanawork/macpanda/main/install.sh | bash
```

This downloads the latest release into `/Applications`, adds it to Spotlight and Finder's right-click menu, and opens a **setup assistant** that walks you through tools, permissions and shortcuts.

<details>
<summary>Other ways to install</summary>

- **DMG:** download `MacPanda.dmg` from [Releases](https://github.com/darshparsanawork/macpanda/releases/latest) and drag MacPanda to Applications. Builds aren't notarized, so open it the first time with **right-click → Open**, or run `xattr -dr com.apple.quarantine /Applications/MacPanda.app`.
- **From source** (needs Xcode Command Line Tools: `xcode-select --install`):
  ```bash
  git clone https://github.com/darshparsanawork/macpanda && cd macpanda && ./install.sh
  ```
  Source installs are signed with a local identity, so permissions survive rebuilds.

</details>

## 🧰 What's inside

<table>
  <tr>
    <td width="50%" valign="top">
      <h3>📸 Screenshot Tool</h3>
      Shottr-style area capture with an annotation editor, OCR that copies text (and QR codes), a one-click color picker, pins, and repeat-last-area. Works across every connected display.
    </td>
    <td width="50%" valign="top">
      <h3>🗂 File Tools</h3>
      Right-click in Finder: <b>HEIC → PNG in one click</b>, <b>compress</b> images and PDFs under an upload limit (e.g. 500 KB for GST), split CSVs by MB or rows, split/merge ZIPs and PDFs, MP4 → MP3 and more.
    </td>
  </tr>
  <tr>
    <td width="50%" valign="top">
      <h3>🔗 Link Cleaner</h3>
      Copy a link, paste it clean. Strips <code>utm_*</code>, <code>gclid</code>, <code>fbclid</code>, YouTube's <code>si</code>, Amazon's <code>ref</code>… while keeping timestamps, search terms and login/verification links intact.
    </td>
    <td width="50%" valign="top">
      <h3>🔋 Battery</h3>
      Hold your MacBook at <b>50, 60, 70, 80… %</b> and run from the adapter. 80%+ uses macOS's own limit; lower limits use a tiny optional helper. Health, cycles and adapter info at a glance.
    </td>
  </tr>
</table>

<p align="center">
  <img src="docs/images/dashboard-home.png" alt="MacPanda Dashboard" width="74%">
  &nbsp;
  <img src="docs/images/menubar-panel.png" alt="Menu-bar panel" width="22%">
</p>
<p align="center"><sub>The Dashboard (switch tools on and off, map shortcuts) and the 🐼 menu-bar panel (your pinned tools, one click away).</sub></p>

---

## 📸 Screenshot Tool

| Shortcut | What it does |
|---|---|
| **⌘⇧3** | Select an area, or click a window → editor (crop, annotate, copy, save, pin) |
| **⌘⇧2** | Select an area → its **text** (and any QR / barcode) is copied |
| **⌘⇧1** | Click any pixel → its **hex color** is copied |
| **⌘⇧4** | Full screen of the display under the pointer → editor |
| **⌘⇧5** | Repeat the last area |

Every shortcut can be remapped in the Dashboard. The setup assistant offers to hand ⌘⇧3/4/5 over from macOS (one click to give them back).

<p align="center"><img src="docs/images/editor.png" alt="Shottr-style editor" width="90%"></p>

- **Editor:** Copy · Save · Pin, a backdrop menu, arrow, rectangle, text, step counter, pen, pixelate/blur, ruler, plus crop, oval, highlighter, spotlight, magnifier and color picker under `•••`. Pixel color under the cursor (`Tab` copies it), image size and zoom in the toolbar.
- **Multi-display:** all displays freeze together, so you select on whichever one you like. The crosshair, loupe and keyboard focus follow the pointer between displays. The editor opens on the display you captured, and plugging or unplugging a display cancels a selection cleanly.
- **OCR:** Apple's document-reading engine on macOS 26+ (paragraph-aware), the classic Vision engine on older versions. Small text is upscaled first for accuracy.

## 🗂 File Tools

Right-click files or folders in Finder → **Quick Actions**:

| Action | |
|---|---|
| **Convert to PNG with MacPanda** | One click, no window. HEIC / WebP / TIFF → PNG next to the original, and Finder selects the result. |
| **Compress with MacPanda** | One click, no window. Images & PDFs shrink under your size limit (500 KB by default). |
| **Convert & Split with MacPanda** | The full window: photos start on *Convert to PNG*, PNGs and PDFs on *Compress*. Press ⏎. |

<p align="center"><img src="docs/images/file-tools-heic.png" alt="File Tools window" width="46%"></p>

| Group | Actions |
|---|---|
| **Convert** | Images → PNG · JPEG · HEIC, resize · images → one PDF · PDF → PNG pages · video/audio → MP3 · M4A · WAV · video → MP4 · HEVC · GIF |
| **Compress** | Images and PDFs under **100 KB · 200 KB · 500 KB (GST registration) · 1 MB · 2 MB · 5 MB (GST refunds) · 10 MB** or any size. Best quality that fits; location metadata removed. |
| **Split** | CSV by MB or rows (header in every part, quoted newlines safe) · text by size/lines · PDF every N pages · folder/ZIP into ZIPs ≤ N MB · ZIP volumes · raw `.001` parts |
| **Merge** | PDFs · CSVs (header once) · `.001` parts → original |
| **Archive** | ZIP · extract ZIP/TAR/GZ/BZ2/XZ |

Measured on an M2 Pro MacBook Pro: HEIC → PNG in **0.3 s**, an 11 MB PNG photo → **490 KB** in **0.4 s**. Multi-GB CSVs stream in 4 MB chunks. Media uses Apple's encoders; MP3/GIF/WAV use [ffmpeg](https://ffmpeg.org) (one-click install from the Dashboard).

## 🔗 Link Cleaner

Off by default; switch it on in the setup assistant, the Dashboard or the menu-bar panel. Then just copy links as usual.

| You copy | You paste |
|---|---|
| `shop.example.com/dashboard?gclid=Cj0K&gad_source=1&srsltid=AfmB&tab=billing` | `shop.example.com/dashboard?tab=billing` |
| `youtube.com/watch?v=dQw4w9WgXcQ&t=42s&si=AbCdEf&pp=ygUF` | `youtube.com/watch?v=dQw4w9WgXcQ&t=42s` |
| `google.com/url?url=https://news.site/story?utm_source=x…` | `news.site/story` |
| `amazon.in/Apple-MacBook/dp/B0CX23V2ZK/ref=sr_1_3?crid=…&th=1` | `amazon.in/dp/B0CX23V2ZK?th=1` |
| `app.example.com/verify?token=eyJ…&email=a@b.com&utm_campaign=welcome` | `app.example.com/verify?token=eyJ…&email=a@b.com` |
| `bucket.s3.amazonaws.com/f.pdf?X-Amz-Signature=…` | *unchanged: signed links are never touched* |

How it stays safe:

1. **Only known trackers go.** About 60 names are removed everywhere (`utm_*`, `gclid`, `fbclid`, `msclkid`, `mc_cid`, `_hsenc`, `mkt_tok`, `srsltid`…), plus per-site rules for YouTube, X, Instagram, Spotify, LinkedIn, Facebook, Reddit, TikTok, AliExpress, eBay and Bing. Any parameter it doesn't recognise is kept.
2. **Signed links** (pre-signed downloads, signed verification emails) are left exactly as copied.
3. **Login, reset and invite links** keep their `token`, `code`, `state`, `oobCode` and so on.
4. **Password-manager copies** are ignored, as is any domain you exclude.
5. **Undo:** click the notice to get the original link back.

It checks one number every 0.4 s and reads the clipboard only when it changes. <a href="docs/images/link-cleaner.png">Screenshot</a>.

## 🔋 Battery

| Limit | How it's held | Needs |
|---|---|---|
| **80, 85, 90, 95 %** | macOS's own Charge Limit (macOS 26.4+). Charging stops at the limit and the Mac runs from the adapter. | Nothing. No password, nothing installed. |
| **50, 60, 70 %** | The optional **MacPanda Battery Helper**, a ~120 KB background service, installed once with your admin password. | Removable any time; removing it restores normal charging. |
| **Off** | Factory charging to 100%. | |

The helper picks the best method the Mac's firmware allows:

- **Charge pause:** charging stops at the limit while the Mac stays on the adapter.
- **Firmware limit:** the firmware enforces the limit itself.
- **Adapter mode:** on macOS 27, where Apple locked the charge keys, the Mac switches to battery at the limit and back to the adapter 3% lower.

Safety rules:

- The adapter is always restored before sleep, at 10% battery, and when the helper stops.
- macOS's own 80% limit stays on as a backstop.
- The real controller state is re-checked every 30 s.

<p align="center"><img src="docs/images/battery.png" alt="Battery page" width="74%"></p>

## 🚀 Setup assistant & permissions

<p align="center">
  <img src="docs/images/setup-welcome.png" alt="Setup: choose tools" width="48%">
  <img src="docs/images/setup-permissions.png" alt="Setup: permissions with live status" width="48%">
</p>

The first launch walks you through five steps: tools → permissions → shortcuts → battery → done. Each permission row **turns green by itself** as soon as macOS confirms it. If Screen Recording needs a restart, MacPanda relaunches straight back to the same step.

| Permission | Why | When |
|---|---|---|
| Screen Recording | See the screen when you press a capture shortcut | Screenshot Tool on |
| Automation → Finder | Read the Finder selection for the optional File Tools shortcut | Optional |
| Administrator (once) | Install the Battery Helper | Only for limits below 80% |

MacPanda never asks for Accessibility, Full Disk Access, Input Monitoring, camera or microphone. Reopen the assistant any time from Dashboard → General, or with `open macpanda://setup`.

## 🤖 Automation

```bash
open "macpanda://area"          # also: fullscreen, text, color, repeat, delayed, last
open "macpanda://png?path=/Users/me/Desktop/IMG_0001.heic"
open "macpanda://compress?path=/Users/me/Desktop/scan.pdf"
open "macpanda://files?path=/Users/me/Downloads/big.csv"
open "macpanda://panel"         # the menu-bar panel
open "macpanda://dashboard/battery"
open "macpanda://setup"
```

Works from Raycast, Alfred, Shortcuts, Stream Deck or any script.

---

## 🛠 Development

```bash
make dev        # debug build, run in the terminal with logs
make test       # headless self-test: capture, editor, OCR, every file action, compression,
                #   Link Cleaner (17 real-world links), battery-helper logic, UI snapshots
make install    # build, sign, install to /Applications, launch
make release    # build/MacPanda.zip + build/MacPanda.dmg
```

- **Stack:** Swift + AppKit via Swift Package Manager. No Xcode project and no third-party dependencies.
- **Hotkeys:** Carbon (no Accessibility permission needed).
- **Capture:** ScreenCaptureKit.
- **Logs:** `/usr/bin/log stream --predicate 'subsystem == "com.macpanda.app"'`.

```
Sources/
├─ MacPanda/                 the menu-bar app
│  ├─ App/                   launch, modules, shortcuts & hotkeys, prefs, macOS shortcut hand-over
│  ├─ Setup/                 setup assistant + live permission checks
│  ├─ Dashboard/             Dashboard window and its pages
│  ├─ UI/                    AppKit kit (cards, tiles, recorder), menu-bar panel, multi-display placement
│  ├─ Screenshot/            capture, multi-display overlay, OCR, output, Editor/
│  ├─ FileTools/             action catalog, jobs, compression, File Tools window
│  ├─ LinkCleaner/           rules (pure, tested) + clipboard watcher
│  ├─ Battery/               status (IOKit) + charge limit (macOS limit & helper install)
│  └─ SelfTest.swift
├─ MacPandaBatteryHelper/    optional root daemon for limits below 80%
└─ CSMC/                     tiny C client for the battery controller (SMC)
```

**Adding a tool:**

1. Add a case to `ModuleID` (App/Modules.swift).
2. Add its shortcuts to `Action` (App/Shortcuts.swift), if any.
3. Add a page in `DashboardPages`.

The module switch, hotkey registration, menu-bar section and setup toggle come for free.

**Releases:** pushing a `v*` tag makes the [workflow](.github/workflows/release.yml) build a universal app (arm64 + x86_64), run the self-test and attach the ZIP and DMG to a GitHub Release.

## ❓ FAQ

<details><summary><b>macOS asks for Screen Recording again after an update</b></summary>
Release builds are signed ad hoc, so macOS treats each one as new. Install from source (or set the signing secrets in the workflow) for a stable identity.
</details>
<details><summary><b>The Finder actions don't show up</b></summary>
Dashboard → File Tools → <i>Refresh Finder menu</i>, then relaunch Finder (⌥-right-click Finder in the Dock → Relaunch). They live under <b>Quick Actions</b> in the right-click menu.
</details>
<details><summary><b>How do I remove the Battery Helper?</b></summary>
Dashboard → Battery → <i>Remove…</i> It stops, restores normal charging and deletes itself. <code>./uninstall.sh</code> also removes it.
</details>

## Uninstall

```bash
curl -fsSL https://raw.githubusercontent.com/darshparsanawork/macpanda/main/uninstall.sh | bash
```

## License

MIT. MacPanda is an independent project, inspired by Shottr's workflow, and is not affiliated with it.
