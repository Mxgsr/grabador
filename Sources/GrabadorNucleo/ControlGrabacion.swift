import CoreMedia
import Foundation

/// Estado que comparten las dos pistas mientras se graba: las pausas y el micrófono silenciado.
/// Lo cambian la app o el CLI y lo consultan las colas de cada pista; por eso todo pasa por un candado.
///
/// **Pausas.** Lo que suena durante una pausa no se graba, y al reanudar el audio sigue pegado a
/// lo anterior: la pausa no deja un silencio en el archivo. Para que las dos pistas sigan alineadas,
/// ambas descuentan exactamente las mismas pausas, según el reloj del sistema de cada buffer
/// (no según cuándo llega el buffer). El error de alineación por pausa es, como mucho, un buffer (~20 ms).
///
/// **Micrófono silenciado.** La pista del micrófono sigue avanzando, pero con silencio: así no se
/// desfasa. Ojo: esto solo silencia la grabación, no tu micrófono en Meet o Zoom.
package final class ControlGrabacion: @unchecked Sendable {
    private struct TramoPausa {
        let inicio: CMTime
        var fin: CMTime?  // nil mientras la pausa sigue
    }

    private let candado = NSLock()
    private var tramos: [TramoPausa] = []
    private var silenciado = false

    package init() {}

    /// Ahora, en el reloj del sistema: el mismo en el que vienen los buffers de ScreenCaptureKit.
    package static func ahora() -> CMTime {
        CMClockGetTime(CMClockGetHostTimeClock())
    }

    // MARK: Pausas

    package var pausado: Bool {
        candado.withLock { tramos.last.map { $0.fin == nil } ?? false }
    }

    /// Devuelve false si ya estaba en pausa.
    @discardableResult
    package func pausar(en momento: CMTime = ahora()) -> Bool {
        candado.withLock {
            if let ultimo = tramos.last, ultimo.fin == nil { return false }
            tramos.append(TramoPausa(inicio: momento, fin: nil))
            return true
        }
    }

    /// Devuelve false si no estaba en pausa.
    @discardableResult
    package func reanudar(en momento: CMTime = ahora()) -> Bool {
        candado.withLock {
            guard let ultimo = tramos.indices.last, tramos[ultimo].fin == nil else { return false }
            tramos[ultimo].fin = max(momento, tramos[ultimo].inicio)
            return true
        }
    }

    /// Lleva el tiempo de un buffer (reloj del sistema) a la línea de tiempo de la grabación,
    /// descontando las pausas anteriores. Devuelve nil si el buffer cae dentro de una pausa.
    package func tiempoEnGrabacion(_ tiempo: CMTime) -> CMTime? {
        candado.withLock {
            var descontar = CMTime.zero
            for tramo in tramos {
                if tiempo < tramo.inicio { break }
                guard let fin = tramo.fin, tiempo >= fin else { return nil }  // dentro de la pausa
                descontar = descontar + (fin - tramo.inicio)
            }
            return tiempo - descontar
        }
    }

    /// Segundos en pausa hasta `momento` (cuenta la pausa en curso, si la hay).
    package func segundosEnPausa(hasta momento: CMTime = ahora()) -> Double {
        candado.withLock {
            tramos.reduce(0) { total, tramo in
                let fin = tramo.fin ?? max(momento, tramo.inicio)
                return total + (fin - tramo.inicio).seconds
            }
        }
    }

    /// Las pausas para el JSON: en qué segundo del audio quedó cada corte y cuánto duró.
    /// `inicioSesion` es el instante en que empezó la sesión, en el reloj del sistema.
    package func pausas(desde inicioSesion: CMTime, hasta momento: CMTime = ahora()) -> [Pausa] {
        candado.withLock {
            var previas = 0.0
            return tramos.map { tramo in
                let fin = tramo.fin ?? max(momento, tramo.inicio)
                let duracion = (fin - tramo.inicio).seconds
                let enAudio = max(0, (tramo.inicio - inicioSesion).seconds - previas)
                previas += duracion
                return Pausa(inicioS: Self.redondear(enAudio), duracionS: Self.redondear(duracion))
            }
        }
    }

    // MARK: Micrófono

    package var micSilenciado: Bool {
        get { candado.withLock { silenciado } }
        set { candado.withLock { silenciado = newValue } }
    }

    private static func redondear(_ segundos: Double) -> Double {
        (segundos * 1000).rounded() / 1000
    }
}
