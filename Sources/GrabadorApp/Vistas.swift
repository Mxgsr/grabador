import AppKit
import GrabadorNucleo
import SwiftUI

/// El panel que se abre al hacer clic en el ícono de la barra de menú.
struct Panel: View {
    @EnvironmentObject private var modelo: Modelo
    @Environment(\.openWindow) private var abrirVentana

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            encabezado

            switch modelo.estado {
            case .listo, .iniciando:
                preparacion
            case .grabando, .cerrando:
                controles
                if modelo.enVivo {
                    vistaPreviaEnVivo
                }
            }

            mensajes

            Divider()
            HStack {
                Button("Abrir carpeta", systemImage: "folder") { modelo.abrirCarpeta() }
                Spacer()
                Button("Salir") { NSApp.terminate(nil) }
                    .keyboardShortcut("q")
            }
            .buttonStyle(.borderless)
            .font(.callout)
        }
        .padding(14)
        .frame(width: 360)
    }

    private var encabezado: some View {
        HStack {
            Text("Grabador").font(.headline)
            Spacer()
            switch modelo.estado {
            case .grabando:
                Label(modelo.pausado ? "En pausa" : "Grabando",
                      systemImage: modelo.pausado ? "pause.circle.fill" : "record.circle.fill")
                    .foregroundStyle(modelo.pausado ? Color.orange : Color.red)
                    .font(.callout.weight(.semibold))
            case .iniciando:
                Text("Iniciando…").foregroundStyle(.secondary).font(.callout)
            case .cerrando:
                Text("Cerrando archivos…").foregroundStyle(.secondary).font(.callout)
            case .listo:
                EmptyView()
            }
        }
    }

    // MARK: Antes de grabar

    private var preparacion: some View {
        VStack(alignment: .leading, spacing: 10) {
            TextField("Nombre de la grabación", text: $modelo.nombre)
                .textFieldStyle(.roundedBorder)
                .onSubmit { Task { await modelo.iniciar() } }

            Toggle("Transcripción en vivo", isOn: $modelo.enVivo)
            Toggle("Transcribir con Transcriptor Pro al terminar", isOn: $modelo.transcribirAlTerminar)

            Button {
                Task { await modelo.iniciar() }
            } label: {
                Label("Grabar", systemImage: "record.circle")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .tint(.red)
            .controlSize(.large)
            .disabled(modelo.estado != .listo)
        }
        .toggleStyle(.switch)
        .controlSize(.small)
    }

    // MARK: Grabando

    private var controles: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(Formato.reloj(modelo.segundos))
                .font(.system(size: 30, weight: .medium, design: .rounded))
                .monospacedDigit()
                .frame(maxWidth: .infinity)

            if modelo.mostrarRecordatorio {
                Label("¿Avisaste que estás grabando?", systemImage: "hand.raised.fill")
                    .font(.callout)
                    .foregroundStyle(.orange)
                    .frame(maxWidth: .infinity)
            }

            HStack(spacing: 8) {
                Button {
                    modelo.alternarPausa()
                } label: {
                    Label(modelo.pausado ? "Reanudar" : "Pausar",
                          systemImage: modelo.pausado ? "play.fill" : "pause.fill")
                        .frame(maxWidth: .infinity)
                }

                Button {
                    modelo.alternarMicrofono()
                } label: {
                    Label(modelo.micSilenciado ? "Activar mic" : "Silenciar mic",
                          systemImage: modelo.micSilenciado ? "mic.fill" : "mic.slash.fill")
                        .frame(maxWidth: .infinity)
                }
                .help("Silencia tu micrófono solo en la grabación; en la reunión te siguen escuchando.")

                Button {
                    Task { await modelo.terminar() }
                } label: {
                    Label("Terminar", systemImage: "stop.fill")
                        .frame(maxWidth: .infinity)
                }
                .tint(.red)
            }
            .buttonStyle(.bordered)
            .controlSize(.large)
            .disabled(modelo.estado != .grabando)

            if modelo.micSilenciado {
                Text("Tu micrófono no se está grabando. En la reunión te siguen escuchando.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var vistaPreviaEnVivo: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(modelo.estadoEnVivo ?? "Transcripción en vivo")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                Spacer()
                Button("Ver todo", systemImage: "arrow.up.left.and.arrow.down.right") {
                    abrirVentana(id: VentanaTranscripcion.id)
                    NSApp.activate()
                }
                .buttonStyle(.borderless)
                .font(.caption)
            }
            ListaTranscripcion(fragmentos: Array(modelo.fragmentos.suffix(12)), compacta: true)
                .frame(height: 170)
                .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 8))
        }
    }

    // MARK: Avisos

    @ViewBuilder
    private var mensajes: some View {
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
}

/// Ventana grande con toda la transcripción en vivo de la grabación actual (o la última).
struct VentanaTranscripcion: View {
    static let id = "transcripcion"
    @EnvironmentObject private var modelo: Modelo

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(modelo.estadoEnVivo ?? "Transcripción en vivo")
                    .foregroundStyle(.secondary)
                Spacer()
                if modelo.grabando {
                    Text(Formato.reloj(modelo.segundos)).monospacedDigit()
                }
            }
            .font(.callout)
            .padding(10)
            Divider()
            ListaTranscripcion(fragmentos: modelo.fragmentos, compacta: false)
        }
        .frame(minWidth: 360, minHeight: 300)
    }
}

/// Las frases, cada una con su hora y quién habla. Las provisorias van en gris hasta que se cierran.
struct ListaTranscripcion: View {
    let fragmentos: [FragmentoEnVivo]
    let compacta: Bool

    var body: some View {
        ScrollViewReader { desplazador in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: compacta ? 4 : 8) {
                    if fragmentos.isEmpty {
                        Text("Aquí aparecerá lo que se diga.")
                            .foregroundStyle(.tertiary)
                            .padding(.top, 4)
                    }
                    ForEach(fragmentos) { fragmento in
                        Linea(fragmento: fragmento, compacta: compacta)
                            .id(fragmento.id)
                    }
                }
                .padding(compacta ? 8 : 14)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            // Sigue a la última frase a medida que llegan
            .onChange(of: fragmentos.last) { _, ultimo in
                if let ultimo {
                    desplazador.scrollTo(ultimo.id, anchor: .bottom)
                }
            }
        }
    }
}

private struct Linea: View {
    let fragmento: FragmentoEnVivo
    let compacta: Bool

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            if !compacta {
                Text(Formato.reloj(fragmento.inicioS))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.tertiary)
            }
            Text(fragmento.etiqueta)
                .font((compacta ? Font.caption : Font.callout).weight(.semibold))
                .foregroundStyle(fragmento.rol == "yo" ? Color.blue : Color.green)
            Text(fragmento.texto)
                .font(compacta ? .caption : .body)
                .foregroundStyle(fragmento.esFinal ? .primary : .secondary)
                .italic(!fragmento.esFinal)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
