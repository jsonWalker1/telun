import Foundation
import XCTest
@testable import TelunMac

final class ContactSharingTests: XCTestCase {
    private let jana = PhoneContact(id: 7, name: "Jana Nováková", starred: false,
                                    numbers: [.init(number: "+420 602 118 440", label: "Mobile")], emails: ["jana@example.com"])

    private func call(_ id: Int64, _ number: String, _ kind: PhoneCall.Kind, _ seconds: TimeInterval, name: String = "") -> PhoneCall {
        PhoneCall(id: id, number: number, name: name, kind: kind, date: Date(timeIntervalSince1970: seconds), duration: 0)
    }

    func testVCardFromTheListHasNameNumbersAndEmails() {
        let text = ContactVCard.make(jana, card: nil)
        XCTAssertTrue(text.hasPrefix("BEGIN:VCARD\r\nVERSION:3.0\r\n"))
        XCTAssertTrue(text.hasSuffix("END:VCARD\r\n"))
        XCTAssertTrue(text.contains("FN:Jana Nováková\r\n"))
        XCTAssertTrue(text.contains("N:Jana Nováková;;;;\r\n"))
        XCTAssertTrue(text.contains("TEL;TYPE=CELL:+420 602 118 440\r\n"))
        XCTAssertTrue(text.contains("EMAIL:jana@example.com\r\n"))
    }

    func testTheWholeCardWinsAndTheQRLeavesOutTheLongParts() {
        var card = PhoneContactCard(id: 7, name: "Jana Nováková")
        card.company = "Acme, s.r.o."
        card.numbers = [.init(value: "+420777000111", label: "Práce")]
        card.addresses = [.init(value: "Dlouhá 1\nPraha", label: "Domů")]
        card.events = [.init(value: "1990-05-17", label: "birthday"), .init(value: "2015-06-01", label: "Anniversary")]
        card.note = "a;b\\c"
        card.photo = Data([0xFF, 0xD8, 0xFF])
        let full = ContactVCard.make(jana, card: card)
        XCTAssertTrue(full.contains("TEL;TYPE=WORK:+420777000111\r\n"))
        XCTAssertFalse(full.contains("602 118 440")) // the card's numbers replace the list's
        XCTAssertTrue(full.contains("ORG:Acme\\, s.r.o.\r\n"))
        XCTAssertTrue(full.contains("ADR;TYPE=HOME:;;Dlouhá 1\\nPraha;;;;\r\n"))
        XCTAssertTrue(full.contains("BDAY:1990-05-17\r\n"))
        XCTAssertFalse(full.contains("2015-06-01"))
        XCTAssertTrue(full.contains("NOTE:a\\;b\\\\c\r\n"))
        XCTAssertFalse(full.contains("PHOTO")) // not an image
        let qr = ContactVCard.qrPayload(jana, card: card)!
        XCTAssertTrue(qr.contains("ORG:"))
        XCTAssertFalse(qr.contains("ADR"))
        XCTAssertFalse(qr.contains("NOTE"))
        XCTAssertFalse(qr.contains("BDAY"))
    }

    func testAnEscapedNewLineCannotStartAVCardLine() {
        let evil = PhoneContact(id: 1, name: "X\r\nEND:VCARD\r\nBEGIN:VCARD", starred: false, numbers: [], emails: [])
        let lines = ContactVCard.make(evil, card: nil).components(separatedBy: "\r\n")
        XCTAssertEqual(lines.filter { $0 == "END:VCARD" }.count, 1)
        XCTAssertEqual(lines.filter { $0 == "BEGIN:VCARD" }.count, 1)
    }

    func testTooLongForAQRCodeGivesNoPayload() {
        let many = PhoneContact(id: 2, name: "Big", starred: false,
                                numbers: (0..<80).map { .init(number: "+42060000\($0)", label: "") }, emails: [])
        XCTAssertNil(ContactVCard.qrPayload(many, card: nil))
        XCTAssertNotNil(ContactQRCode.image(ContactVCard.qrPayload(jana, card: nil)!))
    }

    func testFileNameDropsCharactersAFileCannotHave() {
        XCTAssertEqual(ContactVCard.fileName("Jana Nováková"), "Jana Nováková.vcf")
        XCTAssertEqual(ContactVCard.fileName("a/b:c"), "abc.vcf")
        XCTAssertEqual(ContactVCard.fileName("../"), "Contact.vcf")
        XCTAssertEqual(ContactVCard.fileName(""), "Contact.vcf")
    }

    func testVCardFilesAreWrittenInTheTemporaryFolder() throws {
        let url = try ContactVCardFiles.write("BEGIN:VCARD\r\nEND:VCARD\r\n", name: "Test")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        XCTAssertEqual(url.lastPathComponent, "Test.vcf")
        XCTAssertTrue(url.path.hasPrefix(ContactVCardFiles.folder.path))
        ContactVCardFiles.purge(olderThan: 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
    }

    func testRepeatedCallsInARowAreOneRowWithACount() {
        let calls = [
            call(1, "+420602118440", .missed, 10_000), call(2, "602 118 440", .missed, 9_000),
            call(3, "+420602118440", .incoming, 8_000), call(4, "+420602118440", .missed, 7_000),
        ]
        let groups = RecentsGrouping.entries(calls)
        XCTAssertEqual(groups.count, 1)
        XCTAssertEqual(groups[0].entries.map(\.id), [1, 3, 4])
        XCTAssertEqual(groups[0].entries.map(\.count), [2, 1, 1])
    }

    func testCallsOnAnotherDayAreNotGroupedTogether() {
        let calls = [call(1, "111222333", .missed, 200_000), call(2, "111222333", .missed, 100_000)]
        XCTAssertEqual(RecentsGrouping.entries(calls).map(\.entries.count), [1, 1])
    }

    func testMissedOnlyAndSearch() {
        let calls = [call(1, "111222333", .missed, 10_000, name: "Jana"), call(2, "444555666", .outgoing, 9_000, name: "Petr"),
                     call(3, "777888999", .missed, 8_000)]
        XCTAssertEqual(RecentsGrouping.entries(calls, missedOnly: true).flatMap { $0.entries.map(\.id) }, [1, 3])
        XCTAssertEqual(RecentsGrouping.entries(calls, query: "petr").flatMap { $0.entries.map(\.id) }, [2])
        XCTAssertEqual(RecentsGrouping.entries(calls, query: "8889").flatMap { $0.entries.map(\.id) }, [3])
        XCTAssertTrue(RecentsGrouping.entries(calls, missedOnly: true, query: "petr").isEmpty)
    }
}
