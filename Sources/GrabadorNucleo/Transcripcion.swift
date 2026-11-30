import AVFoundation
import Foundation

/// Reunión: junta las dos pistas en un solo audio, lo transcribe con Transcriptor Pro reconociendo
/// hablantes (`-d`) y deja la conversación como nota .md. Nota de voz: transcribe la pista del
/// micrófono, sin hablantes, y deja el texto corrido.
///
///     [00:12:03] Hablante 1: Ok, entonces lo vemos el jueves.
///
///     [00:12:10] Hablante 2: Perfecto, te mando la minuta.
///
/// Las pistas separadas se conservan; la mezcla (`<nombre>_mezcla.m4a`) y lo que entrega
/// Transcriptor Pro (`<nombre>_mezcla.blocks.txt`/`.json`) quedan junto a ellas, fuera del vault.
package enum Transcripcion {
    /// La nota va a la carpeta de transcripciones (o a la de notas de voz) de `configuracion`,
    /// por ejemplo dentro del vault de Obsidian; si no hay ninguna configurada, queda junto al audio.
    /// `registro`: si se indica, lo que imprime Transcriptor Pro va a ese archivo (la app no tiene Terminal).
    /// Devuelve la nota .md que quedó escrita.
    @discardableResult
    package static func ejecutar(en carpeta: URL, configuracion: Configuracion = .leer(), rehacer: Bool = false,
                                 registro: URL? = nil) async throws -> URL {
        let archivos = (try? FileManager.default.contentsOfDirectory(at: carpeta, includingPropertiesForKeys: nil)) ?? []
        guard let json = archivos.first(where: { $0.pathExtension == "json" && !$0.lastPathComponent.contains(".blocks.") }) else {
            throw ErrorGrabador("No encontré el JSON de la grabación en \(carpeta.path).")
        }
        let metadatos = try Metadatos.leer(de: json)
        if metadatos.completa == false {
            throw ErrorGrabador("Esta grabación quedó a medias. Corre primero: grabador recuperar")
        }
        guard !metadatos.pistas.isEmpty else {
            throw ErrorGrabador("El JSON no tiene pistas que transcribir.")
        }

        // Una reunión se transcribe mezclada y con hablantes; una nota de voz, directo del micrófono
        let audio: URL
        if metadatos.esNota {
            audio = carpeta.appendingPathComponent(metadatos.pistas[0].archivo)
        } else {
            audio = try await prepararMezcla(metadatos, en: carpeta, rehacer: rehacer)
        }
        let bloques = carpeta.appendingPathComponent("\(audio.deletingPathExtension().lastPathComponent).blocks.txt")

        if rehacer || !FileManager.default.fileExists(atPath: bloques.path) {
            Bitacora.anotar(metadatos.esNota ? "\n▶ Transcribiendo la nota de voz…"
                                             : "\n▶ Transcribiendo con reconocimiento de hablantes…")
            try correrTranscriptor(audio: audio, salida: carpeta, hablantes: !metadatos.esNota, registro: registro)
        } else {
            // Si renombraste hablantes con `transcriptor nombres`, esto toma los nombres nuevos
            Bitacora.anotar("✓ \(bloques.lastPathComponent) ya existe; lo reutilizo.")
        }

        let transcrito = try String(contentsOf: bloques, encoding: .utf8)
        let texto = metadatos.esNota ? sinTiempos(transcrito) : transcrito
        let destino = metadatos.esNota ? configuracion.destinoNotasDeVoz : configuracion.destinoNotas
        let archivoNota = try escribirNota(metadatos, carpetaAudio: carpeta, texto: texto, destino: destino)
        Bitacora.anotar("\n■ Transcripción lista: \(archivoNota.path)")
        return archivoNota
    }

    // MARK: Mezcla

    /// Deja `<nombre>_mezcla.m4a` en la carpeta de la grabación, si no existe ya (o con `rehacer`).
    /// La usa `grabador` al terminar de grabar, con o sin `-t`, y antes de transcribir.
    @discardableResult
    package static func prepararMezcla(_ metadatos: Metadatos, en carpeta: URL, rehacer: Bool = false) async throws -> URL {
        let mezcla = carpeta.appendingPathComponent("\(metadatos.nombre)_mezcla.m4a")
        if rehacer || !FileManager.default.fileExists(atPath: mezcla.path) {
            Bitacora.anotar("\n▶ Juntando las pistas en \(mezcla.lastPathComponent)…")
            try await mezclar(metadatos.pistas, en: carpeta, hacia: mezcla)
        }
        return mezcla
    }

    /// Pone cada pista en su desfase y exporta todo como un solo .m4a; así los tiempos de la
    /// transcripción quedan contados desde el inicio de la sesión.
    private static func mezclar(_ pistas: [Pista], en carpeta: URL, hacia destino: URL) async throws {
        let composicion = AVMutableComposition()
        for pista in pistas {
            let asset = AVURLAsset(url: carpeta.appendingPathComponent(pista.archivo))
            guard let origen = try await asset.loadTracks(withMediaType: .audio).first,
                  let nueva = composicion.addMutableTrack(withMediaType: .audio,
                                                          preferredTrackID: kCMPersistentTrackID_Invalid) else {
                Bitacora.anotar("⚠️  \(pista.archivo) no trae audio; queda fuera de la mezcla.")
                continue
            }
            let duracion = try await asset.load(.duration)
            let desfase = CMTime(seconds: pista.desfaseS, preferredTimescale: 48_000)
            if desfase > .zero {
                nueva.insertEmptyTimeRange(CMTimeRange(start: .zero, duration: desfase))
            }
            try nueva.insertTimeRange(CMTimeRange(start: .zero, duration: duracion), of: origen, at: desfase)
        }

        // Al recodificar, la exportación suma todas las pistas de audio en una sola
        guard let exportador = AVAssetExportSession(asset: composicion, presetName: AVAssetExportPresetAppleM4A) else {
            throw ErrorGrabador("No pude preparar la mezcla de las pistas.")
        }
        if FileManager.default.fileExists(atPath: destino.path) {
            try FileManager.default.removeItem(at: destino)  // solo con --rehacer: es una mezcla anterior
        }
        try await exportador.export(to: destino, as: .m4a)
    }

    // MARK: Nota

    /// Escribe la nota para Obsidian: propiedades arriba (fecha, duración, dónde está el audio) y
    /// después el texto. Se llama igual que la carpeta de la grabación ("2026-10-26_0913_reu_equipo.md")
    /// y va a `destino` o, sin él, junto al audio. Si ya existe, la reemplaza.
    @discardableResult
    package static func escribirNota(_ metadatos: Metadatos, carpetaAudio: URL, texto: String,
                                     destino: URL?) throws -> URL {
        let carpetaNota = destino ?? carpetaAudio
        try FileManager.default.createDirectory(at: carpetaNota, withIntermediateDirectories: true)
        let archivo = carpetaNota.appendingPathComponent("\(carpetaAudio.lastPathComponent).md")
        let minutos = max(1, Int((metadatos.duracionS / 60).rounded()))
        let contenido = """
        ---
        fecha: \(metadatos.inicio)
        duracion: \(minutos) min
        audio: "\(carpetaAudio.path)"
        tags: [\(metadatos.esNota ? "nota_de_voz" : "transcripcion")]
        ---

        # \(metadatos.nombre)

        \(texto.trimmingCharacters(in: .whitespacesAndNewlines))

        """
        try contenido.write(to: archivo, atomically: true, encoding: .utf8)
        return archivo
    }

    /// Quita el `[HH:MM:SS]` del inicio de cada línea: en una nota de voz los tiempos estorban.
    static func sinTiempos(_ bloques: String) -> String {
        bloques.split(separator: "\n", omittingEmptySubsequences: false).map { linea -> String in
            guard linea.hasPrefix("["), let cierre = linea.firstIndex(of: "]") else { return String(linea) }
            return linea[linea.index(after: cierre)...].trimmingCharacters(in: .whitespaces)
        }.joined(separator: "\n")
    }

    // MARK: Transcriptor Pro

    private static func correrTranscriptor(audio: URL, salida: URL, hablantes: Bool, registro: URL?) throws {
        // Al grabar, Ctrl+C se ignora para cerrar los archivos con calma. Esa configuración la
        // heredaría Transcriptor Pro, así que se restaura: aquí Ctrl+C debe poder cortar.
        for senal in [SIGINT, SIGHUP, SIGTERM] {
            signal(senal, SIG_DFL)
        }

        guard let comando = buscarTranscriptor() else {
            throw ErrorGrabador("""
            No encontré el comando `transcriptor`. Dime dónde está con:
              grabador config --transcriptor /ruta/a/transcriptor
            """)
        }

        let proceso = Process()
        proceso.executableURL = comando
        // -d: reconoce quién habla (necesita el token de Hugging Face de Transcriptor Pro)
        proceso.arguments = ["transcribir", audio.path] + (hablantes ? ["-d"] : []) + ["--sin-preguntas", "-o", salida.path]
        if let registro {
            FileManager.default.createFile(atPath: registro.path, contents: nil)
            let archivo = try FileHandle(forWritingTo: registro)
            proceso.standardOutput = archivo
            proceso.standardError = archivo
        }
        try proceso.run()
        proceso.waitUntilExit()

        guard proceso.terminationStatus == 0 else {
            throw ErrorGrabador("Transcriptor Pro terminó con error (código \(proceso.terminationStatus)).")
        }
    }

    /// Dónde está `transcriptor`: lo que diga `grabador config`, si no el PATH, y si no los lugares
    /// donde suele quedar (instalado con uv, o el entorno virtual del repo en ~/Proyectos/Transcriptor).
    package static func buscarTranscriptor() -> URL? {
        var candidatos: [String] = []
        if let configurado = Configuracion.leer().transcriptor {
            candidatos.append(configurado)
        }
        let path = ProcessInfo.processInfo.environment["PATH"] ?? ""
        candidatos += path.split(separator: ":").map { "\($0)/transcriptor" }
        candidatos += ["~/.local/bin/transcriptor", "~/Proyectos/Transcriptor/.venv/bin/transcriptor"]
            .map { NSString(string: $0).expandingTildeInPath }
        return candidatos.first { FileManager.default.isExecutableFile(atPath: $0) }
            .map { URL(fileURLWithPath: $0) }
    }
}
