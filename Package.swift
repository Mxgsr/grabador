// swift-tools-version:6.0
// Paquete de Grabador: graba micrófono y audio del sistema, 100 % local.
//
// - GrabadorNucleo: la captura, la escritura de pistas, el JSON, la mezcla y la transcripción en vivo.
//   No tiene interfaz; lo usan los dos programas de abajo.
// - grabador: el CLI de siempre (`swift run grabador`).
// - GrabadorApp: la app de barra de menú. Se empaqueta como Grabador.app con `scripts/crear-app.sh`.
import PackageDescription

let package = Package(
    name: "Grabador",
    // macOS 15 es el mínimo porque ScreenCaptureKit solo captura el micrófono desde esa versión.
    // La transcripción en vivo pide macOS 26; en versiones anteriores la app graba igual, sin ella.
    platforms: [.macOS(.v15)],
    products: [
        .executable(name: "grabador", targets: ["Grabador"]),
        .executable(name: "GrabadorApp", targets: ["GrabadorApp"]),
    ],
    dependencies: [
        // Única dependencia: lee los argumentos del CLI. Se descarga al compilar; el programa no usa red.
        .package(url: "https://github.com/apple/swift-argument-parser", from: "1.5.0"),
    ],
    targets: [
        .target(name: "GrabadorNucleo"),
        .executableTarget(
            name: "Grabador",
            dependencies: [
                "GrabadorNucleo",
                .product(name: "ArgumentParser", package: "swift-argument-parser"),
            ]
        ),
        .executableTarget(
            name: "GrabadorApp",
            dependencies: ["GrabadorNucleo"]
        ),
    ],
    // Modo Swift 5: evita los chequeos estrictos de concurrencia de Swift 6 mientras el prototipo madura
    swiftLanguageModes: [.v5]
)
