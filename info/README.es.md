# MPV‑SW‑Capture

**Tu consola. Tu monitor. Casi cero lag. Se siente igual que tu TV.**

Una aplicación completa y lista para usar **impulsada por MPV** para Windows que convierte prácticamente cualquier tarjeta de captura en una experiencia de juego de consola de baja latencia — con shaders, bezels, recortes, temas, herramientas y personalización sin límites.

![Logotipo de MPV‑SW‑Capture](https://github.com/TyRaS-SW/MPV-SW-Capture/blob/main/assets/msc_menu_es.jpg)

> 🎮 Funciona con **cualquier consola HDMI** · 🖥️ Funciona con **cualquier tarjeta de captura** — USB o PCI, de gama básica o alta

> **¿Qué es MPV‑SW‑Capture?**  
> Es una aplicación completa construida sobre MPV — no solo un archivo de configuración. Los scripts Lua, el menú interactivo, las herramientas externas, el instalador, los shaders y los bezels son lo que transforma un simple `mpv.exe` en una estación completa de captura para consolas.

---

## ✨ ¿Por qué MPV‑SW‑Capture?

- **Latencia mínima** — se reproduce casi con la misma fluidez que conectar tu consola directamente a un TV.
- **Portátil** — copia la carpeta a cualquier lugar. Sin instalación, sin registro, sin restos.
- **Personalización sin límites** — shaders, formas, bezels, recortes, temas, escalado de resolución y más.
- **Dos backends de audio** — elige lo que mejor funcione en tu configuración: **WASAPI** (nativo, compatible con OBS) o **FFplay** (alternativa clásica).
- **Menú estilo Smart‑TV** — el clic derecho o `ESC` abre una interfaz moderna, tematizada y compatible con teclado.
- **Mantenido activamente** — 7 versiones principales, mejoras semanales y un conjunto de funciones en crecimiento.

---

## 📋 Características

### 🎨 Visuales
- **Shaders** — CRT, VHS, Arcade, Sharpen, Anti‑Aliasing, NSO RPMSC5x y más.
- **Formas** — curvatura CRT, keystone, inclinación y otros efectos de geometría. Se pueden combinar libremente con cualquier shader.
- **Bezels** — NSO, CRT, portátiles o tus propios bezels personalizados, con **Fit Full 16:9 to Bezel**.
- **Recortes** — presets perfectos al píxel para sistemas NSO (GBA, NES, SNES, N64…) con **Fit Full 16:9 to Crop**.
- **Resolución de entrada** — captura y escala hasta 4K mediante CPU o GPU, con un uso de recursos muy bajo.
- **Precisión de color** — perfil ICC automático, RGB completo, conversión de SDR a HDR, corrección automática BT.601 / BT.709.

### 🔊 Audio
- **Dos backends** — Plugin de audio WASAPI (predeterminado) o FFplay Low Latency (alternativa).
- **Aumento de audio** — amplifica el audio de captura del 100 % hasta el 400 % con indicador de riesgo de clipping.
- **Barra lateral de volumen al pasar el cursor** — barra flotante de audio para ajustes rápidos sobre la marcha.
- **Ajuste de WASAPI** — modo de período, tamaño de búfer y parámetros de bajo nivel desde Setup.

### 📸 Captura
- **Capturas de pantalla** — con o sin superposiciones (función dedicada **Take Window Screenshot**).
- **Grabación de vídeo** — clips de 30 / 60 / 90 / 120 s, contador en tiempo real y recuperación automática de grabaciones interrumpidas.
- **Conjunto completo de atajos** — `CTRL+0` → `CTRL+3` para Clean All, Screenshot, Window Screenshot y Record.

### 🖥️ Interfaz
- **9 temas** — incluidos temas automáticos de Halloween, Navidad y Año Nuevo.
- **Menú multilingüe** — inglés, español, japonés (ampliable mediante archivos `.dat`).
- **Ajustes persistentes** — audio, ICC, modo de escalado y más sobreviven a los reinicios.
- **Navegación tipo TV** — el menú recuerda tu última sección y pestaña.
- **Modo streamer** — oculta los mensajes OSD para una emisión limpia.

### 🧰 Herramientas
- **Setup** — selección de dispositivo, idioma, inicio automático, parámetros de WASAPI.
- **Instalador** — instala, actualiza, Clean Install, herramientas extra, recuperación inteligente de archivos.
- **Bezel Manager** — crea, importa y gestiona bezels.
- **Video Manager** — opciones de vídeo avanzadas sin editar archivos de configuración.
- **FFPlay Stream Helper** — integración con OBS en un clic para el backend FFplay.
- **Stream Menu** — panel de control externo para streamers.
- **Capture Card Check** — diagnóstico en profundidad con recomendaciones personalizadas.
- **Capture Card Rescue** — recuperación de emergencia para tarjetas de captura USB bloqueadas.

---

## ⚙️ Cómo funciona — latencia mínima, dos backends de audio

MPV por sí solo puede introducir una latencia notable al manejar tanto audio como vídeo de una tarjeta de captura. MPV‑SW‑Capture incluye **dos backends de audio** y puedes cambiar entre ellos en cualquier momento.

### 🔊 Plugin de audio WASAPI (predeterminado)
- Audio nativo en proceso — MPV maneja tanto vídeo como audio.
- **Capturable de forma nativa por OBS, Discord y herramientas similares** — sin plugins de terceros.
- Menor uso de CPU y RAM que FFplay.
- Disponible en Windows 10 / 11 con la mayoría de tarjetas de captura modernas.

### 🎞️ FFplay Low Latency (alternativa)
- Proceso dividido: MPV maneja el vídeo y `ffplay` maneja el audio.
- Ambos se ejecutan silenciosamente y se mantienen sincronizados.
- Requiere el plugin `win-capture-audio` para OBS.
- Úsalo solo si WASAPI no es compatible o da problemas en tu sistema.

Cambia en cualquier momento desde **AUDIO → AUDIO OUTPUT MODE** en el menú, o desde la herramienta Setup.

---

## 📦 Requisitos

- **PC con Windows** (se recomienda Windows 10 u 11).
- **Una tarjeta de captura** — USB o PCI, de gama básica o alta. **Cualquier tarjeta de captura funciona.**
  - Para la *mejor* experiencia: USB 3.0, soporte 1080p60 y loop‑through.
  - Incluso la tarjeta más barata se puede usar y sacar el máximo partido a MPV‑SW‑Capture.
- **Tu propia consola compatible con HDMI.**
- **`mpv`** y **`ffmpeg` / `ffplay`** — descargados e instalados automáticamente por el Instalador incluido.

> **✨ Nota sobre dependencias:**  
> Por licencias y tamaño, `mpv` y `ffmpeg` no se incluyen. El Instalador descarga las versiones correctas por ti.  
> ¿Prefieres instalarlos manualmente? Obténlos de:
> - [mpv (builds de zhongfly)](https://github.com/zhongfly/mpv-winbuild/releases)
> - [ffmpeg (gyan.dev Essentials)](https://www.gyan.dev/ffmpeg/builds/)

---

## 🛠️ Instalación

**La forma más rápida:** sigue la guía paso a paso.

👉 **[Guía de instalación](https://tyras-sw.github.io/MPV-SW-Capture/?lang=es&view=install)**

La guía cubre todo: descargar la versión, ejecutar `1_INSTALLER_MSC_First-Usage.cmd`, configurar la aplicación mediante la herramienta Setup y lanzar MPV‑SW‑Capture por primera vez.

---

## 🖼️ Capturas de pantalla / Ejemplos

| Menú personalizado | Ejemplo de shader + forma |
|-------------|------------------------|
| ![Menú personalizado](https://github.com/TyRaS-SW/MPV-SW-Capture/blob/main/assets/msc_menu_es.jpg) | ![Ejemplo de shader](https://github.com/TyRaS-SW/MPV-SW-Capture/blob/main/assets/mpv-sw-capture3.jpg) |
| *Menú con clic derecho / ESC con shaders, bezels, recorte, opciones de ventana y captura.* | *Ejemplo de un shader de estilo CRT + forma curva CRT aplicada mediante MPV‑SW‑Capture.* |

| Ejemplo de bezel | Ejemplo de recorte |
|---------------|--------------|
| ![Ejemplo de bezel](https://github.com/TyRaS-SW/MPV-SW-Capture/blob/main/assets/mpv-sw-capture4.jpg) | ![Ejemplo de recorte](https://github.com/TyRaS-SW/MPV-SW-Capture/blob/main/assets/mpv-sw-capture5.jpg) |
| *Ejemplo de bezel aplicado alrededor de la imagen capturada para un aspecto más auténtico.* | *Ventana recortada para coincidir con una resolución de GB en NSO, usando los presets de recorte. Perfecto si no quieres los bordes normales.* |

| Ejemplo de ventana estirada | Ejemplo de combinación |
|------------------------|---------------------|
| ![Ejemplo de ventana estirada](https://github.com/TyRaS-SW/MPV-SW-Capture/blob/main/assets/mpv-sw-capture6.jpg) | ![Ejemplo de combinación](https://github.com/TyRaS-SW/MPV-SW-Capture/blob/main/assets/mpv-sw-capture7.jpg) |
| *Opción Stretch Window activada para llenar más la pantalla mientras se mantiene visible la captura.* | *Ejemplo de una combinación de Shader + Crop (a 4:3) + Stretch. Crop no se puede mezclar con Bezel.* |

> Las imágenes de bezel incluidas en este proyecto son marcos genéricos de estilo CRT/portátil (creados/editados para este proyecto) y no son recursos oficiales de ninguna consola o juego. Son solo superposiciones decorativas.

---

## 💖 Patrocinadores

Si MPV‑SW‑Capture te resulta útil, considera apoyar el desarrollo mediante [GitHub Sponsors](https://github.com/sponsors/TyRaS-SW).  
Los patrocinadores ayudan a mantener el proyecto y hacen posibles nuevas funciones.

También puedes apoyarme en Ko‑fi:  
[![Apóyame en Ko-fi](https://ko-fi.com/img/githubbutton_sm.svg)](https://ko-fi.com/tyras_sw)

---

## 📄 Licencia

Este proyecto (scripts Lua, archivos batch, bezels, documentación y shaders originales creados por TyRaS‑SW) está licenciado bajo la **Licencia MIT** — consulta el archivo `LICENSE`.

Este repositorio también incluye shaders de terceros bajo sus propias licencias (licencias permisivas estilo BSD, la Licencia Pública General Reducida de GNU (LGPL), licencias específicas de proveedores como la licencia del SDK de AMD FidelityFX y otros términos upstream).  
Consulta `NOTICE.md` y los encabezados de los archivos individuales de shaders para más detalles.

La Licencia MIT de este repositorio se aplica **solo** al código original creado por TyRaS‑SW. **No** vuelve a licenciar ni anula los términos de los shaders de terceros ni de los binarios externos (mpv, ffmpeg, etc.), que permanecen bajo sus respectivas licencias upstream.

---

## 🏷️ Aviso de marcas comerciales

Nintendo Switch y Nintendo Switch 2 son marcas comerciales de Nintendo Co., Ltd.  
Este proyecto no está afiliado, respaldado ni patrocinado por Nintendo.