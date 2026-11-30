import AVFoundation
import AudioToolbox
import CoreAudio
import CoreMedia
import Foundation

/// Captura solo audio, sin ScreenCaptureKit: el micrófono con AVAudioEngine y el audio del sistema
/// con un "tap" de Core Audio (macOS 14.4 o superior). Es la que usa la app.
///
/// A diferencia de `CapturaPantalla`, macOS no la trata como pantalla compartida: pide el permiso
/// de **Micrófono** y el de **Grabación de audio del sistema** (solo audio), y nada más.
/// Para una nota de voz no hay pista del sistema, y entonces solo se pide el micrófono.
final class CapturaAudio: FuenteDeAudio, @unchecked Sendable {
    private let pistaSistema: EscritorPista?
    private let pistaMic: EscritorPista?
    private let alPerderCaptura: () -> Void
    private var microfono: EntradaMicrofono?
    private var sistema: TapSistema?

    init(pistaSistema: EscritorPista?, pistaMic: EscritorPista?, alPerderCaptura: @escaping () -> Void) {
        self.pistaSistema = pistaSistema
        self.pistaMic = pistaMic
        self.alPerderCaptura = alPerderCaptura
    }

    func iniciar() async throws {
        // El permiso de micrófono se pide primero: la primera vez muestra el aviso de macOS
        var conMicrofono = false
        if pistaMic != nil {
            conMicrofono = await AVCaptureDevice.requestAccess(for: .audio)
            if !conMicrofono && pistaSistema == nil {
                throw ErrorGrabador("""
                Falta el permiso de micrófono. Actívalo para Grabador en Ajustes del Sistema → \
                Privacidad y seguridad → Micrófono.
                """)
            }
            if !conMicrofono {
                Bitacora.anotar("⚠️  Sin permiso de micrófono: solo se graba el audio del sistema.")
            }
        }

        // El audio del sistema va antes que el micrófono: crear su dispositivo de captura puede
        // hacer que macOS reorganice el audio, y así el micrófono parte con todo ya asentado
        if let pistaSistema {
            let tap = TapSistema(pista: pistaSistema, alPerder: alPerderCaptura)
            try tap.iniciar()
            sistema = tap
        }

        if let pistaMic, conMicrofono {
            // Si se pierde el micrófono pero queda el audio del sistema, se sigue grabando
            let soloMic = pistaSistema == nil
            let entrada = EntradaMicrofono(pista: pistaMic, alPerder: { [alPerderCaptura] in
                if soloMic { alPerderCaptura() }
            })
            do {
                try entrada.iniciar()
                microfono = entrada
            } catch {
                guard !soloMic else { throw error }
                Bitacora.anotar("⚠️  \(error) Solo se graba el audio del sistema.")
            }
        }
    }

    func detener() async {
        microfono?.detener()
        sistema?.detener()
    }
}

// MARK: - Micrófono

/// El micrófono predeterminado, con AVAudioEngine. Si cambia el dispositivo (por ejemplo, al
/// conectar unos AirPods), el motor se detiene solo y avisa: se arma uno nuevo con el micrófono
/// que haya quedado. El rato sin audio lo rellena `EscritorPista` con silencio.
private final class EntradaMicrofono: @unchecked Sendable {
    private let pista: EscritorPista
    private let alPerder: () -> Void
    /// Arrancar, parar y reconectar ocurren en esta cola, de a uno
    private let cola = DispatchQueue(label: "grabador.microfono")
    private var motor: AVAudioEngine?
    private var observador: NSObjectProtocol?
    private var detenido = false

    private static let intentosDeReconexion = 5

    init(pista: EscritorPista, alPerder: @escaping () -> Void) {
        self.pista = pista
        self.alPerder = alPerder
    }

    func iniciar() throws {
        try cola.sync { try arrancar() }
    }

    func detener() {
        cola.sync {
            detenido = true
            parar()
        }
    }

    private func arrancar() throws {
        let nuevo = AVAudioEngine()
        let entrada = nuevo.inputNode
        let formato = entrada.outputFormat(forBus: 0)
        // Sin micrófono disponible el formato viene vacío, e instalar el tap así tumba el programa
        guard formato.sampleRate > 0, formato.channelCount > 0 else {
            throw ErrorGrabador("No encontré ningún micrófono.")
        }
        entrada.installTap(onBus: 0, bufferSize: 4096, format: formato) { [pista] buffer, cuando in
            // El motor reutiliza el buffer al volver de aquí: se copia antes de pasarlo a la cola de la pista
            guard let copia = buffer.copia() else { return }
            let instante = cuando.isHostTimeValid
                ? CMClockMakeHostTimeFromSystemUnits(cuando.hostTime)
                : ControlGrabacion.ahora()
            pista.cola.async { pista.agregar(copia, en: instante) }
        }
        nuevo.prepare()
        do {
            try nuevo.start()
        } catch {
            entrada.removeTap(onBus: 0)
            throw ErrorGrabador("No pude abrir el micrófono: \(error.localizedDescription)")
        }
        observador = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: nuevo, queue: nil
        ) { [weak self] _ in
            self?.cola.async { self?.reconectar() }
        }
        motor = nuevo
    }

    private func parar() {
        if let observador {
            NotificationCenter.default.removeObserver(observador)
        }
        observador = nil
        motor?.inputNode.removeTap(onBus: 0)
        motor?.stop()
        motor = nil
    }

    /// Se llama en `cola` cuando macOS cambia de micrófono.
    private func reconectar() {
        guard !detenido else { return }
        Bitacora.anotar("  🎧 Cambió el micrófono. Reconecto…")
        parar()
        for intento in 1...Self.intentosDeReconexion {
            Thread.sleep(forTimeInterval: 0.5)  // macOS tarda un momento en dejar listo el dispositivo nuevo
            guard !detenido else { return }
            do {
                try arrancar()
                Bitacora.anotar("  🔄 Micrófono recuperado (intento \(intento)). Sigo grabando.")
                return
            } catch {
                Bitacora.anotar("  … intento \(intento) de \(Self.intentosDeReconexion) falló: \(error)")
            }
        }
        Bitacora.anotar("⚠️  Perdí el micrófono y no pude recuperarlo.")
        alPerder()
    }
}

// MARK: - Audio del sistema

/// Todo lo que suena en el Mac, con un tap de Core Audio. El tap se monta sobre un dispositivo
/// "agregado" privado (no aparece en Ajustes de Sonido) que usa el reloj de la salida actual.
/// No cambia lo que se escucha: solo copia el audio.
///
/// Si cambia la salida predeterminada (audífonos que se conectan o desconectan), el tap se arma
/// de nuevo sobre la salida nueva. El rato sin audio lo rellena `EscritorPista` con silencio.
private final class TapSistema: @unchecked Sendable {
    private let pista: EscritorPista
    private let alPerder: () -> Void
    private let cola = DispatchQueue(label: "grabador.tap")
    private var tap = AudioObjectID(kAudioObjectUnknown)
    private var agregado = AudioObjectID(kAudioObjectUnknown)
    private var proceso: AudioDeviceIOProcID?
    private var escucha: AudioObjectPropertyListenerBlock?
    private var detenido = false

    private static let intentosDeReconexion = 5
    private static var salidaPredeterminada = AudioObjectPropertyAddress(
        mSelector: kAudioHardwarePropertyDefaultOutputDevice,
        mScope: kAudioObjectPropertyScopeGlobal,
        mElement: kAudioObjectPropertyElementMain)

    init(pista: EscritorPista, alPerder: @escaping () -> Void) {
        self.pista = pista
        self.alPerder = alPerder
    }

    func iniciar() throws {
        try cola.sync {
            try arrancar()
            let bloque: AudioObjectPropertyListenerBlock = { [weak self] _, _ in self?.reconectar() }
            AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject),
                                                &Self.salidaPredeterminada, cola, bloque)
            escucha = bloque
        }
    }

    func detener() {
        cola.sync {
            detenido = true
            if let escucha {
                AudioObjectRemovePropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject),
                                                       &Self.salidaPredeterminada, cola, escucha)
            }
            escucha = nil
            parar()
        }
    }

    private func arrancar() throws {
        // Un tap de todo el sistema, en estéreo, sin excluir ninguna app (Grabador no emite sonido)
        let descripcion = CATapDescription(stereoGlobalTapButExcludeProcesses: [])
        descripcion.uuid = UUID()
        descripcion.name = "Grabador"
        descripcion.isPrivate = true
        descripcion.muteBehavior = .unmuted  // se sigue escuchando todo igual

        var nuevoTap = AudioObjectID(kAudioObjectUnknown)
        try Self.comprobar(AudioHardwareCreateProcessTap(descripcion, &nuevoTap), "crear el tap de audio del sistema")
        tap = nuevoTap

        do {
            var descripcionFormato = try Self.leer(AudioStreamBasicDescription(), de: nuevoTap, kAudioTapPropertyFormat)
            guard let formato = AVAudioFormat(streamDescription: &descripcionFormato) else {
                throw ErrorGrabador("El audio del sistema llegó en un formato desconocido.")
            }

            let salida = try Self.leer(AudioObjectID(kAudioObjectUnknown), de: AudioObjectID(kAudioObjectSystemObject),
                                       kAudioHardwarePropertyDefaultOutputDevice)
            let uidSalida = try Self.leerTexto(de: salida, kAudioDevicePropertyDeviceUID)
            let configuracion: [String: Any] = [
                kAudioAggregateDeviceNameKey: "Grabador (audio del sistema)",
                kAudioAggregateDeviceUIDKey: UUID().uuidString,
                kAudioAggregateDeviceMainSubDeviceKey: uidSalida,
                kAudioAggregateDeviceIsPrivateKey: true,
                kAudioAggregateDeviceIsStackedKey: false,
                kAudioAggregateDeviceTapAutoStartKey: true,
                kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: uidSalida]],
                kAudioAggregateDeviceTapListKey: [[
                    kAudioSubTapDriftCompensationKey: true,
                    kAudioSubTapUIDKey: descripcion.uuid.uuidString,
                ]],
            ]
            var nuevoAgregado = AudioObjectID(kAudioObjectUnknown)
            try Self.comprobar(AudioHardwareCreateAggregateDevice(configuracion as CFDictionary, &nuevoAgregado),
                               "crear el dispositivo de captura")
            agregado = nuevoAgregado

            // Core Audio entrega el audio en la cola de la pista, la misma en la que se escribe
            var nuevoProceso: AudioDeviceIOProcID?
            try Self.comprobar(
                AudioDeviceCreateIOProcIDWithBlock(&nuevoProceso, nuevoAgregado, pista.cola) { [pista] _, entrada, tiempoEntrada, _, _ in
                    // La memoria de `entrada` solo vale durante esta llamada: se copia
                    guard let envoltorio = AVAudioPCMBuffer(pcmFormat: formato, bufferListNoCopy: entrada, deallocator: nil),
                          let copia = envoltorio.copia() else { return }
                    let marca = tiempoEntrada.pointee
                    let instante = marca.mFlags.contains(.hostTimeValid)
                        ? CMClockMakeHostTimeFromSystemUnits(marca.mHostTime)
                        : ControlGrabacion.ahora()
                    pista.agregar(copia, en: instante)
                },
                "preparar la lectura del audio del sistema")
            proceso = nuevoProceso
            try Self.comprobar(AudioDeviceStart(nuevoAgregado, nuevoProceso), "iniciar la captura del audio del sistema")
        } catch {
            parar()
            throw error
        }
    }

    private func parar() {
        if agregado != kAudioObjectUnknown {
            if let proceso {
                AudioDeviceStop(agregado, proceso)
                AudioDeviceDestroyIOProcID(agregado, proceso)
            }
            AudioHardwareDestroyAggregateDevice(agregado)
        }
        if tap != kAudioObjectUnknown {
            AudioHardwareDestroyProcessTap(tap)
        }
        proceso = nil
        agregado = AudioObjectID(kAudioObjectUnknown)
        tap = AudioObjectID(kAudioObjectUnknown)
    }

    /// Se llama en `cola` cuando cambia la salida predeterminada.
    private func reconectar() {
        guard !detenido else { return }
        Bitacora.anotar("  🎧 Cambió la salida de audio. Reconecto la captura del sistema…")
        parar()
        for intento in 1...Self.intentosDeReconexion {
            Thread.sleep(forTimeInterval: 0.5)
            guard !detenido else { return }
            do {
                try arrancar()
                Bitacora.anotar("  🔄 Audio del sistema recuperado (intento \(intento)). Sigo grabando.")
                return
            } catch {
                Bitacora.anotar("  … intento \(intento) de \(Self.intentosDeReconexion) falló: \(error)")
            }
        }
        Bitacora.anotar("⚠️  No pude recuperar el audio del sistema. Cierro y guardo lo grabado.")
        alPerder()
    }

    // MARK: Auxiliares de Core Audio

    private static func comprobar(_ estado: OSStatus, _ accion: String) throws {
        guard estado == noErr else {
            throw ErrorGrabador("No pude \(accion) (error \(estado) de Core Audio).")
        }
    }

    /// Lee una propiedad de tamaño fijo. `vacio` solo sirve para indicar el tipo y reservar el espacio.
    private static func leer<Valor>(_ vacio: Valor, de objeto: AudioObjectID,
                                    _ selector: AudioObjectPropertySelector) throws -> Valor {
        var direccion = AudioObjectPropertyAddress(mSelector: selector,
                                                   mScope: kAudioObjectPropertyScopeGlobal,
                                                   mElement: kAudioObjectPropertyElementMain)
        var valor = vacio
        var tamano = UInt32(MemoryLayout<Valor>.size)
        let estado = withUnsafeMutablePointer(to: &valor) {
            AudioObjectGetPropertyData(objeto, &direccion, 0, nil, &tamano, $0)
        }
        try comprobar(estado, "leer un dato del dispositivo de audio")
        return valor
    }

    private static func leerTexto(de objeto: AudioObjectID, _ selector: AudioObjectPropertySelector) throws -> String {
        guard let texto = try leer(nil as Unmanaged<CFString>?, de: objeto, selector) else {
            throw ErrorGrabador("El dispositivo de audio no tiene identificador.")
        }
        return texto.takeRetainedValue() as String
    }
}

// MARK: - Copia de buffers

extension AVAudioPCMBuffer {
    /// Una copia con memoria propia, para usarla después de que el sistema reutilice el original.
    func copia() -> AVAudioPCMBuffer? {
        guard let nuevo = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frameLength) else { return nil }
        nuevo.frameLength = frameLength
        let origen = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: audioBufferList))
        let destino = UnsafeMutableAudioBufferListPointer(nuevo.mutableAudioBufferList)
        for (parteOrigen, parteDestino) in zip(origen, destino) {
            guard let datosOrigen = parteOrigen.mData, let datosDestino = parteDestino.mData else { continue }
            memcpy(datosDestino, datosOrigen, Int(min(parteOrigen.mDataByteSize, parteDestino.mDataByteSize)))
        }
        return nuevo
    }
}
