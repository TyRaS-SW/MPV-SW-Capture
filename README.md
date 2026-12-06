# MPV‑SW‑Capture

**Your console. Your monitor. Almost zero lag. Feels just like your TV.**

A complete, ready‑to‑use **application powered by MPV** for Windows that turns virtually any capture card into a low‑latency console gaming experience — with shaders, bezels, crops, themes, tools, and endless customization.

![MPV‑SW‑Capture Logo](assets/msc_menu.jpg)

> 🎮 Works with **any HDMI console** · 🖥️ Works with **any capture card** — USB or PCI, entry-level or high-end

> **What is MPV‑SW‑Capture?**  
> It's a full application built on top of MPV — not just a config file. The Lua scripts, interactive ASS menu, external tools, installer, shaders, and bezels are what transform a plain `mpv.exe` into a complete console capture station.

---

## ✨ Why MPV‑SW‑Capture?

- **Minimal latency** — plays almost as smoothly as connecting your console directly to a TV.
- **Portable** — copy the folder anywhere. No install, no registry, no leftovers.
- **Endless customization** — shaders, shapes, bezels, crops, themes, resolution scaling, and more.
- **Two audio backends** — pick what works best on your setup: **WASAPI** (native, OBS‑ready) or **FFplay** (classic fallback).
- **Smart‑TV style menu** — right‑click or `ESC` opens a modern, themed, keyboard‑friendly interface.
- **Actively maintained** — 7 major versions, weekly improvements, growing feature set.

---

## 📋 Features

### 🎨 Visuals
- **Shaders** — CRT, VHS, Arcade, Sharpen, Anti‑Aliasing, NSO 5xBRZ, and more.
- **Shapes** — CRT curvature, keystone, tilt, and other geometry effects. Freely combinable with any shader.
- **Bezels** — NSO, CRT, handheld, or your own custom bezels, with **Fit Full 16:9 to Bezel**.
- **Crops** — pixel‑perfect presets for NSO systems (GBA, NES, SNES, N64…) with **Fit Full 16:9 to Crop**.
- **Input Resolution** — capture and scale up to 4K via CPU or GPU, with very low resource usage.
- **Color accuracy** — Auto ICC Profile, Full RGB, Convert SDR to HDR, automatic BT.601 / BT.709 correction.

### 🔊 Audio
- **Two backends** — WASAPI Audio Plugin (default) or FFplay Low Latency (fallback).
- **Audio Boost** — amplify capture audio from 100% up to 400% with clipping‑risk indicator.
- **Hover Volume Sidebar** — floating audio rail for quick on‑the‑fly adjustments.
- **WASAPI tuning** — period mode, buffer size, and low‑level parameters from Setup.

### 📸 Capture
- **Screenshots** — with or without overlays (dedicated **Take Window Screenshot**).
- **Video recording** — 30 / 60 / 90 / 120 s clips, real‑time counter, auto‑recovery of interrupted recordings.
- **Full shortcut set** — `CTRL+0` → `CTRL+3` for Clean All, Screenshot, Window Screenshot, and Record.

### 🖥️ Interface
- **9 themes** — including automatic Halloween, Christmas, and New Year themes.
- **Multi‑language menu** — English, Spanish, Japanese (extensible via `.dat` files).
- **Persistent settings** — audio, ICC, scaling mode, and more survive restarts.
- **TV‑like navigation** — the menu remembers your last section and tab.
- **Streamer Mode** — Hide OSD Messages for a clean broadcast.

### 🧰 Tools
- **Setup** — device selection, language, autostart, WASAPI parameters.
- **Installer** — install, update, Clean Install, extra tools, smart file recovery.
- **Bezel Manager** — create, import, and manage bezels.
- **Video Manager** — advanced video options without editing config files.
- **FFPlay Stream Helper** — one‑click OBS integration for the FFplay backend.
- **Stream Menu** — external control panel for streamers.
- **Capture Card Check** — in‑depth diagnostic with tailored recommendations.
- **Capture Card Rescue** — emergency recovery for stuck USB capture cards.

---

## ⚙️ How it works — minimal lag, two audio backends

MPV alone can introduce noticeable latency when handling both audio and video from a capture card. MPV‑SW‑Capture ships with **two audio backends**, and you can switch between them at any time.

### 🔊 WASAPI Audio Plugin (default)
- Native in‑process audio — MPV handles both video and audio.
- **Capturable natively by OBS, Discord, and similar tools** — no third‑party plugins.
- Lower CPU and RAM usage than FFplay.
- Available on Windows 10 / 11 with most modern capture cards.

### 🎞️ FFplay Low Latency (fallback)
- Split‑process: MPV handles video, `ffplay` handles audio.
- Both run silently and stay in sync.
- Requires the `win-capture-audio` plugin for OBS.
- Use only if WASAPI is unsupported or problematic on your system.

Switch anytime from **AUDIO → AUDIO OUTPUT MODE** in the menu, or from the Setup tool.

---

## 📦 Requirements

- **Windows PC** (Windows 10 or 11 recommended).
- **A capture card** — USB or PCI, entry‑level or high‑end. **Any capture card works.**
  - For the *best* experience: USB 3.0, 1080p60 support, and loop‑through.
  - Even the cheapest card can be used and get the most out of MPV‑SW‑Capture.
- **Your own HDMI‑compatible console.**
- **`mpv`** and **`ffmpeg` / `ffplay`** — downloaded and installed automatically by the included Installer.

> **✨ Note on dependencies:**  
> Due to licensing and size, `mpv` and `ffmpeg` are not bundled. The Installer downloads the correct versions for you.  
> Prefer to install manually? Grab them from:
> - [mpv (zhongfly builds)](https://github.com/zhongfly/mpv-winbuild/releases)
> - [ffmpeg (gyan.dev Essentials)](https://www.gyan.dev/ffmpeg/builds/)

---

## 🛠️ Installation

**Fastest way:** follow the step‑by‑step guide.

👉 **[Installation Guide](https://github.com/TyRaS-SW/MPV-SW-Capture/wiki/Guide%E2%80%90Installation)**

The guide covers everything: downloading the release, running `1_INSTALLER_MSC_First-Usage.cmd`, configuring the app through the Setup tool, and launching MPV‑SW‑Capture for the first time.

Prefer the older manual method?  
**[MANUAL Install](https://github.com/TyRaS-SW/MPV-SW-Capture/wiki/Guide%E2%80%90MANUAL-Installation)**

---

## 🖼️ Screenshots / Examples

| Custom Menu | Shader + Shape example |
|-------------|------------------------|
| ![Custom Menu](assets/mpv-sw-capture2.jpg) | ![Shader example](assets/mpv-sw-capture3.jpg) |
| *Right‑click / ESC menu with shaders, bezels, crop, window and capture options.* | *Example of a CRT‑style shader + CRT Curved Shape applied through MPV‑SW‑Capture.* |

| Bezel example | Crop example |
|---------------|--------------|
| ![Bezel example](assets/mpv-sw-capture4.jpg) | ![Crop example](assets/mpv-sw-capture5.jpg) |
| *Example bezel applied around the captured image for a more authentic look.* | *Window cropped to match a GB resolution in NSO, using the crop presets. Perfect if you don't want the normal borders.* |

| Stretch window example | Combination example |
|------------------------|---------------------|
| ![Stretch window example](assets/mpv-sw-capture6.jpg) | ![Combination example](assets/mpv-sw-capture7.jpg) |
| *Stretch Window option enabled to fill more of the screen while keeping the capture visible.* | *Example of a combination of Shader + Crop (to 4:3) + Stretch. Crop cannot be mixed with Bezel.* |

> Bezel images included in this project are generic CRT/handheld‑style frames (created/edited for this project) and are not official assets from any console or game. They are decorative overlays only.

---

## ❓ FAQ

You can find the Frequently Asked Questions here:  
**[FAQ](FAQ.md)**

---

## 📄 LEEME en Español (Spanish README)

Puedes encontrar este README en Español aquí:  
**[LEEME](https://github.com/TyRaS-SW/MPV-SW-Capture/wiki/LEEME)**

---

## 💖 Sponsors

If MPV‑SW‑Capture is useful to you, consider supporting development through [GitHub Sponsors](https://github.com/sponsors/TyRaS-SW).  
Sponsors help keep the project maintained and make new features possible.

You can also support me on Ko‑fi:  
[![Support me on Ko-fi](https://ko-fi.com/img/githubbutton_sm.svg)](https://ko-fi.com/tyras_sw)

---

## 📄 License

This project (Lua scripts, batch files, bezels, documentation, and original shaders authored by TyRaS‑SW) is licensed under the **MIT License** – see the `LICENSE` file.

This repository also bundles third‑party shaders under their own licenses (BSD‑style permissive licenses, the GNU Lesser General Public License (LGPL), vendor‑specific licenses such as the AMD FidelityFX SDK license, and other upstream terms).  
See `NOTICE.md` and the headers of individual shader files for details.

The MIT License in this repository applies **only** to original code authored by TyRaS‑SW. It does **not** relicense or override the terms of third‑party shaders or external binaries (mpv, ffmpeg, etc.), which remain under their respective upstream licenses.

---

## 🏷️ Trademark disclaimer

Nintendo Switch and Nintendo Switch 2 are trademarks of Nintendo Co., Ltd.  
This project is not affiliated with, endorsed by, or sponsored by Nintendo.