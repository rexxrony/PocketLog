<div align="center">

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/icon-dark.png" />
  <source media="(prefers-color-scheme: light)" srcset="docs/screenshots/icon-light.png" />
  <img src="docs/screenshots/icon-dark.png" width="96" alt="PocketLog Icon" />
</picture>

# PocketLog

**Fast, full-quality D-Log & D-Log 2 batch video converter for macOS.**

[![Download DMG](https://img.shields.io/badge/Download-PocketLog%20v1.0.0%20(.dmg)-f2f1ee?style=for-the-badge&logo=apple&logoColor=080808&labelColor=080808)](https://github.com/rexxrony/PocketLog/releases/latest/download/PocketLog-1.0.0-arm64.dmg)
[![macOS 26+](https://img.shields.io/badge/macOS-26%2B%20(Apple%20Silicon)-101010?style=for-the-badge&labelColor=191919)](https://github.com/rexxrony/PocketLog/releases/latest)
[![Swift 6](https://img.shields.io/badge/Swift-6-101010?style=for-the-badge&logo=swift&logoColor=f2f1ee&labelColor=191919)](Package.swift)

<br />

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/pocketlog-features-dark.png" />
  <source media="(prefers-color-scheme: light)" srcset="docs/screenshots/pocketlog-features-light.png" />
  <img src="docs/screenshots/pocketlog-features-dark.png" width="100%" alt="PocketLog — Auto Detection, Live Preview, AI Auto & Export" />
</picture>

</div>

---

## Main Features

- **Automatic D-Log / D-Log 2 Detection** — Reads exact camera metadata and color tags to separate D-Log and D-Log 2 clips automatically, with one-click manual override.
- **GPU-Accelerated Exports** — Uses Apple Silicon Metal 3D tetrahedral LUT interpolation + VideoToolbox hardware encoding to convert 4K 10-bit footage far faster than CPU encoding.
- **Full-Quality Output** — Preserves original resolution, frame rate, color tags, and stream-copied audio. Outputs **ProRes 422 HQ** (default), **ProRes 422**, or opt-in **HEVC 10-bit**. Original files are never modified.
- **Built-In LUTs & AI Auto Lighting** — Ships ready to use with encrypted `.cube` LUT packs, live LUT preview, split compare, exposure/lighting sliders, and on-device **AI Auto** balancing (individually per clip when using *Apply to All*).
- **Smart Export & Queue Control** — Export selected clips only (or all when none are selected), delete selected clips with a toolbar badge counter, rename files automatically (`DLOG` / `DLOG2`), and export to a **Folder** or **ZIP** archive.
- **Already-Exported Tagging** — Tags exported videos automatically so re-imported exports are recognized, badged (**Graded D-Log** / **Graded D-Log 2**), sorted to the bottom, and listed under **Exported**.
- **Camera Import & Safe Eject** — Detects plugged-in cameras/SD cards with instant thumbnails, `⌘`-click selection, and safe **Eject**.
- **Adaptive Dark & Light UI** — Minimal dark (`#060606`) and light (`#f2f1ee`) theme that automatically follows macOS appearance, with Undo/Redo and Force Touch haptics.

---

## Screenshots

<table>
  <tr>
    <th align="center">Queue, Preview &amp; AI Auto (Dark)</th>
    <th align="center">Queue, Preview &amp; AI Auto (Light)</th>
  </tr>
  <tr>
    <td><img src="docs/screenshots/pocketlog-features-dark.png" alt="PocketLog Dark Mode with Clips and AI Auto" /></td>
    <td><img src="docs/screenshots/pocketlog-features-light.png" alt="PocketLog Light Mode with Clips and AI Auto" /></td>
  </tr>
  <tr>
    <th align="center">Camera Detection &amp; Safe Eject</th>
    <th align="center">Custom DMG Installer</th>
  </tr>
  <tr>
    <td><img src="docs/screenshots/pocketlog-camera.png" alt="PocketLog Connected Camera" /></td>
    <td><img src="docs/screenshots/pocketlog-dmg.png" alt="PocketLog DMG Installer" /></td>
  </tr>
</table>

---

## Download & Install

1. Download **[PocketLog-1.0.0-arm64.dmg](https://github.com/rexxrony/PocketLog/releases/latest/download/PocketLog-1.0.0-arm64.dmg)** from the [latest release](https://github.com/rexxrony/PocketLog/releases/latest).
2. Open the `.dmg` and drag **PocketLog.app** into **Applications**.
3. Everything needed (`ffmpeg`, `ffprobe`, `exiftool`, and LUTs) is bundled inside the app.

> **First launch note:** Because this build is ad-hoc signed, macOS may show a Gatekeeper prompt on first launch. Open **System Settings → Privacy & Security → Open Anyway**, or run:
> ```bash
> xattr -dr com.apple.quarantine /Applications/PocketLog.app
> ```

**Requirements:** macOS 26+ on Apple Silicon (`arm64`).

---

## Build from Source

```bash
git clone https://github.com/rexxrony/PocketLog.git
cd PocketLog
swift test
./scripts/build-app.sh
open dist/PocketLog.app
```

*(Place `ffmpeg`, `ffprobe`, and `exiftool` inside `Resources/bin/` if you want the CLI fallback tools bundled into your custom build.)*

---

<div align="center">
  <sub>Developed by <strong>Rex Rony Jacob</strong> · © 2026</sub>
</div>
