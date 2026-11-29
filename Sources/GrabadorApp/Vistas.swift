import AppKit
import GrabadorNucleo
import SwiftUI

// MARK: - Ventana principal

/// La ventana de la app: a la izquierda los controles, a la derecha el texto
/// (la transcripción en vivo, la última grabación o la lista de grabaciones anteriores).
struct VentanaPrincipal: View {
    static let id = "principal"
    @EnvironmentObject private var modelo: Modelo

    var body: some View {
        HStack(spacing: 0) {
            Group {
                if modelo.ocupado {
                    ControlesDeGrabacion()
                } else {
                    Preparacion()
                }
            }
            .padding(20)
            .frame(width: 300)
            .frame(maxHeight: .infinity, alignment: .top)

            Divider()

            Group {
                if modelo.ocupado {
                    TextoEnVivo()
                } else if modelo.ultima != nil {
                    UltimaGrabacion()
                } else {
                    Recientes()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(nsColor: .textBackgroundColor))
        }
        .frame(minWidth: 680, minHeight: 440)
    }
}

// MARK: - Antes de grabar

struct Preparacion: View {
    @EnvironmentObject private var modelo: Modelo

    private var esNota: Bool { modelo.modo == .nota }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Picker("Qué grabar", selection: $modelo.modo) {
                Text("Reunión").tag(Grabacion.Modo.reunion)
                Text("Nota de voz").tag(Grabacion.Modo.nota)
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            Text(esNota
                 ? "Graba solo tu micrófono y deja lo que digas como una nota de texto."
                 : "Graba tu micrófono y lo que suena en el Mac, en pistas separadas.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            VStack(alignment: .leading, spacing: 4) {
                Text("Nombre").font(.caption).foregroundStyle(.secondary)
                TextField("Nombre", text: esNota ? $modelo.nombreNota : $modelo.nombreReunion)
                    .textFieldStyle(.roundedBorder)
            }

            VStack(alignment: .leading, spacing: 8) {
                Toggle("Transcribir mientras grabo", isOn: $modelo.enVivo)
                Toggle("Mejorar con Transcriptor Pro al terminar", isOn: $modelo.transcribirAlTerminar)
            }
            .toggleStyle(.checkbox)

            Button {
                Task { await modelo.iniciar() }
            } label: {
                Label(esNota ? "Grabar nota" : "Grabar reunión", systemImage: "record.circle")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .tint(.red)
            .controlSize(.large)
            .keyboardShortcut(.defaultAction)
            .disabled(modelo.estado != .listo)

            Mensajes()
            Spacer(minLength: 0)
        }
    }
}

// MARK: - Mientras se graba

struct ControlesDeGrabacion: View {
    @EnvironmentObject private var modelo: Modelo
    @State private var confirmarDescarte = false

    private var esNota: Bool { modelo.modoEnCurso == .nota }

    var body: some View {
        VStack(spacing: 14) {
            Label(titulo, systemImage: modelo.pausado ? "pause.circle.fill" : "record.circle.fill")
                .font(.headline)
                .foregroundStyle(modelo.pausado ? Color.orange : Color.red)

            Text(Formato.reloj(modelo.segundos))
                .font(.system(size: 44, weight: .medium, design: .rounded))
                .monospacedDigit()

            if modelo.mostrarRecordatorio {
                Label("¿Avisaste que estás grabando?", systemImage: "hand.raised.fill")
                    .font(.callout)
                    .foregroundStyle(.orange)
            }

            VStack(spacing: 8) {
                Button {
                    modelo.alternarPausa()
                } label: {
                    Label(modelo.pausado ? "Reanudar" : "Pausar",
                          systemImage: modelo.pausado ? "play.fill" : "pause.fill")
                        .frame(maxWidth: .infinity)
                }

                if !esNota {
                    Button {
                        modelo.alternarMicrofono()
                    } label: {
                        Label(modelo.micSilenciado ? "Activar mi micrófono" : "Silenciar mi micrófono",
                              systemImage: modelo.micSilenciado ? "mic.fill" : "mic.slash.fill")
                            .frame(maxWidth: .infinity)
                    }
                    .help("Silencia tu micrófono solo en la grabación; en la reunión te siguen escuchando.")
                }

                Button {
                    Task { await modelo.terminar() }
                } label: {
                    Label("Terminar y guardar", systemImage: "stop.fill")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)

                Button(role: .destructive) {
                    confirmarDescarte = true
                } label: {
                    Label("Descartar", systemImage: "trash")
                        .frame(maxWidth: .infinity)
                }
            }
            .buttonStyle(.bordered)
            .controlSize(.large)
            .disabled(modelo.estado != .grabando)

            if modelo.micSilenciado {
                Text("Tu micrófono no se está grabando. En la reunión te siguen escuchando.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }

            Mensajes()
            Spacer(minLength: 0)
        }
        .confirmationDialog("¿Descartar esta grabación?", isPresented: $confirmarDescarte) {
            Button("Descartar", role: .destructive) {
                Task { await modelo.descartar() }
            }
            Button("Seguir grabando", role: .cancel) {}
        } message: {
            Text("Se detiene y sus archivos van a la Papelera.")
        }
    }

    private var titulo: String {
        switch modelo.estado {
        case .iniciando: return "Iniciando…"
        case .cerrando: return "Guardando…"
        default:
            if modelo.pausado { return "En pausa" }
            return esNota ? "Grabando nota" : "Grabando reunión"
        }
    }
}

/// La transcripción mientras se graba: una conversación en una reunión, texto corrido en una nota.
struct TextoEnVivo: View {
    @EnvironmentObject private var modelo: Modelo

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(encabezado)
                .font(.callout)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 18)
                .padding(.vertical, 10)
            Divider()
            ScrollView {
                Group {
                    if modelo.fragmentos.isEmpty {
                        Text(modelo.enVivo ? "Aquí aparecerá lo que se diga." : "")
                            .foregroundStyle(.tertiary)
                    } else if modelo.modoEnCurso == .nota {
                        textoCorrido
                    } else {
                        Conversacion(fragmentos: modelo.fragmentos)
                    }
                }
                .padding(18)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .defaultScrollAnchor(.bottom)  // sigue a lo último que se dijo
        }
    }

    private var encabezado: String {
        if !modelo.enVivo { return "Transcripción en vivo desactivada. El audio se está grabando igual." }
        return modelo.estadoEnVivo ?? "Transcripción en vivo"
    }

    /// Lo ya cerrado en negro y la frase en curso en gris.
    private var textoCorrido: some View {
        let cerrado = TranscripcionEnVivo.textoCorrido(modelo.finales)
        let enCurso = modelo.provisorios.values.map(\.texto).joined(separator: " ")
        let separador = cerrado.isEmpty || enCurso.isEmpty ? "" : " "
        return Text("\(Text(cerrado))\(separador)\(Text(enCurso).foregroundStyle(.secondary))")
            .font(.title3)
            .lineSpacing(5)
            .textSelection(.enabled)
    }
}

/// Las frases de una reunión, cada una con su hora y quién habla. Las provisorias van en gris.
struct Conversacion: View {
    let fragmentos: [FragmentoEnVivo]

    var body: some View {
        LazyVStack(alignment: .leading, spacing: 10) {
            ForEach(fragmentos) { fragmento in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(Formato.reloj(fragmento.inicioS))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.tertiary)
                    Text(fragmento.etiqueta)
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(fragmento.rol == "yo" ? Color.blue : Color.green)
                        .frame(width: 42, alignment: .leading)
                    Text(fragmento.texto)
                        .foregroundStyle(fragmento.esFinal ? .primary : .secondary)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }
}

// MARK: - Después de grabar

/// La grabación que se acaba de terminar: su texto y qué hacer con él.
struct UltimaGrabacion: View {
    @EnvironmentObject private var modelo: Modelo

    var body: some View {
        if let ultima = modelo.ultima {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 8) {
                    Image(systemName: ultima.modo == .nota ? "text.bubble" : "person.2")
                        .foregroundStyle(.secondary)
                    Text(ultima.nombre).font(.headline)
                    Text(Formato.duracion(ultima.duracion)).foregroundStyle(.secondary)
                    Spacer()
                    Button("Cerrar", systemImage: "xmark") { modelo.ultima = nil }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.borderless)
                        .help("Volver a la lista de grabaciones")
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 10)
                Divider()

                ScrollView {
                    Group {
                        if ultima.texto.isEmpty {
                            Text("Esta grabación no tiene texto. El audio quedó guardado.")
                                .foregroundStyle(.secondary)
                        } else {
                            Text(ultima.texto)
                                .font(ultima.modo == .nota ? .title3 : .body)
                                .lineSpacing(5)
                                .textSelection(.enabled)
                        }
                    }
                    .padding(18)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }

                Divider()
                HStack {
                    Button("Copiar texto", systemImage: "doc.on.doc") { modelo.copiarTexto() }
                        .disabled(ultima.texto.isEmpty)
                    if let nota = ultima.nota {
                        Button("Abrir nota", systemImage: "note.text") { modelo.abrir(nota) }
                    }
                    Spacer()
                    Button("Mostrar en Finder", systemImage: "folder") { modelo.mostrarEnFinder(ultima.carpeta) }
                }
                .padding(12)
            }
        }
    }
}

/// Las grabaciones anteriores, de la más nueva a la más antigua.
struct Recientes: View {
    @EnvironmentObject private var modelo: Modelo

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Grabaciones").font(.headline)
                Spacer()
                Button("Abrir carpeta", systemImage: "folder") { modelo.abrirCarpetaDeAudios() }
                    .buttonStyle(.borderless)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 10)
            Divider()

            if modelo.recientes.isEmpty {
                Text("Todavía no hay grabaciones.")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(modelo.recientes) { reciente in
                    HStack(spacing: 10) {
                        Image(systemName: reciente.esNota ? "text.bubble" : "person.2")
                            .foregroundStyle(.secondary)
                            .frame(width: 22)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(reciente.nombre)
                            Text("\(Formato.fecha(reciente.fecha)) · \(Formato.duracion(reciente.duracion))")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        if let nota = reciente.nota {
                            Button("Abrir nota", systemImage: "note.text") { modelo.abrir(nota) }
                                .labelStyle(.iconOnly)
                                .help("Abrir la nota")
                        }
                        Button("Mostrar en Finder", systemImage: "folder") { modelo.mostrarEnFinder(reciente.carpeta) }
                            .labelStyle(.iconOnly)
                            .help("Mostrar los audios en Finder")
                    }
                    .buttonStyle(.borderless)
                    .padding(.vertical, 2)
                }
                .listStyle(.inset)
            }
        }
        .onAppear { modelo.cargarRecientes() }
    }
}

/// Avisos (permisos, errores, "Nota guardada") y lo que se está haciendo en segundo plano.
struct Mensajes: View {
    @EnvironmentObject private var modelo: Modelo

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let trabajo = modelo.trabajoDeFondo {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text(trabajo).font(.callout)
                }
            }
            if let aviso = modelo.aviso {
                Text(aviso)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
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
                boton("Grabar reunión", "person.2") {
                    Task { await modelo.iniciar(.reunion) }
                }
                boton("Grabar nota de voz", "text.bubble") {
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
                Button("Salir") { NSApp.terminate(nil) }
            }
            .buttonStyle(.borderless)
        }
        .padding(12)
        .frame(width: 250)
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
