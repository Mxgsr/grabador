import AVFoundation
import AppKit
import Foundation
import GrabadorNucleo

/// El estado de la app y las acciones de los botones. Vive en el hilo principal (la interfaz)
/// y le delega el trabajo pesado al núcleo (`Grabacion`, `TranscripcionEnVivo`, `Transcripcion`).
@MainActor
final class Modelo: ObservableObject {
    static let compartido = Modelo()

    enum Estado: Equatable {
        case listo, iniciando, grabando, cerrando
    }

    @Published private(set) var estado: Estado = .listo
    @Published private(set) var pausado = false
    @Published private(set) var micSilenciado = false
    @Published private(set) var segundos: TimeInterval = 0
    @Published private(set) var mostrarRecordatorio = false

    @Published var nombre = "reunion"
    @Published var enVivo: Bool {
        didSet { UserDefaults.standard.set(enVivo, forKey: "enVivo") }
    }
    @Published var transcribirAlTerminar: Bool {
        didSet { UserDefaults.standard.set(transcribirAlTerminar, forKey: "transcribirAlTerminar") }
    }

    /// Frases cerradas de las dos pistas, ordenadas por tiempo
    @Published private(set) var finales: [FragmentoEnVivo] = []
    /// La frase en curso de cada pista ("yo", "otros"), que se va corrigiendo mientras se habla
    @Published private(set) var provisorios: [String: FragmentoEnVivo] = [:]
    /// Estado de la transcripción en vivo: idioma, descarga del modelo o por qué no está
    @Published private(set) var estadoEnVivo: String?

    /// Último aviso importante (permisos, errores); se muestra en el panel
    @Published private(set) var aviso: String?
    /// Lo que se está haciendo después de grabar (mezcla, Transcriptor Pro)
    @Published private(set) var trabajoDeFondo: String?
    @Published private(set) var ultimaCarpeta: URL?

    private var grabacion: Grabacion?
    private var transcripcionEnVivo: TranscripcionEnVivo?
    private var reloj: Timer?

    private init() {
        let ajustes = UserDefaults.standard
        enVivo = ajustes.object(forKey: "enVivo") as? Bool ?? true
        transcribirAlTerminar = ajustes.object(forKey: "transcribirAlTerminar") as? Bool ?? false
    }

    var grabando: Bool { estado == .grabando }

    /// Lo que muestra la transcripción: las frases cerradas y, al final, las que están en curso.
    var fragmentos: [FragmentoEnVivo] {
        finales + provisorios.values.sorted { $0.inicioS < $1.inicioS }
    }

    // MARK: Botones

    func iniciar() async {
        guard estado == .listo else { return }
        estado = .iniciando
        aviso = nil

        guard Permisos.tieneGrabacionDePantalla() else {
            Permisos.pedir()  // la primera vez muestra el aviso de macOS
            aviso = """
            Falta el permiso «Grabación de pantalla y audio del sistema». Actívalo para Grabador en \
            Ajustes del Sistema → Privacidad y seguridad, y vuelve a abrir la app.
            """
            estado = .listo
            return
        }
        // Se pide antes de capturar para que el aviso de macOS salga ahora y no a mitad de la reunión
        if !(await AVCaptureDevice.requestAccess(for: .audio)) {
            aviso = """
            Sin permiso de micrófono: solo se grabará el audio del sistema. Actívalo en \
            Ajustes del Sistema → Privacidad y seguridad → Micrófono.
            """
        }

        let configuracion = Configuracion.leer()
        do {
            let nueva = try await Grabacion.iniciar(en: configuracion.audios, nombre: nombre, alPerderCaptura: {
                DispatchQueue.main.async { MainActor.assumeIsolated { Modelo.compartido.capturaPerdida() } }
            })
            grabacion = nueva
            finales = []
            provisorios = [:]
            estadoEnVivo = nil
            pausado = false
            micSilenciado = false
            segundos = 0
            estado = .grabando
            empezarReloj()
            recordar()
            if enVivo {
                await conectarEnVivo(a: nueva, idioma: configuracion.idiomaEnVivo)
            }
        } catch {
            aviso = error.localizedDescription
            estado = .listo
        }
    }

    func alternarPausa() {
        guard let grabacion, grabando else { return }
        if grabacion.pausado { grabacion.reanudar() } else { grabacion.pausar() }
        pausado = grabacion.pausado
    }

    func alternarMicrofono() {
        guard let grabacion, grabando else { return }
        grabacion.micSilenciado.toggle()
        micSilenciado = grabacion.micSilenciado
    }

    /// Termina la grabación. Al salir de la app (`paraSalir`) solo se cierran los archivos:
    /// la mezcla y la transcripción se pueden hacer después con `grabador transcribir`.
    func terminar(paraSalir: Bool = false) async {
        guard estado == .grabando, let grabacion else { return }
        estado = .cerrando
        reloj?.invalidate()
        reloj = nil
        mostrarRecordatorio = false
        let enVivoActual = transcripcionEnVivo
        transcripcionEnVivo = nil

        let carpeta = grabacion.sesion.carpeta
        let resultado: Grabacion.Resultado
        do {
            resultado = try await grabacion.terminar()
        } catch {
            aviso = "No pude cerrar bien la grabación: \(error.localizedDescription). Prueba `grabador recuperar`."
            self.grabacion = nil
            estado = .listo
            return
        }
        // Ya no llega audio: se esperan las últimas frases y se guarda el texto junto a los audios
        await enVivoActual?.terminar(
            guardandoEn: carpeta.appendingPathComponent("\(grabacion.sesion.nombre)_en_vivo.txt"))
        provisorios = [:]
        self.grabacion = nil
        ultimaCarpeta = carpeta
        estado = .listo

        guard !paraSalir else { return }
        guard !resultado.pistas.isEmpty else {
            aviso = "No llegó audio a ninguna pista. Revisa los permisos de micrófono y de grabación."
            return
        }
        await despuesDeGrabar(grabacion)
    }

    /// Mezcla las pistas y, si se pidió, transcribe con Transcriptor Pro. Se puede empezar
    /// otra grabación mientras tanto.
    private func despuesDeGrabar(_ grabacion: Grabacion) async {
        let carpeta = grabacion.sesion.carpeta
        do {
            trabajoDeFondo = "Juntando las pistas…"
            _ = try await grabacion.mezclar()
            if transcribirAlTerminar {
                trabajoDeFondo = "Transcribiendo con Transcriptor Pro… (puede tardar varios minutos)"
                let destino = Configuracion.leer().destinoNotas
                let registro = carpeta.appendingPathComponent("transcriptor.log")
                // Transcriptor Pro es un proceso aparte que bloquea mientras corre: fuera del hilo principal
                try await Task.detached {
                    try await Transcripcion.ejecutar(en: carpeta, destino: destino, registro: registro)
                }.value
                aviso = "Transcripción lista."
            } else {
                aviso = "Grabación guardada."
            }
        } catch {
            aviso = "\(error.localizedDescription) Las pistas están a salvo; reintenta con: grabador transcribir \"\(carpeta.path)\""
        }
        trabajoDeFondo = nil
    }

    func abrirCarpeta() {
        let destino = ultimaCarpeta ?? URL(fileURLWithPath: NSString(string: Configuracion.leer().audios).expandingTildeInPath)
        NSWorkspace.shared.open(destino)
    }

    // MARK: Transcripción en vivo

    private func conectarEnVivo(a grabacion: Grabacion, idioma: String?) async {
        guard TranscripcionEnVivo.disponible else {
            estadoEnVivo = "La transcripción en vivo necesita macOS 26."
            return
        }
        estadoEnVivo = "Preparando la transcripción en vivo…"
        do {
            let nueva = try await TranscripcionEnVivo.iniciar(
                para: grabacion, idioma: idioma,
                alCambiar: { fragmento in
                    // DispatchQueue.main respeta el orden de llegada: un provisorio no pisa al final que lo siguió
                    DispatchQueue.main.async { MainActor.assumeIsolated { Modelo.compartido.recibir(fragmento) } }
                },
                alAvisar: { mensaje in
                    DispatchQueue.main.async { MainActor.assumeIsolated { Modelo.compartido.estadoEnVivo = mensaje } }
                })
            // Si se terminó la grabación mientras se descargaba el modelo, se descarta
            guard self.grabacion === grabacion, estado == .grabando else {
                await nueva.terminar(guardandoEn: grabacion.sesion.carpeta.appendingPathComponent("\(grabacion.sesion.nombre)_en_vivo.txt"))
                return
            }
            transcripcionEnVivo = nueva
            estadoEnVivo = "En vivo (\(nueva.idioma))"
        } catch {
            estadoEnVivo = error.localizedDescription
        }
    }

    private func recibir(_ fragmento: FragmentoEnVivo) {
        guard fragmento.esFinal else {
            provisorios[fragmento.rol] = fragmento
            return
        }
        provisorios[fragmento.rol] = nil
        guard !fragmento.texto.isEmpty else { return }
        // Casi siempre va al final; se busca hacia atrás por si la otra pista iba adelantada
        let posicion = finales.lastIndex { $0.inicioS <= fragmento.inicioS }.map { $0 + 1 } ?? 0
        finales.insert(fragmento, at: posicion)
    }

    // MARK: Auxiliares

    /// Muestra un aviso del núcleo en el panel (por ejemplo, "La captura se detuvo… intento reconectar").
    func avisar(_ mensaje: String) {
        aviso = mensaje.replacingOccurrences(of: "⚠️", with: "").trimmingCharacters(in: .whitespaces)
    }

    private func capturaPerdida() {
        aviso = "Se perdió la captura y no se pudo recuperar. Guardé lo grabado hasta ese momento."
        Task { await terminar() }
    }

    private func empezarReloj() {
        reloj?.invalidate()
        reloj = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { _ in
            MainActor.assumeIsolated {
                let modelo = Modelo.compartido
                modelo.segundos = modelo.grabacion?.segundosGrabados ?? 0
            }
        }
    }

    /// "¿Avisaste que estás grabando?" queda a la vista los primeros 20 segundos.
    private func recordar() {
        mostrarRecordatorio = true
        Task {
            try? await Task.sleep(for: .seconds(20))
            mostrarRecordatorio = false
        }
    }
}
