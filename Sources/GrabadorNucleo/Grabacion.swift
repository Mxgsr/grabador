import AVFoundation
import CoreMedia
import Foundation

/// Una grabación de principio a fin: crea la carpeta y el JSON, arranca la captura, permite pausar
/// y silenciar el micrófono, y al terminar cierra los archivos y deja el JSON completo.
/// La usan igual el CLI (`grabador`) y la app de barra de menú.
package final class Grabacion: @unchecked Sendable {
    package let sesion: Sesion
    /// Pausas y micrófono silenciado; lo comparten las dos pistas
    private let control: ControlGrabacion
    /// Inicio de la sesión en el reloj del sistema (el de los buffers de audio)
    private let inicioReloj: CMTime
    private let captura: Captura

    /// Lo que queda al terminar: las pistas que recibieron audio y los segundos grabados.
    package struct Resultado {
        package let pistas: [Pista]
        package let duracion: TimeInterval
    }

    /// Crea la sesión y empieza a grabar.
    /// `alPerderCaptura` se llama (desde cualquier hilo) si la captura se cae y no se logra recuperar:
    /// en ese caso hay que llamar a `terminar()` para guardar lo grabado.
    package static func iniciar(en raiz: String, nombre: String,
                                alPerderCaptura: @escaping @Sendable () -> Void) async throws -> Grabacion {
        guard Permisos.tieneGrabacionDePantalla() else {
            throw ErrorGrabador("Falta el permiso de grabación de pantalla y audio del sistema.")
        }

        // Se toman juntos: la hora del JSON y el mismo instante en el reloj de los buffers de audio
        let inicio = Date()
        let inicioReloj = ControlGrabacion.ahora()

        let sesion = try Sesion.crear(en: raiz, nombre: nombre, inicio: inicio)
        if let aviso = Sesion.avisoSincronizacion(para: sesion.carpeta) {
            Bitacora.anotar("⚠️  \(aviso)")
        }

        // El JSON se escribe desde el principio, marcado como incompleto hasta que termine bien
        try sesion.guardarMetadatos(duracion: 0, completa: false)
        let registro = RegistroSesion(sesion: sesion)

        let control = ControlGrabacion()
        let captura = Captura(carpeta: sesion.carpeta, nombre: sesion.nombre, inicio: inicioReloj,
                              control: control, alEmpezarPista: registro.anotar,
                              alPerderCaptura: alPerderCaptura)
        let grabacion = Grabacion(sesion: sesion, inicioReloj: inicioReloj, captura: captura, control: control)
        do {
            try await captura.iniciar()
        } catch {
            throw ErrorGrabador("No pude iniciar la captura: \(error.localizedDescription)")
        }
        Bitacora.anotar("● Grabando en \(sesion.carpeta.path)")
        return grabacion
    }

    private init(sesion: Sesion, inicioReloj: CMTime, captura: Captura, control: ControlGrabacion) {
        self.sesion = sesion
        self.inicioReloj = inicioReloj
        self.captura = captura
        self.control = control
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
        captura.pistaMic.derivar(mic)
        captura.pistaSistema.derivar(sistema)
    }

    // MARK: Cierre

    /// Detiene la captura, cierra los dos archivos y deja el JSON completo.
    package func terminar() async throws -> Resultado {
        let fin = ControlGrabacion.ahora()
        control.reanudar(en: fin)  // si estaba en pausa, la pausa termina aquí
        let pistas = await captura.detener()
        let pausas = control.pausas(desde: inicioReloj, hasta: fin)
        let duracion = max(0, (fin - inicioReloj).seconds - control.segundosEnPausa(hasta: fin))
        try sesion.guardarMetadatos(duracion: duracion, pistas: pistas, pausas: pausas, completa: true)

        if !pistas.contains(where: { $0.rol == "yo" }) {
            Bitacora.anotar("⚠️  No llegó audio del micrófono. Revisa Ajustes → Privacidad y seguridad → Micrófono.")
        }
        if !pistas.contains(where: { $0.rol == "otros" }) {
            Bitacora.anotar("⚠️  No llegó audio del sistema. ¿Estaba sonando algo mientras grababas?")
        }
        for pista in pistas {
            Bitacora.anotar("  • \(pista.archivo) (desfase \(String(format: "%.3f", pista.desfaseS)) s)")
        }
        Bitacora.anotar("■ Listo: \(String(format: "%.1f", duracion)) s. Metadatos en \(sesion.archivoMetadatos.lastPathComponent)")
        return Resultado(pistas: pistas, duracion: duracion)
    }

    /// Junta las dos pistas en `<nombre>_mezcla.m4a`. Llamar después de `terminar()`.
    package func mezclar() async throws -> URL {
        let metadatos = try Metadatos.leer(de: sesion.archivoMetadatos)
        return try await Transcripcion.prepararMezcla(metadatos, en: sesion.carpeta)
    }
}
