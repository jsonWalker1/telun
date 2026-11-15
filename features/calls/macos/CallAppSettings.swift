import Foundation
import SwiftUI

// CALLS MVP A: per-app switch "Show calls from this app" on this Mac. A VoIP app with its own Mac app
// (WhatsApp for Mac rings too) would otherwise ring twice. Only the call card is affected: the app's
// other notifications (messages, its missed-call notification) are forwarded as before. Local to this
// Mac; nothing changes on the phone or on the wire.

/// Whether a forwarded call from [androidPackage] gets a call card on this Mac. Default: shown.
func shouldShowRemoteCall(androidPackage: String, hiddenPackages: Set<String>) -> Bool {
    !hiddenPackages.contains(androidPackage)
}

/// Android VoIP apps that commonly have their own Mac app; listed in Settings → Calls as soon as any
/// notification of theirs was seen, so the switch is there before their first call.
let knownVoipCallPackages: Set<String> = [
    "com.whatsapp", "com.whatsapp.w4b", "org.thoughtcrime.securesms", "org.telegram.messenger",
    "com.viber.voip", "com.facebook.orca", "com.microsoft.teams", "com.skype.raider",
]

/// The apps Settings → Calls lists: every app a call came from, plus known VoIP apps seen in any
/// forwarded notification. package -> display name.
func callSettingsApps(seenCallApps: [String: String], seenNotificationApps: [String: String]) -> [String: String] {
    seenNotificationApps.filter { knownVoipCallPackages.contains($0.key) }.merging(seenCallApps) { _, call in call }
}

@MainActor
final class CallAppSettings: ObservableObject {
    private struct Stored: Codable {
        /// Android apps a call has come from: package -> display name.
        var seenApps: [String: String] = [:]
        var hiddenPackages: Set<String> = []
    }

    static let storageKey = "callApps.v1"
    static let maxSeenApps = 64

    @Published private(set) var seenApps: [String: String]
    @Published private(set) var hiddenPackages: Set<String>
    private let store: UserDefaults

    init(store: UserDefaults = .standard) {
        self.store = store
        let stored = store.data(forKey: Self.storageKey).flatMap { try? JSONDecoder().decode(Stored.self, from: $0) } ?? Stored()
        seenApps = stored.seenApps
        hiddenPackages = stored.hiddenPackages
    }

    func shows(_ androidPackage: String) -> Bool {
        shouldShowRemoteCall(androidPackage: androidPackage, hiddenPackages: hiddenPackages)
    }

    /// A call arrived from this app: list it in Settings (also while it is hidden).
    func observe(androidPackage: String, displayName: String) {
        guard !androidPackage.isEmpty, seenApps[androidPackage] != displayName else { return }
        guard seenApps[androidPackage] != nil || seenApps.count < Self.maxSeenApps else { return }
        seenApps[androidPackage] = String(displayName.prefix(128))
        save()
    }

    func setShows(_ shows: Bool, androidPackage: String) {
        if shows { hiddenPackages.remove(androidPackage) } else { hiddenPackages.insert(androidPackage) }
        save()
    }

    private func save() {
        let stored = Stored(seenApps: seenApps, hiddenPackages: hiddenPackages)
        if let data = try? JSONEncoder().encode(stored) { store.set(data, forKey: Self.storageKey) }
    }
}

@MainActor
struct CallAppSettingsView: View {
    @ObservedObject var calls: CallAppSettings
    @ObservedObject var notificationApps: NotificationActionSettings
    /// Called after a switch changes, so a card of a now hidden app goes at once.
    var changed: () -> Void = {}

    var body: some View {
        let apps = callSettingsApps(seenCallApps: calls.seenApps, seenNotificationApps: notificationApps.seenApps)
        Section("Calls") {
            Text("Which phone apps show their calls on this Mac. Turn an app off when its own Mac app rings too (for example WhatsApp for Mac); its messages still arrive. The call card's ··· menu offers the same.")
                .font(.caption).foregroundStyle(.secondary)
            if apps.isEmpty {
                Text("Apps appear here after their first call.").foregroundStyle(.secondary)
            } else {
                ForEach(apps.sorted { $0.value.localizedCaseInsensitiveCompare($1.value) == .orderedAscending }, id: \.key) { package, name in
                    Toggle(name, isOn: Binding(
                        get: { calls.shows(package) },
                        set: {
                            calls.setShows($0, androidPackage: package)
                            changed()
                        }
                    ))
                    .help(package)
                }
            }
        }
    }
}
