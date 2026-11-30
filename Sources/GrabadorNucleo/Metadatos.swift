import Foundation

/// El JSON que acompaña a cada grabación. Es el contrato con Transcriptor Pro:
/// si cambia o desaparece un campo, hay que subir `version` (agregar uno nuevo no lo exige).
///
/// {
///   "completa": true,
///   "duracion_s": 1834.2,
///   "inicio": "2026-10-23T10:00:00-03:00",
///   "nombre": "reunion",
///   "pistas": [
///     {"archivo": "reunion_mic.m4a", "desfase_s": 0.2, "rol": "yo",
///      "duracion_s": 1833.9, "deriva_s": 0.001, "huecos": [{"inicio_s": 612.4, "duracion_s": 0.83}]},
///     {"archivo": "reunion_sistema.m4a", "desfase_s": 0.135, "rol": "otros",
///      "duracion_s": 1834.0, "deriva_s": 0.0, "huecos": []}
///   ],
///   "pausas": [{"inicio_s": 754.2, "duracion_s": 120.5}],
///   "tipo": "reunion",
///   "version": 1
/// }
package struct Metadatos: Codable {
    package var version = 1
    package var nombre: String
    package var inicio: String       // ISO 8601 con la zona horaria local
    package var duracionS: Double    // segundos de audio (sin contar las pausas)
    package var pistas: [Pista]
    /// false mientras se graba o si el programa se cayó; nil en JSON anteriores a este campo (= completa)
    package var completa: Bool?
    /// Pausas que se cortaron del audio (solo desde la app); nil o vacío si no hubo
    package var pausas: [Pausa]?
    /// "reunion" (micrófono + sistema) o "nota" (nota de voz, solo micrófono); nil = reunión
    package var tipo: String?

    package var esNota: Bool { tipo == "nota" }
}

package struct Pista: Codable {
    package var rol: String          // "yo" (micrófono) u "otros" (audio del sistema)
    package var archivo: String      // nombre del .m4a dentro de la misma carpeta
    package var desfaseS: Double     // segundos entre el inicio de la sesión y el primer audio de esta pista
    // Los tres siguientes se miden al cerrar; faltan si la grabación se cortó o es anterior a ellos
    package var duracionS: Double?   // segundos de audio en el archivo (incluye el silencio de los huecos)
    package var derivaS: Double?     // duracionS menos lo que duró de verdad según el reloj; cerca de 0 = sin deriva
    package var huecos: [Hueco]?     // tramos sin audio que se rellenaron con silencio

    package init(rol: String, archivo: String, desfaseS: Double) {
        self.rol = rol
        self.archivo = archivo
        self.desfaseS = desfaseS
    }
}

/// Un tramo sin audio (por ejemplo, mientras macOS cambiaba de micrófono), relleno con silencio.
package struct Hueco: Codable {
    package var inicioS: Double      // segundos desde el inicio de la sesión
    package var duracionS: Double
}

/// Una pausa de la grabación. El tramo pausado no está en el audio: `inicioS` dice en qué segundo
/// del audio quedó el corte, y `duracionS` cuánto tiempo real duró la pausa.
package struct Pausa: Codable {
    package var inicioS: Double
    package var duracionS: Double
}

extension Metadatos {
    package static func leer(de archivo: URL) throws -> Metadatos {
        let decodificador = JSONDecoder()
        decodificador.keyDecodingStrategy = .convertFromSnakeCase  // "duracion_s" → duracionS
        return try decodificador.decode(Metadatos.self, from: Data(contentsOf: archivo))
    }

    /// La escritura es atómica: o queda el archivo anterior o el nuevo, nunca uno a medias.
    package func guardar(en archivo: URL) throws {
        let codificador = JSONEncoder()
        // sortedKeys: sin esto el orden de los campos cambia de una vez a otra
        codificador.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        codificador.keyEncodingStrategy = .convertToSnakeCase  // duracionS → "duracion_s"
        try codificador.encode(self).write(to: archivo, options: .atomic)
    }
}
