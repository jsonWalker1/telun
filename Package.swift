// swift-tools-version: 5.10
import Foundation
import PackageDescription

// DOMAIN SOURCE TREE (see ARCHITECTURE.md). SwiftPM only accepts target paths inside the package
// root, so the package lives at the repository root while macos/ stays the app shell (resources,
// build and release scripts). Sources are the legacy macos/Sources/BridgeyMac plus
// features/<feature>/macos for every feature listed below, plus the platform/macos adapter
// directories listed below; tests are macos/Tests/BridgeyMacTests
// plus features/<feature>/tests/macos. Everything else in the repository (docs, android/, *.md
// next to the sources, ...) is excluded so the build stays warning-free.
//
// The list is explicit on purpose: SwiftPM caches this manifest and re-evaluates it only when this
// file changes, so directories discovered at evaluation time would go unnoticed after a move.

/// Feature domains that have moved into features/<name>/ (keep in sync with android/app/build.gradle.kts).
/// A new features/<name>/tests directory is seen only after the manifest is evaluated again (edit this file).
let features = ["calls", "clipboard", "files", "find", "handoff", "kvm", "media", "notifications", "phone-apps", "photos", "ping", "quick-actions", "screen-share", "telemetry"]

/// Platform adapter directories that have moved into platform/macos/.
let platformSources = ["platform/macos/transport", "platform/macos/ble"]

/// Non-feature domain directories (keep in sync with android/app/build.gradle.kts).
let domainSources = [
    "diagnostics/macos", "app/macos", "ui/macos",
    "core/identity/macos", "core/trust/macos", "core/presence/macos",
    "core/connection/macos", "core/messaging/macos", "core/authorization/macos",
]
let domainTestSources = ["diagnostics/tests/macos"]

let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().path
let fileManager = FileManager.default

func children(_ relative: String) -> [String] {
    let path = relative.isEmpty ? root : "\(root)/\(relative)"
    return ((try? fileManager.contentsOfDirectory(atPath: path)) ?? []).sorted()
        .map { relative.isEmpty ? $0 : "\(relative)/\($0)" }
}

func isDirectory(_ relative: String) -> Bool {
    var directory: ObjCBool = false
    return fileManager.fileExists(atPath: "\(root)/\(relative)", isDirectory: &directory) && directory.boolValue
}

func featureDirectories(_ subdirectory: String) -> [String] {
    features.map { "features/\($0)/\(subdirectory)" }.filter(isDirectory)
}

/// Every path under `relative` that is not a Swift file inside one of `sources`.
func everythingExcept(_ sources: [String], under relative: String = "") -> [String] {
    children(relative).flatMap { entry -> [String] in
        if sources.contains(where: { entry == $0 || entry.hasPrefix($0 + "/") }) {
            if isDirectory(entry) { return everythingExcept(sources, under: entry) }
            return entry.hasSuffix(".swift") ? [] : [entry]
        }
        if sources.contains(where: { $0.hasPrefix(entry + "/") }) {
            return everythingExcept(sources, under: entry)
        }
        return [entry]
    }
}

let appSources = ["macos/Sources/BridgeyMac"] + featureDirectories("macos") + platformSources + domainSources
let testSources = ["macos/Tests/BridgeyMacTests"] + featureDirectories("tests/macos") + domainTestSources

let package = Package(
    name: "Bridgey",
    platforms: [.macOS("15.0")],   // D-M1 (2026-12-13): macOS 15+, the TLS transport minimum (D-B1); V1 is removed, so there is no fallback below it
    products: [.executable(name: "BridgeyMac", targets: ["BridgeyMac"])],
    targets: [
        .executableTarget(
            name: "BridgeyMac",
            dependencies: ["TelunTlsAuth", "TelunTlsTransport"],   // C2.1 adapters (TlsAdapters.swift); TLS step 3: the control connection (TlsControlTransport.swift)
            path: ".",
            exclude: everythingExcept(appSources),
            sources: appSources
        ),
        // TLS authentication core (docs/architecture/security/tls13/interfaces.md): a separate target so that the public
        // surface is the only way in. Only the TLS adapters of the app (TlsAdapters.swift) depend on it; core/ is excluded from the app targets by everythingExcept.
        .target(name: "TelunTlsAuth", path: "core/connection/tls-auth/macos/Sources/TelunTlsAuth"),
        // TLS adapters and throw-away leaf identities (interfaces.md section 15): a separate target outside the app's platformSources. The app
        // uses it for the TLS control connection (TLS step 3, behind a developer switch until V1 is removed).
        .target(name: "TelunTlsTransport", dependencies: ["TelunTlsAuth"], path: "platform/macos/tls-transport/Sources/TelunTlsTransport"),
        .testTarget(
            name: "TelunTlsTransportTests",
            dependencies: ["TelunTlsTransport", "TelunTlsAuth"],
            path: "platform/macos/tls-transport/Tests/TelunTlsTransportTests"
        ),
        .testTarget(
            name: "TelunTlsAuthTests",
            dependencies: ["TelunTlsAuth"],
            path: "core/connection/tls-auth/macos/Tests/TelunTlsAuthTests"
        ),
        .testTarget(
            name: "BridgeyMacTests",
            dependencies: ["BridgeyMac", "TelunTlsAuth"],
            path: ".",
            exclude: everythingExcept(testSources),
            sources: testSources
        ),
    ],
    swiftLanguageVersions: [.v5]
)
