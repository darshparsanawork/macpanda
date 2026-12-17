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
  <b>Screenshots like Shottr</b> · <b>AI clipboard</b> · <b>Claude usage</b> · <b>Finder file tools</b> · <b>Clean links</b> · <b>Battery charge limit</b><br>
  One small menu-bar app that starts at login and keeps running. No account, no analytics, nothing uploaded. ~15 MB of memory when idle.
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
      <h3>📋 Clipboard</h3>
      <b>⌥⌘V</b> opens everything you've copied: text, code, links, images, files. Pin what you reuse, name it, and search in plain words: <i>"python code from 2 days ago in vscode"</i>, understood by Apple's on-device AI. Remembers the app and web page each copy came from.
    </td>
  </tr>
  <tr>
    <td width="50%" valign="top">
      <h3>✨ AI Usage</h3>
      Your Claude plan's <b>5-hour and weekly limits</b> live in the menu bar, plus tokens per day and per model for <b>every Claude account</b> you use with Claude Code, and API organizations via the Admin API.
    </td>
    <td width="50%" valign="top">
      <h3>🗂 File Tools</h3>
      Right-click files in Finder → <b>MacPanda</b>: it offers what fits (an MP4 → MP3, a GIF, a smaller video; 20 photos → PNG or one PDF), runs many files at once, with Best/Balanced/Smallest quality. <b>HEIC → PNG in one click</b>, <b>compress</b> images and PDFs under an upload limit (e.g. 500 KB for GST), split CSVs by MB or rows, split/merge ZIPs and PDFs, MP4 → MP3 and more.
    </td>
  </tr>
  <tr>
    <td width="50%" valign="top">
      <h3>⬇️ Video Downloader</h3>
      Copy a <b>YouTube, Instagram, TikTok, X, Facebook, Reddit or Vimeo</b> link and a small popup offers to download it: thumbnail, title, every quality with its size, or just the MP3. Clean file names from the title and channel, a few downloads at once, and 4K that plays in QuickTime.
    </td>
    <td width="50%" valign="top">
      <h3>🧹 Menu Bar Icons</h3>
      Hide icons you rarely use behind a small <b>‹</b> next to 🐼, like Bartender. Click ‹ to show them, find any icon by name in the <b>Panda Bar</b>, and arrange everything from the Dashboard. Works on <b>macOS 27</b>, where most menu bar managers broke.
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
  <img src="docs/images/demo-dashboard-tour.gif" alt="A tour of the MacPanda Dashboard" width="74%">
  &nbsp;
  <img src="docs/images/demo-menubar.gif" alt="The menu-bar panel and its widgets" width="22%">
</p>
<p align="center"><sub>The Dashboard (every tool, its settings and shortcuts) and the 🐼 menu-bar panel (your widgets, one click away). All animations on this page are recorded from the real app with <code>make demo</code>, using made-up data.</sub></p>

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

<p align="center"><img src="docs/images/demo-screenshot-editor.gif" alt="Annotating a screenshot: arrow, rectangle, text, steps, highlighter, pixelate, backdrop" width="90%"></p>

- **Editor:** Copy · Save · Pin, a backdrop menu, arrow, rectangle, text, step counter, pen, pixelate/blur, ruler, plus crop, oval, highlighter, spotlight, magnifier and color picker under `•••`. Pixel color under the cursor (`Tab` copies it), image size and zoom in the toolbar.
- **Multi-display:** all displays freeze together, so you select on whichever one you like. The crosshair, loupe and keyboard focus follow the pointer between displays. The editor opens on the display you captured, and plugging or unplugging a display cancels a selection cleanly.
- **OCR:** Apple's document-reading engine on macOS 26+ (paragraph-aware), the classic Vision engine on older versions. Small text is upscaled first for accuracy.

## 📋 Clipboard

<p align="center"><img src="docs/images/demo-clipboard.gif" alt="Clipboard: browse, filter by type, search in plain words, pin" width="90%"></p>

Press **⌥⌘V** (remappable) anywhere. The panel opens over the app you're in, without taking focus from it.

- **Pinned on top, recent below.** Pin anything (text, images, files) with ⌘P, give it a name with ⌘R, reorder pins with ⌥⌘↑/↓. ⌘1–9 picks an item instantly.
- **Do more without leaving the keyboard:** ⇧↓ selects several items and ⏎ pastes them together; ⌘T pastes a variant (plain text, one line, trimmed, UPPER/lower/Title case, pretty or minified JSON, clean link, Markdown link, just the code); ⌘E edits before pasting; ⌘Z undoes a delete; ⏸ pauses recording for 15 min, an hour, or until you resume (handy while screen sharing).
- **Keeps formatting:** text copied with bold, links or tables pastes back the same way; ⇧⏎ pastes plain. The same text copied again with different spacing stays one item.
- **Lists and numbering survive:** web pages and chat apps (ChatGPT, Claude, Google Docs…) draw "1. 2. 3." and bullets themselves, so plain text usually loses them. MacPanda rebuilds them from the formatted copy, so a prompt with numbered steps and nested bullets pastes with its numbers, even into plain-text boxes. ⌘T also offers it as **Markdown** (headings, bold, links, code blocks, tables) or as plain text.
- **Markdown, exactly:** Markdown you copy is recognised as Markdown and kept character for character; ⌘T can paste it *formatted* (rich text) instead. Copy a `.md` or `.txt` file in Finder and MacPanda keeps what's inside: search for words in it, and ⌘T pastes its text exactly or formatted.
- **Fields that block pasting:** banks often refuse a pasted account number or password. MacPanda notices: in password fields it types the text, and when ⌘V didn't change the field it types it instead ("Typed it for you"). Press ⌥⏎ in the panel to type any item, or ⌃⌥⌘V anywhere to type what's on the clipboard. Typing uses your keyboard layout and waits until you let go of the shortcut keys.
- **Pastes reliably:** waits for the app to come forward before pasting, and if a password field has taken secure keyboard input, it copies instead and tells you to press ⌘V.
- **⏎ pastes into the app you were in** (⇧⏎ as plain text). That needs the optional Accessibility permission; without it, ⏎ copies and you press ⌘V.
- **Knows what each copy is:** link, email, phone, color, number, JSON, file path, image, file, or **code with its language** (Python, Swift, JS/TS, SQL, shell…). It also records the **app** and, from browsers, the **web page** it came from.
- **Search in plain words.** Time (*yesterday*, *2 days ago*, *this morning*, *last week*), type (*code*, *link*, *image*), language and app (*from vscode*, *in chrome*) are understood instantly by built-in rules; Apple's on-device model (macOS 26+, Apple Intelligence) fills in the rest, e.g. *"the meeting link someone sent me"*. Nothing leaves your Mac. Images are OCR'd in the background so their text is searchable too.
- **Best match, and just the part you need.** Search *otp* and the top row is the newest one-time code: ⏎ pastes **482913**, not the whole message. Ask for something inside an item (*"what was the invoice total"*) and the on-device model picks the item and the exact value (*₹12,450.00*); a value that isn't really in the item is thrown away, so nothing is ever made up.
- **Hard to miss things:** numbers and words *inside* text (*6543* finds a Zoom link, *20419* finds *INV-20419*), misspellings (*invocie*), everyday words (*delivery location* finds an address, *bill total* finds an invoice), and facts noticed at copy time (one-time codes, addresses, dates, flights, amounts, error logs). When nothing has every word, close matches are shown and labelled as such.
- **Passwords too:** passwords copied from password managers (Passwords, 1Password, Bitwarden…) and anything that looks like an API key are kept like every other copy, marked with 🔑, and shown in full. Turn on *Hide them on screen* (Dashboard → Clipboard) to show them as •••• until you press Show, e.g. while screen sharing, or switch off *Save passwords*. You can also list apps to never record from.
- **Storage:** a local SQLite database with full-text search. Keep 200 to 5,000 items for 7 days to a year (default 1,000 / 30 days). Pins are kept forever.

**iPhone.** MacPanda works with Apple's **Universal Clipboard**: copy on the Mac, paste on your iPhone (and back). Dashboard → Clipboard checks the requirements (same Apple Account, Wi-Fi, Bluetooth, Handoff on both). Apple only syncs the *latest* copy, for a short time; your full history stays on the Mac.

## ✨ AI Usage

See how much of your Claude plan you've used, for every account, from the menu bar.

<p align="center">
  <img src="docs/images/demo-ai-connect.gif" alt="Connecting a Claude account: Sign in with Claude, approve in the browser, connected" width="44%">
  <img src="docs/images/demo-ai-usage.gif" alt="AI Usage: 5-hour and weekly limits for two accounts, daily tokens by model" width="54%">
</p>

- **Connect with one click:** *Sign in with Claude* opens claude.ai in your browser; approve, and the account is connected. The sign-in is done by Claude Code, Anthropic's official app (MacPanda installs it for you from claude.ai if it's missing), so MacPanda never sees your password or tokens. Anthropic doesn't allow other apps to offer claude.ai login themselves; this keeps you inside the rules.
- **Live plan limits (Pro / Max):** turned on automatically when you connect. Claude Code hands MacPanda the official 5-hour and weekly `rate_limits` after every reply through its status line, with reset times. Your existing status line keeps working (it's chained, and restored if you turn this off). The numbers refresh whenever Claude Code runs.
- **Daily history:** tokens per day and per model (input, output, cache) for the last 7/14/30 days, read from Claude Code's local session files, with an estimated cost.
- **Several accounts:** press *Connect another Claude account* and sign in with a different account; each gets its own Claude Code folder (`~/.claude`, `~/.claude-account2`, …). Rename, sign out or hide accounts from the card's ••• menu. To use one in Terminal: `CLAUDE_CONFIG_DIR=~/.claude-account2 claude`.
- **API organizations:** paste an Admin API key (`sk-ant-admin…`) to chart an organization's daily tokens by model. The key is stored in your Keychain only.
- MacPanda never reads Claude sign-in tokens, only the account's email and organization name.

## 🐼 Menu bar & always on

<p align="center">
  <img src="docs/images/demo-menubar.gif" alt="Menu-bar widgets: reorder and hide" width="34%">
  <img src="docs/images/menubar-settings.png" alt="Menu Bar settings: widget order and visibility" width="62%">
</p>

- **Click 🐼 for your widgets:** clipboard search with pins and latest copies, capture tiles, AI usage bars, File Tools, Link Cleaner and battery. Choose which appear and in what order in Dashboard → Menu Bar. Right-click 🐼 for the classic menu.
- **Separate icons:** an ✨ AI icon with your highest plan % (amber at 70%, red at 90%) and, optionally, a clipboard icon.
- **Always running:** MacPanda installs a per-user launch agent. It starts quietly at login (no windows, no prompts), keeps every tool working with the Dashboard closed, and is restarted by macOS if it ever crashes. Quit keeps it quit until next login. Turn it off in Dashboard → General → Open at login.

## 🗂 File Tools

Right-click files or folders in Finder → **MacPanda ▸**. The menu lists only what fits the selection, most likely first:

| You select | MacPanda offers |
|---|---|
| A video | Convert to MP3 · M4A · Compress video · MP4 · Make a GIF · WAV |
| 6 videos | Convert 6 videos to MP3 · Compress 6 videos · Make 6 GIFs… |
| iPhone photos (HEIC, ProRAW DNG), WebP, AVIF, TIFF… | Convert to PNG · Convert to JPEG (most compatible, keeps date & camera info) · **Remove background** · Compress to a size… · Combine into one PDF · Resize… |
| iPhone videos (MOV) | Convert to MP4 (instant when it's already H.264) · MP3 · M4A (instant copy of the audio) · Compress video · Make a GIF |
| PDFs | Compress to a size… · Merge into one · Pages to PNG · Split… |
| CSVs, text, archives, folders | Split… · Merge · Extract · Compress to ZIP · Split into ZIPs for email… |

<p align="center">
  <img src="docs/images/demo-finder-menu.gif" alt="Finder right-click → MacPanda: actions for a video, for six videos, for twelve photos; one click runs them" width="49%">
  <img src="docs/images/demo-file-tools.gif" alt="File Tools window: suggested actions, Best / Balanced / Smallest quality, where to save" width="49%">
</p>

- **One click runs it.** A small card shows progress (*4 of 6 done · 71%*), with Cancel. When it's done, Finder selects the results and the card shows the saving (*640 MB → 58 MB*). Items ending in … ask first.
- **More options…** opens the File Tools window: the suggestions as big buttons, every other action one click away, **Best · Balanced · Smallest** quality (what each means is shown, e.g. *HEVC · up to 1080p*, *~190 kbps*, *540 px · 12 fps*), sizes, and where to save (next to the originals, Downloads, or any folder). Your choices are remembered per action.
### ✂️ Remove background

<p align="center"><img src="docs/images/demo-remove-background.gif" alt="Remove background: a parrot photo, then the cut-out on transparency, then on white" width="44%"></p>

One click in Finder (MacPanda → **Remove background**), or Image tools in the File Tools window. It uses Apple's own subject-lifting model, the one behind "Lift subject" in Photos, running on the Mac's Neural Engine. Nothing is uploaded and nothing is downloaded.

- **Sharp edges at full resolution:** the subject is found on a ≤ 2048 px copy (fast, light), then the mask is brought back to full size with an edge-preserving upsample guided by the photo itself, so outlines and fur stay crisp.
- **Transparent PNG** by default; **white background (JPEG)** and **crop to the subject** are one choice away. The photo's date and camera details are kept.
- Measured on an M2 Pro: a 512 px photo in 0.4 s, a 36 MP photo in about 1.1 s; memory is handed back right after.

### ⚡️ Fast without overloading your Mac

- **Shortcuts instead of re-encoding:** an iPhone MOV that's already H.264 becomes an MP4 by repackaging (75 MB in 0.12 s, no quality loss); M4A copies AAC audio straight out (0.07 s); a video that's already compact HEVC is left alone.
- **Adapts as it runs:** before each file starts, MacPanda checks the Mac's performance cores, heat, Low Power Mode, battery and memory pressure. Big batches use every core when plugged in and cool, slow down by themselves when the Mac warms up or runs on battery (the progress card says why), and speed back up after. Huge files go one at a time.
- **Memory-aware:** each file's working memory is estimated up front (a 48 MP photo needs far more than a 12 MP one), and the batch stays within about a fifth of your RAM.
- **Polite:** one-click jobs run at background priority so the Mac stays responsive; ffmpeg gets only its share of cores; the Finder menu is built from file names alone, so it opens instantly even for hundreds of files.
- **Easy to take back:** the progress card shows time left, then **Undo** (moves the new files to the Trash; originals are never touched). Long jobs wait for you with a soft sound instead of disappearing.

| Group | Actions |
|---|---|
| **Convert** | Images → PNG · JPEG · HEIC, resize · images → one PDF · PDF → PNG pages · video/audio → MP3 · M4A · WAV · video → MP4 · HEVC · GIF |
| **Compress** | Images and PDFs under **100 KB · 200 KB · 500 KB (GST registration) · 1 MB · 2 MB · 5 MB (GST refunds) · 10 MB** or any size. Best quality that fits; location metadata removed. |
| **Split** | CSV by MB or rows (header in every part, quoted newlines safe) · text by size/lines · PDF every N pages · folder/ZIP into ZIPs ≤ N MB · ZIP volumes · raw `.001` parts |
| **Merge** | PDFs · CSVs (header once) · `.001` parts → original |
| **Archive** | ZIP · extract ZIP/TAR/GZ/BZ2/XZ |

Measured on an M2 Pro MacBook Pro: HEIC → PNG in **0.3 s**, an 11 MB PNG photo → **490 KB** in **0.4 s**. Multi-GB CSVs stream in 4 MB chunks. Media uses Apple's encoders; MP3/GIF/WAV use [ffmpeg](https://ffmpeg.org) (one-click install from the Dashboard).

## ⬇️ Video Downloader

<p align="center"><img src="docs/images/video-popup.png" alt="The download popup: thumbnail, title, quality with size, MP3, Download" width="46%"></p>

Copy a video link anywhere (browser, WhatsApp, Slack…). A popup appears top-right without taking focus from what you're doing:

- **Picks for you, lets you choose:** every quality the video has (4K, 1440p, 1080p, 720p…) with its estimated size, or **MP3 / M4A** audio. It remembers your last choice.
- **Plays everywhere:** MP4 with H.264 + AAC whenever the site offers it. YouTube's 4K and 1440p only come as VP9/AV1, so MacPanda converts them to **HEVC** with the Mac's media engine, so they play in QuickTime, Photos and on iPhone.
- **Smart names:** `How Rockets Work — Veritasium (1080p).mp4`. For reels and posts, whose titles are often just "Video by …", the name comes from the first line of the caption: `Sunrise over the Himalayas — @natgeo.mp4`. It never overwrites a file.
- **Several at once:** copy text with several links and download them all in one click. A YouTube link that's part of a playlist offers the whole playlist. A few downloads run side by side (you choose how many). Cancelling removes the partial files.
- **Live progress** in the popup (speed, time left), then **Show in Finder · Open · Copy** (copy the file to paste into WhatsApp or Mail). The **Downloads** window lists everything and takes any link from any site yt-dlp supports.
- **Sign-in only when needed:** many Instagram reels and some X, Facebook and age-restricted YouTube videos need you signed in. The popup then offers to use the sign-in from a browser you're logged in to (Chrome, Safari, Firefox, Brave, Edge…). yt-dlp reads it on your Mac; MacPanda never sees or stores it. Set it to ask each time (default), always use one browser, or never.
- **Per site:** switch the popup off for any site in Dashboard → Video Downloader. Quality, folder, parallel downloads and how long the popup stays are there too.

It runs [yt-dlp](https://github.com/yt-dlp/yt-dlp) with ffmpeg. MacPanda uses your Homebrew copy if you have one, or installs its own (checked against its published SHA-256) that updates itself daily, since sites change often. YouTube also needs a JavaScript runtime: `brew install deno`.

Download only videos you have the right to keep, such as your own uploads or videos whose creators allow it. Some sites' terms forbid downloading.

## 🧹 Menu Bar Icons

A small **‹** sits next to 🐼. Icons left of it are hidden until you click ‹. Right-click it for options; ⌥-click it for the Panda Bar.

- **Arrange from the Dashboard:** every icon is listed with **Hide / Show / Always Hide** buttons, and MacPanda moves it for you with a ⌘-drag, as you would. Or ⌘-drag icons yourself. **Tidy Up** hides every third-party icon in one click; **Show All** brings everything back.
- **Three sections:** shown, hidden behind ‹, and optionally **always hidden** (never in the menu bar; open them from the Panda Bar).
- **Panda Bar and Search:** a bar under the menu bar lists hidden icons by name (Wi‑Fi, Battery and other macOS icons get their own symbols). Search by name and press ⏎ to open an icon's menu. MacPanda shows it just long enough to open, then hides it again.
- **You decide when they hide:** they stay shown until you click ‹ again (default), or hide automatically after 5–30 seconds. Optionally show them when you hover over the right side of the menu bar. Shortcuts for both are in the Dashboard.
- **macOS 27:** macOS 27 throws out status items that get too wide, which broke the trick every menu bar manager used. MacPanda instead uses macOS 27's own menu bar allow-list (the mechanism behind exam mode, first found by [Hidden Bar](https://github.com/consolelabs/hidden)): macOS hides the icons and reflows the bar itself, so nothing ends up behind the notch. On macOS 27, hiding is per app, and macOS keeps its own icons (Wi‑Fi, battery, clock) visible; remove those in System Settings › Menu Bar. While icons are hidden, a click on the clock still opens Notification Center: MacPanda lifts the restriction for it.
- **macOS 14–26:** the classic way: the ‹ divider widens to push hidden icons out of the menu bar.
- Needs Accessibility to find, open and move icons. MacPanda must run from /Applications.

## 🔗 Link Cleaner

Off by default; switch it on in the setup assistant, the Dashboard or the menu-bar panel. Then just copy links as usual.

<p align="center"><img src="docs/images/demo-link-cleaner.gif" alt="Link Cleaner: a tracked link becomes a clean one when pasted" width="80%"></p>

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

<p align="center"><img src="docs/images/demo-setup.gif" alt="Setup assistant: tools, permissions, shortcuts, battery, done" width="74%"></p>

The first launch walks you through five steps: tools → permissions → shortcuts → battery → done. Each permission row **turns green by itself** as soon as macOS confirms it. If Screen Recording needs a restart, MacPanda relaunches straight back to the same step.

| Permission | Why | When |
|---|---|---|
| Screen Recording | See the screen when you press a capture shortcut | Screenshot Tool on |
| Automation → Finder | Read the Finder selection for the optional File Tools shortcut | Optional |
| Accessibility | Paste a clipboard item straight into the app you're in | Optional |
| Administrator (once) | Install the Battery Helper | Only for limits below 80% |

MacPanda never asks for Full Disk Access, Input Monitoring, camera or microphone. Reopen the assistant any time from Dashboard → General, or with `open macpanda://setup`.

## 🤖 Automation

```bash
open "macpanda://area"          # also: fullscreen, text, color, repeat, delayed, last
open "macpanda://png?path=/Users/me/Desktop/IMG_0001.heic"
open "macpanda://compress?path=/Users/me/Desktop/scan.pdf"
open "macpanda://files?path=/Users/me/Downloads/big.csv"
open "macpanda://clipboard?q=python%20yesterday"   # clipboard, pre-searched
open "macpanda://ai"            # AI Usage (macpanda://ai/live turns on live limits)
open "macpanda://panel"         # the menu-bar panel
open "macpanda://download?url=https://youtu.be/…"   # download popup for any link
open "macpanda://videos"        # the Downloads window
open "macpanda://bar/toggle"    # show/hide hidden menu bar icons (also bar/bar, bar/search)
open "macpanda://dashboard/battery"
open "macpanda://setup"
```

Works from Raycast, Alfred, Shortcuts, Stream Deck or any script.

---

## 🛠 Development

```bash
make dev        # debug build, run in the terminal with logs
make demo       # re-record the README animations from the real UI (made-up data) → docs/images/demo-*.gif
make test       # headless self-test: capture, editor, OCR, every file action, compression,
                #   Link Cleaner (17 real-world links), battery-helper logic, clipboard
                #   (classifier, capture, search, on-device AI), AI usage + bridge, UI snapshots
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
│  ├─ Clipboard/             history store (SQLite + FTS5), classifier, search + on-device AI, panel
│  ├─ AIUsage/               accounts, Claude Code history, status-line bridge, Admin API, page
│  ├─ LinkCleaner/           rules (pure, tested); shares the clipboard watcher
│  ├─ Battery/               status (IOKit) + charge limit (macOS limit & helper install)
│  └─ SelfTest.swift
├─ MacPandaFinder/           Finder extension: the "MacPanda ▸" right-click menu
├─ PandaSuggest/             which actions fit a set of files (shared by the app and the extension)
├─ MacPandaStatusline/       Claude Code status-line bridge (writes live plan limits for MacPanda)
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
<details><summary><b>MacPanda doesn't show up in Finder's right-click menu</b></summary>
Dashboard → File Tools → Finder menu → <i>Turn On</i> (or System Settings → General → Login Items &amp; Extensions → File Providers / Finder → MacPanda). If it's on and still missing, relaunch Finder (⌥-right-click Finder in the Dock → Relaunch).
</details>
<details><summary><b>Why ⌥⌘V and not ⌘⇧V?</b></summary>
⌘⇧V (or ⌥⇧⌘V) is "Paste and Match Style" in many apps. Pick any shortcut in Dashboard → Clipboard.
</details>
<details><summary><b>Does MacPanda keep my passwords?</b></summary>
Yes, if you copy them: they're kept in your clipboard history (on this Mac only) like any other copy, marked 🔑, until you delete them or they age out with the rest of the history. Turn off <i>Save passwords</i> in Dashboard → Clipboard to stop that, or <i>Hide them on screen</i> to mask them.
</details>
<details><summary><b>Can my iPhone see my whole clipboard history?</b></summary>
Not without an iPhone app. Apple's Universal Clipboard shares the latest copy between nearby devices for a short time, both ways, and MacPanda keeps the full history on the Mac.
</details>
<details><summary><b>The AI Usage plan bars are empty</b></summary>
Connect the account with <i>Sign in with Claude</i> (live limits switch on automatically), then use Claude Code once: the numbers arrive with its next reply. They're only sent for Pro/Max plans. Usage on claude.ai and the Claude apps counts toward the same limits, so the bars reflect it the next time Claude Code reports.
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
