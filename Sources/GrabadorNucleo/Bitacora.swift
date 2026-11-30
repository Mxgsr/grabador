import Foundation

/// Adónde van los mensajes del núcleo ("Llegó audio del micrófono", "Hueco de 0,8 s", etc.).
/// El CLI los imprime en la Terminal; la app los guarda en ~/Library/Logs/Grabador/grabador.log
/// y muestra los avisos importantes en el panel.
package enum Bitacora {
    /// Se cambia una sola vez al arrancar, antes de grabar.
    package static var salida: (String) -> Void = { print($0) }

    package static func anotar(_ mensaje: String) {
        salida(mensaje)
    }
}
