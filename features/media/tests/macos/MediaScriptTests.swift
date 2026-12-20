import XCTest
@testable import BridgeyMac

final class MediaScriptTests: XCTestCase {
    func testEachRemoteActionMapsToThePlayersVerb() {
        XCTAssertEqual(MediaScript.command("toggle", value: ""), "playpause")
        XCTAssertEqual(MediaScript.command("pause", value: ""), "pause")
        XCTAssertEqual(MediaScript.command("next", value: ""), "next track")
        XCTAssertEqual(MediaScript.command("previous", value: ""), "previous track")
        XCTAssertEqual(MediaScript.command("seek", value: "123"), "set player position to 123")
        XCTAssertEqual(MediaScript.command("volume", value: "100"), "set sound volume to 100")
    }

    func testAnUnknownActionIsNotACommand() {
        XCTAssertNil(MediaScript.command("eject", value: ""))
        XCTAssertNil(MediaScript.command("", value: ""))
    }

    func testOperandsOutsideTheirRangeAreRefused() {
        XCTAssertNil(MediaScript.command("volume", value: "101"))
        XCTAssertNil(MediaScript.command("volume", value: "-1"))
        XCTAssertNil(MediaScript.command("seek", value: "-1"))
        XCTAssertNil(MediaScript.command("seek", value: String(MediaScript.maxSeconds + 1)))
        XCTAssertNotNil(MediaScript.command("seek", value: String(MediaScript.maxSeconds)))
    }

    func testAnOperandThatIsNotANumberNeverReachesTheScript() {
        XCTAssertNil(MediaScript.command("seek", value: "1\n do shell script \"open /tmp\""))
        XCTAssertNil(MediaScript.command("volume", value: "5; quit"))
        XCTAssertNil(MediaScript.command("seek", value: " 5"))
    }

    func testTheTellNamesThePlayerAndHasATimeout() {
        let script = MediaScript.tell(.spotify, "pause")
        XCTAssertTrue(script.contains("tell application id \"com.spotify.client\""))
        XCTAssertTrue(script.contains("with timeout of 3 seconds"))
        XCTAssertTrue(script.contains("pause"))
    }

    func testSpotifyDurationIsInMilliseconds() {
        XCTAssertTrue(MediaScript.statusQuery(for: .spotify).contains("/ 1000"))
        XCTAssertFalse(MediaScript.statusQuery(for: .music).contains("/ 1000"))
    }

    private func status(_ fields: [String]) -> String { fields.joined(separator: "\u{1f}") }

    func testAStatusAnswerBecomesASnapshot() throws {
        let snapshot = try XCTUnwrap(MediaScript.snapshot(fromStatus: status(["Song", "Band", "playing", "12", "200", "55"])))
        XCTAssertEqual(snapshot.title, "Song")
        XCTAssertEqual(snapshot.artist, "Band")
        XCTAssertTrue(snapshot.playing)
        XCTAssertEqual([snapshot.position, snapshot.duration, snapshot.volume], [12, 200, 55])
    }

    func testPausedIsNotPlaying() throws {
        XCTAssertFalse(try XCTUnwrap(MediaScript.snapshot(fromStatus: status(["", "", "paused", "0", "0", "0"]))).playing)
    }

    func testAnAnswerOfTheWrongShapeIsNoSnapshot() {
        XCTAssertNil(MediaScript.snapshot(fromStatus: ""))
        XCTAssertNil(MediaScript.snapshot(fromStatus: status(["a", "b", "playing"])))
        XCTAssertNil(MediaScript.snapshot(fromStatus: status(Array(repeating: "x", count: 7))))
    }

    func testWhatThePlayerSaysIsBounded() throws {
        let long = String(repeating: "t", count: 300)
        let snapshot = try XCTUnwrap(MediaScript.snapshot(fromStatus: status([long, long, "playing", "-5", "99999999", "400"])))
        XCTAssertEqual(snapshot.title.count, 256)
        XCTAssertEqual(snapshot.artist.count, 256)
        XCTAssertEqual(snapshot.position, 0)
        XCTAssertEqual(snapshot.duration, MediaScript.maxSeconds)
        XCTAssertEqual(snapshot.volume, 100)
    }

    func testNumbersThatAreNotNumbersCountAsZero() throws {
        let snapshot = try XCTUnwrap(MediaScript.snapshot(fromStatus: status(["a", "b", "playing", "x", "y", "z"])))
        XCTAssertEqual([snapshot.position, snapshot.duration, snapshot.volume], [0, 0, 0])
    }

    func testThePayloadHasTheWireFields() {
        let body = MediaSnapshot(title: "T", artist: "A", playing: true, position: 1, duration: 2, volume: 3, detail: "d")
            .payload(player: .music)
        XCTAssertEqual(body["version"] as? Int, 1)
        XCTAssertEqual(body["player"] as? String, "Music")
        XCTAssertEqual(body["title"] as? String, "T")
        XCTAssertNil(body["artwork"])
        var withCover = MediaSnapshot()
        withCover.artwork = "abc"
        XCTAssertEqual(withCover.payload(player: .spotify)["artwork"] as? String, "abc")
    }
}

final class MediaArtworkTests: XCTestCase {
    func testTheBytesInsideADescriptorAreRead() {
        XCTAssertEqual(MediaArtwork.bytes(fromDescriptor: "«data tdta0102FF»"), Data([0x01, 0x02, 0xFF]))
    }

    func testAnythingElseIsNotADescriptor() {
        XCTAssertNil(MediaArtwork.bytes(fromDescriptor: "/Users/me/cover.jpg"))
        XCTAssertNil(MediaArtwork.bytes(fromDescriptor: "«data tdta»"), "no bytes")
        XCTAssertNil(MediaArtwork.bytes(fromDescriptor: "«data tdta012»"), "odd number of digits")
        XCTAssertNil(MediaArtwork.bytes(fromDescriptor: "«data tdta01ZZ»"), "not hexadecimal")
        XCTAssertNil(MediaArtwork.bytes(fromDescriptor: "«data tdta0102"), "unterminated")
    }

    func testAnOversizeDescriptorIsRefused() {
        let hex = String(repeating: "00", count: MediaArtwork.maxDescriptorBytes)
        XCTAssertNil(MediaArtwork.bytes(fromDescriptor: "«data tdta\(hex)»"))
    }

    func testBytesThatAreNoImageGiveNoThumbnail() {
        XCTAssertNil(MediaArtwork.thumbnail(fromDescriptor: "«data tdta00010203»"))
    }

    func testARealImageBecomesASmallJpeg() throws {
        let size = NSSize(width: 400, height: 400)
        let image = NSImage(size: size)
        image.lockFocus()
        NSColor.red.setFill()
        NSRect(origin: .zero, size: size).fill()
        image.unlockFocus()
        let png = try XCTUnwrap(NSBitmapImageRep(data: try XCTUnwrap(image.tiffRepresentation))?.representation(using: .png, properties: [:]))
        let descriptor = "«data tdta" + png.map { String(format: "%02X", $0) }.joined() + "»"
        let thumbnail = try XCTUnwrap(MediaArtwork.thumbnail(fromDescriptor: descriptor))
        let jpeg = try XCTUnwrap(Data(base64Encoded: thumbnail))
        XCTAssertLessThanOrEqual(jpeg.count, MediaArtwork.maxThumbnailBytes)
        XCTAssertEqual(Array(jpeg.prefix(2)), [0xFF, 0xD8])
    }
}
