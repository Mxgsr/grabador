import AppKit
import Foundation
import GrabadorNucleo
import SwiftUI

/// App de barra de menú de Grabador: un ícono arriba a la derecha con grabar, pausar,
/// silenciar el micrófono y terminar, y una ventana opcional con la transcripción en vivo.
/// No tiene ícono en el Dock (LSUIElement en el Info.plist y política `.accessory`).
@main
struct GrabadorApp: App {
    @NSApplicationDelegateAdaptor(Delegado.self) private var delegado
    @ObservedObject private var modelo = Modelo.compartido

    var body: some Scene {
        MenuBarExtra {
            Panel()
                .environmentObject(modelo)
        } label: {
            Etiqueta()
                .environmentObject(modelo)
        }
        .menuBarExtraStyle(.window)

        Window("Transcripción en vivo", id: VentanaTranscripcion.id) {
            VentanaTranscripcion()
                .environmentObject(modelo)
        }
        .defaultSize(width: 520, height: 600)
        .defaultLaunchBehavior(.suppressed)  // que no se abra sola al iniciar la app (macOS 15+)
    }
}

/// Lo que se ve en la barra de menú: un micrófono si no se graba, y un punto con el tiempo si se graba.
struct Etiqueta: View {
    @EnvironmentObject private var modelo: Modelo

    var body: some View {
        if modelo.grabando || modelo.estado == .cerrando {
            // Un solo Text con los íconos adentro: la barra de menú no siempre dibuja un HStack completo
            let estado = Image(systemName: modelo.pausado ? "pause.circle.fill" : "record.circle.fill")
            let mic = Image(systemName: modelo.micSilenciado ? "mic.slash.fill" : "mic.fill")
            Text("\(estado) \(Formato.reloj(modelo.segundos)) \(mic)")
                .monospacedDigit()
        } else {
            Image(systemName: modelo.trabajoDeFondo == nil ? "mic.circle" : "waveform.circle")
        }
    }
}

final class Delegado: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        // Sin ícono en el Dock aunque se abra sin empaquetar (con `swift run GrabadorApp`)
        NSApp.setActivationPolicy(.accessory)
        Registro.configurar()
    }

    /// Si se sale de la app grabando (Cmd+Q, cerrar sesión, apagar), primero se cierran los archivos.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let modelo = Modelo.compartido
        guard modelo.grabando else { return .terminateNow }
        Task { @MainActor in
            await modelo.terminar(paraSalir: true)
            NSApp.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}

/// Los mensajes del núcleo van a ~/Library/Logs/Grabador/grabador.log (se ve con la app Consola).
/// Los avisos (⚠️) también aparecen en el panel.
enum Registro {
    static let archivo = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Logs/Grabador/grabador.log")

    static func configurar() {
        try? FileManager.default.createDirectory(at: archivo.deletingLastPathComponent(),
                                                 withIntermediateDirectories: true)
        if !FileManager.default.fileExists(atPath: archivo.path) {
            FileManager.default.createFile(atPath: archivo.path, contents: nil)
        }
        let cola = DispatchQueue(label: "grabador.registro")
        let hora = ISO8601DateFormatter()
        hora.timeZone = .current
        Bitacora.salida = { mensaje in
            let limpio = mensaje.trimmingCharacters(in: .whitespacesAndNewlines)
            if limpio.hasPrefix("⚠️") {
                DispatchQueue.main.async { MainActor.assumeIsolated { Modelo.compartido.avisar(limpio) } }
            }
            let linea = "\(hora.string(from: Date())) \(limpio)\n"
            cola.async {
                guard let manejador = try? FileHandle(forWritingTo: archivo) else { return }
                defer { try? manejador.close() }
                manejador.seekToEndOfFile()
                manejador.write(Data(linea.utf8))
            }
        }
    }
}

enum Formato {
    static func reloj(_ segundos: TimeInterval) -> String {
        TranscripcionEnVivo.reloj(segundos)
    }
}
