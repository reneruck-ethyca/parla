import Foundation
import Combine
import TranscribeCore

/// Observable wrapper around the plain-Codable `TranscriptionSettings` from the
/// core. Persists to `UserDefaults` as JSON so the choice survives launches.
/// Kept in the app layer because Combine/ObservableObject are Apple-only; the
/// core stays cross-platform.
@MainActor
final class SettingsStore: ObservableObject {
    private static let defaultsKey = "TranscriptionSettings.v1"

    @Published var settings: TranscriptionSettings {
        didSet { persist() }
    }

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let data = defaults.data(forKey: Self.defaultsKey),
           let decoded = try? TranscriptionSettings.decoded(from: data) {
            self.settings = decoded
        } else {
            self.settings = TranscriptionSettings()
        }
    }

    private func persist() {
        if let data = try? settings.encoded() {
            defaults.set(data, forKey: Self.defaultsKey)
        }
    }
}
