import AppKit
import Foundation
import GrabadorNucleo
import SwiftUI

/// Grabador: una ventana normal para grabar reuniones y notas de voz, la ventana de Ajustes (⌘,)
/// y un ícono en la barra de menú con los controles rápidos (se puede cerrar la ventana y seguir
/// grabando desde ahí).
@main
struct GrabadorApp: App {
    @NSApplicationDelegateAdaptor(Delegado.self) private var delegado
    @ObservedObject private var modelo = Modelo.compartido

    var body: some Scene {
        Window("Grabador", id: VentanaPrincipal.id) {
            VentanaPrincipal()
                .environmentObject(modelo)
        }
        .defaultSize(width: 920, height: 620)
        .commands {
            // El menú "Grabación" de la barra superior, con sus atajos de teclado
            CommandMenu("Grabación") {
                Button("Grabar reunión") { Task { await modelo.iniciar(.reunion) } }
                    .keyboardShortcut("r")
                    .disabled(modelo.ocupado)
                Button("Grabar nota de voz") { Task { await modelo.iniciar(.nota) } }
                    .keyboardShortcut("n")
                    .disabled(modelo.ocupado)
                Divider()
                Button(modelo.pausado ? "Reanudar" : "Pausar") { modelo.alternarPausa() }
                    .keyboardShortcut("p")
                    .disabled(!modelo.grabando)
                Button(modelo.micSilenciado ? "Activar mi micrófono" : "Silenciar mi micrófono") { modelo.alternarMicrofono() }
                    .keyboardShortcut("m", modifiers: [.command, .shift])
                    .disabled(!modelo.grabando || modelo.modoEnCurso == .nota)
                Button("Terminar y guardar") { Task { await modelo.terminar() } }
                    .keyboardShortcut("s")
                    .disabled(!modelo.grabando)
                Button("Descartar…") { modelo.confirmarDescarte = true }
                    .disabled(!modelo.grabando)
            }
        }

        Settings {
            Ajustes()
                .environmentObject(modelo)
        }

        MenuBarExtra {
            PanelDeBarra()
                .environmentObject(modelo)
        } label: {
            Etiqueta()
                .environmentObject(modelo)
        }
        .menuBarExtraStyle(.window)
    }
}

/// Lo que se ve en la barra de menú: un micrófono si no se graba, y el tiempo si se graba.
struct Etiqueta: View {
    @EnvironmentObject private var modelo: Modelo

    var body: some View {
        if modelo.grabando || modelo.estado == .cerrando {
            // Un solo Text con el ícono adentro: la barra de menú no siempre dibuja un HStack completo
            let estado = Image(systemName: modelo.pausado ? "pause.circle.fill" : "record.circle.fill")
            Text("\(estado) \(Formato.reloj(modelo.segundos))")
                .monospacedDigit()
        } else {
            Image(systemName: modelo.trabajoDeFondo == nil ? "mic.circle" : "waveform.circle")
        }
    }
}

final class Delegado: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        // `Grabador --instantaneas <carpeta>`: dibuja las pantallas con datos de ejemplo y sale
        if let indice = CommandLine.arguments.firstIndex(of: "--instantaneas"),
           CommandLine.arguments.indices.contains(indice + 1) {
            let carpeta = URL(fileURLWithPath: CommandLine.arguments[indice + 1], isDirectory: true)
            Task { @MainActor in
                await Instantaneas.generar(en: carpeta)
                exit(0)
            }
            return
        }
        Registro.configurar()
        Modelo.compartido.cargarRecientes()
    }

    /// Cerrar la ventana no cierra la app: sigue en la barra de menú (y en el Dock).
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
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
/// Los avisos (⚠️) también aparecen en la ventana.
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

    /// "3 min" o "45 s"
    static func duracion(_ segundos: TimeInterval) -> String {
        segundos < 60 ? "\(Int(segundos.rounded())) s" : "\(Int((segundos / 60).rounded())) min"
    }

    /// El nombre de una grabación para mostrarlo: en los archivos los espacios van como "_"
    static func titulo(_ nombre: String) -> String {
        nombre.replacingOccurrences(of: "_", with: " ")
    }

    /// La ruta con ~ en vez de /Users/nombre
    static func rutaCorta(_ url: URL) -> String {
        (url.path as NSString).abbreviatingWithTildeInPath
    }

    static func fecha(_ fecha: Date?) -> String {
        guard let fecha else { return "" }
        return fecha.formatted(.dateTime.day().month(.abbreviated).hour().minute())
    }
}
