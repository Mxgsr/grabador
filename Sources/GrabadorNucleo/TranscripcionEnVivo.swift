import AVFoundation
import CoreMedia
import Foundation
import Speech

/// Un trozo de la transcripción en vivo. Mientras alguien habla llegan versiones provisorias
/// (`esFinal == false`, siempre con el mismo `id` por pista) que se reemplazan entre sí; cuando
/// el reconocedor cierra la frase llega la versión final, con un `id` nuevo.
package struct FragmentoEnVivo: Identifiable, Sendable, Equatable {
    package let id: UUID
    package let rol: String        // "yo" (micrófono) u "otros" (audio del sistema)
    package let inicioS: Double    // segundo de la grabación en que empieza (sin contar pausas)
    package let finS: Double       // segundo en que termina
    package let texto: String
    package let esFinal: Bool

    package var etiqueta: String { rol == "yo" ? "Yo" : "Otros" }

    package init(id: UUID = UUID(), rol: String, inicioS: Double, finS: Double, texto: String, esFinal: Bool) {
        self.id = id
        self.rol = rol
        self.inicioS = inicioS
        self.finS = finS
        self.texto = texto
        self.esFinal = esFinal
    }
}

/// Transcripción en vivo con SpeechAnalyzer de Apple (macOS 26 o superior): de las dos pistas en
/// una reunión, o solo del micrófono en una nota de voz.
///
/// Todo ocurre en el Mac: el audio nunca sale de él. La primera vez, macOS descarga el modelo
/// del idioma desde Apple (una sola vez, lo administra el sistema); después funciona sin internet.
///
/// Cada pista tiene su propio reconocedor, así que lo del micrófono queda como "Yo" y lo del
/// sistema como "Otros". Es una vista rápida durante la reunión; la transcripción buena, con
/// hablantes, sigue siendo la de Transcriptor Pro al terminar.
package final class TranscripcionEnVivo: @unchecked Sendable {
    /// true si este Mac puede transcribir en vivo (macOS 26 y hardware compatible).
    package static var disponible: Bool {
        if #available(macOS 26, *) {
            return SpeechTranscriber.isAvailable
        }
        return false
    }

    private let candado = NSLock()
    private var finales: [FragmentoEnVivo] = []
    /// Los motores (`MotorEnVivo`, solo macOS 26). Se guardan como AnyObject para que esta clase
    /// se pueda usar también en macOS 15, donde simplemente no se crea.
    private var motores: [AnyObject] = []
    package private(set) var idioma: String = ""

    private init() {}

    /// Prepara el idioma (lo descarga la primera vez) y conecta las dos pistas de `grabacion`.
    /// - idioma: por ejemplo "es-CL"; nil = español con la región del sistema.
    /// - alCambiar: se llama con cada fragmento nuevo o actualizado, desde cualquier hilo.
    /// - alAvisar: mensajes de estado ("Descargando el modelo…").
    package static func iniciar(para grabacion: Grabacion, idioma: String?,
                                alCambiar: @escaping @Sendable (FragmentoEnVivo) -> Void,
                                alAvisar: @escaping @Sendable (String) -> Void) async throws -> TranscripcionEnVivo {
        guard #available(macOS 26, *) else {
            throw ErrorGrabador("La transcripción en vivo necesita macOS 26 o superior.")
        }
        guard SpeechTranscriber.isAvailable else {
            throw ErrorGrabador("Este Mac no permite la transcripción en vivo de Apple.")
        }
        guard let locale = await MotorEnVivo.elegirIdioma(idioma) else {
            throw ErrorGrabador("El reconocedor de Apple no tiene español disponible en este Mac.")
        }

        let enVivo = TranscripcionEnVivo()
        enVivo.idioma = locale.identifier(.bcp47)
        let anotar: @Sendable (FragmentoEnVivo) -> Void = { [weak enVivo] fragmento in
            if fragmento.esFinal { enVivo?.guardarFinal(fragmento) }
            alCambiar(fragmento)
        }

        // Un reconocedor por pista. Si macOS no deja correr dos a la vez, se sigue con el que partió.
        var errores: [String] = []
        for rol in grabacion.modo == .nota ? ["yo"] : ["otros", "yo"] {
            do {
                let motor = try await MotorEnVivo(rol: rol, locale: locale, alAvisar: alAvisar)
                try await motor.arrancar(alResultado: anotar)
                enVivo.motores.append(motor)
            } catch {
                errores.append("\(rol == "yo" ? "micrófono" : "sistema"): \(error.localizedDescription)")
            }
        }
        guard !enVivo.motores.isEmpty else {
            throw ErrorGrabador("No pude iniciar la transcripción en vivo (\(errores.joined(separator: "; "))).")
        }
        if !errores.isEmpty {
            alAvisar("Transcripción en vivo solo de una pista. Falló \(errores.joined(separator: "; ")).")
        }

        let motores = enVivo.motores.compactMap { $0 as? MotorEnVivo }
        let mic = motores.first { $0.rol == "yo" }
        let sistema = motores.first { $0.rol == "otros" }
        grabacion.derivarAudio(mic: mic.map { motor in { motor.agregar($0, enS: $1) } },
                               sistema: sistema.map { motor in { motor.agregar($0, enS: $1) } })
        Bitacora.anotar("  📝 Transcripción en vivo activa (\(enVivo.idioma))")
        return enVivo
    }

    /// Espera las últimas frases y devuelve todas las frases cerradas, ordenadas por tiempo.
    /// Si se indica `archivo`, además las guarda como líneas `[HH:MM:SS] Yo: …`.
    /// Llamar después de `Grabacion.terminar()`, cuando ya no llega audio.
    @discardableResult
    package func terminar(guardandoEn archivo: URL? = nil) async -> [FragmentoEnVivo] {
        if #available(macOS 26, *) {
            for motor in motores.compactMap({ $0 as? MotorEnVivo }) {
                await motor.terminar()
            }
        }
        let frases = candado.withLock { finales }
            .filter { !$0.texto.isEmpty }
            .sorted { $0.inicioS < $1.inicioS }
        guard let archivo, !frases.isEmpty else { return frases }
        do {
            try (Self.conversacion(frases) + "\n").write(to: archivo, atomically: true, encoding: .utf8)
            Bitacora.anotar("■ Transcripción en vivo guardada: \(archivo.lastPathComponent)")
        } catch {
            Bitacora.anotar("⚠️  No pude guardar la transcripción en vivo: \(error)")
        }
        return frases
    }

    /// Las frases como conversación: `[HH:MM:SS] Yo: …`, una por párrafo.
    package static func conversacion(_ frases: [FragmentoEnVivo]) -> String {
        frases.map { "[\(reloj($0.inicioS))] \($0.etiqueta): \($0.texto)" }.joined(separator: "\n\n")
    }

    /// Las frases como texto corrido, para una nota de voz: sin etiquetas ni tiempos, y con un
    /// párrafo nuevo cada vez que hubo un silencio de más de dos segundos.
    package static func textoCorrido(_ frases: [FragmentoEnVivo]) -> String {
        var texto = ""
        var finAnterior: Double?
        for frase in frases where !frase.texto.isEmpty {
            if let finAnterior {
                texto += frase.inicioS - finAnterior > 2 ? "\n\n" : " "
            }
            texto += frase.texto
            finAnterior = frase.finS
        }
        return texto
    }

    private func guardarFinal(_ fragmento: FragmentoEnVivo) {
        candado.withLock { finales.append(fragmento) }
    }

    package static func reloj(_ segundos: Double) -> String {
        let total = Int(max(0, segundos))
        return String(format: "%02d:%02d:%02d", total / 3600, total / 60 % 60, total % 60)
    }
}

/// Un reconocedor para una pista: convierte el audio al formato que pide SpeechAnalyzer y
/// entrega los resultados con el tiempo de la grabación.
@available(macOS 26, *)
private final class MotorEnVivo: @unchecked Sendable {
    let rol: String
    private let transcriber: SpeechTranscriber
    private let analyzer: SpeechAnalyzer
    private let formatoAnalisis: AVAudioFormat
    private let flujo: AsyncStream<AnalyzerInput>
    private let entrada: AsyncStream<AnalyzerInput>.Continuation
    /// Mismo id para todas las versiones provisorias de esta pista: la interfaz las reemplaza
    private let idProvisorio = UUID()
    private var tareaResultados: Task<Void, Never>?

    // Lo siguiente se toca solo en la cola de la pista (desde `agregar`)
    private var conversor: AVAudioConverter?
    private var formatoEntrada: AVAudioFormat?

    /// Segundo de la grabación en que empezó el audio entregado al reconocedor. Los tiempos que
    /// devuelve SpeechAnalyzer cuentan desde ahí, y como se le entrega todo seguido (también el
    /// silencio de los huecos y del micrófono silenciado), sumarlo basta para alinearlos.
    private let candado = NSLock()
    private var inicioS: Double?

    init(rol: String, locale: Locale, alAvisar: @escaping @Sendable (String) -> Void) async throws {
        // Todo se arma en variables locales: en el init de una clase no se puede leer `self` antes de llenarlo
        let transcriber = SpeechTranscriber(locale: locale,
                                            transcriptionOptions: [],
                                            // provisorios mientras se habla, priorizando la rapidez
                                            reportingOptions: [.volatileResults, .fastResults],
                                            attributeOptions: [.audioTimeRange])

        // La primera vez macOS descarga el modelo del idioma; después ya está instalado y esto no hace nada
        if let pedido = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
            alAvisar("Descargando el modelo de \(locale.identifier(.bcp47)) para la transcripción en vivo (solo la primera vez)…")
            try await pedido.downloadAndInstall()
        }

        guard let formato = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber]) else {
            throw ErrorGrabador("SpeechAnalyzer no indicó un formato de audio.")
        }
        let (flujo, entrada) = AsyncStream.makeStream(of: AnalyzerInput.self)
        self.rol = rol
        self.transcriber = transcriber
        self.formatoAnalisis = formato
        self.analyzer = SpeechAnalyzer(modules: [transcriber])
        self.flujo = flujo
        self.entrada = entrada
    }

    func arrancar(alResultado: @escaping @Sendable (FragmentoEnVivo) -> Void) async throws {
        let rol = rol
        let idProvisorio = idProvisorio
        tareaResultados = Task { [transcriber, weak self] in
            do {
                for try await resultado in transcriber.results {
                    let texto = String(resultado.text.characters).trimmingCharacters(in: .whitespacesAndNewlines)
                    let desde = self?.inicioEntregado() ?? 0
                    let fragmento = FragmentoEnVivo(
                        id: resultado.isFinal ? UUID() : idProvisorio,
                        rol: rol,
                        inicioS: desde + resultado.range.start.seconds,
                        finS: desde + resultado.range.end.seconds,
                        texto: texto,
                        esFinal: resultado.isFinal)
                    // Un final vacío igual se entrega: así la interfaz borra el provisorio
                    if !texto.isEmpty || resultado.isFinal {
                        alResultado(fragmento)
                    }
                }
            } catch {
                Bitacora.anotar("⚠️  La transcripción en vivo (\(rol)) se detuvo: \(error.localizedDescription)")
            }
        }
        try await analyzer.start(inputSequence: flujo)
    }

    /// Se llama en la cola de la pista con cada tramo que se escribe (48 kHz, float).
    func agregar(_ pcm: AVAudioPCMBuffer, enS segundo: Double) {
        candado.withLock {
            if inicioS == nil { inicioS = segundo }
        }
        if formatoEntrada != pcm.format {
            formatoEntrada = pcm.format
            conversor = AVAudioConverter(from: pcm.format, to: formatoAnalisis)
            conversor?.downmix = true  // la pista del sistema es estéreo; el reconocedor quiere mono
        }
        guard let convertido = convertir(pcm) else { return }
        entrada.yield(AnalyzerInput(buffer: convertido))
    }

    private func inicioEntregado() -> Double {
        candado.withLock { inicioS ?? 0 }
    }

    /// Termina la entrada y espera a que el reconocedor entregue las últimas frases.
    func terminar() async {
        entrada.finish()
        do {
            try await analyzer.finalizeAndFinishThroughEndOfInput()
        } catch {
            Bitacora.anotar("⚠️  No pude cerrar la transcripción en vivo (\(rol)): \(error.localizedDescription)")
        }
        await tareaResultados?.value
    }

    private func convertir(_ pcm: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        guard let conversor else { return nil }
        let proporcion = formatoAnalisis.sampleRate / pcm.format.sampleRate
        let capacidad = AVAudioFrameCount((Double(pcm.frameLength) * proporcion).rounded(.up)) + 64
        guard let salida = AVAudioPCMBuffer(pcmFormat: formatoAnalisis, frameCapacity: capacidad) else { return nil }

        var entregado = false
        var error: NSError?
        let estado = conversor.convert(to: salida, error: &error) { _, estadoEntrada in
            // El conversor pide datos; le damos este buffer una sola vez y guarda el resto para el siguiente
            if entregado {
                estadoEntrada.pointee = .noDataNow
                return nil
            }
            entregado = true
            estadoEntrada.pointee = .haveData
            return pcm
        }
        guard estado != .error, salida.frameLength > 0 else { return nil }
        return salida
    }

    /// El idioma pedido si Apple lo tiene; si no, otra variante de español
    /// (primero las latinoamericanas). nil = español con la región del sistema.
    static func elegirIdioma(_ pedido: String?) async -> Locale? {
        let deseado = Locale(identifier: pedido ?? "es-\(Locale.current.region?.identifier ?? "ES")")
        if let exacto = await SpeechTranscriber.supportedLocale(equivalentTo: deseado) {
            return exacto
        }
        let lengua = deseado.language.languageCode?.identifier ?? "es"
        let candidatos = await SpeechTranscriber.supportedLocales
            .filter { $0.language.languageCode?.identifier == lengua }
        for region in ["CL", "419", "MX", "US", "ES"] {
            if let variante = candidatos.first(where: { $0.region?.identifier == region }) {
                return variante
            }
        }
        return candidatos.first
    }
}
