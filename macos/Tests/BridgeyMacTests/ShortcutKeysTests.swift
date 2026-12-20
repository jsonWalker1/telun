import Carbon
import XCTest
@testable import BridgeyMac

final class ShortcutKeysTests: XCTestCase {
    func testEveryLetterHasItsOwnKeyCode() {
        XCTAssertEqual(ShortcutKeys.letters.count, 26)
        XCTAssertEqual(Set(ShortcutKeys.codes.values).count, 26)
    }

    func testTheLettersAreSortedForThePicker() {
        XCTAssertEqual(ShortcutKeys.letters, ShortcutKeys.letters.sorted())
        XCTAssertEqual(ShortcutKeys.letters.first, "A")
        XCTAssertEqual(ShortcutKeys.letters.last, "Z")
    }

    func testOffIsAlwaysAllowedEvenWhenAnotherActionIsOff() {
        let assigned: [ShortcutAction: String] = [.clipboard: "Off", .call: "Off"]
        XCTAssertNil(ShortcutKeys.check("Off", for: .link, assigned: assigned))
    }

    func testAnUnknownKeyIsRejected() {
        XCTAssertEqual(ShortcutKeys.check("1", for: .ping, assigned: [:]), .unknownKey)
        XCTAssertEqual(ShortcutKeys.check("c", for: .ping, assigned: [:]), .unknownKey, "letters are upper case")
    }

    func testAKeyAnotherActionHasIsRejected() {
        XCTAssertEqual(ShortcutKeys.check("C", for: .call, assigned: [.clipboard: "C"]), .takenBy(.clipboard))
    }

    func testKeepingYourOwnKeyIsFine() {
        XCTAssertNil(ShortcutKeys.check("C", for: .clipboard, assigned: [.clipboard: "C"]))
    }

    func testTheDefaultsDoNotCollide() {
        let defaults = Dictionary(uniqueKeysWithValues: ShortcutAction.allCases.map { ($0, $0.defaultKey) })
        for (action, key) in defaults { XCTAssertNil(ShortcutKeys.check(key, for: action, assigned: defaults)) }
    }

    func testModifiersAreControlOptionAndMaybeShift() {
        XCTAssertEqual(ShortcutKeys.modifiers(shift: false), UInt32(controlKey | optionKey))
        XCTAssertEqual(ShortcutKeys.modifiers(shift: true), UInt32(controlKey | optionKey | shiftKey))
    }
}
