import AppKit
import Foundation
import GrabadorNucleo

/// Una grabación guardada, leída de la carpeta de audios, para la barra lateral.
struct Reciente: Identifiable, Equatable {
    let carpeta: URL
    let nombre: String
    let esNota: Bool
    let fecha: Date?
    let duracion: TimeInterval
    let nota: URL?  // la nota .md, si existe
    var id: URL { carpeta }
}

/// Lo que está elegido en la barra lateral.
enum Seleccion: Hashable {
    /// La pantalla para grabar (o la grabación en curso)
    case nueva
    /// Una grabación guardada, por su carpeta
    case grabacion(URL)
}

/// Las carpetas que se eligen en Ajustes.
enum CarpetaConfigurable {
    case audios, transcripciones, notas
}

/// El estado de la app y las acciones de los botones. Vive en el hilo principal (la interfaz)
/// y le delega el trabajo pesado al núcleo (`Grabacion`, `TranscripcionEnVivo`, `Transcripcion`).
///
/// Todo el estado de las vistas está aquí, como `@Published`: con solo las Command Line Tools
/// (sin Xcode) el compilador no trae la macro de `@State`, así que las vistas no guardan nada.
@MainActor
final class Modelo: ObservableObject {
    static let compartido = Modelo()

    enum Estado: Equatable {
        case listo, iniciando, grabando, cerrando
    }

    // MARK: Grabación en curso

    @Published private(set) var estado: Estado = .listo
    @Published private(set) var pausado = false
    @Published private(set) var micSilenciado = false
    @Published private(set) var segundos: TimeInterval = 0
    @Published private(set) var mostrarRecordatorio = false
    /// Qué se está grabando ahora (o lo último que se grabó)
    @Published private(set) var modoEnCurso: Grabacion.Modo = .reunion
    @Published private(set) var nombreEnCurso = ""
    /// Muestra la pregunta "¿Descartar esta grabación?"
    @Published var confirmarDescarte = false

    /// Frases cerradas, ordenadas por tiempo
    @Published private(set) var finales: [FragmentoEnVivo] = []
    /// La frase en curso de cada pista ("yo", "otros"), que se va corrigiendo mientras se habla
    @Published private(set) var provisorios: [String: FragmentoEnVivo] = [:]
    /// Estado de la transcripción en vivo: idioma, descarga del modelo o por qué no está
    @Published private(set) var estadoEnVivo: String?

    // MARK: Lo elegido antes de grabar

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

    // MARK: Grabaciones guardadas

    @Published private(set) var recientes: [Reciente] = []
    @Published var seleccion: Seleccion? = .nueva {
        didSet { cargarTextoElegido() }
    }
    /// El texto de la grabación elegida en la barra lateral (vacío si no tiene)
    @Published private(set) var textoElegido = ""

    /// Último aviso importante (permisos, errores, "Nota guardada")
    @Published private(set) var aviso: String?
    /// Lo que se está haciendo después de grabar (mezcla, Transcriptor Pro)
    @Published private(set) var trabajoDeFondo: String?

    /// Carpetas e idioma; es el mismo archivo que usa `grabador config`
    @Published private(set) var configuracion = Configuracion.leer()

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

    /// La grabación elegida en la barra lateral, si es una guardada.
    var elegida: Reciente? {
        guard case .grabacion(let carpeta) = seleccion else { return nil }
        return recientes.first { $0.carpeta == carpeta }
    }

    // MARK: Grabar

    func iniciar(_ modoPedido: Grabacion.Modo? = nil) async {
        guard estado == .listo else { return }
        if let modoPedido { modo = modoPedido }
        let modo = modo
        estado = .iniciando
        aviso = nil
        configuracion = Configuracion.leer()  // por si se cambió con `grabador config`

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
            nombreEnCurso = nueva.sesion.nombre
            finales = []
            provisorios = [:]
            estadoEnVivo = nil
            pausado = false
            micSilenciado = false
            segundos = 0
            estado = .grabando
            seleccion = .nueva  // la barra lateral vuelve a la grabación en curso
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

        // La nota de voz queda escrita de inmediato con el texto en vivo
        if grabacion.modo == .nota, !frases.isEmpty, let metadatos = try? grabacion.metadatos() {
            _ = try? Transcripcion.escribirNota(
                metadatos, carpetaAudio: carpeta, texto: TranscripcionEnVivo.textoCorrido(frases),
                destino: configuracion.destinoNotasDeVoz)
        }
        estado = .listo
        cargarRecientes()
        seleccion = .grabacion(carpeta)  // se muestra lo recién grabado, con su texto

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
                trabajoDeFondo = "Transcribiendo con Transcriptor Pro…"
                let registro = carpeta.appendingPathComponent("transcriptor.log")
                let configuracion = configuracion
                // Transcriptor Pro es un proceso aparte que bloquea mientras corre: fuera del hilo principal
                _ = try await Task.detached {
                    try await Transcripcion.ejecutar(en: carpeta, configuracion: configuracion, registro: registro)
                }.value
                aviso = "Transcripción de Transcriptor Pro lista."
            } else {
                aviso = grabacion.modo == .nota ? "Nota guardada." : "Grabación guardada."
            }
        } catch {
            aviso = "\(error.localizedDescription) Los audios están a salvo; reintenta con: grabador transcribir \"\(carpeta.path)\""
        }
        trabajoDeFondo = nil
        cargarRecientes()
        cargarTextoElegido()  // si se está mirando esa grabación, toma el texto nuevo
    }

    // MARK: Grabaciones guardadas

    /// Lee las últimas grabaciones de la carpeta de audios (las más nuevas primero).
    func cargarRecientes() {
        guard !mostrandoEjemplo else { return }
        let configuracion = configuracion
        let fechas = ISO8601DateFormatter()
        let carpetas = ((try? FileManager.default.contentsOfDirectory(
            at: configuracion.carpetaDeAudios, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.hasDirectoryPath }
            .sorted { $0.lastPathComponent > $1.lastPathComponent }
        recientes = carpetas.prefix(50).compactMap { carpeta -> Reciente? in
            let archivos = (try? FileManager.default.contentsOfDirectory(at: carpeta, includingPropertiesForKeys: nil)) ?? []
            guard let json = archivos.first(where: { $0.pathExtension == "json" && !$0.lastPathComponent.contains(".blocks.") }),
                  let metadatos = try? Metadatos.leer(de: json) else { return nil }
            let destino = (metadatos.esNota ? configuracion.destinoNotasDeVoz : configuracion.destinoNotas) ?? carpeta
            let nota = destino.appendingPathComponent("\(carpeta.lastPathComponent).md")
            return Reciente(carpeta: carpeta, nombre: metadatos.nombre, esNota: metadatos.esNota,
                            fecha: fechas.date(from: metadatos.inicio), duracion: metadatos.duracionS,
                            nota: FileManager.default.fileExists(atPath: nota.path) ? nota : nil)
        }
        // Si la grabación elegida ya no está (se descartó o cambió la carpeta), se vuelve al inicio
        if case .grabacion = seleccion, elegida == nil {
            seleccion = .nueva
        }
    }

    /// Carga el texto de la grabación elegida: el de su nota y, si no tiene, el de la transcripción en vivo.
    private func cargarTextoElegido() {
        guard let elegida else {
            textoElegido = ""
            return
        }
        if let nota = elegida.nota, let cuerpo = Self.cuerpo(deNota: nota), !cuerpo.isEmpty {
            textoElegido = cuerpo
            return
        }
        let enVivo = elegida.carpeta.appendingPathComponent("\(elegida.nombre)_en_vivo.txt")
        textoElegido = ((try? String(contentsOf: enVivo, encoding: .utf8)) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func copiarTexto() {
        guard !textoElegido.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(textoElegido, forType: .string)
        aviso = "Texto copiado."
    }

    func abrir(_ archivo: URL) {
        NSWorkspace.shared.open(archivo)
    }

    func mostrarEnFinder(_ carpeta: URL) {
        NSWorkspace.shared.activateFileViewerSelecting([carpeta])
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

    // MARK: Ajustes

    /// Abre el selector de carpetas de macOS y guarda la elegida.
    func elegirCarpeta(_ cual: CarpetaConfigurable) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Elegir"
        switch cual {
        case .audios:
            panel.message = "Carpeta para los audios. Mejor fuera de iCloud y de tu vault."
            panel.directoryURL = configuracion.carpetaDeAudios
        case .transcripciones:
            panel.message = "Carpeta para las transcripciones de reuniones (.md)."
            panel.directoryURL = configuracion.destinoNotas
        case .notas:
            panel.message = "Carpeta para las notas de voz (.md)."
            panel.directoryURL = configuracion.destinoNotasDeVoz
        }
        guard panel.runModal() == .OK, let carpeta = panel.url else { return }
        cambiarCarpeta(cual, a: carpeta.path)
    }

    /// Con nil, la carpeta vuelve a su valor por defecto.
    func cambiarCarpeta(_ cual: CarpetaConfigurable, a ruta: String?) {
        switch cual {
        case .audios: configuracion.carpetaAudios = ruta
        case .transcripciones: configuracion.carpetaTranscripciones = ruta
        case .notas: configuracion.carpetaNotas = ruta
        }
        guardarConfiguracion()
    }

    /// Con nil, se usa español con la región del sistema.
    func cambiarIdioma(_ idioma: String?) {
        configuracion.idiomaEnVivo = idioma
        guardarConfiguracion()
    }

    /// Aviso si la carpeta de audios parece sincronizarse con la nube.
    var avisoDeSincronizacion: String? {
        Sesion.avisoSincronizacion(para: configuracion.carpetaDeAudios.appendingPathComponent("x")) == nil
            ? nil : "Esta carpeta podría sincronizarse con la nube. Para que los audios no salgan del Mac, elige otra."
    }

    private func guardarConfiguracion() {
        do {
            try configuracion.guardar()
        } catch {
            aviso = "No pude guardar los ajustes: \(error.localizedDescription)"
        }
        cargarRecientes()
        cargarTextoElegido()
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

    // MARK: Ejemplos

    /// Pantallas con datos inventados, para `Grabador --instantaneas <carpeta>` (ver `Instantaneas`).
    enum Ejemplo: String, CaseIterable {
        case inicio, grabando, nota, ajustes
    }

    private var mostrandoEjemplo = false

    func mostrarEjemplo(_ ejemplo: Ejemplo) {
        mostrandoEjemplo = true
        let base = URL(fileURLWithPath: "/ejemplo", isDirectory: true)
        let ahora = Date()
        recientes = [
            Reciente(carpeta: base.appendingPathComponent("a"), nombre: "idea_para_la_app", esNota: true,
                     fecha: ahora.addingTimeInterval(-1_800), duracion: 95, nota: nil),
            Reciente(carpeta: base.appendingPathComponent("b"), nombre: "reu_equipo", esNota: false,
                     fecha: ahora.addingTimeInterval(-90_000), duracion: 2_710, nota: nil),
            Reciente(carpeta: base.appendingPathComponent("c"), nombre: "pendientes_semana", esNota: true,
                     fecha: ahora.addingTimeInterval(-180_000), duracion: 48, nota: nil),
        ]
        estado = .listo
        seleccion = .nueva
        aviso = nil
        finales = []
        provisorios = [:]
        switch ejemplo {
        case .inicio, .ajustes:
            break
        case .grabando:
            estado = .grabando
            modoEnCurso = .reunion
            nombreEnCurso = "reu_equipo"
            segundos = 754
            estadoEnVivo = "Transcribiendo en vivo (es-CL)"
            finales = [
                FragmentoEnVivo(rol: "otros", inicioS: 731, finS: 736, texto: "Entonces dejamos la entrega para el jueves y el viernes revisamos juntos lo que falte.", esFinal: true),
                FragmentoEnVivo(rol: "yo", inicioS: 738, finS: 742, texto: "Perfecto. Yo me encargo de mandar la minuta hoy en la tarde.", esFinal: true),
                FragmentoEnVivo(rol: "otros", inicioS: 744, finS: 749, texto: "Buenísimo. ¿Puedes incluir también los compromisos de la semana pasada?", esFinal: true),
            ]
            provisorios = ["yo": FragmentoEnVivo(rol: "yo", inicioS: 751, finS: 753, texto: "Sí, los agrego al final de la", esFinal: false)]
        case .nota:
            seleccion = .grabacion(recientes[0].carpeta)
            textoElegido = """
            Idea para la app: que al terminar una reunión me proponga los compromisos con fecha y \
            el primer paso de cada uno, y que los deje listos para copiar a la nota diaria.

            También revisar si conviene agrupar las notas de voz por día en una sola nota.
            """
        }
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
        reloj = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { _ in
            MainActor.assumeIsolated {
                let modelo = Modelo.compartido
                // Solo se publica al cambiar el segundo: así la ventana no se redibuja de más
                let ahora = (modelo.grabacion?.segundosGrabados ?? modelo.segundos).rounded(.down)
                if ahora != modelo.segundos { modelo.segundos = ahora }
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
