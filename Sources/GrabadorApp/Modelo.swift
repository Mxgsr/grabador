import AppKit
import Foundation
import GrabadorNucleo

/// Una grabación ya terminada, con su texto, para mostrarla en la ventana.
struct Terminada: Equatable {
    let modo: Grabacion.Modo
    let nombre: String
    let carpeta: URL
    var nota: URL?       // la nota .md, si se escribió
    var texto: String    // vacío si no hubo transcripción
    let duracion: TimeInterval
}

/// Una grabación anterior, leída de la carpeta de audios.
struct Reciente: Identifiable {
    let carpeta: URL
    let nombre: String
    let esNota: Bool
    let fecha: Date?
    let duracion: TimeInterval
    let nota: URL?
    var id: URL { carpeta }
}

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
    /// Qué se está grabando ahora (o lo último que se grabó)
    @Published private(set) var modoEnCurso: Grabacion.Modo = .reunion

    /// Muestra la pregunta "¿Descartar esta grabación?". Va aquí y no como @State en la vista porque,
    /// con solo las Command Line Tools (sin Xcode), el compilador no trae la macro de @State.
    @Published var confirmarDescarte = false

    /// Lo elegido en la ventana antes de grabar
    @Published var modo: Grabacion.Modo {
        didSet { UserDefaults.standard.set(modo.rawValue, forKey: "modo") }
    }
    @Published var nombreReunion = "reunion"
    @Published var nombreNota = "nota"
    @Published var enVivo: Bool {
        didSet { UserDefaults.standard.set(enVivo, forKey: "enVivo") }
    }
    @Published var transcribirAlTerminar: Bool {
        didSet { UserDefaults.standard.set(transcribirAlTerminar, forKey: "transcribirAlTerminar") }
    }

    /// Frases cerradas, ordenadas por tiempo
    @Published private(set) var finales: [FragmentoEnVivo] = []
    /// La frase en curso de cada pista ("yo", "otros"), que se va corrigiendo mientras se habla
    @Published private(set) var provisorios: [String: FragmentoEnVivo] = [:]
    /// Estado de la transcripción en vivo: idioma, descarga del modelo o por qué no está
    @Published private(set) var estadoEnVivo: String?

    /// Último aviso importante (permisos, errores); se muestra en la ventana
    @Published private(set) var aviso: String?
    /// Lo que se está haciendo después de grabar (mezcla, Transcriptor Pro)
    @Published private(set) var trabajoDeFondo: String?
    /// La última grabación terminada, para ver y copiar su texto
    @Published var ultima: Terminada?
    @Published private(set) var recientes: [Reciente] = []

    private var grabacion: Grabacion?
    private var transcripcionEnVivo: TranscripcionEnVivo?
    private var reloj: Timer?

    private init() {
        let ajustes = UserDefaults.standard
        modo = Grabacion.Modo(rawValue: ajustes.string(forKey: "modo") ?? "") ?? .reunion
        enVivo = ajustes.object(forKey: "enVivo") as? Bool ?? true
        transcribirAlTerminar = ajustes.object(forKey: "transcribirAlTerminar") as? Bool ?? false
    }

    var grabando: Bool { estado == .grabando }
    var ocupado: Bool { estado != .listo }

    /// Lo que muestra la transcripción: las frases cerradas y, al final, las que están en curso.
    var fragmentos: [FragmentoEnVivo] {
        finales + provisorios.values.sorted { $0.inicioS < $1.inicioS }
    }

    // MARK: Grabar

    func iniciar(_ modoPedido: Grabacion.Modo? = nil) async {
        guard estado == .listo else { return }
        if let modoPedido { modo = modoPedido }
        let modo = modo
        estado = .iniciando
        aviso = nil

        let configuracion = Configuracion.leer()
        // Respaldo por si la captura de solo audio falla en algún Mac:
        //   defaults write local.mxgsr.grabador capturaPorPantalla -bool true
        let fuente: Grabacion.Fuente = UserDefaults.standard.bool(forKey: "capturaPorPantalla") ? .pantalla : .audio
        if fuente == .pantalla, modo == .reunion, !Permisos.tieneGrabacionDePantalla() {
            Permisos.pedir()
            aviso = "Falta el permiso «Grabación de pantalla y audio del sistema». Actívalo y vuelve a abrir la app."
            estado = .listo
            return
        }

        do {
            let nueva = try await Grabacion.iniciar(
                en: configuracion.audios, nombre: modo == .nota ? nombreNota : nombreReunion,
                modo: modo, fuente: fuente,
                alPerderCaptura: {
                    DispatchQueue.main.async { MainActor.assumeIsolated { Modelo.compartido.capturaPerdida() } }
                })
            grabacion = nueva
            modoEnCurso = modo
            finales = []
            provisorios = [:]
            estadoEnVivo = nil
            pausado = false
            micSilenciado = false
            segundos = 0
            ultima = nil
            estado = .grabando
            empezarReloj()
            if modo == .reunion { recordar() }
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

    /// Termina y guarda. Al salir de la app (`paraSalir`) solo se cierran los archivos:
    /// la mezcla y la transcripción se pueden hacer después con `grabador transcribir`.
    func terminar(paraSalir: Bool = false) async {
        guard estado == .grabando, let grabacion else { return }
        let enVivoActual = soltarGrabacion()
        let carpeta = grabacion.sesion.carpeta
        let nombre = grabacion.sesion.nombre

        let resultado: Grabacion.Resultado
        do {
            resultado = try await grabacion.terminar()
        } catch {
            aviso = "No pude cerrar bien la grabación: \(error.localizedDescription). Prueba `grabador recuperar`."
            estado = .listo
            return
        }
        // Ya no llega audio: se esperan las últimas frases y se guarda el texto junto a los audios
        let frases = await enVivoActual?.terminar(
            guardandoEn: carpeta.appendingPathComponent("\(nombre)_en_vivo.txt")) ?? []
        provisorios = [:]

        var terminada = Terminada(modo: grabacion.modo, nombre: nombre, carpeta: carpeta, nota: nil,
                                  texto: "", duracion: resultado.duracion)
        if grabacion.modo == .nota {
            terminada.texto = TranscripcionEnVivo.textoCorrido(frases)
            // La nota de voz queda escrita de inmediato con el texto en vivo
            if !terminada.texto.isEmpty, let metadatos = try? grabacion.metadatos() {
                terminada.nota = try? Transcripcion.escribirNota(
                    metadatos, carpetaAudio: carpeta, texto: terminada.texto,
                    destino: Configuracion.leer().destinoNotasDeVoz)
            }
        } else {
            terminada.texto = TranscripcionEnVivo.conversacion(frases)
        }
        ultima = terminada
        estado = .listo
        cargarRecientes()

        guard !paraSalir else { return }
        guard !resultado.pistas.isEmpty else {
            aviso = "No llegó audio. Revisa los permisos de Grabador en Ajustes del Sistema → Privacidad y seguridad."
            return
        }
        await despuesDeGrabar(grabacion)
    }

    /// Detiene la grabación y manda sus archivos a la Papelera.
    func descartar() async {
        guard estado == .grabando, let grabacion else { return }
        let enVivoActual = soltarGrabacion()
        do {
            try await grabacion.descartar()
            aviso = "Grabación descartada. Quedó en la Papelera por si te arrepientes."
        } catch {
            aviso = "Detuve la grabación, pero no pude moverla a la Papelera: \(error.localizedDescription)"
        }
        await enVivoActual?.terminar()
        finales = []
        provisorios = [:]
        estado = .listo
        cargarRecientes()
    }

    /// Lo común de terminar y descartar: para el reloj y suelta la grabación en curso.
    private func soltarGrabacion() -> TranscripcionEnVivo? {
        estado = .cerrando
        reloj?.invalidate()
        reloj = nil
        mostrarRecordatorio = false
        grabacion = nil
        defer { transcripcionEnVivo = nil }
        return transcripcionEnVivo
    }

    /// Reunión: mezcla las pistas. Y si se pidió, transcribe con Transcriptor Pro (mejor calidad
    /// que la transcripción en vivo). Se puede empezar otra grabación mientras tanto.
    private func despuesDeGrabar(_ grabacion: Grabacion) async {
        let carpeta = grabacion.sesion.carpeta
        do {
            if grabacion.modo == .reunion {
                trabajoDeFondo = "Juntando las pistas…"
                _ = try await grabacion.mezclar()
            }
            if transcribirAlTerminar {
                trabajoDeFondo = "Transcribiendo con Transcriptor Pro… (puede tardar varios minutos)"
                let registro = carpeta.appendingPathComponent("transcriptor.log")
                // Transcriptor Pro es un proceso aparte que bloquea mientras corre: fuera del hilo principal
                let nota = try await Task.detached {
                    try await Transcripcion.ejecutar(en: carpeta, registro: registro)
                }.value
                if ultima?.carpeta == carpeta {
                    ultima?.nota = nota
                    if let texto = Self.cuerpo(deNota: nota) { ultima?.texto = texto }
                }
                aviso = "Transcripción de Transcriptor Pro lista."
            } else {
                aviso = grabacion.modo == .nota ? "Nota guardada." : "Grabación guardada."
            }
        } catch {
            aviso = "\(error.localizedDescription) Los audios están a salvo; reintenta con: grabador transcribir \"\(carpeta.path)\""
        }
        trabajoDeFondo = nil
        cargarRecientes()
    }

    // MARK: Después de grabar

    func copiarTexto() {
        guard let texto = ultima?.texto, !texto.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(texto, forType: .string)
        aviso = "Texto copiado."
    }

    func abrir(_ archivo: URL) {
        NSWorkspace.shared.open(archivo)
    }

    func mostrarEnFinder(_ carpeta: URL) {
        NSWorkspace.shared.activateFileViewerSelecting([carpeta])
    }

    func abrirCarpetaDeAudios() {
        NSWorkspace.shared.open(Configuracion.leer().carpetaDeAudios)
    }

    /// Lee las últimas grabaciones de la carpeta de audios (las más nuevas primero).
    func cargarRecientes() {
        let configuracion = Configuracion.leer()
        let fechas = ISO8601DateFormatter()
        let carpetas = ((try? FileManager.default.contentsOfDirectory(
            at: configuracion.carpetaDeAudios, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.hasDirectoryPath }
            .sorted { $0.lastPathComponent > $1.lastPathComponent }
        recientes = carpetas.prefix(30).compactMap { carpeta -> Reciente? in
            let archivos = (try? FileManager.default.contentsOfDirectory(at: carpeta, includingPropertiesForKeys: nil)) ?? []
            guard let json = archivos.first(where: { $0.pathExtension == "json" && !$0.lastPathComponent.contains(".blocks.") }),
                  let metadatos = try? Metadatos.leer(de: json) else { return nil }
            let destino = (metadatos.esNota ? configuracion.destinoNotasDeVoz : configuracion.destinoNotas) ?? carpeta
            let nota = destino.appendingPathComponent("\(carpeta.lastPathComponent).md")
            return Reciente(carpeta: carpeta, nombre: metadatos.nombre, esNota: metadatos.esNota,
                            fecha: fechas.date(from: metadatos.inicio), duracion: metadatos.duracionS,
                            nota: FileManager.default.fileExists(atPath: nota.path) ? nota : nil)
        }
    }

    /// El texto de una nota .md, sin las propiedades de arriba ni el título.
    private static func cuerpo(deNota nota: URL) -> String? {
        guard let contenido = try? String(contentsOf: nota, encoding: .utf8) else { return nil }
        let partes = contenido.components(separatedBy: "\n---\n")
        let sinPropiedades = partes.count > 1 ? partes.dropFirst().joined(separator: "\n---\n") : contenido
        let lineas = sinPropiedades.split(separator: "\n", omittingEmptySubsequences: false)
            .drop { $0.trimmingCharacters(in: .whitespaces).isEmpty || $0.hasPrefix("# ") }
        return lineas.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: Transcripción en vivo

    private func conectarEnVivo(a grabacion: Grabacion, idioma: String?) async {
        guard TranscripcionEnVivo.disponible else {
            estadoEnVivo = "La transcripción en vivo necesita macOS 26."
            return
        }
        estadoEnVivo = "Preparando la transcripción…"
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
            // Si se terminó la grabación mientras se preparaba (o se descargaba el modelo), se descarta
            guard self.grabacion === grabacion, estado == .grabando else {
                await nueva.terminar()
                return
            }
            transcripcionEnVivo = nueva
            estadoEnVivo = "Transcribiendo en vivo (\(nueva.idioma))"
        } catch {
            estadoEnVivo = error.localizedDescription
        }
    }

    private func recibir(_ fragmento: FragmentoEnVivo) {
        guard ocupado else { return }  // llegó tarde, de una grabación ya cerrada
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

    /// Muestra un aviso del núcleo en la ventana (por ejemplo, "Cambió el micrófono…").
    func avisar(_ mensaje: String) {
        aviso = mensaje.replacingOccurrences(of: "⚠️", with: "").trimmingCharacters(in: .whitespaces)
    }

    private func capturaPerdida() {
        Task {
            await terminar()
            aviso = "Se perdió la captura de audio y no se pudo recuperar. Guardé lo grabado hasta ese momento."
        }
    }

    private func empezarReloj() {
        reloj?.invalidate()
        reloj = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { _ in
            MainActor.assumeIsolated {
                let modelo = Modelo.compartido
                modelo.segundos = modelo.grabacion?.segundosGrabados ?? modelo.segundos
            }
        }
    }

    /// "¿Avisaste que estás grabando?" queda a la vista los primeros 20 segundos de una reunión.
    private func recordar() {
        mostrarRecordatorio = true
        Task {
            try? await Task.sleep(for: .seconds(20))
            mostrarRecordatorio = false
        }
    }
}
