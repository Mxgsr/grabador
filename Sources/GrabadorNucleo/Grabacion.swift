import AVFoundation
import CoreMedia
import Foundation

/// Una grabación de principio a fin: crea la carpeta y el JSON, arranca la captura, permite pausar
/// y silenciar el micrófono, y al terminar cierra los archivos y deja el JSON completo.
/// La usan igual el CLI (`grabador`) y la app.
package final class Grabacion: @unchecked Sendable {
    /// Qué se graba.
    package enum Modo: String, Sendable {
        /// Micrófono y audio del sistema, en dos pistas
        case reunion
        /// Nota de voz: solo el micrófono
        case nota
    }

    /// Con qué se capta el audio.
    package enum Fuente: Sendable {
        /// Core Audio: solo pide permisos de audio. La usa la app.
        case audio
        /// ScreenCaptureKit: pide el permiso de grabación de pantalla. La usa el CLI.
        case pantalla
    }

    package let sesion: Sesion
    package let modo: Modo
    /// Pausas y micrófono silenciado; lo comparten las dos pistas
    private let control: ControlGrabacion
    /// Inicio de la sesión en el reloj del sistema (el del audio)
    private let inicioReloj: CMTime
    private let fuente: FuenteDeAudio
    private let pistaMic: EscritorPista
    private let pistaSistema: EscritorPista?

    /// Lo que queda al terminar: las pistas que recibieron audio y los segundos grabados.
    package struct Resultado {
        package let pistas: [Pista]
        package let duracion: TimeInterval
    }

    /// Crea la sesión y empieza a grabar.
    /// `alPerderCaptura` se llama (desde cualquier hilo) si la captura se cae y no se logra recuperar:
    /// en ese caso hay que llamar a `terminar()` para guardar lo grabado.
    package static func iniciar(en raiz: String, nombre: String, modo: Modo = .reunion, fuente: Fuente,
                                alPerderCaptura: @escaping @Sendable () -> Void) async throws -> Grabacion {
        if fuente == .pantalla {
            guard Permisos.tieneGrabacionDePantalla() else {
                throw ErrorGrabador("Falta el permiso de grabación de pantalla y audio del sistema.")
            }
        }

        // Se toman juntos: la hora del JSON y el mismo instante en el reloj del audio
        let inicio = Date()
        let inicioReloj = ControlGrabacion.ahora()

        let sesion = try Sesion.crear(en: raiz, nombre: nombre, inicio: inicio, tipo: modo.rawValue)
        if let aviso = Sesion.avisoSincronizacion(para: sesion.carpeta) {
            Bitacora.anotar("⚠️  \(aviso)")
        }

        // El JSON se escribe desde el principio, marcado como incompleto hasta que termine bien
        try sesion.guardarMetadatos(duracion: 0, completa: false)
        let registro = RegistroSesion(sesion: sesion)

        let control = ControlGrabacion()
        let pistaMic = EscritorPista(rol: "yo", archivo: sesion.carpeta.appendingPathComponent("\(sesion.nombre)_mic.m4a"),
                                     inicio: inicioReloj, canales: 1, control: control, alEmpezar: registro.anotar)
        let pistaSistema = modo == .nota ? nil : EscritorPista(
            rol: "otros", archivo: sesion.carpeta.appendingPathComponent("\(sesion.nombre)_sistema.m4a"),
            inicio: inicioReloj, canales: 2, control: control, alEmpezar: registro.anotar)

        let captura: FuenteDeAudio
        if fuente == .pantalla, let pistaSistema {
            captura = CapturaPantalla(pistaSistema: pistaSistema, pistaMic: pistaMic, alPerderCaptura: alPerderCaptura)
        } else {
            captura = CapturaAudio(pistaSistema: pistaSistema, pistaMic: pistaMic, alPerderCaptura: alPerderCaptura)
        }

        let grabacion = Grabacion(sesion: sesion, modo: modo, control: control, inicioReloj: inicioReloj,
                                  fuente: captura, pistaMic: pistaMic, pistaSistema: pistaSistema)
        do {
            try await captura.iniciar()
        } catch {
            // No quedó nada grabado: se saca la carpeta recién creada para no dejar sesiones vacías
            try? FileManager.default.removeItem(at: sesion.archivoMetadatos)
            if (try? FileManager.default.contentsOfDirectory(atPath: sesion.carpeta.path))?.isEmpty == true {
                try? FileManager.default.removeItem(at: sesion.carpeta)
            }
            throw (error as? ErrorGrabador) ?? ErrorGrabador("No pude iniciar la captura: \(error.localizedDescription)")
        }
        Bitacora.anotar("● Grabando en \(sesion.carpeta.path)")
        return grabacion
    }

    private init(sesion: Sesion, modo: Modo, control: ControlGrabacion, inicioReloj: CMTime,
                 fuente: FuenteDeAudio, pistaMic: EscritorPista, pistaSistema: EscritorPista?) {
        self.sesion = sesion
        self.modo = modo
        self.control = control
        self.inicioReloj = inicioReloj
        self.fuente = fuente
        self.pistaMic = pistaMic
        self.pistaSistema = pistaSistema
    }

    // MARK: Controles

    package var pausado: Bool { control.pausado }

    package func pausar() {
        if control.pausar() { Bitacora.anotar("  ⏸  En pausa") }
    }

    package func reanudar() {
        if control.reanudar() { Bitacora.anotar("  ▶ Grabando de nuevo") }
    }

    package var micSilenciado: Bool {
        get { control.micSilenciado }
        set {
            control.micSilenciado = newValue
            Bitacora.anotar(newValue ? "  🔇 Micrófono silenciado en la grabación" : "  🎙 Micrófono activo")
        }
    }

    /// Segundos grabados hasta ahora, sin contar las pausas.
    package var segundosGrabados: TimeInterval {
        let total = (ControlGrabacion.ahora() - inicioReloj).seconds
        return max(0, total - control.segundosEnPausa())
    }

    /// Conecta la transcripción en vivo: cada pista entrega lo que escribe, con el segundo de la
    /// sesión en que empieza. Con nil se desconecta.
    package func derivarAudio(mic: ((AVAudioPCMBuffer, Double) -> Void)?,
                              sistema: ((AVAudioPCMBuffer, Double) -> Void)?) {
        pistaMic.derivar(mic)
        pistaSistema?.derivar(sistema)
    }

    // MARK: Cierre

    /// Detiene la captura, cierra los archivos y deja el JSON completo.
    package func terminar() async throws -> Resultado {
        let fin = ControlGrabacion.ahora()
        control.reanudar(en: fin)  // si estaba en pausa, la pausa termina aquí
        let pistas = await cerrarPistas()
        let pausas = control.pausas(desde: inicioReloj, hasta: fin)
        let duracion = max(0, (fin - inicioReloj).seconds - control.segundosEnPausa(hasta: fin))
        try sesion.guardarMetadatos(duracion: duracion, pistas: pistas, pausas: pausas, completa: true)

        if !pistas.contains(where: { $0.rol == "yo" }) {
            Bitacora.anotar("⚠️  No llegó audio del micrófono. Revisa Ajustes → Privacidad y seguridad → Micrófono.")
        }
        if modo == .reunion, !pistas.contains(where: { $0.rol == "otros" }) {
            Bitacora.anotar("⚠️  No llegó audio del sistema. ¿Estaba sonando algo mientras grababas?")
        }
        for pista in pistas {
            Bitacora.anotar("  • \(pista.archivo) (desfase \(String(format: "%.3f", pista.desfaseS)) s)")
        }
        Bitacora.anotar("■ Listo: \(String(format: "%.1f", duracion)) s. Metadatos en \(sesion.archivoMetadatos.lastPathComponent)")
        return Resultado(pistas: pistas, duracion: duracion)
    }

    /// Detiene la captura y manda la carpeta de la grabación a la Papelera (se puede recuperar desde ahí).
    package func descartar() async throws {
        _ = await cerrarPistas()
        try FileManager.default.trashItem(at: sesion.carpeta, resultingItemURL: nil)
        Bitacora.anotar("🗑  Grabación descartada: \(sesion.carpeta.lastPathComponent) quedó en la Papelera.")
    }

    /// Junta las dos pistas en `<nombre>_mezcla.m4a`. Llamar después de `terminar()`. Solo reuniones.
    package func mezclar() async throws -> URL {
        let metadatos = try Metadatos.leer(de: sesion.archivoMetadatos)
        return try await Transcripcion.prepararMezcla(metadatos, en: sesion.carpeta)
    }

    /// Los metadatos tal como quedaron en el JSON.
    package func metadatos() throws -> Metadatos {
        try Metadatos.leer(de: sesion.archivoMetadatos)
    }

    private func cerrarPistas() async -> [Pista] {
        await fuente.detener()
        var pistas: [Pista] = []
        for escritor in [pistaMic, pistaSistema].compactMap({ $0 }) {
            if let pista = await escritor.finalizar() {
                pistas.append(pista)
            }
        }
        return pistas
    }
}
