*English* · [Русский](README.ru.md)

<p align="center">
  <img src="docs/images/icon.png" width="128" alt="Mangosteen icon">
</p>

<h1 align="center">Mangosteen</h1>

<p align="center">
  <b>Zero-click file converter and toolbox for macOS.</b><br>
  Start dragging a file, tap a key, drop it on a segment — done.
</p>

<p align="center">
  <img src="https://img.shields.io/badge/macOS-14%2B-671E38?logo=apple&logoColor=white" alt="macOS 14+">
  <img src="https://img.shields.io/badge/Swift-SwiftUI%20%2B%20AppKit-671E38?logo=swift&logoColor=white" alt="Swift">
  <img src="https://img.shields.io/badge/works-offline-671E38" alt="Works offline">
  <img src="https://img.shields.io/badge/languages-8-671E38" alt="Languages">
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-671E38" alt="MIT License"></a>
</p>

<p align="center">
  <a href="https://github.com/SpaceCadet0/Mangosteen/releases/latest"><b>Download the latest version</b></a>
</p>

```
0.0 % CPU at rest  ·  ≈90 MB memory  ·  58 MB app (24 MB download)  ·  nothing asked at launch
```

---

Mangosteen lives in the menu bar and waits for you to drag something. Grab a file in Finder, on the desktop or in
any app, tap a modifier key without letting go, and a wheel opens right under the pointer. Drop the file on a
segment and the result appears next to the original. No windows to open, no save dialogs, no uploads, no limits.

<p align="center">
  <img src="docs/images/demo.webp" width="100%" alt="Mangosteen in action: convert, tools and actions wheels"><br>
  <sub><a href="docs/media/mangosteen-demo.mp4">Watch it as MP4</a></sub>
</p>

<p align="center">
  <img src="docs/images/en/wheel-convert.png" width="260" alt="Convert wheel">
  <img src="docs/images/en/wheel-tools.png" width="260" alt="Tools wheel">
  <img src="docs/images/en/wheel-actions.png" width="260" alt="Actions wheel">
</p>

| While dragging, tap | Wheel | What it does |
|:---:|:---:|---|
| `⇧ Shift` | **Convert** | Turns the file into another format |
| `⌘ Command` | **Tools** | Opens an editor with a live preview |
| `⌃ Control` | **Actions** | AirDrop, Float shelf, copy, move, path, Terminal |

The keys can be changed in Settings. Without dragging, the same wheels are in the menu bar menu: pick the files,
then click a segment.

A wheel can have a back side: its centre then shows “↻ N more”. Scroll over the wheel, hold the file over the centre
or click the centre to turn it over. Settings → Wheels puts any segment on the front, on the back or out of sight;
Settings → Appearance sets the accent colour, the wheel's opacity and a glass effect.

A picture can also be dragged straight out of a web browser: it is saved to Downloads and the segment works on that
file. Only the picture the browser hands over is used; links are not downloaded.

## Highlights

- **Zero clicks.** The wheel shows only what makes sense for the files you are holding.
- **Never touches the original.** Results are written next to the source; names never clash.
- **Fully offline.** Everything runs on your Mac. Nothing is uploaded, nothing is tracked.
- **No limits.** Any number of files, any size, as often as you like.
- **Finder too.** Right-click files → Services → Mangosteen opens the same wheels, and Recent Results in the menu bar lists what was made (deleting sends files to the Trash).
- **Quiet.** The only network request is Check for Updates, and only when you click it: it opens the releases page.
- **Self-contained.** ffmpeg, ffprobe, cwebp, gif2webp and vtracer are bundled inside the app.
- **Native.** SwiftUI and AppKit, ImageIO, PDFKit, Core Image and Vision.
- **Eight languages.** English, Spanish, German, French, Portuguese (Brazil), Simplified Chinese, Japanese and Russian, switchable in Settings.

## Convert

| Kind | Formats |
|---|---|
| Images | PNG, JPG, WebP, HEIC, TIFF, AVIF, GIF, PDF (several photos make one PDF) · also reads camera RAW (CR2, CR3, NEF, ARW, DNG…), JPEG XL, BMP, SVG, PSD, ICO, DDS, DICOM and more; writes ICO, ICNS, PSD, TGA, OpenEXR and a Favicon set for websites |
| PDF | to images, text or DOCX |
| Video | MP4, MOV, MKV, WebM, AVI, WMV — into each other, GIF and MP3 · also reads FLV, MPEG, VOB, TS, M2TS, 3GP, OGV |
| Audio | MP3, M4A, WAV, FLAC, OGG, Opus, AIFF, WMA · also reads APE, WavPack, AMR, AC3, DTS |
| Subtitles | SRT, VTT, ASS/SSA — into each other and into text; Tools → Subtitles saves the text subtitle tracks of a video |
| Tables | CSV, TSV, XLSX, JSON — into each other (CSV with commas, semicolons or tabs); a workbook with several sheets becomes a folder of tables |
| Archives | ZIP, TAR, TAR.GZ, 7Z, ISO — and folders into archives · also unpacks RAR, CAB, DMG, TAR.XZ, TAR.BZ2 and single GZ files |
| Documents | DOCX, ODT, RTF, RTFD, TXT, Markdown, HTML — into each other and into PDF / Soon |
| Books | EPUB, FB2 — into each other and into PDF, DOCX, RTF, TXT, Markdown and HTML; documents into books |

When the target container accepts the original streams, video is copied without re-encoding, so it is instant and
lossless. Otherwise it is encoded as H.264, HEVC or AV1, as chosen in Settings, optionally on Apple's hardware
encoders, which are several times faster.

## Tools

Every tool opens a small window with a live preview. Close it and nothing is changed.

### Images

<p align="center">
  <img src="docs/images/en/images-annotate-background.png" width="100%" alt="Annotate and Background">
</p>

- **Annotate** — arrows, shapes, text, numbered steps, pencil, highlighter, magnifier and pasted images.
- **Background** — put a photo on a colour, gradient, image or a blurred copy of itself, with margin, rounded corners (up to a circle) and shadow.
- **Editor** — light, colour, detail and effects; hold the preview to compare with the original, double-click a slider to reset it.
- **Compress** — presets, quality, target file size, resize and format change. Works for PDF too: scanned pages are redrawn as JPEG, and images on pages with text (Google Docs, Word exports) are re-encoded while the text and links stay.
- **Remove bg** — cuts the subject out of a photo with Vision and leaves the background transparent (PNG) or fills it with a colour.
- **Text** — recognises text in photos and scanned PDF pages (OCR) with progress and a Stop button, and saves it as a text file.
- **Crop** — free frame, aspect ratios or an exact size; rotate, mirror, and split into a grid of parts with movable cut lines. The Size tab resizes in pixels, percent or by the long side.
- **Collage** — grid, row, column or a featured photo on a colour or gradient, with optional shadows; drag photos in the preview or rows in the list to reorder them.
- **Redact** — finds faces and text with Vision and hides them with a fill, blur or pixels.
- **Metadata** — view everything, edit common fields, remove the location or all metadata.
- **Watermark** — text, a logo or both on photos and videos, single or tiled; on video it can also move.
- **To vector** — traces a logo, drawing or scan into SVG, in colour or black and white, without a background if you like.
- **Live → video** — saves the motion part of a Live Photo as MP4.

<p align="center">
  <img src="docs/images/en/images-editor-compress.png" width="100%" alt="Photo editor and Compress">
</p>

### PDF

- **Split** — cut a PDF into several documents: scissors between pages, leave out pages you don't need; presets for every page, in half or every N pages.
- **Page order** — reorder, rotate, duplicate and delete pages.
- **Merge** several PDFs into one.
- **Pages per sheet** — 2, 4, 6 or 9 pages on one sheet; text stays text.

### Video and audio

<p align="center">
  <img src="docs/images/en/video-bleep-redact.png" width="100%" alt="Bleep and Redact video">
</p>

- **Trim** and **Split** on a zoomable timeline with frame previews.
- **Speed**, **Volume** (EBU R128 loudness normalisation) and **Compress**.
- **Bleep** — mark words on the timeline and listen to the bleeped version before saving.
- **Redact video** — hide areas with a blur, pixels or a fill, each with its own time range.
- **Crop video**, **Join** clips and export **Frames** as PNG.
- **Channels** for audio and a **Visualizer** that turns a song into an MP4.
- **Speech to text** — subtitles from what is said, recognised on your Mac.
- Remove **black bars**, turn **HDR into SDR**, and edit the **metadata** of video, audio and PDF.

### Archives

- **Extract** archives next to the original.

## Actions

- **AirDrop** the files straight away.
- **Float** — a floating shelf with previews that holds files until you drag them somewhere else, in copy or move mode.
- **Copy** or **Move** to a folder, **copy the path**, **open in Terminal** or iTerm2.

## First launch

<p align="center">
  <img src="docs/images/en/welcome.png" width="720" alt="Welcome window">
</p>

The welcome window explains the three wheels and plays the demo animation. You can reopen it any time from the menu bar icon.

## Install

You need macOS 14 or later and a Mac with Apple silicon (M1 or later).

1. Download the ZIP from the [latest release](https://github.com/SpaceCadet0/Mangosteen/releases/latest), unzip it
   and move `Mangosteen.app` to Applications.
2. The app is signed ad hoc and not notarized, so macOS blocks the first launch. Open it once, then go to
   **System Settings → Privacy & Security** and click **Open Anyway**.

### Build it yourself

Requirements: macOS 14 or later, Xcode 26 or later, [XcodeGen](https://github.com/yonaskolb/XcodeGen), and the
Homebrew tools that get bundled into the app:

```bash
brew install xcodegen webp ffmpeg
```

Build a self-contained app (ffmpeg, ffprobe, cwebp, gif2webp and vtracer with their libraries inside) and install it into
`/Applications`:

```bash
scripts/release.sh --install
```

Without `--install`, the app stays in `build.noindex/release/Build/Products/Release/Mangosteen.app`.

## Development

```bash
xcodegen generate
xcodebuild -scheme Mangosteen -derivedDataPath build.noindex build
open build.noindex/Build/Products/Debug/Mangosteen.app
```

Tests:

```bash
xcodebuild -scheme Mangosteen -derivedDataPath build.noindex test
```

Translations live in `scripts/translations.json` (Russian strings are the keys). After adding text, build once and
run `scripts/check_translations.py --write` to see what is missing and regenerate the `.strings` files.

Debug builds can capture any tool window to check the layout:
`Mangosteen --snapshot <wheel item id> <output> <files…>` (see `AppDelegate`).

The roadmap is in [docs/PLAN.md](docs/PLAN.md) (in Russian).

The app is not sandboxed and is signed ad hoc. It is made for personal use.

## Donate

Mangosteen is free and open source. If it saves you time, you can support its development:

- [Ko-fi](https://ko-fi.com/igorrusakov)
- [Patreon](https://www.patreon.com/IgorRusakov)
- [PayPal](https://paypal.me/IgorRusakov1505)
- [Boosty](https://boosty.to/igor.rusakov)

## License

Mangosteen is released under the [MIT License](LICENSE). The release build bundles [FFmpeg](https://ffmpeg.org)
(GPL v3, built by Homebrew), [libwebp](https://chromium.googlesource.com/webm/libwebp) tools (BSD) and
[vtracer](https://github.com/visioncortex/vtracer) (MIT), which keep their own licenses.
