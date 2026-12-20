import Foundation

/// The AppleScript this Mac runs against the player. Only fixed scripts and validated integer operands: nothing
/// that arrives from the phone is ever part of the source.
enum MediaScript {
    static let maxSeconds = 604_800
    private static let fieldSeparator = "\u{1f}"

    /// The player's own verb for a remote action, or nil for an unknown action or an operand out of range.
    static func command(_ action: String, value: String) -> String? {
        switch action {
        case "toggle": return "playpause"
        case "pause": return "pause"
        case "next": return "next track"
        case "previous": return "previous track"
        case "seek": return Int(value).flatMap { (0...maxSeconds).contains($0) ? "set player position to \($0)" : nil }
        case "volume": return Int(value).flatMap { (0...100).contains($0) ? "set sound volume to \($0)" : nil }
        default: return nil
        }
    }

    /// `body` inside a `tell` of the player, with a three-second AppleScript timeout.
    static func tell(_ player: MediaPlayer, _ body: String) -> String {
        "with timeout of 3 seconds\n tell application id \"\(player.bundleID)\"\n\(body)\n end tell\nend timeout"
    }

    /// Reads title, artist, state, position, duration and volume, joined with the unit separator.
    static func statusQuery(for player: MediaPlayer) -> String {
        let duration = player == .spotify ? "(duration of current track) / 1000" : "duration of current track"
        return tell(player, """
            set sep to ASCII character 31
            set t to ""
            set a to ""
            set d to 0
            set p to 0
            try
                set t to name of current track
                set a to artist of current track
                set d to \(duration)
                set p to player position
            end try
            if (count t) > 256 then set t to text 1 thru 256 of t
            if (count a) > 256 then set a to text 1 thru 256 of a
            return t & sep & a & sep & (player state as text) & sep & (p as integer) & sep & (d as integer) & sep & sound volume
            """)
    }

    static func artworkQuery(for player: MediaPlayer) -> String {
        tell(player, "return raw data of artwork 1 of current track")
    }

    /// The snapshot a status query printed; nil when the output is not six fields (the player did not answer).
    /// Whatever the player says is bounded here.
    static func snapshot(fromStatus output: String) -> MediaSnapshot? {
        let fields = output.components(separatedBy: fieldSeparator)
        guard fields.count == 6 else { return nil }
        func seconds(_ text: String, limit: Int) -> Int { min(max(Int(text) ?? 0, 0), limit) }
        return MediaSnapshot(title: String(fields[0].prefix(256)), artist: String(fields[1].prefix(256)),
                             playing: fields[2] == "playing", position: seconds(fields[3], limit: maxSeconds),
                             duration: seconds(fields[4], limit: maxSeconds), volume: seconds(fields[5], limit: 100))
    }
}

/// Kept as a free function for callers that predate `MediaScript`.
func mediaCommand(_ action: String, value: String) -> String? {
    MediaScript.command(action, value: value)
}
