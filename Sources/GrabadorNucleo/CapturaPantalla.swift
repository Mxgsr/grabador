import CoreMedia
import Foundation
import ScreenCaptureKit

/// De dónde sale el audio de una grabación. Hay dos: `CapturaAudio` (Core Audio, la que usa la app)
/// y `CapturaPantalla` (ScreenCaptureKit, la que usa el CLI). Las dos entregan el audio a los
/// mismos `EscritorPista`, así que los archivos y el JSON salen iguales.
protocol FuenteDeAudio: AnyObject, Sendable {
    func iniciar() async throws
    /// Deja de entregar audio. No cierra los archivos: eso lo hace `Grabacion`.
    func detener() async
}

/// Captura el audio del sistema y el del micrófono con ScreenCaptureKit, y entrega cada uno
/// a su propio `EscritorPista`. Requiere macOS 15 o superior (`captureMicrophone`).
///
/// macOS la trata como si compartieras la pantalla: pide el permiso de "Grabación de pantalla y
/// audio del sistema" y muestra el indicador de pantalla compartida. Por eso la app usa
/// `CapturaAudio`; esta queda para el CLI, donde el permiso es de Terminal y ya está probada.
///
/// Si la captura se cae (por ejemplo, al cambiar de micrófono), se reconecta sola sin cerrar
/// los archivos: el tiempo que estuvo caída queda como silencio en cada pista.
final class CapturaPantalla: NSObject, FuenteDeAudio, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    private let pistaSistema: EscritorPista
    private let pistaMic: EscritorPista
    /// Se llama si la captura se cayó y no se pudo recuperar: hay que terminar la grabación
    private let alPerderCaptura: () -> Void
    private let colaVideo = DispatchQueue(label: "grabador.video")
    /// Protege `stream` y `deteniendo`, que se tocan desde la tarea principal y desde el delegado
    private let candado = NSLock()
    private var stream: SCStream?
    private var deteniendo = false

    private static let intentosDeReconexion = 5

    init(pistaSistema: EscritorPista, pistaMic: EscritorPista, alPerderCaptura: @escaping () -> Void) {
        self.pistaSistema = pistaSistema
        self.pistaMic = pistaMic
        self.alPerderCaptura = alPerderCaptura
    }

    func iniciar() async throws {
        let nuevo = try await crearStream()
        try await nuevo.startCapture()
        candado.withLock { stream = nuevo }
    }

    func detener() async {
        let actual = candado.withLock { () -> SCStream? in
            deteniendo = true
            return stream
        }
        if let actual {
            try? await actual.stopCapture()  // falla si el stream ya se había detenido solo; no importa
        }
    }

    /// Arma un stream nuevo con la pantalla actual. Se usa al iniciar y al reconectar.
    private func crearStream() async throws -> SCStream {
        let contenido = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let pantalla = contenido.displays.first else {
            throw ErrorGrabador("No encontré ninguna pantalla para crear el filtro de captura.")
        }
        // El filtro exige una pantalla aunque solo nos interese el audio
        let filtro = SCContentFilter(display: pantalla, excludingApplications: [], exceptingWindows: [])

        let config = SCStreamConfiguration()
        // Video mínimo (2×2 píxeles, 1 cuadro por segundo); los cuadros se descartan
        config.width = 2
        config.height = 2
        config.minimumFrameInterval = CMTime(value: 1, timescale: 1)
        config.capturesAudio = true
        config.captureMicrophone = true              // macOS 15+; usa el micrófono predeterminado
        config.excludesCurrentProcessAudio = true    // que grabador no se grabe a sí mismo
        config.sampleRate = 48_000
        config.channelCount = 2

        let nuevo = SCStream(filter: filtro, configuration: config, delegate: self)
        // Sin una salida de video, ScreenCaptureKit llena la consola de avisos por cada cuadro sin destino
        try nuevo.addStreamOutput(self, type: .screen, sampleHandlerQueue: colaVideo)
        // Cada pista recibe sus buffers en su propia cola, la misma en la que escribe
        try nuevo.addStreamOutput(self, type: .audio, sampleHandlerQueue: pistaSistema.cola)
        try nuevo.addStreamOutput(self, type: .microphone, sampleHandlerQueue: pistaMic.cola)
        return nuevo
    }

    /// Intenta volver a capturar varias veces. Si no lo logra, avisa con `alPerderCaptura`.
    private func reconectar() async {
        for intento in 1...Self.intentosDeReconexion {
            try? await Task.sleep(for: .seconds(1))
            if candado.withLock({ deteniendo }) { return }
            do {
                let nuevo = try await crearStream()
                try await nuevo.startCapture()
                let seguir = candado.withLock { () -> Bool in
                    guard !deteniendo else { return false }
                    stream = nuevo
                    return true
                }
                if !seguir {
                    try? await nuevo.stopCapture()
                    return
                }
                Bitacora.anotar("  🔄 Captura recuperada (intento \(intento)). Sigo grabando.")
                return
            } catch {
                Bitacora.anotar("  … intento \(intento) de \(Self.intentosDeReconexion) falló: \(error.localizedDescription)")
            }
        }
        Bitacora.anotar("⚠️  No pude recuperar la captura. Cierro y guardo lo grabado.")
        alPerderCaptura()
    }

    // MARK: SCStreamOutput

    func stream(_ stream: SCStream, didOutputSampleBuffer buffer: CMSampleBuffer, of tipo: SCStreamOutputType) {
        guard buffer.isValid else { return }
        switch tipo {
        case .audio: pistaSistema.agregar(buffer)
        case .microphone: pistaMic.agregar(buffer)
        default: break  // .screen: el video no nos interesa
        }
    }

    // MARK: SCStreamDelegate

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        let debeReconectar = candado.withLock { () -> Bool in
            // Solo nos importa el stream vigente, y no si estamos cerrando a propósito
            guard !deteniendo, stream === self.stream else { return false }
            self.stream = nil
            return true
        }
        guard debeReconectar else { return }
        Bitacora.anotar("\n⚠️  La captura se detuvo: \(error.localizedDescription). Intento reconectar…")
        Task { await self.reconectar() }
    }
}
