import AppKit
import GrabadorNucleo
import SwiftUI

// Nota: las vistas no usan @State (ver `Modelo`). Todo lo que cambia está en el modelo.

// MARK: - Ventana principal

/// La ventana de la app, con la estructura habitual de macOS: a la izquierda la barra lateral
/// con las grabaciones, y a la derecha lo elegido (grabar, la grabación en curso o una guardada).
struct VentanaPrincipal: View {
    static let id = "principal"
    @EnvironmentObject private var modelo: Modelo

    var body: some View {
        NavigationSplitView {
            BarraLateral()
                .navigationSplitViewColumnWidth(min: 200, ideal: 220, max: 300)
        } detail: {
            Group {
                if let elegida = modelo.elegida {
                    GrabacionGuardada(grabacion: elegida)
                } else if modelo.ocupado {
                    GrabacionEnCurso()
                } else {
                    NuevaGrabacion()
                }
            }
            .frame(minWidth: 520)
        }
        .frame(minWidth: 780, minHeight: 480)
        .confirmationDialog("¿Descartar esta grabación?", isPresented: $modelo.confirmarDescarte) {
            Button("Descartar", role: .destructive) {
                Task { await modelo.descartar() }
            }
            Button("Seguir grabando", role: .cancel) {}
        } message: {
            Text("Se detiene y sus archivos van a la Papelera.")
        }
    }
}

// MARK: - Barra lateral

struct BarraLateral: View {
    @EnvironmentObject private var modelo: Modelo

    var body: some View {
        List(selection: $modelo.seleccion) {
            Label {
                Text(modelo.ocupado ? "Grabando · \(Formato.reloj(modelo.segundos))" : "Nueva grabación")
                    .monospacedDigit()
            } icon: {
                Image(systemName: modelo.ocupado ? "record.circle.fill" : "plus.circle.fill")
                    .foregroundStyle(modelo.ocupado ? Color.red : Color.accentColor)
            }
            .tag(Seleccion.nueva)

            Section("Grabaciones") {
                ForEach(modelo.recientes) { reciente in
                    Label {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(Formato.titulo(reciente.nombre))
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                            Text("\(Formato.fecha(reciente.fecha)) · \(Formato.duracion(reciente.duracion))")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    } icon: {
                        Image(systemName: reciente.esNota ? "text.bubble" : "person.2")
                    }
                    .padding(.vertical, 2)
                    .tag(Seleccion.grabacion(reciente.carpeta))
                    .contextMenu {
                        Button("Mostrar en Finder") { modelo.mostrarEnFinder(reciente.carpeta) }
                        if let nota = reciente.nota {
                            Button("Abrir nota") { modelo.abrir(nota) }
                        }
                    }
                }
            }
        }
        .listStyle(.sidebar)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            Mensajes()
        }
        .onAppear { modelo.cargarRecientes() }
    }
}

/// Avisos (permisos, errores, "Nota guardada") y lo que se está haciendo en segundo plano.
/// Van al pie de la barra lateral, donde se ven desde cualquier pantalla.
struct Mensajes: View {
    @EnvironmentObject private var modelo: Modelo

    var body: some View {
        if modelo.trabajoDeFondo != nil || modelo.aviso != nil {
            VStack(alignment: .leading, spacing: 6) {
                if let trabajo = modelo.trabajoDeFondo {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.small)
                        Text(trabajo)
                    }
                }
                if let aviso = modelo.aviso {
                    Text(aviso)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
            }
            .font(.caption)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
        }
    }
}

// MARK: - Antes de grabar

struct NuevaGrabacion: View {
    @EnvironmentObject private var modelo: Modelo

    private var esNota: Bool { modelo.modo == .nota }

    var body: some View {
        VStack(spacing: 22) {
            VStack(spacing: 6) {
                Text(esNota ? "Nota de voz" : "Reunión")
                    .font(.largeTitle.weight(.bold))
                Text(esNota
                     ? "Graba tu micrófono y deja lo que digas como una nota de texto."
                     : "Graba tu micrófono y lo que suena en el Mac, en pistas separadas.")
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }

            TextField("Nombre", text: esNota ? $modelo.nombreNota : $modelo.nombreReunion)
                .textFieldStyle(.roundedBorder)
                .multilineTextAlignment(.center)
                .frame(width: 260)

            VStack(spacing: 8) {
                Button {
                    Task { await modelo.iniciar() }
                } label: {
                    ZStack {
                        Circle()
                            .fill(Color.red.gradient)
                            .frame(width: 84, height: 84)
                            .shadow(color: .red.opacity(0.35), radius: 10, y: 4)
                        Image(systemName: esNota ? "mic.fill" : "person.2.fill")
                            .font(.system(size: 30, weight: .semibold))
                            .foregroundStyle(.white)
                    }
                }
                .buttonStyle(BotonQueSeHunde())
                .keyboardShortcut(.defaultAction)
                .disabled(modelo.estado != .listo)
                .help("Empezar a grabar (Retorno)")

                Text(modelo.estado == .iniciando ? "Iniciando…" : "Grabar")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

            VStack(spacing: 0) {
                opcion("Transcribir mientras grabo", "Texto en vivo, procesado en tu Mac", $modelo.enVivo)
                Divider().padding(.leading, 14)
                opcion("Mejorar con Transcriptor Pro al terminar", "Más lento y más preciso", $modelo.transcribirAlTerminar)
            }
            .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10))
            .frame(width: 380)

            HStack(spacing: 5) {
                Image(systemName: "folder")
                    .foregroundStyle(.secondary)
                Text(destino)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                // Abre Ajustes (⌘,), donde se eligen las carpetas
                SettingsLink {
                    Text("Cambiar…")
                        .foregroundStyle(Color.accentColor)
                }
                .buttonStyle(.plain)
            }
            .font(.caption)
            .frame(maxWidth: 380)
        }
        .padding(30)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .navigationTitle("Grabador")
        .navigationSubtitle("")
        .toolbar {
            ToolbarItem(placement: .principal) {
                Picker("Qué grabar", selection: $modelo.modo) {
                    Text("Reunión").tag(Grabacion.Modo.reunion)
                    Text("Nota de voz").tag(Grabacion.Modo.nota)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 220)
            }
        }
    }

    /// Dónde va a quedar lo que se grabe: la nota (nota de voz) o los audios (reunión).
    private var destino: String {
        let configuracion = modelo.configuracion
        let carpeta = esNota ? (configuracion.destinoNotasDeVoz ?? configuracion.carpetaDeAudios)
                             : configuracion.carpetaDeAudios
        return (esNota ? "Notas en " : "Audios en ") + Formato.rutaCorta(carpeta)
    }

    private func opcion(_ titulo: String, _ detalle: String, _ valor: Binding<Bool>) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 1) {
                Text(titulo)
                Text(detalle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Toggle(titulo, isOn: valor)
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
    }
}

/// El botón redondo de grabar: se encoge un poco al apretarlo.
struct BotonQueSeHunde: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.93 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

// MARK: - Mientras se graba

/// La transcripción en vivo ocupa la ventana, y los controles flotan abajo.
struct GrabacionEnCurso: View {
    @EnvironmentObject private var modelo: Modelo

    private var esNota: Bool { modelo.modoEnCurso == .nota }

    var body: some View {
        Group {
            if modelo.fragmentos.isEmpty {
                ContentUnavailableView {
                    Label(esNota ? "Te escucho" : "Grabando", systemImage: "waveform")
                } description: {
                    Text(descripcionVacia)
                }
            } else {
                ScrollView {
                    Group {
                        if esNota {
                            textoCorrido
                        } else {
                            Conversacion(fragmentos: modelo.fragmentos)
                        }
                    }
                    .padding(28)
                    .frame(maxWidth: 720, alignment: .leading)
                    .frame(maxWidth: .infinity)
                }
                // Con poco texto parte arriba; cuando ya no cabe, sigue a lo último que se dijo
                .defaultScrollAnchor(.top, for: .alignment)
                .defaultScrollAnchor(.bottom, for: .initialOffset)
                .defaultScrollAnchor(.bottom, for: .sizeChanges)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 8) {
                if modelo.mostrarRecordatorio {
                    Label("¿Avisaste que estás grabando?", systemImage: "hand.raised.fill")
                        .foregroundStyle(.orange)
                }
                if modelo.micSilenciado {
                    Text("Tu micrófono no se está grabando. En la reunión te siguen escuchando.")
                        .foregroundStyle(.secondary)
                }
                BarraDeControl()
            }
            .font(.callout)
            .padding(.horizontal, 16)
            .padding(.bottom, 18)
        }
        .navigationTitle(Formato.titulo(modelo.nombreEnCurso))
        .navigationSubtitle(subtitulo)
        .toolbar {
            // Mantiene la barra de herramientas mientras se graba y muestra cómo va la transcripción
            ToolbarItem(placement: .primaryAction) {
                Label(estadoDeTranscripcion, systemImage: modelo.enVivo ? "waveform" : "waveform.slash")
                    .labelStyle(.titleAndIcon)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6)
            }
        }
    }

    private var estadoDeTranscripcion: String {
        modelo.enVivo ? (modelo.estadoEnVivo ?? "Transcripción en vivo") : "Sin transcripción en vivo"
    }

    private var subtitulo: String {
        switch modelo.estado {
        case .iniciando: return "Iniciando…"
        case .cerrando: return "Guardando…"
        default:
            if modelo.pausado { return "En pausa" }
            return esNota ? "Grabando nota de voz" : "Grabando reunión"
        }
    }

    private var descripcionVacia: String {
        if !modelo.enVivo { return "La transcripción en vivo está desactivada. El audio se está grabando igual." }
        return modelo.estadoEnVivo ?? "Aquí aparecerá lo que se diga."
    }

    /// Nota de voz: lo ya cerrado en negro y la frase en curso en gris.
    private var textoCorrido: some View {
        let cerrado = TranscripcionEnVivo.textoCorrido(modelo.finales)
        let enCurso = modelo.provisorios.values.map(\.texto).joined(separator: " ")
        let separador = cerrado.isEmpty || enCurso.isEmpty ? "" : " "
        return Text("\(Text(cerrado))\(separador)\(Text(enCurso).foregroundStyle(.secondary))")
            .font(.title3)
            .lineSpacing(6)
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Los controles de la grabación en una cápsula flotante: tiempo, pausar, silenciar, descartar y terminar.
struct BarraDeControl: View {
    @EnvironmentObject private var modelo: Modelo

    var body: some View {
        HStack(spacing: 10) {
            HStack(spacing: 7) {
                Circle()
                    .fill(modelo.pausado ? Color.orange : Color.red)
                    .frame(width: 9, height: 9)
                Text(Formato.reloj(modelo.segundos))
                    .font(.title3.weight(.medium))
                    .monospacedDigit()
            }
            .padding(.leading, 6)
            .padding(.trailing, 4)

            Button {
                modelo.alternarPausa()
            } label: {
                Label(modelo.pausado ? "Reanudar" : "Pausar", systemImage: modelo.pausado ? "play.fill" : "pause.fill")
            }

            if modelo.modoEnCurso == .reunion {
                Button {
                    modelo.alternarMicrofono()
                } label: {
                    Label(modelo.micSilenciado ? "Activar mic" : "Silenciar mic",
                          systemImage: modelo.micSilenciado ? "mic.fill" : "mic.slash.fill")
                }
                .help("Silencia tu micrófono solo en la grabación; en la reunión te siguen escuchando.")
            }

            Button(role: .destructive) {
                modelo.confirmarDescarte = true
            } label: {
                Label("Descartar", systemImage: "trash")
            }
            .help("Detener y mandar esta grabación a la Papelera")

            Button {
                Task { await modelo.terminar() }
            } label: {
                Label("Terminar", systemImage: "stop.fill")
            }
            .buttonStyle(.borderedProminent)
            .tint(.red)
            .help("Terminar y guardar")
        }
        .buttonStyle(.bordered)
        .buttonBorderShape(.capsule)
        .controlSize(.large)
        .labelStyle(.titleAndIcon)
        .disabled(modelo.estado != .grabando)
        .padding(8)
        .vidrio()
    }
}

extension View {
    /// Fondo de la cápsula flotante: el vidrio de macOS 26 y, antes de eso, el material translúcido.
    @ViewBuilder
    func vidrio() -> some View {
        if #available(macOS 26, *) {
            self.glassEffect()
        } else {
            self.background(.regularMaterial, in: Capsule())
                .overlay(Capsule().strokeBorder(.quaternary))
                .shadow(color: .black.opacity(0.12), radius: 8, y: 2)
        }
    }
}

/// Las frases de una reunión: quién habla, a qué hora y qué dijo. Las provisorias van en gris.
struct Conversacion: View {
    let fragmentos: [FragmentoEnVivo]

    var body: some View {
        LazyVStack(alignment: .leading, spacing: 14) {
            ForEach(fragmentos) { fragmento in
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(fragmento.etiqueta)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(fragmento.rol == "yo" ? Color.accentColor : Color.green)
                        Text(Formato.reloj(fragmento.inicioS))
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.tertiary)
                    }
                    Text(fragmento.texto)
                        .foregroundStyle(fragmento.esFinal ? .primary : .secondary)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }
}

// MARK: - Una grabación guardada

struct GrabacionGuardada: View {
    @EnvironmentObject var modelo: Modelo
    let grabacion: Reciente

    var body: some View {
        Group {
            if modelo.textoElegido.isEmpty {
                ContentUnavailableView {
                    Label("Sin texto", systemImage: "waveform")
                } description: {
                    Text("Esta grabación no tiene transcripción. El audio está guardado.")
                } actions: {
                    Button("Mostrar en Finder") { modelo.mostrarEnFinder(grabacion.carpeta) }
                }
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        Text(Formato.titulo(grabacion.nombre))
                            .font(.largeTitle.weight(.bold))
                        Text(modelo.textoElegido)
                            .font(grabacion.esNota ? .title3 : .body)
                            .lineSpacing(6)
                            .textSelection(.enabled)
                    }
                    .padding(28)
                    .frame(maxWidth: 720, alignment: .leading)
                    .frame(maxWidth: .infinity)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .navigationTitle(Formato.titulo(grabacion.nombre))
        .navigationSubtitle("\(grabacion.esNota ? "Nota de voz" : "Reunión") · \(Formato.fecha(grabacion.fecha)) · \(Formato.duracion(grabacion.duracion))")
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Button("Copiar texto", systemImage: "doc.on.doc") { modelo.copiarTexto() }
                    .disabled(modelo.textoElegido.isEmpty)
                    .help("Copiar el texto")
                if let nota = grabacion.nota {
                    Button("Abrir nota", systemImage: "note.text") { modelo.abrir(nota) }
                        .help("Abrir la nota .md")
                }
                Button("Mostrar en Finder", systemImage: "folder") { modelo.mostrarEnFinder(grabacion.carpeta) }
                    .help("Mostrar los audios en Finder")
            }
        }
    }
}

// MARK: - Ajustes

/// La ventana de Ajustes (⌘,): dónde se guarda cada cosa y cómo se transcribe.
/// Escribe en ~/.config/grabador/config.json, el mismo archivo de `grabador config`.
struct Ajustes: View {
    @EnvironmentObject private var modelo: Modelo

    private static let idiomas = [
        ("es-CL", "Español (Chile)"), ("es-MX", "Español (México)"), ("es-ES", "Español (España)"),
        ("es-US", "Español (Estados Unidos)"), ("en-US", "Inglés (Estados Unidos)"), ("pt-BR", "Portugués (Brasil)"),
    ]

    var body: some View {
        let configuracion = modelo.configuracion
        Form {
            Section {
                carpeta(.audios, "Audios", "Las pistas de cada grabación",
                        ruta: configuracion.carpetaDeAudios, propia: configuracion.carpetaAudios != nil)
                if let aviso = modelo.avisoDeSincronizacion {
                    Label(aviso, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
                carpeta(.transcripciones, "Transcripciones", "Reuniones, como notas .md",
                        ruta: configuracion.destinoNotas, propia: configuracion.carpetaTranscripciones != nil,
                        porDefecto: "Junto a cada audio")
                carpeta(.notas, "Notas de voz",
                        configuracion.carpetaNotas == nil ? "Sin carpeta propia: van con las transcripciones" : "El texto, como notas .md",
                        ruta: configuracion.destinoNotasDeVoz, propia: configuracion.carpetaNotas != nil,
                        porDefecto: "Junto a cada audio")
            } header: {
                Text("Carpetas")
            }

            Section("Transcripción en vivo") {
                Toggle("Transcribir mientras grabo", isOn: $modelo.enVivo)
                Picker("Idioma", selection: Binding(
                    get: { configuracion.idiomaEnVivo ?? "" },
                    set: { modelo.cambiarIdioma($0.isEmpty ? nil : $0) })
                ) {
                    Text("Español de tu región (automático)").tag("")
                    ForEach(Self.idiomas, id: \.0) { idioma in
                        Text(idioma.1).tag(idioma.0)
                    }
                }
            }

            Section("Transcriptor Pro") {
                Toggle("Mejorar la transcripción al terminar", isOn: $modelo.transcribirAlTerminar)
                LabeledContent("Comando") {
                    Text(Transcripcion.buscarTranscriptor().map { Formato.rutaCorta($0) } ?? "No lo encontré")
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .frame(maxWidth: 340, alignment: .trailing)
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 620, height: 484)
    }

    private func carpeta(_ cual: CarpetaConfigurable, _ titulo: String, _ detalle: String,
                         ruta: URL?, propia: Bool, porDefecto: String = "") -> some View {
        LabeledContent {
            HStack(spacing: 8) {
                Text(ruta.map { Formato.rutaCorta($0) } ?? porDefecto)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: 230, alignment: .trailing)
                    .help(ruta?.path ?? porDefecto)
                if propia {
                    Button("Restablecer", systemImage: "arrow.uturn.backward") {
                        modelo.cambiarCarpeta(cual, a: nil)
                    }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .help("Volver a la carpeta por defecto")
                }
                Button("Elegir…") { modelo.elegirCarpeta(cual) }
                    .fixedSize()
            }
        } label: {
            Text(titulo)
            Text(detalle)
        }
    }
}

// MARK: - Barra de menú

/// El panel del ícono de la barra de menú: los controles rápidos, sin abrir la ventana.
struct PanelDeBarra: View {
    @EnvironmentObject private var modelo: Modelo
    @Environment(\.openWindow) private var abrirVentana

    var body: some View {
        VStack(spacing: 8) {
            if modelo.ocupado {
                HStack {
                    Image(systemName: modelo.pausado ? "pause.circle.fill" : "record.circle.fill")
                        .foregroundStyle(modelo.pausado ? Color.orange : Color.red)
                    Text(modelo.modoEnCurso == .nota ? "Nota de voz" : "Reunión")
                    Spacer()
                    Text(Formato.reloj(modelo.segundos)).monospacedDigit()
                }
                .font(.headline)
                .padding(.bottom, 2)

                boton(modelo.pausado ? "Reanudar" : "Pausar", modelo.pausado ? "play.fill" : "pause.fill") {
                    modelo.alternarPausa()
                }
                if modelo.modoEnCurso == .reunion {
                    boton(modelo.micSilenciado ? "Activar mi micrófono" : "Silenciar mi micrófono",
                          modelo.micSilenciado ? "mic.fill" : "mic.slash.fill") {
                        modelo.alternarMicrofono()
                    }
                }
                boton("Terminar y guardar", "stop.fill") {
                    Task { await modelo.terminar() }
                }
            } else {
                boton("Grabar reunión", "person.2.fill") {
                    Task { await modelo.iniciar(.reunion) }
                }
                boton("Grabar nota de voz", "mic.fill") {
                    Task { await modelo.iniciar(.nota) }
                }
            }

            Divider()
            HStack {
                Button("Abrir Grabador") {
                    abrirVentana(id: VentanaPrincipal.id)
                    NSApp.activate()
                }
                Spacer()
                SettingsLink {
                    Text("Ajustes…")
                }
                .simultaneousGesture(TapGesture().onEnded { NSApp.activate() })
                Button("Salir") { NSApp.terminate(nil) }
            }
            .buttonStyle(.borderless)
        }
        .padding(12)
        .frame(width: 270)
    }

    private func boton(_ titulo: String, _ icono: String, _ accion: @escaping () -> Void) -> some View {
        Button(action: accion) {
            Label(titulo, systemImage: icono)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .buttonStyle(.bordered)
        .controlSize(.large)
        .disabled(modelo.estado == .iniciando || modelo.estado == .cerrando)
    }
}
