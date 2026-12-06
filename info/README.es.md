# MPV‑SW‑Capture

**Tu consola. Tu monitor. Casi cero lag. Se siente como en tu TV.**

Una **aplicación completa impulsada por MPV** para Windows, lista para usar, que convierte prácticamente cualquier capturadora en una experiencia de juego de consola con baja latencia — con shaders, bezels, crops, temas, herramientas y personalización sin límites.

![MPV‑SW‑Capture Logo](assets/msc_menu.jpg)

> 🎮 Funciona con **cualquier consola con HDMI** · 🖥️ Funciona con **cualquier capturadora** — USB o PCI, básica o de gama alta

> **¿Qué es MPV‑SW‑Capture?**  
> Es una aplicación completa construida sobre MPV — no es solo un archivo de configuración. Los scripts de Lua, el menú ASS interactivo, las herramientas externas, el instalador, los shaders y los bezels son los que transforman un simple `mpv.exe` en una estación de captura de consola completa.

---

## ✨ ¿Por qué MPV‑SW‑Capture?

- **Latencia mínima** — se juega casi tan fluido como conectando la consola directamente a un TV.
- **Portable** — copia la carpeta a cualquier lado. Sin instalación, sin registro, sin archivos residuales.
- **Personalización sin límites** — shaders, shapes, bezels, crops, temas, escalado de resolución y más.
- **Dos backends de audio** — elige el que mejor funcione en tu setup: **WASAPI** (nativo, listo para OBS) o **FFplay** (fallback clásico).
- **Menú estilo Smart‑TV** — clic derecho o `ESC` abre una interfaz moderna, con temas y compatible con teclado.
- **Mantenimiento activo** — 7 versiones mayores, mejoras semanales, catálogo de funciones en crecimiento.

---

## 📋 Funciones

### 🎨 Visuales
- **Shaders** — CRT, VHS, Arcade, Sharpen, Anti‑Aliasing, NSO 5xBRZ y más.
- **Shapes** — curvatura CRT, keystone, tilt y otros efectos de geometría. Combinables libremente con cualquier shader.
- **Bezels** — NSO, CRT, handheld o tus propios bezels personalizados, con **Fit Full 16:9 to Bezel**.
- **Crops** — presets pixel‑perfect para sistemas NSO (GBA, NES, SNES, N64…) con **Fit Full 16:9 to Crop**.
- **Input Resolution** — captura y escala hasta 4K vía CPU o GPU, con muy bajo consumo de recursos.
- **Precisión de color** — Auto ICC Profile, Full RGB, Convert SDR to HDR y corrección automática BT.601 / BT.709.

### 🔊 Audio
- **Dos backends** — WASAPI Audio Plugin (por defecto) o FFplay Low Latency (fallback).
- **Audio Boost** — amplifica el audio de captura del 100% hasta el 400% con indicador de riesgo de clipping.
- **Hover Volume Sidebar** — barra flotante de audio para ajustes rápidos sin abrir el menú.
- **Ajuste fino de WASAPI** — period mode, tamaño de buffer y parámetros de bajo nivel desde el Setup.

### 📸 Captura
- **Screenshots** — con o sin overlays (incluye **Take Window Screenshot** dedicado).
- **Grabación de video** — clips de 30 / 60 / 90 / 120 s, contador en tiempo real, auto‑recuperación de grabaciones interrumpidas.
- **Set completo de atajos** — `CTRL+0` → `CTRL+3` para Clean All, Screenshot, Window Screenshot y Record.

### 🖥️ Interfaz
- **9 temas** — con temas automáticos de Halloween, Navidad y Año Nuevo.
- **Menú multi‑idioma** — inglés, español y japonés (extensible vía archivos `.dat`).
- **Ajustes persistentes** — audio, ICC, modo de escalado y más sobreviven al reinicio.
- **Navegación estilo TV** — el menú recuerda tu última sección y pestaña.
- **Streamer Mode** — Hide OSD Messages para transmisiones limpias.

### 🧰 Herramientas
- **Setup** — selección de dispositivo, idioma, autostart, parámetros WASAPI.
- **Installer** — instalación, actualización, Clean Install, herramientas extra, recuperación inteligente de archivos.
- **Bezel Manager** — crear, importar y administrar bezels.
- **Video Manager** — opciones avanzadas de video sin editar archivos de configuración.
- **FFPlay Stream Helper** — integración con OBS en un clic para el backend FFplay.
- **Stream Menu** — panel de control externo para streamers.
- **Capture Card Check** — diagnóstico profundo con recomendaciones personalizadas.
- **Capture Card Rescue** — recuperación de emergencia para capturadoras USB trabadas.

---

## ⚙️ Cómo funciona — latencia mínima, dos backends de audio

MPV por sí solo puede introducir latencia notable al manejar audio y video de una capturadora al mismo tiempo. MPV‑SW‑Capture incluye **dos backends de audio** y puedes cambiar entre ellos en cualquier momento.

### 🔊 WASAPI Audio Plugin (por defecto)
- Audio nativo en proceso — MPV maneja tanto video como audio.
- **Capturable nativamente por OBS, Discord y herramientas similares** — sin plugins de terceros.
- Menor uso de CPU y RAM que FFplay.
- Disponible en Windows 10 / 11 con la mayoría de capturadoras modernas.

### 🎞️ FFplay Low Latency (fallback)
- Proceso dividido: MPV maneja el video, `ffplay` maneja el audio.
- Ambos corren en silencio y sincronizados.
- Requiere el plugin `win-capture-audio` para OBS.
- Úsalo solo si WASAPI no está soportado o da problemas en tu sistema.

Cambia en cualquier momento desde **AUDIO → AUDIO OUTPUT MODE** en el menú, o desde la herramienta Setup.

---

## 📦 Requisitos

- **PC con Windows** (se recomienda Windows 10 u 11).
- **Una capturadora** — USB o PCI, básica o de gama alta. **Cualquier capturadora funciona.**
  - Para la *mejor* experiencia: USB 3.0, soporte 1080p60 y loop‑through.
  - Incluso la capturadora más barata se puede usar y sacarle el máximo a MPV‑SW‑Capture.
- **Tu propia consola compatible con HDMI.**
- **`mpv`** y **`ffmpeg` / `ffplay`** — descargados e instalados automáticamente por el Installer incluido.

> **✨ Nota sobre las dependencias:**  
> Por temas de licencias y tamaño, `mpv` y `ffmpeg` no vienen incluidos. El Installer descarga las versiones correctas por ti.  
> ¿Prefieres instalarlos manualmente? Consíguelos desde:
> - [mpv (builds de zhongfly)](https://github.com/zhongfly/mpv-winbuild/releases)
> - [ffmpeg (gyan.dev Essentials)](https://www.gyan.dev/ffmpeg/builds/)

---

## 🛠️ Instalación

**La forma más rápida:** sigue la guía paso a paso.

👉 **[Guía de Instalación](https://github.com/TyRaS-SW/MPV-SW-Capture/wiki/Guide%E2%80%90Installation)**

La guía cubre todo: descargar la release, ejecutar `1_INSTALLER_MSC_First-Usage.cmd`, configurar la app desde el Setup y abrir MPV‑SW‑Capture por primera vez.

¿Prefieres el método manual anterior?  
**[Instalación MANUAL](https://github.com/TyRaS-SW/MPV-SW-Capture/wiki/Guide%E2%80%90MANUAL-Installation)**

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

Puedes encontrar las Preguntas Frecuentes aquí:  
**[FAQ](FAQ.md)**

---

## 📄 LEEME en Español (Spanish README)

Puedes encontrar este README en Español aquí:  
**[LEEME](https://github.com/TyRaS-SW/MPV-SW-Capture/wiki/LEEME)**

---

## 💖 Sponsors

Si MPV‑SW‑Capture te resulta útil, considera apoyar el desarrollo a través de [GitHub Sponsors](https://github.com/sponsors/TyRaS-SW).  
Los sponsors ayudan a mantener el proyecto y hacen posibles nuevas funciones.

También puedes apoyarme en Ko‑fi:  
[![Support me on Ko-fi](https://ko-fi.com/img/githubbutton_sm.svg)](https://ko-fi.com/tyras_sw)

---

## 📄 Licencia

Este proyecto (scripts de Lua, archivos batch, bezels, documentación y shaders originales creados por TyRaS‑SW) está bajo la **Licencia MIT** — consulta el archivo `LICENSE`.

Este repositorio también incluye shaders de terceros bajo sus propias licencias (licencias permisivas tipo BSD, la GNU Lesser General Public License (LGPL), licencias específicas de proveedores como la del AMD FidelityFX SDK, y otros términos upstream).  
Consulta `NOTICE.md` y los encabezados de cada archivo de shader para más detalles.

La Licencia MIT de este repositorio se aplica **únicamente** al código original creado por TyRaS‑SW. **No** relicencia ni sobrescribe los términos de los shaders de terceros ni de los binarios externos (mpv, ffmpeg, etc.), que permanecen bajo sus respectivas licencias upstream.

---

## 🏷️ Aviso de marcas registradas

Nintendo Switch y Nintendo Switch 2 son marcas registradas de Nintendo Co., Ltd.  
Este proyecto no está afiliado, respaldado ni patrocinado por Nintendo.