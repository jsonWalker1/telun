import Foundation

/// The Mac player the phone's media card controls.
enum MediaPlayer: String, CaseIterable, Identifiable {
    case off, music, spotify

    var id: String { rawValue }

    var title: String {
        switch self {
        case .off: "Off"
        case .music: "Music"
        case .spotify: "Spotify"
        }
    }

    var bundleID: String { self == .music ? "com.apple.Music" : "com.spotify.client" }
}

/// What the player is doing now, as the phone's card shows it. `detail` explains an empty card ("Open Music on your Mac").
struct MediaSnapshot {
    var title = ""
    var artist = ""
    var playing = false
    var position = 0
    var duration = 0
    var volume = 0
    var detail = ""
    /// A small base64 JPEG.
    var artwork: String?

    /// The `media.state` body (version 1).
    func payload(player: MediaPlayer) -> [String: Any] {
        var body: [String: Any] = [
            "version": 1, "player": player.title, "title": title, "artist": artist, "playing": playing,
            "position": position, "duration": duration, "volume": volume, "detail": detail,
        ]
        if let artwork { body["artwork"] = artwork }
        return body
    }
}
