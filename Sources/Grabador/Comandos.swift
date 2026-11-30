import ArgumentParser
import Foundation
import GrabadorNucleo

/// `grabador config`: muestra las carpetas o las cambia.
struct Config: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Muestra o cambia las carpetas de audios y de transcripciones."
    )

    @Option(help: "Carpeta de audios (mejor fuera de iCloud y del vault).")
    var audios: String?

    @Option(help: "Carpeta para las notas de transcripción, por ejemplo dentro de tu vault de Obsidian.")
    var transcripciones: String?

    @Option(help: "Carpeta para las notas de voz de la app. Sin ella, van a la de transcripciones.")
    var notas: String?

    @Option(help: "Ruta al comando `transcriptor` de Transcriptor Pro, si no lo encuentra solo.")
    var transcriptor: String?

    @Option(help: "Idioma de la transcripción en vivo de la app, por ejemplo es-CL o es-ES.")
    var idioma: String?

    func run() throws {
        var configuracion = Configuracion.leer()
        if let audios {
            configuracion.carpetaAudios = Self.rutaCompleta(audios)
        }
        if let transcripciones {
            configuracion.carpetaTranscripciones = Self.rutaCompleta(transcripciones)
        }
        if let notas {
            configuracion.carpetaNotas = Self.rutaCompleta(notas)
        }
        if let transcriptor {
            configuracion.transcriptor = Self.rutaCompleta(transcriptor)
        }
        if let idioma {
            configuracion.idiomaEnVivo = idioma
        }
        if audios != nil || transcripciones != nil || notas != nil || transcriptor != nil || idioma != nil {
            try configuracion.guardar()
            print("✓ Guardado en \(Configuracion.archivo.path)")
        }

        print("Audios:          \(configuracion.audios)")
        print("Transcripciones: \(configuracion.carpetaTranscripciones ?? "junto a cada audio")")
        print("Notas de voz:    \(configuracion.destinoNotasDeVoz?.path ?? "junto a cada audio")")
        print("Transcriptor:    \(Transcripcion.buscarTranscriptor()?.path ?? "no encontrado")")
        print("Idioma en vivo:  \(configuracion.idiomaEnVivo ?? "español con la región del sistema")")
        let audiosURL = URL(fileURLWithPath: NSString(string: configuracion.audios).expandingTildeInPath)
        if let aviso = Sesion.avisoSincronizacion(para: audiosURL.appendingPathComponent("x")) {
            print("⚠️  \(aviso)")
        }
    }

    /// Guarda la ruta completa, para que no dependa de desde dónde se corra el comando.
    private static func rutaCompleta(_ ruta: String) -> String {
        let expandida = NSString(string: ruta).expandingTildeInPath
        return URL(fileURLWithPath: expandida).standardizedFileURL.path
    }
}

/// `grabador permiso`: revisa el permiso y, si falta, abre el aviso de macOS.
struct Permiso: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Revisa o pide el permiso de grabación de pantalla y audio del sistema."
    )

    func run() throws {
        if Permisos.tieneGrabacionDePantalla() {
            print("✅ El permiso de grabación está activo.")
            return
        }
        Permisos.pedir()
        Permisos.explicar()
    }
}

/// `grabador recuperar`: busca grabaciones que quedaron a medias (corte de luz, cierre inesperado)
/// y deja su JSON completo con lo que se alcanzó a guardar.
struct Recuperar: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Completa el JSON de las grabaciones que quedaron a medias."
    )

    @Option(name: .shortAndLong, help: "Carpeta de los audios (por defecto, la de `grabador config`).")
    var carpeta: String?

    func run() async throws {
        let ruta = carpeta ?? Configuracion.leer().audios
        let base = URL(fileURLWithPath: NSString(string: ruta).expandingTildeInPath, isDirectory: true)
        let revisadas = try await Recuperacion.revisar(carpeta: base)
        print(revisadas == 0
              ? "No hay grabaciones a medias en \(base.path)."
              : "Listo: \(revisadas) \(revisadas == 1 ? "grabación revisada" : "grabaciones revisadas").")
    }
}

/// `grabador transcribir <carpeta>`: transcribe (o vuelve a unir) una grabación ya hecha.
/// Sirve para las que se grabaron sin `-t`, se recuperaron o cuya transcripción se cortó.
struct Transcribir: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Transcribe una grabación ya hecha (para reintentar si la transcripción se cortó).",
        shouldDisplay: false  // lo normal es `grabador -t`; este queda como respaldo
    )

    @Argument(help: "Carpeta de la grabación, por ejemplo ~/Grabaciones/2026-10-26_0913_reu_equipo")
    var carpeta: String

    @Flag(help: "Vuelve a mezclar y transcribir aunque ya exista la transcripción.")
    var rehacer = false

    func run() async throws {
        let url = URL(fileURLWithPath: NSString(string: carpeta).expandingTildeInPath, isDirectory: true)
        try await Transcripcion.ejecutar(en: url, rehacer: rehacer)
    }
}
