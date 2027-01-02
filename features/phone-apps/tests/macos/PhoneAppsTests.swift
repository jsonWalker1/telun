import Foundation
import XCTest
@testable import TelunMac

@MainActor
final class PhoneAppsTests: XCTestCase {
    private func page(_ json: [String: Any]) -> Data { try! JSONSerialization.data(withJSONObject: json) }

    private func message(_ id: Int64, _ seconds: TimeInterval, sent: Bool = false, body: String? = nil, pending: PhoneMessage.PendingState? = nil) -> PhoneMessage {
        PhoneMessage(id: id, threadID: 1, address: "+420602118440", body: body ?? "m\(id)", date: Date(timeIntervalSince1970: seconds), sent: sent, pending: pending)
    }

    func testPagesAreAssembledInOrderOnlyForTheirRequest() {
        let store = PhoneAppsStore()
        store.bind(to: "A", name: "A")
        var sent: [[String: Any]] = []
        store.send = { _, _, payload in sent.append(payload); return true }
        store.refresh("calls")
        let requestID = sent[0]["requestId"] as! String
        let call: (Int) -> [String: Any] = { ["id": $0, "number": "60211844\($0)", "name": "", "type": "missed", "date": 1_000, "duration": 0] }
        store.receive(kind: "phone.page", data: page(["version": 1, "what": "calls", "requestId": requestID, "page": 1, "pages": 2, "items": [call(2)]]))
        XCTAssertTrue(store.calls.isEmpty) // waits for page 0
        store.receive(kind: "phone.page", data: page(["version": 1, "what": "calls", "requestId": "other", "page": 0, "pages": 1, "items": [call(9)]]))
        XCTAssertTrue(store.calls.isEmpty) // not asked for
        store.receive(kind: "phone.page", data: page(["version": 1, "what": "calls", "requestId": requestID, "page": 0, "pages": 2, "items": [call(1)]]))
        XCTAssertEqual(store.calls.map(\.id), [1, 2])
        XCTAssertEqual(store.calls.first?.kind, .missed)
        XCTAssertEqual(store.status(of: "calls"), .ready)
    }

    func testAnOffPhoneSaysSo() {
        let store = PhoneAppsStore()
        store.bind(to: "A", name: "A")
        var sent: [[String: Any]] = []
        store.send = { _, _, payload in sent.append(payload); return true }
        store.refresh("threads")
        store.receive(kind: "phone.page", data: page(["version": 1, "error": "off", "what": "threads", "requestId": sent[0]["requestId"]!]))
        XCTAssertEqual(store.status(of: "threads"), .off)
        let disconnected = PhoneAppsStore()
        disconnected.refresh("contacts")
        XCTAssertEqual(disconnected.status(of: "contacts"), .unavailable)
    }

    func testPagesFromAnotherVersionOrTooLargeAreIgnored() {
        XCTAssertNil(PhoneAppsPage.parse(page(["version": 2, "what": "calls", "requestId": "r"])))
        XCTAssertNil(PhoneAppsPage.parse(Data(repeating: 0x20, count: 70_000)))
        XCTAssertNil(PhoneAppsPage.parse(page(["version": 1, "items": []])))
    }

    func testContactsNeedANumberAndAreBounded() {
        XCTAssertNil(PhoneAppsParse.contact(["id": 1, "name": "No number", "numbers": []]))
        let contact = PhoneAppsParse.contact(["id": 2, "name": String(repeating: "J", count: 300), "starred": true,
                                              "numbers": [["number": "+420 602 118 440", "label": "Mobile"]], "emails": ["Jana@Firma.CZ"]])
        XCTAssertEqual(contact?.name.count, 128)
        XCTAssertEqual(contact?.emails, ["jana@firma.cz"])
    }

    func testNumbersMatchAcrossFormats() {
        XCTAssertEqual(phoneNumberKey("+420 602 118 440"), phoneNumberKey("602118440"))
        XCTAssertNotEqual(phoneNumberKey("602118440"), phoneNumberKey("602118441"))
    }

    // 2026-11-24: senders without digits were all "", so one click selected every one of them.
    func testSendersWithoutDigitsAreDistinct() {
        XCTAssertNotEqual(phoneNumberKey("Vodafone"), phoneNumberKey("CSOB"))
        XCTAssertEqual(phoneNumberKey("Vodafone"), phoneNumberKey(" vodafone "))
        let store = PhoneAppsStore()
        store.bind(to: "A", name: "A")
        XCTAssertNil(store.contact(forNumber: "Vodafone"))
    }

    func testARefreshKeepsOlderPagesAndASentTextUntilThePhonesCopyArrives() {
        let older = [message(1, 10), message(2, 20)]
        let sending = message(-1, 100, sent: true, body: "ahoj", pending: nil)
        var merged = PhoneAppsStore.merge(existing: older + [sending], incoming: [message(3, 50)], earlier: false)
        XCTAssertEqual(merged.map(\.id), [-1, 3, 2, 1])
        merged = PhoneAppsStore.merge(existing: merged, incoming: [message(4, 101, sent: true, body: "ahoj"), message(3, 50)], earlier: false)
        XCTAssertEqual(merged.map(\.id), [4, 3, 2, 1])
        let failed = message(-2, 200, sent: true, body: "x", pending: .failed("Not sent"))
        XCTAssertEqual(PhoneAppsStore.merge(existing: [failed], incoming: [], earlier: false).map(\.id), [-2])
    }

    func testEarlierMessagesAreAppendedWithoutDuplicates() {
        let merged = PhoneAppsStore.merge(existing: [message(3, 30), message(2, 20)], incoming: [message(2, 20), message(1, 10)], earlier: true)
        XCTAssertEqual(merged.map(\.id), [3, 2, 1])
    }

    func testSendingWithoutAPhoneFailsVisibly() {
        let store = PhoneAppsStore()
        store.bind(to: "A", name: "A")
        store.sendText("ahoj", to: "602118440", threadID: 7)
        XCTAssertEqual(store.messages[7]?.first?.pending, .failed("A is not connected"))
    }

    func testASentConfirmationClearsSending() {
        let store = PhoneAppsStore()
        store.bind(to: "A", name: "A")
        var sent: [[String: Any]] = []
        store.send = { _, _, payload in sent.append(payload); return true }
        store.sendText("ahoj", to: "602118440", threadID: 7)
        XCTAssertEqual(store.messages[7]?.first?.pending, .sending)
        store.receive(kind: "sms.sent", data: page(["version": 1, "clientId": sent[0]["clientId"]!, "ok": false, "error": "permission"]))
        XCTAssertEqual(store.messages[7]?.first?.pending, .failed(PhoneAppsStore.sendFailure("permission")))
    }
}

@MainActor
final class PhoneAppsQATests: XCTestCase {
    private func message(_ id: Int64, _ seconds: TimeInterval, body: String = "ok", pending: PhoneMessage.PendingState? = nil) -> PhoneMessage {
        PhoneMessage(id: id, threadID: 1, address: "602118440", body: body, date: Date(timeIntervalSince1970: seconds), sent: true, pending: pending)
    }

    // QA C3 / D5: one copy from the phone confirms one local text, not every text with the same body.
    func testOnePhoneCopyConfirmsOnlyOneOfTwoSameTexts() {
        let merged = PhoneAppsStore.merge(existing: [message(-1, 100), message(-2, 105)], incoming: [message(7, 100)], earlier: false)
        XCTAssertEqual(merged.filter { $0.id < 0 }.count, 1)
        XCTAssertEqual(merged.filter { $0.id < 0 }.first?.id, -2)
    }

    // QA C2: a reset mid-send drops the text; a late sms.sent for it does nothing.
    func testResetDuringSendingLeavesNothingSending() {
        let store = PhoneAppsStore()
        store.bind(to: "A", name: "A")
        var sent: [[String: Any]] = []
        store.send = { _, _, payload in sent.append(payload); return true }
        store.sendText("hi", to: "602118440", threadID: 3)
        store.reset()
        store.receive(kind: "sms.sent", data: try! JSONSerialization.data(withJSONObject: ["version": 1, "clientId": sent[0]["clientId"]!, "ok": true]))
        XCTAssertTrue(store.messages.values.joined().isEmpty)
        XCTAssertGreaterThan(PhoneAppsStore.sendTimeout, 60) // the phone answers within 60 s; the Mac waits longer
    }

    // QA D3 / ux 2026-11-24: another phone, chosen on purpose, starts empty; drafts stay with their phone.
    func testAnotherPhoneStartsEmpty() {
        let store = PhoneAppsStore()
        store.bind(to: "A", name: "A")
        var sent: [[String: Any]] = []
        store.send = { _, _, payload in sent.append(payload); return true }
        store.refresh("threads")
        store.receive(kind: "phone.page", data: try! JSONSerialization.data(withJSONObject: [
            "version": 1, "what": "threads", "requestId": sent[0]["requestId"]!, "page": 0, "pages": 1,
            "items": [["threadId": 5, "address": "602118440", "snippet": "x", "date": 1, "unread": 0]]]))
        store.drafts["602118440"] = "half a text"
        XCTAssertEqual(store.threads.count, 1)
        store.bind(to: "B", name: "B")
        XCTAssertTrue(store.threads.isEmpty)
        XCTAssertEqual(store.boundPhone, "B")
        XCTAssertNil(store.drafts["602118440"])
        store.bind(to: "A", name: "A")
        XCTAssertEqual(store.drafts["602118440"], "half a text")
    }

    // Review 2026-11-24 (F1): a text goes from the phone shown, never from another one; with that
    // phone gone the conversation stays and the text says so.
    func testATextGoesOnlyThroughThePhoneShown() {
        let store = PhoneAppsStore()
        store.bind(to: "A", name: "Galaxy A")
        var connected = true
        var sentTo: [String] = []
        store.send = { phone, _, payload in
            guard connected else { return false }
            sentTo.append(phone)
            if payload["what"] as? String == "threads" {
                DispatchQueue.main.async {
                    store.receive(kind: "phone.page", data: try! JSONSerialization.data(withJSONObject: [
                        "version": 1, "what": "threads", "requestId": payload["requestId"]!, "page": 0, "pages": 1,
                        "items": [["threadId": 5, "address": "602118440", "snippet": "x", "date": 1, "unread": 0]]]))
                }
            }
            return true
        }
        store.refresh("threads")
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        store.sendText("hi", to: "602118440", threadID: 5)
        XCTAssertEqual(sentTo, ["A", "A"])
        connected = false
        store.sendText("again", to: "602118440", threadID: 5)
        XCTAssertEqual(store.threads.count, 1)
        XCTAssertEqual(store.boundPhone, "A")
        XCTAssertEqual(store.messages[5]?.first?.pending, .failed("Galaxy A is not connected"))
    }

    // F3: an error for one conversation ends that conversation's spinner, with or without its thread.
    func testAnErrorForAConversationEndsItsSpinner() {
        let store = PhoneAppsStore()
        store.bind(to: "A", name: "A")
        var sent: [[String: Any]] = []
        store.send = { _, _, payload in sent.append(payload); return true }
        store.refresh("messages", threadID: 7)
        XCTAssertEqual(store.status(of: "messages:7"), .loading)
        store.receive(kind: "phone.page", data: try! JSONSerialization.data(withJSONObject: [
            "version": 1, "what": "messages", "requestId": sent[0]["requestId"]!, "error": "not_allowed"]))
        XCTAssertEqual(store.status(of: "messages:7"), .notAllowed)
    }

    // F7: a text whose fate is unknown offers no blind Try Again.
    func testAnUnconfirmedTextIsNotRetried() {
        let unknown = PhoneAppsStore.sendFailure("unknown", phone: "S23")
        XCTAssertFalse(PhoneAppsStore.canRetry(unknown))
        XCTAssertTrue(PhoneAppsStore.canRetry(PhoneAppsStore.sendFailure("sim")))
    }

    // User 2026-11-25: over the BLE link alone contacts, Recents and a card are asked for too.
    func testContactsOverBluetoothOnlyAreAskedFor() {
        let store = PhoneAppsStore()
        store.bind(to: "A", name: "A")
        var sent: [String] = []
        store.onWifi = { _ in false }
        store.send = { _, _, payload in sent.append(payload["what"] as? String ?? ""); return true }
        store.refresh("contacts")
        store.refresh("calls")
        store.refresh("threads")
        store.loadCard(7)
        XCTAssertEqual(store.status(of: "contacts"), .loading)
        XCTAssertEqual(store.status(of: "calls"), .loading)
        XCTAssertEqual(sent, ["contacts", "calls", "threads", "contact"])
    }

    func testANewestConversationsPageKeepsTheOlderOnesShown() {
        let t = { (id: Int64, at: Double) in PhoneThread(threadID: id, address: "\(id)", name: "", snippet: "", date: Date(timeIntervalSince1970: at), unread: 0) }
        let merged = PhoneAppsStore.mergeThreads(existing: [t(1, 50), t(2, 40), t(3, 10)], incoming: [t(2, 90), t(4, 60)])
        XCTAssertEqual(merged.map(\.threadID), [2, 4, 1, 3])
    }

    // MMS 2026-11-24: attachments arrive as a list, their bytes in pieces, and go out in pieces.
    func testAttachmentsArePartsAndTheirBytesComeInPieces() throws {
        let store = PhoneAppsStore()
        store.bind(to: "A", name: "A")
        var sent: [(String, [String: Any])] = []
        store.send = { _, kind, payload in sent.append((kind, payload)); return true }
        let message = PhoneAppsParse.message(["id": 1_099_511_627_776 + 50, "threadId": 80, "body": "", "date": 1, "sent": true,
                                              "attachments": [["part": 7, "type": "image/GIF", "name": "cat.gif"], ["part": -1, "type": "x"]]])!
        XCTAssertEqual(message.attachments, [PhoneAttachment(part: 7, type: "image/gif", name: "cat.gif")])
        XCTAssertEqual(message.attachments[0].label, "GIF")
        store.loadMedia(7)
        XCTAssertEqual(store.mediaStatus[7], .loading)
        let request = try XCTUnwrap(sent.last?.1["requestId"] as? String)
        XCTAssertEqual(sent.last?.1["what"] as? String, "media")
        func piece(_ index: Int, _ bytes: [UInt8]) -> Data {
            try! JSONSerialization.data(withJSONObject: ["version": 1, "requestId": request, "part": 7, "index": index, "count": 2,
                                                         "type": "image/gif", "data": Data(bytes).base64EncodedString()])
        }
        store.receive(kind: "phone.media", data: piece(1, [3, 4]))
        XCTAssertNil(store.media[7])
        store.receive(kind: "phone.media", data: piece(0, [1, 2]))
        XCTAssertEqual(store.media[7], Data([1, 2, 3, 4]))
        XCTAssertEqual(store.mediaStatus[7], .ready)

        sent = []
        store.sendAttachment(Data(count: 50_000), type: "image/jpeg", name: "image.jpg", text: "Ahoj", to: "602118440", threadID: 80)
        XCTAssertEqual(sent.map(\.0), ["mms.send", "mms.chunk", "mms.chunk", "mms.chunk"])
        XCTAssertEqual(sent[0].1["size"] as? Int, 50_000)
        XCTAssertEqual(sent.dropFirst().compactMap { Data(base64Encoded: $0.1["data"] as! String)?.count }, [24_000, 24_000, 2_000])
        XCTAssertEqual(store.messages[80]?.first?.pending, .sending)
        XCTAssertEqual(store.messages[80]?.first?.attachments.first?.type, "image/jpeg")
    }

    func testAnAttachmentOverBluetoothFailsAtOnceAndKeepsItsBytesForTryAgain() {
        let store = PhoneAppsStore()
        store.bind(to: "A", name: "A")
        var sent: [String] = []
        store.onWifi = { _ in false }
        store.send = { _, kind, _ in sent.append(kind); return true }
        store.sendAttachment(Data([1, 2, 3]), type: "audio/mp4", name: "audio.m4a", text: "", to: "602118440", threadID: 5)
        XCTAssertEqual(sent, [])
        let message = store.messages[5]!.first!
        XCTAssertEqual(message.pending, .failed("Photos and voice messages need Wi‑Fi"))
        XCTAssertEqual(store.media[message.attachments[0].part], Data([1, 2, 3]))
        store.loadMedia(9)
        XCTAssertEqual(store.mediaStatus[9], .wifiOnly)
    }

    func testPhotosAreMadeSmallEnoughAndLargeGIFsAreRefused() throws {
        let image = NSImage(size: NSSize(width: 3_000, height: 2_000), flipped: false) { rect in
            for i in 0..<300 { NSColor(calibratedHue: CGFloat(i) / 300, saturation: 1, brightness: 1, alpha: 1).setFill()
                NSRect(x: CGFloat(i) * 10, y: 0, width: 10, height: rect.height).fill() }
            return true
        }
        let tiff = try XCTUnwrap(image.tiffRepresentation)
        guard case let .success(photo) = MessagesMedia.prepare(data: tiff, type: .tiff, limit: 300 * 1_024) else { return XCTFail() }
        XCTAssertEqual(photo.type, "image/jpeg")
        XCTAssertLessThanOrEqual(photo.data.count, 300 * 1_024 - 2_048)
        XCTAssertEqual(MessagesMedia.prepare(data: Data(count: 400_000), type: .gif, limit: 300 * 1_024).failureValue, .tooLarge(300 * 1_024))
        XCTAssertEqual(MessagesMedia.prepare(data: Data(count: 10), type: .pdf, limit: 300 * 1_024).failureValue, .unsupported)
        XCTAssertEqual(PhoneAppsStore.sendFailure("too_large", limit: 600 * 1_024), "Too large for an MMS (your carrier allows 600 kB)")
    }

    // HW 2026-11-24: Samsung hides a "restricted" MMS from other apps; the conversation says so.
    func testHiddenMessagesAreCountedFromTheNewestPage() {
        let store = PhoneAppsStore()
        store.bind(to: "A", name: "A")
        var sent: [[String: Any]] = []
        store.send = { _, _, payload in sent.append(payload); return true }
        store.refresh("messages", threadID: 80)
        store.receive(kind: "phone.page", data: try! JSONSerialization.data(withJSONObject: [
            "version": 1, "what": "messages", "requestId": sent[0]["requestId"]!, "threadId": 80, "page": 0, "pages": 1, "hidden": 1,
            "items": [["id": 1, "threadId": 80, "body": "x", "date": 1, "sent": false]]]))
        XCTAssertEqual(store.hiddenCount[80], 1)
    }

    // TLN-0012: a text to a new number showed twice once the phone filed it in a conversation.
    func testATextToANewNumberShowsOnceWhenThePhoneFilesIt() {
        let store = PhoneAppsStore()
        store.bind(to: "A", name: "A")
        var sent: [[String: Any]] = []
        store.send = { _, _, payload in sent.append(payload); return true }
        store.sendText("Ahoj", to: "+420604000111", threadID: nil)
        XCTAssertEqual(store.messages[0]?.count, 1)
        store.refresh("messages", threadID: 91)
        let request = sent.first { $0["what"] as? String == "messages" }!["requestId"]!
        store.receive(kind: "phone.page", data: try! JSONSerialization.data(withJSONObject: [
            "version": 1, "what": "messages", "requestId": request, "threadId": 91, "page": 0, "pages": 1,
            "items": [["id": 501, "threadId": 91, "address": "+420604000111", "body": "Ahoj",
                       "date": Int64(Date().timeIntervalSince1970 * 1_000), "sent": true]]]))
        XCTAssertNil(store.messages[0], "nothing left waiting")
        XCTAssertEqual(store.messages[91]?.map(\.body), ["Ahoj"], "the phone's copy stands for the sent text")
    }

    // HW 2026-11-24: after dialling, the Phone window shows the call instead of the keypad.
    func testTheWindowFollowsTheCallFromDiallingToTheEnd() {
        let store = PhoneAppsStore()
        store.bind(to: "A", name: "A")
        store.startedDialing("602118440")
        XCTAssertEqual(store.dialing?.number, "602118440")
        let call = RemoteCallStatus(notificationID: "n1", deviceID: "A", applicationName: "Phone", caller: "Máma", detail: "",
                                    type: "ongoing", actions: [RemoteCallAction(id: "t", title: "Hang up")], source: .notification)
        store.callChanged(call)
        XCTAssertNil(store.dialing)
        let started = store.callStartedAt
        XCTAssertNotNil(started)
        store.callChanged(call)
        XCTAssertEqual(store.callStartedAt, started)
        store.callChanged(nil)
        XCTAssertNil(store.call)
        XCTAssertNil(store.callStartedAt)
    }

    func testCallButtonsAreRecognisedInEnglishAndCzech() {
        XCTAssertTrue(InCallButtonStyle.of("Hang up").isHangUp)
        XCTAssertTrue(InCallButtonStyle.of("Ukončit hovor").isHangUp)
        XCTAssertTrue(InCallButtonStyle.of("Odmítnout").isHangUp)
        XCTAssertEqual(InCallButtonStyle.of("Přijmout").symbol, "phone.fill")
        XCTAssertEqual(InCallButtonStyle.of("Speaker").symbol, "speaker.wave.2.fill")
        XCTAssertEqual(InCallButtonStyle.of("Ztlumit").symbol, "mic.slash.fill")
    }

    // Dual SIM 2026-11-24: the SIMs come as a list; a text and a call can name one.
    func testSimsAreParsedAndATextNamesItsSim() throws {
        let store = PhoneAppsStore()
        store.bind(to: "A", name: "A")
        var sent: [[String: Any]] = []
        store.send = { _, _, payload in sent.append(payload); return true }
        store.refresh("sims")
        store.receive(kind: "phone.page", data: try! JSONSerialization.data(withJSONObject: [
            "version": 1, "what": "sims", "requestId": sent[0]["requestId"]!, "page": 0, "pages": 1,
            "items": [["subId": 1, "slot": 0, "name": "Soukromá", "color": "#1E88E5", "defaultSms": true],
                      ["subId": 2, "slot": 1, "name": "Služební", "color": "javascript:", "defaultVoice": true],
                      ["subId": -1, "slot": 2, "name": "x"]]]))
        XCTAssertEqual(store.sims.map(\.name), ["Soukromá", "Služební"])
        XCTAssertTrue(store.dualSIM)
        XCTAssertEqual(store.sims[1].color, "#8E8E93")
        store.sendText("Ahoj", to: "602118440", threadID: 5, subID: 2)
        XCTAssertEqual(sent.last?["subId"] as? Int, 2)
        XCTAssertEqual(store.messages[5]?.first?.subID, 2)
        XCTAssertEqual(PhoneAppsParse.message(["id": 1, "threadId": 5, "subId": 1])?.subID, 1)
        let call = try JSONSerialization.jsonObject(with: JSONEncoder().encode(CallRequestPayload(number: "602118440"))) as? [String: Any]
        XCTAssertNil(call?["subId"])
        let fromSim = try JSONSerialization.jsonObject(with: JSONEncoder().encode(CallRequestPayload(number: "602118440", subId: 2))) as? [String: Any]
        XCTAssertEqual(fromSim?["subId"] as? Int, 2)
    }

    func testOpeningAConversationHereClearsItsUnreadHere() {
        let store = PhoneAppsStore()
        store.bind(to: "A", name: "A")
        let thread = PhoneThread(threadID: 5, address: "1", name: "", snippet: "", date: Date(timeIntervalSince1970: 50), unread: 2)
        XCTAssertEqual(store.unread(thread), 2)
        store.markSeen(thread)
        XCTAssertEqual(store.unread(thread), 0)
        let newer = PhoneThread(threadID: 5, address: "1", name: "", snippet: "", date: Date(timeIntervalSince1970: 60), unread: 3)
        XCTAssertEqual(store.unread(newer), 3)
    }

    func testTryAgainSendsTheTextAgain() {
        let store = PhoneAppsStore()
        store.bind(to: "A", name: "A")
        store.sendText("hi", to: "602118440", threadID: 3) // no phone: fails
        let failed = store.messages[3]!.first!
        var sent = 0
        store.send = { _, _, _ in sent += 1; return true }
        store.retry(failed)
        XCTAssertEqual(sent, 1)
        XCTAssertEqual(store.messages[3]?.count, 1)
        XCTAssertEqual(store.messages[3]?.first?.pending, .sending)
    }

    func testWindowSubtitleNamesThePhoneThenTheMeeting() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let later = CalendarSpan(start: now.addingTimeInterval(600), end: now.addingTimeInterval(1_800), title: "Standup", busy: true, allDay: false)
        XCTAssertEqual(PhoneAppsFormat.windowSubtitle(phone: "Galaxy S23", meeting: later, now: now), "Galaxy S23 · Standup in 10 min")
        XCTAssertEqual(PhoneAppsFormat.windowSubtitle(phone: "Galaxy S23", meeting: nil, now: now), "Galaxy S23")
        XCTAssertTrue(PhoneAppsFormat.windowSubtitle(phone: "S23", meeting: later, now: now.addingTimeInterval(700)).hasPrefix("S23 · In Standup until"))
    }

    func testBubblesOfOneSideWithinTwoMinutesAreOneGroup() {
        XCTAssertTrue(ConversationView.sameGroup(message(1, 0), message(2, 100)))
        XCTAssertFalse(ConversationView.sameGroup(message(1, 0), message(2, 200)))
        var received = message(3, 10); received = PhoneMessage(id: 3, threadID: 1, address: "1", body: "x", date: received.date, sent: false)
        XCTAssertFalse(ConversationView.sameGroup(message(1, 0), received))
    }
}

final class ContactCardTests: XCTestCase {
    func testACardIsParsedAndBounded() {
        let card = PhoneAppsParse.card(["id": 7, "name": "Jan", "company": "Firma", "jobTitle": "CEO", "nickname": "Honza",
                                        "numbers": [["number": "602118440", "label": "mobile"]], "emails": [["email": "jan@x.cz", "label": "work"]],
                                        "addresses": [["address": "Praha 1", "label": "home"]], "events": [["date": "--05-17", "label": "birthday"]],
                                        "websites": ["x.cz"], "note": String(repeating: "n", count: 5_000), "photo": "not base64"])
        XCTAssertEqual(card?.company, "Firma")
        XCTAssertEqual(card?.emails.first, .init(value: "jan@x.cz", label: "work"))
        XCTAssertEqual(card?.note.count, 1_000)
        XCTAssertNil(card?.photo, "only a real small image")
        XCTAssertEqual(PhoneAppsFormat.webURL("x.cz"), "https://x.cz")
        XCTAssertNotEqual(PhoneAppsFormat.contactDate("--05-17"), "--05-17")
        XCTAssertEqual(PhoneAppsFormat.contactDate("garbage"), "garbage")
    }
}

final class CalendarMathTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private func span(_ from: TimeInterval, _ to: TimeInterval, busy: Bool = true, allDay: Bool = false, title: String = "Standup") -> CalendarSpan {
        CalendarSpan(start: now.addingTimeInterval(from * 60), end: now.addingTimeInterval(to * 60), title: title, busy: busy, allDay: allDay)
    }

    func testBusyMergesBackToBackMeetings() {
        XCTAssertEqual(CalendarMath.availability([span(-10, 20), span(22, 50), span(120, 150)], at: now), .busy(until: now.addingTimeInterval(50 * 60)))
    }

    // Labs: the current meeting's title only when asked for, and never a free/busy-only "Busy".
    func testBusyTitleOnlyWhenShownAndShared() {
        let until = now.addingTimeInterval(50 * 60)
        let spans = [span(-10, 20, title: "Sprint review"), span(22, 50, title: "Retro")]
        XCTAssertEqual(CalendarMath.availability(spans, at: now), .busy(until: until))
        XCTAssertEqual(CalendarMath.availability(spans, at: now, titles: true), .busy(until: until, title: "Sprint review"))
        XCTAssertEqual(CalendarMath.availability([span(-10, 20, title: "Busy")], at: now, titles: true), .busy(until: now.addingTimeInterval(20 * 60)))
        XCTAssertEqual(CalendarMath.availability([span(-10, 20, title: "  ")], at: now, titles: true), .busy(until: now.addingTimeInterval(20 * 60)))
        XCTAssertTrue(CalendarMath.describe(.busy(until: until, title: "Sprint review"), at: now).hasSuffix(" · Sprint review"))
        XCTAssertFalse(CalendarMath.describe(.busy(until: until), at: now).contains(" · "))
    }

    // The contact card: the rest of today, all-day first, titles only when shown and shared.
    func testScheduleIsTheRestOfToday() {
        let utc = { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; return c }()
        let spans = [span(60, 90, title: "Retro"), span(-60, -30, title: "Past"), span(-5, 25, title: "Busy"),
                     span(-600, 2000, allDay: true, title: "Trip"), span(10, 20, busy: false, title: "Free"), span(3000, 3030, title: "Tomorrow")]
        let hidden = CalendarMath.schedule(spans, at: now, calendar: utc)
        XCTAssertEqual(hidden.map(\.title), ["Busy", "Busy", "Busy"])
        XCTAssertEqual(hidden.map(\.allDay), [true, false, false])
        XCTAssertEqual(CalendarMath.schedule(spans, at: now, titles: true, calendar: utc).map(\.title), ["Trip", "Busy", "Retro"])
        XCTAssertEqual(CalendarMath.schedule([], at: now, calendar: utc), [])
    }

    func testFreeMeetingsAndFreeAllDayEventsDoNotCount() {
        let utc = { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; return c }()
        let result = CalendarMath.availability([span(-10, 20, busy: false), span(-600, 600, busy: false, allDay: true), span(30, 60)], at: now, calendar: utc)
        XCTAssertEqual(result, .free(next: now.addingTimeInterval(30 * 60)))
        XCTAssertEqual(CalendarMath.availability([], at: now), .free(next: nil))
    }

    func testNextMeetingIsTheCurrentOrTheSoonest() {
        XCTAssertEqual(CalendarMath.nextMeeting([span(60, 90, title: "Later"), span(-5, 25, title: "Now")], at: now)?.title, "Now")
        XCTAssertNil(CalendarMath.nextMeeting([span(-60, -30), span(0, 600, allDay: true)], at: now))
        XCTAssertTrue(CalendarMath.describe(span(10, 40), at: now).hasPrefix("In 10 min: Standup"))
    }

    // QA 2026-11-24 (D2): free, cancelled and declined events are not your next meeting.
    func testNextMeetingSkipsFreeEvents() {
        XCTAssertEqual(CalendarMath.nextMeeting([span(10, 40, busy: false, title: "Free"), span(60, 90, title: "Real")], at: now)?.title, "Real")
    }

    // D7: an all-day busy event (out of office) is busy; a free all-day one is not.
    func testAllDayBusyCountsAllDayFreeDoesNot() {
        XCTAssertEqual(CalendarMath.availability([span(-600, 600, allDay: true)], at: now), .busy(until: now.addingTimeInterval(600 * 60)))
        XCTAssertEqual(CalendarMath.availability([span(-600, 600, busy: false, allDay: true)], at: now), .free(next: nil))
    }

    // D8: the end of the day is tomorrow's midnight, also on a 25-hour DST day.
    func testFreeNextOnADSTDay() {
        var prague = Calendar(identifier: .gregorian); prague.timeZone = TimeZone(identifier: "Europe/Prague")!
        // 2026-10-25 is the 25-hour day in Prague; 22:30 local, a meeting at 23:30 local is still today.
        let evening = prague.date(from: DateComponents(year: 2026, month: 10, day: 25, hour: 22, minute: 30))!
        let meeting = CalendarSpan(start: evening.addingTimeInterval(3_600), end: evening.addingTimeInterval(5_400), title: "Late", busy: true, allDay: false)
        XCTAssertEqual(CalendarMath.availability([meeting], at: evening, calendar: prague), .free(next: meeting.start))
        let tomorrow = CalendarSpan(start: evening.addingTimeInterval(3 * 3_600), end: evening.addingTimeInterval(4 * 3_600), title: "T", busy: true, allDay: false)
        XCTAssertEqual(CalendarMath.availability([tomorrow], at: evening, calendar: prague), .free(next: nil))
    }

    // D8: a time on another day names the day.
    func testATimeTomorrowSaysTheDay() {
        var utc = Calendar(identifier: .gregorian); utc.timeZone = TimeZone(identifier: "UTC")!
        let late = utc.date(from: DateComponents(year: 2026, month: 11, day: 24, hour: 23))!
        XCTAssertFalse(CalendarMath.clock(late.addingTimeInterval(7_200), now: late, calendar: utc) == late.addingTimeInterval(7_200).formatted(date: .omitted, time: .shortened))
        XCTAssertEqual(CalendarMath.clock(late.addingTimeInterval(1_800), now: late, calendar: utc), late.addingTimeInterval(1_800).formatted(date: .omitted, time: .shortened))
    }

    func testDescribeBoundaries() {
        XCTAssertEqual(CalendarMath.describe(span(59.99, 90), at: now), "In 59 min: Standup")
        XCTAssertEqual(CalendarMath.describe(span(0.5, 30), at: now), "In 1 min: Standup")
        XCTAssertTrue(CalendarMath.describe(span(0, 30), at: now).hasPrefix("Now: Standup"))
        XCTAssertTrue(CalendarMath.describe(span(60, 90), at: now).hasPrefix("At "))
    }

    // D1/D6: a calendar named with someone's e-mail is theirs, unless it is the account's own.
    func testAnotherPersonsCalendarIsNeverYours() {
        XCTAssertTrue(CalendarMath.isSomeoneElses(title: "k@firma.cz", accountTitle: "me@gmail.com"))
        XCTAssertFalse(CalendarMath.isSomeoneElses(title: "me@gmail.com", accountTitle: "Me@Gmail.com "))
        XCTAssertFalse(CalendarMath.isSomeoneElses(title: "Work", accountTitle: "me@gmail.com"))
    }
}

@MainActor
final class CallerContactTests: XCTestCase {
    // D3: by number first; by name only when one contact has it; never the wrong person.
    func testTheCallerIsFoundByNumberOrAUniqueName() {
        let store = PhoneAppsStore()
        store.bind(to: "A", name: "A")
        var sent: [[String: Any]] = []
        store.send = { _, _, payload in sent.append(payload); return true }
        store.refresh("contacts")
        let contact: (Int, String, String) -> [String: Any] = { id, name, number in
            ["id": id, "name": name, "starred": false, "numbers": [["number": number, "label": "mobile"]], "emails": ["\(id)@x.cz"]] }
        store.receive(kind: "phone.page", data: try! JSONSerialization.data(withJSONObject: [
            "version": 1, "what": "contacts", "requestId": sent[0]["requestId"]!, "page": 0, "pages": 1,
            "items": [contact(1, "Jan Novák", "602118440"), contact(2, "Eva", "603000001"), contact(3, "Eva", "603000002")]]))
        XCTAssertEqual(store.contact(forCaller: "jan  novák", detail: "")?.id, 1)
        XCTAssertEqual(store.contact(forCaller: "Unknown", detail: "+420 602 118 440")?.id, 1)
        XCTAssertNil(store.contact(forCaller: "Eva", detail: ""), "two contacts named Eva: unsure, nothing")
        XCTAssertEqual(store.contact(forCaller: "Eva", detail: "603000002")?.id, 3)
    }
}

final class TelunAppLinkTests: XCTestCase {
    func testLaunchersAndLinksOpenOnlyKnownWindows() {
        XCTAssertEqual(TelunAppLink(URL(string: "telun://phone")!), .phone)
        XCTAssertEqual(TelunAppLink(URL(string: "telun://mode?toggle=bluetooth_only")!), .toggleBluetoothOnly) // PROD-57
        XCTAssertEqual(TelunAppLink(URL(string: "telun://mode?toggle=connection")!), .toggleConnection)
        XCTAssertNil(TelunAppLink(URL(string: "telun://mode?toggle=forget")!))
        XCTAssertEqual(TelunAppLink(URL(string: "TELUN://Messages")!), .messages(to: nil))
        XCTAssertEqual(TelunAppLink(URL(string: "telun://messages?to=%2B420%20602%20118%20440")!), .messages(to: normalizedPhoneNumber("+420 602 118 440")))
        XCTAssertEqual(TelunAppLink(URL(string: "telun://messages?to=javascript:alert(1)")!), .messages(to: nil))
        XCTAssertNil(TelunAppLink(URL(string: "telun://settings")!))
        XCTAssertNil(TelunAppLink(URL(string: "tel:602118440")!))
    }
}

private extension Result {
    var failureValue: Failure? { if case let .failure(error) = self { return error }; return nil }
}
