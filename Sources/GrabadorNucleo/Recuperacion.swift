import AVFoundation
import Foundation

/// Completa las grabaciones que quedaron a medias (corte de luz, cierre inesperado):
/// mide cuánto se alcanzó a guardar de cada pista y deja su JSON marcado como completo.
package enum Recuperacion {
    /// Revisa todas las sesiones dentro de `base`. Devuelve cuántas estaban a medias.
    @discardableResult
    package static func revisar(carpeta base: URL) async throws -> Int {
        let sesiones = (try? FileManager.default.contentsOfDirectory(at: base, includingPropertiesForKeys: nil)) ?? []

        var revisadas = 0
        for carpetaSesion in sesiones.sorted(by: { $0.path < $1.path }) {
            let archivos = (try? FileManager.default.contentsOfDirectory(at: carpetaSesion, includingPropertiesForKeys: nil)) ?? []
            guard let json = archivos.first(where: { $0.pathExtension == "json" && !$0.lastPathComponent.contains(".blocks.") }),
                  let metadatos = try? Metadatos.leer(de: json),
                  metadatos.completa == false else { continue }

            revisadas += 1
            Bitacora.anotar("• \(carpetaSesion.lastPathComponent)")
            try await recuperar(metadatos, en: carpetaSesion).guardar(en: json)
        }
        return revisadas
    }

    private static func recuperar(_ original: Metadatos, en carpeta: URL) async -> Metadatos {
        var metadatos = original

        // Si el corte fue antes de que se anotaran las pistas, se buscan los archivos por nombre
        if metadatos.pistas.isEmpty {
            for (rol, sufijo) in [("yo", "mic"), ("otros", "sistema")] {
                let nombre = "\(metadatos.nombre)_\(sufijo).m4a"
                if FileManager.default.fileExists(atPath: carpeta.appendingPathComponent(nombre).path) {
                    metadatos.pistas.append(Pista(rol: rol, archivo: nombre, desfaseS: 0))
                    Bitacora.anotar("  ℹ \(nombre): no se alcanzó a anotar su desfase; uso 0.")
                }
            }
        }

        var legibles: [Pista] = []
        var duracion = 0.0
        for pista in metadatos.pistas {
            let asset = AVURLAsset(url: carpeta.appendingPathComponent(pista.archivo))
            do {
                let segundos = try await asset.load(.duration).seconds
                guard segundos.isFinite, segundos > 0 else { throw ErrorGrabador("no trae audio") }
                Bitacora.anotar("  ✓ \(pista.archivo): \(String(format: "%.1f", segundos)) s rescatados")
                legibles.append(pista)
                duracion = max(duracion, pista.desfaseS + segundos)
            } catch {
                Bitacora.anotar("  ✗ \(pista.archivo) no se puede leer (\(error)); queda fuera del JSON.")
            }
        }

        metadatos.pistas = legibles
        metadatos.duracionS = (duracion * 10).rounded() / 10
        metadatos.completa = true
        return metadatos
    }
}
