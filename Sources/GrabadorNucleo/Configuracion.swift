import Foundation

/// Ajustes que se eligen una vez y se guardan en ~/.config/grabador/config.json.
package struct Configuracion: Codable, Sendable {
    /// Dónde van los audios y su JSON. Conviene que quede fuera de iCloud y del vault de Obsidian.
    package var carpetaAudios: String?
    /// Dónde va la nota .md con la transcripción, por ejemplo una carpeta de tu vault de Obsidian.
    /// Sin valor, la nota queda junto a los audios.
    package var carpetaTranscripciones: String?
    /// Dónde van las notas de voz (.md). Sin valor, la carpeta de transcripciones.
    package var carpetaNotas: String?
    /// Ruta al comando `transcriptor`. Sin valor, se busca en los lugares habituales.
    package var transcriptor: String?
    /// Idioma de la transcripción en vivo, por ejemplo "es-CL" o "es-ES". Sin valor, el del sistema.
    package var idiomaEnVivo: String?

    package static let porDefectoAudios = "~/Grabaciones"
    package static let archivo = URL(fileURLWithPath: NSString(string: "~/.config/grabador/config.json").expandingTildeInPath)

    package var audios: String { carpetaAudios ?? Self.porDefectoAudios }

    package static func leer() -> Configuracion {
        let decodificador = JSONDecoder()
        decodificador.keyDecodingStrategy = .convertFromSnakeCase
        guard let datos = try? Data(contentsOf: archivo),
              let configuracion = try? decodificador.decode(Configuracion.self, from: datos) else {
            return Configuracion()
        }
        return configuracion
    }

    package func guardar() throws {
        try FileManager.default.createDirectory(at: Self.archivo.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        let codificador = JSONEncoder()
        codificador.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        codificador.keyEncodingStrategy = .convertToSnakeCase
        try codificador.encode(self).write(to: Self.archivo, options: .atomic)
    }

    package init() {}

    /// La carpeta de transcripciones como URL, si se configuró.
    package var destinoNotas: URL? {
        carpetaTranscripciones.map { URL(fileURLWithPath: $0, isDirectory: true) }
    }

    /// La carpeta de las notas de voz: la suya si se configuró y, si no, la de transcripciones.
    package var destinoNotasDeVoz: URL? {
        (carpetaNotas ?? carpetaTranscripciones).map { URL(fileURLWithPath: $0, isDirectory: true) }
    }

    /// La carpeta de audios como URL.
    package var carpetaDeAudios: URL {
        URL(fileURLWithPath: NSString(string: audios).expandingTildeInPath, isDirectory: true)
    }
}
