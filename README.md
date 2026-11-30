# Grabador de voz

Graba el micrófono y el audio del sistema de tu Mac en pistas separadas, en una carpeta local, y al terminar deja además un audio con las dos juntas. También graba notas de voz y las deja como texto. Opcionalmente lo transcribe con [Transcriptor Pro](https://github.com/Mxgsr/Transcriptor-pro) y deja la conversación como nota `.md`.

Todo ocurre en tu Mac: no usa internet ni telemetría. La única conexión es al compilar, para descargar `swift-argument-parser`.

**Estado:** CLI funcional (fases 1 a 3) y app con ventana (fase 4). Graba reuniones y notas de voz, aguanta cortes y cambios de audífonos, se puede pausar, silenciar el micrófono y descartar, transcribe en vivo, mezcla las pistas y transcribe con Transcriptor Pro.

## Requisitos

- Mac con Apple Silicon (M1 o posterior).
- **macOS 15 Sequoia o posterior.** ScreenCaptureKit solo captura el micrófono desde esa versión.
- **macOS 26 Tahoe**, solo para la transcripción en vivo de la app. En macOS 15 la app graba igual, sin ella.
- **Command Line Tools de Apple** (incluyen Swift 6). No hace falta Xcode completo, aunque también sirve.
- Opcional, para transcribir: Transcriptor Pro instalado y con su token de Hugging Face configurado (lo usa para reconocer quién habla).

## Instalar en otro Mac

### 1. Instalar las Command Line Tools

En Terminal:

```
xcode-select --install
```

Acepta la ventana que aparece y espera a que termine. Comprueba que quedó Swift 6 o superior:

```
swift --version
```

Si ya tenías Xcode instalado, este paso no hace falta.

### 2. Descargar el código

El repositorio es privado, así que necesitas haber iniciado sesión en GitHub en ese Mac (con `gh auth login` o con tus credenciales de git).

```
mkdir -p ~/Proyectos
cd ~/Proyectos
git clone https://github.com/Mxgsr/grabador.git
cd grabador
```

### 3. Compilar

```
swift build -c release
```

La primera vez tarda uno o dos minutos y descarga `swift-argument-parser`. El programa queda en `.build/release/grabador`.

### 4. Copiar el programa a un lugar del PATH

Para poder escribir `grabador` desde cualquier carpeta:

```
sudo mkdir -p /usr/local/bin
sudo cp .build/release/grabador /usr/local/bin/
```

Comprueba que funciona:

```
grabador --help
```

> Si prefieres no usar `sudo`, cópialo a `~/.local/bin` y agrega `export PATH="$HOME/.local/bin:$PATH"` a tu `~/.zshrc`.
>
> Cuando actualices el código (`git pull`), repite los pasos 3 y 4.

### 5. Dar los permisos de macOS

El permiso se le da a la **app desde la que corres el comando** (Terminal, iTerm, etc.), no al archivo `grabador`.

1. **Grabación de pantalla y audio del sistema.** Corre:
   ```
   grabador permiso
   ```
   Si falta, macOS muestra un aviso. Ve a Ajustes del Sistema → Privacidad y seguridad → **Grabación de pantalla y audio del sistema** y activa Terminal. Después cierra Terminal por completo con **Cmd+Q** y vuelve a abrirla: el permiso solo se aplica al reiniciarla. Al volver a correr `grabador permiso` debe decir "✅ El permiso de grabación está activo".
2. **Micrófono.** La primera grabación muestra el aviso de micrófono para Terminal: acéptalo. Si lo rechazaste, actívalo en Ajustes del Sistema → Privacidad y seguridad → **Micrófono** → Terminal.

### 6. Elegir las carpetas (una sola vez)

Por defecto los audios van a `~/Grabaciones` y la nota de transcripción queda junto a cada audio. Para cambiarlo:

```
grabador config --audios ~/Grabaciones
grabador config --transcripciones "/ruta/a/tu/vault/Transcripciones"
grabador config            # muestra las carpetas actuales
```

Deja la carpeta de audios **fuera de iCloud** y de cualquier carpeta sincronizada (ojo con Escritorio y Documentos si tienes iCloud Drive activado para ellas); el programa avisa si la carpeta parece sincronizarse. La configuración se guarda en `~/.config/grabador/config.json`.

### 7. Probar

Pon un video de YouTube, graba unos 30 segundos hablando a ratos y termina con **Ctrl+C**:

```
grabador -n prueba
```

Revisa la carpeta:

```
open ~/Grabaciones/
```

Debe haber una carpeta `AAAA-MM-DD_HHMM_prueba` con `prueba_mic.m4a` (solo tu voz), `prueba_sistema.m4a` (solo el video), `prueba_mezcla.m4a` (las dos juntas) y `prueba.json`.

## Uso diario

```
grabador -n reu_equipo        # graba hasta Ctrl+C y deja las pistas y la mezcla
grabador -t -n reu_equipo     # lo mismo y además transcribe al terminar
```

- `-n, --nombre`: nombre de la grabación (por defecto `reunion`). Se usa en la carpeta y en los archivos.
- `-t, --transcribir`: al terminar, transcribe la mezcla con Transcriptor Pro, reconociendo hablantes, y deja la nota `.md` en la carpeta de transcripciones.
- `-c, --carpeta`: carpeta de los audios solo para esta grabación.
- Al terminar con **Ctrl+C** siempre se crea `<nombre>_mezcla.m4a`, con las dos pistas alineadas, se transcriba o no.
- Usa audífonos: sin ellos, el micrófono capta por los parlantes la voz de los demás y queda duplicada en la mezcla.
- Avisa siempre a los demás que estás grabando.

La nota de transcripción se ve así:

```
[00:12:03] Hablante 1: Ok, entonces lo vemos el jueves.

[00:12:10] Hablante 2: Perfecto, te mando la minuta.
```

### Transcribir después o poner nombres

```
grabador transcribir ~/Grabaciones/2026-10-26_0913_reu_equipo            # transcribe una grabación ya hecha
grabador transcribir ~/Grabaciones/2026-10-26_0913_reu_equipo --rehacer  # vuelve a mezclar y transcribir desde cero
```

Para cambiar "Hablante 1" por nombres reales:

```
transcriptor nombres -e <carpeta>/<nombre>_mezcla.blocks.json
grabador transcribir <carpeta>
```

### Transcriptor Pro

`grabador` busca el comando `transcriptor` en este orden: lo que diga `grabador config --transcriptor`, el PATH, `~/.local/bin/transcriptor` y `~/Proyectos/Transcriptor/.venv/bin/transcriptor`. Si lo instalaste en otro lugar:

```
grabador config --transcriptor /ruta/a/transcriptor
```

## La app

Una ventana normal (con ícono en el Dock) para grabar **reuniones** y **notas de voz**, más un ícono en la barra de menú con los controles rápidos. Usa el mismo núcleo, las mismas carpetas y el mismo formato que el CLI.

- **Barra lateral:** "Nueva grabación" y la lista de grabaciones guardadas. Al elegir una se ve su texto, con botones para copiarlo, abrir la nota y mostrar los audios en Finder.
- **Mientras grabas:** la transcripción ocupa la ventana y los controles flotan abajo (tiempo, pausar, silenciar, descartar y terminar).
- **Menú Grabación:** grabar reunión (⌘R), grabar nota de voz (⌘N), pausar (⌘P), silenciar micrófono (⇧⌘M) y terminar y guardar (⌘S).
- **Ajustes (⌘,):** las carpetas de audios, de transcripciones y de notas de voz, y el idioma de la transcripción en vivo. Es la misma configuración de `grabador config`.

### Instalarla

Desde la carpeta del repo:

```
scripts/crear-app.sh
open ~/Applications/Grabador.app
```

El script compila, arma `Grabador.app` en `~/Applications` y la firma. No necesita Xcode ni `sudo`. Cuando actualices el código, cierra la app y vuelve a correrlo.

### Permisos (la primera vez)

La app **no pide compartir la pantalla**. Pide solo audio:

1. **Micrófono**, al grabar por primera vez.
2. **Grabación de audio del sistema**, solo al grabar una reunión. Es el permiso "solo audio" de macOS: lo que suena en el Mac, sin la pantalla. Si lo rechazas, la pista del sistema queda en silencio; se cambia en Ajustes del Sistema → Privacidad y seguridad → Grabación de pantalla y audio del sistema → **Solo grabación de audio del sistema**.

Una nota de voz usa solo el micrófono.

> **Ojo al recompilar.** Sin certificado, el script firma "ad hoc" y macOS ve cada compilación como una app nueva, así que vuelve a pedir los permisos. Para evitarlo, crea una vez un certificado propio: Acceso a Llaveros → Asistente para certificados → Crear un certificado… → nombre `Grabador Dev`, tipo **Firma de código**. Después compila con `IDENTIDAD="Grabador Dev" scripts/crear-app.sh`.

### Reunión

Graba tu micrófono y el audio del sistema en pistas separadas.

- **Pausar:** lo que suena en pausa no se graba, y al reanudar el audio sigue pegado a lo anterior. Las dos pistas se cortan por igual, así que siguen alineadas. Cada pausa queda anotada en el JSON (`pausas`).
- **Silenciar mi micrófono:** tu micrófono queda en silencio **solo en la grabación**. En Meet o Zoom te siguen escuchando; para eso usa el botón de la reunión.
- **Terminar y guardar:** cierra los archivos, guarda la transcripción en vivo (`<nombre>_en_vivo.txt`) y deja `<nombre>_mezcla.m4a`. La ventana muestra el texto, con botones para copiarlo y para abrir la carpeta.
- **Descartar:** detiene la grabación y manda sus archivos a la Papelera (pide confirmación).

### Nota de voz

Graba solo tu micrófono y deja lo que dijiste como texto corrido.

- Al terminar, la nota queda como `.md` (con fecha, duración y la ruta del audio) en la carpeta de notas, y su texto aparece en la ventana listo para **copiar**.
- La carpeta de notas se elige en **Ajustes (⌘,)** o con `grabador config --notas`; sin ella, se usa la de transcripciones; sin ninguna, queda junto al audio.
- El audio queda en la carpeta de audios, en `<nombre>_mic.m4a`.

### Transcripción

- **Transcribir mientras grabo** usa **SpeechAnalyzer** de Apple (macOS 26). En una reunión, tu micrófono aparece como **Yo** y el audio del sistema como **Otros**. La frase en curso se ve en gris y se corrige sola al cerrarse.
- **Mejorar con Transcriptor Pro al terminar** vuelve a transcribir con Whisper en segundo plano: tarda más, pero es más preciso. En una reunión reconoce hablantes; en una nota de voz reemplaza el texto de la nota. Lo que imprime queda en `transcriptor.log`.
- **Privacidad:** todo se procesa en el Mac y el audio nunca sale de él. La primera vez, macOS descarga desde Apple el modelo de español (una sola vez, lo administra el sistema). Después funciona sin internet.
- **Idioma:** por defecto español con la región de tu Mac (por ejemplo `es-CL`). Se cambia en Ajustes o con `grabador config --idioma es-ES`.

### Otros detalles

- Cerrar la ventana no cierra la app: sigue en la barra de menú, desde donde también se puede grabar, pausar y terminar.
- **Salir mientras grabas** (Cmd+Q, apagar el Mac): primero cierra los archivos. La mezcla queda pendiente y se hace con `grabador transcribir <carpeta>`.
- Los mensajes de la app (reconexiones, huecos, errores) quedan en `~/Library/Logs/Grabador/grabador.log`.
- La app capta el audio con Core Audio, y el CLI con ScreenCaptureKit (por eso el CLI sí usa el permiso de grabación de pantalla de Terminal). Si en algún Mac la captura de la app fallara, se puede volver al método del CLI con `defaults write local.mxgsr.grabador capturaPorPantalla -bool true`.

## Si algo se corta

- **Ctrl+C, cerrar la ventana de Terminal o apagar el Mac:** el grabador lo detecta y cierra los archivos bien.
- **Conectar o desconectar audífonos a mitad de grabación:** la captura se reconecta sola sin cortar la grabación.
- **Corte de luz, `kill -9` o el programa se cae:** los `.m4a` se escriben en fragmentos de 10 s, así que se pierden como mucho los últimos segundos. El JSON queda marcado `"completa": false`. Para rescatarlo:
  ```
  grabador recuperar
  ```
  Revisa las grabaciones a medias, mide cuánto se alcanzó a guardar y completa su JSON.

## Formato de salida

```
~/Grabaciones/2026-10-23_1000_reunion/
├── reunion_mic.m4a          (tu micrófono)
├── reunion_sistema.m4a      (audio del sistema: los demás)
├── reunion_mezcla.m4a       (las dos juntas, alineadas)
├── reunion_en_vivo.txt      (solo desde la app: la transcripción en vivo)
└── reunion.json             (fecha, duración, tipo, pistas, su desfase y las pausas)
```

El JSON es el contrato con el transcriptor. Ver `Sources/GrabadorNucleo/Metadatos.swift`.

## Comandos

| Comando | Qué hace |
|---|---|
| `grabador` o `grabador grabar` | Graba hasta Ctrl+C |
| `grabador permiso` | Revisa o pide el permiso de grabación |
| `grabador config` | Muestra o cambia las carpetas (audios, transcripciones, notas de voz) y el idioma en vivo |
| `grabador recuperar` | Completa grabaciones que quedaron a medias |
| `grabador transcribir <carpeta>` | Transcribe una grabación ya hecha |

`grabador --help` y `grabador <comando> --help` muestran todas las opciones.

## Para desarrollar

Sin instalar, desde la carpeta del repo:

```
swift run grabador --help
swift run -c release grabador -n prueba
swift run GrabadorApp          # la app sin empaquetar: sirve para ver la interfaz, pero los permisos de audio necesitan el .app
```

Estructura:

```
Sources/GrabadorNucleo/   captura (Core Audio y ScreenCaptureKit), escritura de pistas, pausas, JSON, mezcla, transcripción en vivo
Sources/Grabador/         el CLI (comandos de swift-argument-parser)
Sources/GrabadorApp/      la app (SwiftUI): ventana y barra de menú
App/                      Info.plist (datos del .app y textos de los permisos) e ícono
scripts/crear-app.sh      arma y firma Grabador.app
```

`PRUEBA.md` describe la prueba de aceptación con Meet, Zoom y YouTube.
