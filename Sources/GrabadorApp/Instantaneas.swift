import AppKit
import SwiftUI

/// Herramienta de desarrollo: `Grabador.app/Contents/MacOS/Grabador --instantaneas <carpeta>`
/// dibuja cada pantalla con datos inventados y la guarda como PNG, sin grabar nada ni pedir
/// permisos. Sirve para revisar el diseño después de un cambio.
///
/// Las ventanas se dibujan fuera de la pantalla y se copian con `cacheDisplay`, que no necesita
/// el permiso de grabación de pantalla. A cambio, los fondos translúcidos (barra lateral, vidrio)
/// salen planos: es una vista de la distribución, no una captura fiel.
@MainActor
enum Instantaneas {
    static func generar(en carpeta: URL) async {
        try? FileManager.default.createDirectory(at: carpeta, withIntermediateDirectories: true)
        let modelo = Modelo.compartido
        for ejemplo in Modelo.Ejemplo.allCases {
            modelo.mostrarEjemplo(ejemplo)
            let esAjustes = ejemplo == .ajustes
            let vista = esAjustes ? AnyView(Ajustes().environmentObject(modelo))
                                  : AnyView(VentanaPrincipal().environmentObject(modelo))
            let anfitrion = NSHostingController(rootView: vista)
            anfitrion.sceneBridgingOptions = .all  // que el título y la barra de herramientas lleguen a la ventana

            let ventana = NSWindow(contentViewController: anfitrion)
            ventana.styleMask = [.titled, .closable, .miniaturizable, .resizable]
            ventana.title = esAjustes ? "Ajustes" : "Grabador"
            if !esAjustes {
                ventana.setContentSize(NSSize(width: 920, height: 620))
            }
            ventana.setFrameOrigin(NSPoint(x: -6000, y: -6000))  // fuera de la pantalla
            ventana.orderFrontRegardless()
            try? await Task.sleep(for: .seconds(1.2))  // tiempo para que SwiftUI termine de acomodar todo

            if let marco = ventana.contentView?.superview ?? ventana.contentView,
               let imagen = marco.bitmapImageRepForCachingDisplay(in: marco.bounds) {
                marco.cacheDisplay(in: marco.bounds, to: imagen)
                let archivo = carpeta.appendingPathComponent("\(ejemplo.rawValue).png")
                try? imagen.representation(using: .png, properties: [:])?.write(to: archivo)
                print("✓ \(archivo.path)")
            }
            ventana.close()
        }
    }
}
