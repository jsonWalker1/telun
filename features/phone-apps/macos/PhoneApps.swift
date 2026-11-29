import AppKit
import Foundation

// PHONE & MESSAGES ON THE MAC (Labs, 2026-11-23): this Mac's copy of the routed phone's contacts,
// recent calls and SMS conversations, asked for with `phone.request` and answered in `phone.page`
// pages (features/phone-apps/android/PhoneAppsProtocol.kt). Memory only: nothing is written to disk,
// and it is cleared when the phone changes or the feature is turned off.

struct PhoneContact: Identifiable, Equatable {
    struct Number: Equatable, Hashable { let number: String; let label: String }
    let id: Int64
    let name: String
    let starred: Bool
    let numbers: [Number]
    let emails: [String]
}

struct PhoneCall: Identifiable, Equatable {
    enum Kind: String { case incoming, outgoing, missed, rejected, other }
    let id: Int64
    let number: String
    let name: String
    let kind: Kind
    let date: Date
    let duration: TimeInterval
    /// The SIM it went through (dual SIM), when the phone says.
    var subID: Int? = nil
}

/// One of the phone's active SIMs (dual SIM, 2026-11-24): its name as set on the phone and its colour.
struct PhoneSim: Identifiable, Equatable {
    var id: Int { subID }
    let subID: Int
    let slot: Int
    let name: String
    let color: String
    let defaultSMS: Bool
    let defaultVoice: Bool
}

struct PhoneThread: Identifiable, Equatable {
    var id: Int64 { threadID }
    let threadID: Int64
    let address: String
    let name: String
    let snippet: String
    let date: Date
    let unread: Int
}

/// A photo, GIF, voice note or video of an MMS: its part on the phone (negative: one this Mac is sending).
struct PhoneAttachment: Equatable, Hashable {
    let part: Int64
    let type: String
    let name: String

    enum Kind { case image, audio, video, other }
    var kind: Kind {
        if type.hasPrefix("image/") { return .image }
        if type.hasPrefix("audio/") { return .audio }
        if type.hasPrefix("video/") { return .video }
        return .other
    }

    /// What it is, in words (also what shows while it cannot be loaded).
    var label: String {
        switch kind {
        case .image: type == "image/gif" ? "GIF" : "Photo"
        case .audio: "Voice Message"
        case .video: "Video"
        case .other: type.contains("vcard") ? "Contact" : "Attachment"
        }
    }
}

struct PhoneMessage: Identifiable, Equatable {
    let id: Int64
    /// 0 for a text to a new number until the phone files it in a conversation (TLN-0012).
    var threadID: Int64
    let address: String
    let body: String
    let date: Date
    let sent: Bool
    var attachments: [PhoneAttachment] = []
    /// The SIM it came or went through (dual SIM), when the phone says.
    var subID: Int? = nil
    /// A text this Mac sent that the phone has not confirmed yet (or failed).
    var pending: PendingState? = nil
    enum PendingState: Equatable { case sending, failed(String) }
}

/// One `phone.page` as it arrives: bounded strings, at most a few hundred items.
struct PhoneAppsPage {
    let what: String
    let requestID: String
    let threadID: Int64?
    let page: Int
    let pages: Int
    let more: Bool
    /// Messages of this conversation only the phone's own app shows (Samsung hides some).
    let hidden: Int
    let error: String?
    let items: [[String: Any]]

    static func parse(_ data: Data) -> PhoneAppsPage? {
        guard data.count <= 60_000,
              let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              json["version"] as? Int == 1 else { return nil }
        let error = (json["error"] as? String).map { String($0.prefix(32)) }
        let what = (json["what"] as? String).map { String($0.prefix(16)) } ?? ""
        let requestID = (json["requestId"] as? String).map { String($0.prefix(64)) } ?? ""
        if error == nil, what.isEmpty || requestID.isEmpty { return nil }
        let items = ((json["items"] as? [Any]) ?? []).prefix(2_000).compactMap { $0 as? [String: Any] }
        return PhoneAppsPage(what: what, requestID: requestID, threadID: (json["threadId"] as? NSNumber)?.int64Value,
                             page: json["page"] as? Int ?? 0, pages: max(1, min(json["pages"] as? Int ?? 1, 200)),
                             more: json["more"] as? Bool ?? false, hidden: min(max(json["hidden"] as? Int ?? 0, 0), 10_000),
                             error: error, items: items)
    }
}

private func string(_ value: Any?, _ limit: Int) -> String { (value as? String).map { String($0.prefix(limit)) } ?? "" }
private func int64(_ value: Any?) -> Int64? { (value as? NSNumber)?.int64Value }
private func date(_ value: Any?) -> Date { Date(timeIntervalSince1970: TimeInterval(int64(value) ?? 0) / 1_000) }

/// One contact's whole card, read when it is opened (user 2026-11-25: as the phone shows it).
struct PhoneContactCard: Equatable {
    struct Labeled: Equatable, Hashable { let value: String; let label: String }
    let id: Int64
    let name: String
    var nickname = ""
    var company = ""
    var jobTitle = ""
    var numbers: [Labeled] = []
    var emails: [Labeled] = []
    var addresses: [Labeled] = []
    var events: [Labeled] = []
    var websites: [String] = []
    var note = ""
    var photo: Data?
}

enum PhoneAppsParse {
    static func card(_ item: [String: Any]) -> PhoneContactCard? {
        guard let id = int64(item["id"]) else { return nil }
        func labeled(_ key: String, _ field: String, _ limit: Int, max: Int) -> [PhoneContactCard.Labeled] {
            ((item[key] as? [[String: Any]]) ?? []).prefix(max).compactMap { entry in
                let value = string(entry[field], limit)
                return value.isEmpty ? nil : PhoneContactCard.Labeled(value: value, label: string(entry["label"], 24))
            }
        }
        var card = PhoneContactCard(id: id, name: string(item["name"], 128))
        card.nickname = string(item["nickname"], 64)
        card.company = string(item["company"], 128)
        card.jobTitle = string(item["jobTitle"], 128)
        card.numbers = labeled("numbers", "number", 32, max: 8)
        card.emails = labeled("emails", "email", 128, max: 6)
        card.addresses = labeled("addresses", "address", 300, max: 4)
        card.events = labeled("events", "date", 16, max: 4)
        card.websites = ((item["websites"] as? [Any]) ?? []).prefix(4).compactMap { ($0 as? String).map { String($0.prefix(200)) } }
        card.note = string(item["note"], 1_000)
        // Only a small image is accepted (the phone sends its contact thumbnail).
        card.photo = (item["photo"] as? String).flatMap { $0.count <= 16_400 ? Data(base64Encoded: $0) : nil }
            .flatMap { NSImage(data: $0) != nil ? $0 : nil }
        return card
    }

    static func contact(_ item: [String: Any]) -> PhoneContact? {
        guard let id = int64(item["id"]) else { return nil }
        let numbers = ((item["numbers"] as? [[String: Any]]) ?? []).prefix(6).compactMap { n -> PhoneContact.Number? in
            let number = string(n["number"], 32)
            return number.isEmpty ? nil : PhoneContact.Number(number: number, label: string(n["label"], 24))
        }
        guard !numbers.isEmpty else { return nil }
        let emails = ((item["emails"] as? [Any]) ?? []).prefix(4).compactMap { ($0 as? String).map { String($0.prefix(128)).lowercased() } }
        return PhoneContact(id: id, name: string(item["name"], 128), starred: item["starred"] as? Bool ?? false,
                            numbers: numbers, emails: emails)
    }

    static func call(_ item: [String: Any]) -> PhoneCall? {
        guard let id = int64(item["id"]) else { return nil }
        return PhoneCall(id: id, number: string(item["number"], 32), name: string(item["name"], 128),
                         kind: PhoneCall.Kind(rawValue: string(item["type"], 16)) ?? .other, date: date(item["date"]),
                         duration: TimeInterval(int64(item["duration"]) ?? 0), subID: subID(item))
    }

    static func subID(_ item: [String: Any]) -> Int? { (item["subId"] as? Int).flatMap { $0 >= 0 ? $0 : nil } }

    static func sim(_ item: [String: Any]) -> PhoneSim? {
        guard let id = subID(item) else { return nil }
        let color = string(item["color"], 7)
        return PhoneSim(subID: id, slot: item["slot"] as? Int ?? 0, name: string(item["name"], 32),
                        color: color.range(of: "^#[0-9A-Fa-f]{6}$", options: .regularExpression) != nil ? color : "#8E8E93",
                        defaultSMS: item["defaultSms"] as? Bool ?? false, defaultVoice: item["defaultVoice"] as? Bool ?? false)
    }

    static func thread(_ item: [String: Any]) -> PhoneThread? {
        guard let id = int64(item["threadId"]) else { return nil }
        return PhoneThread(threadID: id, address: string(item["address"], 64), name: string(item["name"], 128),
                           snippet: string(item["snippet"], 160), date: date(item["date"]), unread: Int(int64(item["unread"]) ?? 0))
    }

    static func message(_ item: [String: Any]) -> PhoneMessage? {
        guard let id = int64(item["id"]), let thread = int64(item["threadId"]) else { return nil }
        let attachments = ((item["attachments"] as? [Any]) ?? []).prefix(10).compactMap { value -> PhoneAttachment? in
            guard let a = value as? [String: Any], let part = int64(a["part"]), part > 0 else { return nil }
            return PhoneAttachment(part: part, type: string(a["type"], 64).lowercased(), name: string(a["name"], 64))
        }
        return PhoneMessage(id: id, threadID: thread, address: string(item["address"], 64), body: string(item["body"], 8_000),
                            date: date(item["date"]), sent: item["sent"] as? Bool ?? false, attachments: attachments,
                            subID: subID(item))
    }
}

/// For matching a number in different formats: its last 9 digits. A sender with no digits
/// ("Vodafone", a bank) is its own name, never "" (which would make every such sender one).
func phoneNumberKey(_ number: String) -> String {
    let digits = number.filter(\.isNumber)
    if digits.isEmpty { return "name:" + number.trimmingCharacters(in: .whitespaces).lowercased() }
    return String(digits.suffix(9))
}

@MainActor
final class PhoneAppsStore: ObservableObject {
    enum Status: Equatable { case idle, loading, ready, off, permission, unavailable, failed, noAnswer, wifiOnly, linkNoAnswer, notAllowed }

    /// A phone with an older Telun ignores these requests: say so instead of loading forever.
    static let answerTimeout: TimeInterval = 10
    /// Over the BLE link contacts and the call log come in up to 25 small pages: they take longer.
    static let linkAnswerTimeout: TimeInterval = 45

    @Published private(set) var contacts: [PhoneContact] = []
    /// Whole cards of the contacts opened here (memory only, like everything of the phone's).
    @Published private(set) var cards: [Int64: PhoneContactCard] = [:]
    @Published private(set) var calls: [PhoneCall] = []
    @Published private(set) var threads: [PhoneThread] = []
    @Published private(set) var messages: [Int64: [PhoneMessage]] = [:]
    @Published private(set) var hasEarlier: Set<Int64> = []
    /// The phone's active SIMs; a choice shows only with two or more.
    @Published private(set) var sims: [PhoneSim] = []
    var dualSIM: Bool { sims.count >= 2 }
    func sim(_ subID: Int?) -> PhoneSim? { subID.flatMap { id in sims.first { $0.subID == id } } }
    /// Per conversation: how many messages only the phone shows (from its newest page).
    @Published private(set) var hiddenCount: [Int64: Int] = [:]
    @Published private(set) var status: [String: Status] = [:]
    /// The phone's name, for titles ("Galaxy S23").
    @Published var phoneName = "Phone"

    /// Sends a message to exactly this phone (its session, else its BLE link); false when it is not
    /// connected. Never another phone (review 2026-11-24, F1).
    var send: (_ phone: String, _ kind: String, _ payload: [String: Any]) -> Bool = { _, _, _ in false }
    /// Whether the phone is reached over its session (Wi-Fi); over its BLE link alone the phone sends
    /// everything comes in small pages (user 2026-11-25: contacts and the call log too); attachments
    /// and contact photos still need Wi-Fi.
    var onWifi: (_ phone: String) -> Bool = { _ in true }
    /// The phone the windows show, chosen on purpose (ux 2026-11-24): a card, a notification, the
    /// picker, or the first one. Routing never changes it; the store holds that one phone's data.
    @Published private(set) var boundPhone: String?
    /// Unsent text per phone and conversation (by number), kept when you go back or switch phones.
    private var draftsByPhone: [String: [String: String]] = [:]
    var drafts: [String: String] {
        get { boundPhone.flatMap { draftsByPhone[$0] } ?? [:] }
        set { if let boundPhone { draftsByPhone[boundPhone] = newValue } }
    }
    /// A text or photo is on its way: the picker keeps the phone until it is answered.
    var isSending: Bool { outgoing.contains { entry in messages[entry.value.threadID]?.first { $0.id == entry.value.localID }?.pending == .sending } }
    /// The conversation last opened here: a change on the phone refreshes it and the list only (F10).
    private var openThread: Int64?
    /// Whether a Phone or Messages window is on screen; closed, a change waits for the next open (F10).
    var windowsVisible: () -> Bool = { true }
    private var staleWhileHidden = false
    /// Telun cannot mark texts read on the phone, so a conversation opened here counts as seen here.
    @Published private(set) var seen: [Int64: Date] = [:]

    func markSeen(_ thread: PhoneThread) { seen[thread.threadID] = thread.date; openThread = thread.threadID }

    /// Unread as this Mac shows it: the phone's count until the conversation was opened here.
    func unread(_ thread: PhoneThread) -> Int {
        guard let seenAt = seen[thread.threadID], seenAt >= thread.date else { return thread.unread }
        return 0
    }

    /// Shows [phone] from now on; another phone starts empty (QA D3). Drafts stay with their phone.
    func bind(to phone: String, name: String) {
        phoneName = name
        guard phone != boundPhone else { return }
        reset(keepingDrafts: true)
        boundPhone = phone
    }

    func forgetDrafts(of phone: String) { draftsByPhone[phone] = nil }

    /// TLN-0019: the picker chose another phone. Each view reads only when it appears, so the open
    /// windows stayed empty after a switch (also back to the first phone); they are read again here.
    func reloadForNewPhone() {
        refresh("sims")
        refresh("contacts")
        refresh("calls")
        refresh("threads")
    }

    /// The windows were opened again: what changed while they were closed is read now.
    func windowsShown() {
        guard staleWhileHidden else { return }
        staleWhileHidden = false
        refreshAfterChange()
    }

    /// Without an answer the radio's fate is unknown; "Sending…" must not stay forever (QA D2).
    static let sendTimeout: TimeInterval = 90

    private var pending: [String: (what: String, threadID: Int64?, before: Bool, pages: [Int: [[String: Any]]])] = [:]
    private var outgoing: [String: (threadID: Int64, localID: Int64)] = [:]
    private var nextLocalID: Int64 = -1

    func status(of what: String) -> Status { status[what] ?? .idle }

    /// Forgets everything (another phone, the phone forgotten, or the feature turned off).
    func reset(keepingDrafts: Bool = false) {
        contacts = []; cards = [:]; calls = []; threads = []; messages = [:]; hasEarlier = []; status = [:]
        pending = [:]; outgoing = [:]; seen = [:]; openThread = nil; staleWhileHidden = false
        if !keepingDrafts { draftsByPhone = [:]; boundPhone = nil }
        media = [:]; mediaStatus = [:]; mediaOrder = []; mediaRequests = [:]; hiddenCount = [:]; sims = []
    }

    // MARK: The call in progress (the Phone window's in-call screen)

    /// A call the phone reports (the same one the notch shows), or nil.
    @Published private(set) var call: RemoteCallStatus?
    /// When the shown call was first seen in progress, for its timer.
    @Published private(set) var callStartedAt: Date?
    /// A number dialled from the Phone window, until the phone reports the call (or does not).
    @Published private(set) var dialing: Dialing?
    struct Dialing: Equatable {
        let number: String
        let since: Date
        var failed: String?
    }
    /// Without a call reported by then, the window says so instead of "Calling…" forever.
    static let dialTimeout: TimeInterval = 20

    func callChanged(_ new: RemoteCallStatus?) {
        if let new {
            dialing = nil
            let sameCall = call?.notificationID == new.notificationID && call?.deviceID == new.deviceID
            if new.type == "ongoing" && (!sameCall || callStartedAt == nil) { callStartedAt = Date() }
            if new.type != "ongoing" { callStartedAt = nil }
        } else {
            callStartedAt = nil
        }
        call = new
    }

    func startedDialing(_ number: String) {
        let started = Dialing(number: number, since: Date())
        dialing = started
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.dialTimeout) { [weak self] in
            guard let self, self.call == nil, self.dialing?.since == started.since else { return }
            self.dialing?.failed = "Your phone didn't start the call. Check that it is connected and Calls are on."
        }
    }

    func dismissDialing() { dialing = nil }

    // MARK: Photos, voice notes, videos (MMS; over Wi-Fi only, in memory only)

    /// An attachment's bytes once loaded (negative parts: what this Mac is sending).
    @Published private(set) var media: [Int64: Data] = [:]
    @Published private(set) var mediaStatus: [Int64: Status] = [:]
    private var mediaOrder: [Int64] = []
    private var mediaRequests: [String: (part: Int64, count: Int, pieces: [Int: Data])] = [:]
    static let mediaMemoryBytes = 80_000_000
    static let maxMediaBytes = 5_000_000
    /// The carrier's MMS limit as the phone last said it; 300 kB until then (the usual one).
    @Published private(set) var mmsLimit = 300 * 1_024

    func loadMedia(_ part: Int64) {
        guard part > 0, media[part] == nil, mediaStatus[part] != .loading else { return }
        guard let phone = boundPhone else { mediaStatus[part] = .unavailable; return }
        guard onWifi(phone) else { mediaStatus[part] = .wifiOnly; return }
        let requestID = UUID().uuidString.lowercased()
        mediaRequests[requestID] = (part, 0, [:])
        mediaStatus[part] = .loading
        guard send(phone, "phone.request", ["version": 1, "what": "media", "requestId": requestID, "part": part]) else {
            mediaRequests[requestID] = nil
            mediaStatus[part] = .unavailable
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 60) { [weak self] in
            guard let self, self.mediaRequests.removeValue(forKey: requestID) != nil, self.mediaStatus[part] == .loading else { return }
            self.mediaStatus[part] = .noAnswer
        }
    }

    func retryMedia(_ part: Int64) {
        mediaStatus[part] = nil
        loadMedia(part)
    }

    private func keepMedia(_ part: Int64, _ data: Data) {
        media[part] = data
        mediaStatus[part] = .ready
        mediaOrder.removeAll { $0 == part }
        mediaOrder.append(part)
        // The least recently loaded go first; what this Mac is sending stays until it is sent.
        while media.values.reduce(0, { $0 + $1.count }) > Self.mediaMemoryBytes,
              let oldest = mediaOrder.first(where: { $0 > 0 && $0 != part }) {
            mediaOrder.removeAll { $0 == oldest }
            media[oldest] = nil
            mediaStatus[oldest] = nil
        }
    }

    private func receiveMedia(_ json: [String: Any]) {
        guard let requestID = json["requestId"] as? String, var request = mediaRequests[requestID],
              (json["part"] as? NSNumber)?.int64Value == request.part,
              let index = json["index"] as? Int, let count = json["count"] as? Int, (1...250).contains(count), (0..<count).contains(index),
              request.count == 0 || request.count == count,
              let encoded = json["data"] as? String, let piece = Data(base64Encoded: encoded) else { return }
        request.count = count
        request.pieces[index] = piece
        guard request.pieces.values.reduce(0, { $0 + $1.count }) <= Self.maxMediaBytes else {
            mediaRequests[requestID] = nil
            mediaStatus[request.part] = .failed
            return
        }
        guard request.pieces.count == count else { mediaRequests[requestID] = request; return }
        mediaRequests[requestID] = nil
        keepMedia(request.part, (0..<count).reduce(into: Data()) { $0.append(request.pieces[$1]!) })
    }

    /// Raw bytes per `mms.chunk` (base64 in JSON, then encrypted, stays under one 64 KiB frame).
    static let mmsChunkBytes = 24_000

    /// Sends a photo, GIF, voice note or video (with [text]) as an MMS; it shows at once as "Sending…".
    func sendAttachment(_ data: Data, type: String, name: String, text: String, to address: String, threadID: Int64?, subID: Int? = nil) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !data.isEmpty, data.count <= 2_000_000, text.utf16.count <= Self.maxBodyUnits, let phone = boundPhone else { return }
        let clientID = UUID().uuidString.lowercased()
        let thread = threadID ?? 0
        let localID = nextLocalID
        nextLocalID -= 1
        keepMedia(localID, data)
        let attachment = PhoneAttachment(part: localID, type: type, name: name)
        messages[thread, default: []].insert(PhoneMessage(id: localID, threadID: thread, address: address, body: text, date: Date(),
                                                          sent: true, attachments: [attachment], subID: subID, pending: .sending), at: 0)
        outgoing[clientID] = (thread, localID)
        guard onWifi(phone) else { markOutgoing(clientID, failed: "Photos and voice messages need Wi‑Fi"); return }
        var header: [String: Any] = ["version": 1, "address": address, "body": text, "clientId": clientID,
                                     "type": type, "name": name, "size": data.count]
        if let subID { header["subId"] = subID }
        var ok = send(phone, "mms.send", header)
        var index = 0
        var offset = 0
        while ok && offset < data.count {
            let piece = data.subdata(in: offset..<min(data.count, offset + Self.mmsChunkBytes))
            ok = send(phone, "mms.chunk", ["version": 1, "clientId": clientID, "index": index, "data": piece.base64EncodedString()])
            index += 1
            offset += piece.count
        }
        if !ok { markOutgoing(clientID, failed: "\(phoneName) is not connected"); return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 180) { [weak self] in
            guard let self, let (thread, localID) = self.outgoing[clientID],
                  self.messages[thread]?.first(where: { $0.id == localID })?.pending == .sending else { return }
            self.markOutgoing(clientID, failed: Self.sendFailure("unknown", phone: self.phoneName))
        }
    }

    /// TLN-0020: told when a list is asked for with no phone bound (nothing can be sent).
    var noPhoneBound: ((String) -> Void)?

    func refresh(_ what: String, threadID: Int64? = nil, before: Date? = nil) {
        guard let phone = boundPhone else { noPhoneBound?(what); status[key(what, threadID)] = .unavailable; return }
        let requestID = UUID().uuidString.lowercased()
        var payload: [String: Any] = ["version": 1, "what": what, "requestId": requestID]
        if let threadID { payload["threadId"] = threadID }
        if let before { payload["before"] = Int64(before.timeIntervalSince1970 * 1_000) }
        pending = pending.filter { $0.value.what != what || $0.value.threadID != threadID }
        pending[requestID] = (what, threadID, before != nil, [:])
        if status(of: key(what, threadID)) != .ready { status[key(what, threadID)] = .loading }
        if !send(phone, "phone.request", payload) {
            pending[requestID] = nil
            status[key(what, threadID)] = .unavailable
            return
        }
        let statusKey = key(what, threadID)
        DispatchQueue.main.asyncAfter(deadline: .now() + (onWifi(phone) ? Self.answerTimeout : Self.linkAnswerTimeout)) { [weak self] in
            guard let self, self.pending[requestID] != nil else { return }
            self.pending[requestID] = nil
            if self.status[statusKey] == .loading { self.status[statusKey] = self.onWifi(phone) ? .noAnswer : .linkNoAnswer }
        }
    }

    /// A contact's whole card, read again each time it is opened (it may have changed on the phone).
    func loadCard(_ contactID: Int64) {
        guard let phone = boundPhone else { return }
        let requestID = UUID().uuidString.lowercased()
        pending = pending.filter { $0.value.what != "contact" || $0.value.threadID != contactID }
        pending[requestID] = ("contact", contactID, false, [:])
        if cards[contactID] == nil { status[key("contact", contactID)] = .loading }
        guard send(phone, "phone.request", ["version": 1, "what": "contact", "requestId": requestID, "contactId": contactID]) else {
            pending[requestID] = nil
            status[key("contact", contactID)] = .unavailable
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + (onWifi(phone) ? Self.answerTimeout : Self.linkAnswerTimeout)) { [weak self] in
            guard let self, self.pending.removeValue(forKey: requestID) != nil else { return }
            if self.status[self.key("contact", contactID)] == .loading { self.status[self.key("contact", contactID)] = .noAnswer }
        }
    }

    func loadEarlier(threadID: Int64) {
        guard let oldest = messages[threadID]?.filter({ $0.pending == nil }).map(\.date).min() else { return }
        refresh("messages", threadID: threadID, before: oldest)
    }

    private func key(_ what: String, _ threadID: Int64?) -> String { threadID.map { "\(what):\($0)" } ?? what }

    /// Sends a text; it shows in the conversation at once as "Sending…".
    func sendText(_ body: String, to address: String, threadID: Int64?, subID: Int? = nil) {
        let text = body.trimmingCharacters(in: .whitespacesAndNewlines)
        // F6: counted as the phone counts (UTF-16), one rule on both sides.
        guard !text.isEmpty, text.utf16.count <= Self.maxBodyUnits, let phone = boundPhone else { return }
        let clientID = UUID().uuidString.lowercased()
        let thread = threadID ?? 0
        let localID = nextLocalID
        nextLocalID -= 1
        let message = PhoneMessage(id: localID, threadID: thread, address: address, body: text, date: Date(), sent: true, subID: subID, pending: .sending)
        messages[thread, default: []].insert(message, at: 0)
        outgoing[clientID] = (thread, localID)
        var payload: [String: Any] = ["version": 1, "address": address, "body": text, "clientId": clientID]
        if let subID { payload["subId"] = subID }
        if !send(phone, "sms.send", payload) {
            markOutgoing(clientID, failed: "\(phoneName) is not connected")
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.sendTimeout) { [weak self] in
            guard let self, let (thread, localID) = self.outgoing[clientID],
                  self.messages[thread]?.first(where: { $0.id == localID })?.pending == .sending else { return }
            self.markOutgoing(clientID, failed: Self.sendFailure("unknown", phone: self.phoneName))
        }
    }

    static let maxBodyUnits = 2_000

    /// "Try Again" on a text that was not delivered: it goes again as a new text.
    func retry(_ message: PhoneMessage) {
        guard case .failed = message.pending else { return }
        messages[message.threadID]?.removeAll { $0.id == message.id }
        let threadID = message.threadID == 0 ? nil : message.threadID
        if let attachment = message.attachments.first, let data = media[attachment.part] {
            media[attachment.part] = nil
            sendAttachment(data, type: attachment.type, name: attachment.name, text: message.body, to: message.address,
                           threadID: threadID, subID: message.subID)
            return
        }
        sendText(message.body, to: message.address, threadID: threadID, subID: message.subID)
    }

    private func markOutgoing(_ clientID: String, failed: String?) {
        guard let (thread, localID) = outgoing[clientID] else { return }
        guard var list = messages[thread], let index = list.firstIndex(where: { $0.id == localID }) else { return }
        if let failed {
            list[index].pending = .failed(failed)
        } else {
            // Sent: it stays as sent until the phone's own copy arrives with the refresh.
            list[index].pending = nil
        }
        messages[thread] = list
        if failed == nil { outgoing[clientID] = nil }
    }

    // MARK: From the phone

    func receive(kind: String, data: Data) {
        switch kind {
        case "phone.page":
            guard let page = PhoneAppsPage.parse(data) else { return }
            receive(page)
        case "phone.changed":
            guard let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return }
            guard let what = json["what"] as? String, what == "messages" || what == "calls" else { return }
            // F10: closed windows read nothing now, only when they open again.
            guard windowsVisible() else { staleWhileHidden = true; return }
            if what == "calls" { refresh("calls") } else { refreshMessages() }
        case "sms.sent":
            guard let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                  let clientID = json["clientId"] as? String else { return }
            let ok = json["ok"] as? Bool ?? false
            if let max = json["max"] as? Int, (50_000...10_000_000).contains(max) { mmsLimit = max }
            markOutgoing(clientID, failed: ok ? nil : Self.sendFailure(json["error"] as? String, limit: mmsLimit, phone: phoneName))
        case "phone.media":
            guard let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return }
            receiveMedia(json)
        default:
            return
        }
    }

    static func sendFailure(_ error: String?, limit: Int = 300 * 1_024, phone: String = "your phone") -> String {
        switch error {
        case "too_large": "Too large for an MMS (your carrier allows \(limit / 1_024) kB)"
        case "too_long": "Too long for a text (\(maxBodyUnits) characters at most)"
        case "off": "Not sent. Phone & Messages is off on \(phone): Telun ▸ Settings ▸ Labs."
        case "not_allowed": "Not sent. This Mac isn't allowed on \(phone): Telun ▸ Settings ▸ Labs."
        case "permission": "Telun on your phone can't send texts. On your phone: Settings ▸ Apps ▸ Telun ▸ Permissions"
        case "invalid": "Not a number that can get a text"
        case "sim": "That SIM isn't active on your phone"
        case "duplicate": "Already sent"
        // F7: no answer from the radio; it may still go out, so no blind Try Again.
        case "unknown", "timeout": "Not confirmed. Check Messages on \(phone) before sending again."
        default: "Not sent"
        }
    }

    /// A text whose fate is unknown is never sent again from here (F7).
    static func canRetry(_ failure: String) -> Bool { !failure.hasPrefix("Not confirmed") && failure != "Already sent" }

    private func refreshAfterChange() {
        refresh("calls")
        refreshMessages()
    }

    private func refreshMessages() {
        refresh("threads")
        if let openThread, openThread > 0, messages[openThread] != nil { refresh("messages", threadID: openThread) }
    }

    private func receive(_ page: PhoneAppsPage) {
        if page.error != nil, let request = mediaRequests.removeValue(forKey: page.requestID) {
            mediaStatus[request.part] = .failed
            return
        }
        if let error = page.error {
            let state: Status = switch error {
            case "off": .off; case "permission": .permission; case "wifi": .wifiOnly; case "not_allowed": .notAllowed
            case "busy": .noAnswer
            default: .failed
            }
            // F3: the request says which list or conversation this was, also when the phone did not.
            if let request = pending.removeValue(forKey: page.requestID) {
                status[key(request.what, request.threadID)] = state
            } else if page.what.isEmpty || ["off", "not_allowed", "permission"].contains(error) {
                status = status.mapValues { $0 == .loading ? state : $0 }
            } else {
                status[key(page.what, page.threadID)] = state
            }
            return
        }
        guard var request = pending[page.requestID], request.what == page.what else { return }
        request.pages[page.page] = page.items
        pending[page.requestID] = request
        if page.page == 0, page.what == "messages", !request.before, let threadID = request.threadID { hiddenCount[threadID] = page.hidden }
        guard request.pages.count == page.pages else { return }
        pending[page.requestID] = nil
        let items = (0..<page.pages).flatMap { request.pages[$0] ?? [] }
        apply(what: page.what, threadID: request.threadID, earlier: request.before, items: items, more: page.more)
    }

    private func apply(what: String, threadID: Int64?, earlier: Bool, items: [[String: Any]], more: Bool) {
        switch what {
        case "contacts": contacts = items.compactMap(PhoneAppsParse.contact)
        case "calls": calls = items.compactMap(PhoneAppsParse.call)
        case "sims": sims = items.prefix(4).compactMap(PhoneAppsParse.sim)
        case "contact":
            // threadID carries the contact's id for this request (see loadCard).
            guard let contactID = threadID else { return }
            if let card = items.first.flatMap(PhoneAppsParse.card), card.id == contactID { cards[contactID] = card } else { cards[contactID] = nil }
        case "threads":
            let incoming = items.compactMap(PhoneAppsParse.thread)
            // Over the BLE link only the newest conversations come: the older ones shown stay.
            threads = more ? Self.mergeThreads(existing: threads, incoming: incoming) : incoming
        case "messages":
            guard let threadID else { return }
            let incoming = items.compactMap(PhoneAppsParse.message)
            // TLN-0012: a text to a new number waits in thread 0 until the phone files it; it joins
            // its conversation here, so the phone's copy confirms it instead of showing it twice.
            let joining = adoptWaitingTexts(into: threadID, addresses: Set(incoming.map { phoneNumberKey($0.address) }))
            messages[threadID] = Self.merge(existing: (messages[threadID] ?? []) + joining, incoming: incoming, earlier: earlier)
            // A sent photo the phone's copy now stands for: its local bytes go.
            let shown = Set(messages.values.flatMap { $0.flatMap(\.attachments) }.map(\.part))
            for part in media.keys where part < 0 && !shown.contains(part) { media[part] = nil; mediaStatus[part] = nil }
            if more { hasEarlier.insert(threadID) } else if earlier || incoming.count < 60 { hasEarlier.remove(threadID) }
        default: return
        }
        status[key(what, threadID)] = .ready
    }

    /// Moves the texts waiting in thread 0 for one of [addresses] into [threadID] (sent ones keep
    /// tracking their outcome there).
    private func adoptWaitingTexts(into threadID: Int64, addresses: Set<String>) -> [PhoneMessage] {
        guard threadID != 0, var waiting = messages[0], !addresses.isEmpty else { return [] }
        let joining = waiting.filter { addresses.contains(phoneNumberKey($0.address)) }.map { message -> PhoneMessage in
            var moved = message
            moved.threadID = threadID
            return moved
        }
        guard !joining.isEmpty else { return [] }
        waiting.removeAll { addresses.contains(phoneNumberKey($0.address)) }
        messages[0] = waiting.isEmpty ? nil : waiting
        let ids = Set(joining.map(\.id))
        for (clientID, entry) in outgoing where entry.threadID == 0 && ids.contains(entry.localID) {
            outgoing[clientID] = (threadID, entry.localID)
        }
        return joining
    }

    /// The newest conversations replace their copies; older ones not in this page stay, newest first.
    static func mergeThreads(existing: [PhoneThread], incoming: [PhoneThread]) -> [PhoneThread] {
        let oldest = incoming.map(\.date).min() ?? .distantFuture
        let ids = Set(incoming.map(\.threadID))
        return incoming + existing.filter { !ids.contains($0.threadID) && $0.date < oldest }
    }

    /// Newest first. A refresh replaces the newest page and keeps older pages loaded before; a sent
    /// text still "Sending…" stays until the phone's copy of it (same body, sent, close in time) shows up.
    static func merge(existing: [PhoneMessage], incoming: [PhoneMessage], earlier: Bool) -> [PhoneMessage] {
        let confirmed = existing.filter { $0.pending == nil }
        var result: [PhoneMessage]
        if earlier {
            result = confirmed + incoming.filter { message in !confirmed.contains { $0.id == message.id } }
        } else {
            let oldestIncoming = incoming.map(\.date).min() ?? .distantFuture
            result = incoming + confirmed.filter { message in
                message.date < oldestIncoming && !incoming.contains { $0.id == message.id }
            }
        }
        // Each copy from the phone confirms at most one local text, the closest one in time (QA D5).
        var unclaimed = incoming.filter(\.sent)
        let local = existing.filter { $0.pending != nil || $0.id < 0 }.sorted { $0.date < $1.date }.filter { message in
            if case .failed = message.pending { return true }
            let candidates = unclaimed.indices.filter {
                unclaimed[$0].body == message.body && unclaimed[$0].date >= message.date.addingTimeInterval(-60)
                    && unclaimed[$0].date.timeIntervalSince(message.date) < 600
            }
            guard let best = candidates.min(by: { abs(unclaimed[$0].date.timeIntervalSince(message.date)) < abs(unclaimed[$1].date.timeIntervalSince(message.date)) }) else { return true }
            unclaimed.remove(at: best)
            return false
        }
        result = (local + result.filter { $0.id >= 0 })
        return result.sorted { $0.date > $1.date }
    }

    // MARK: Lookups

    /// QA D3: the contact a call is from: by number first, else by a name that only one contact has
    /// (case and spaces aside); nil when unsure, never the wrong person.
    func contact(forCaller caller: String, detail: String) -> PhoneContact? {
        if let byNumber = contact(forNumber: caller) ?? contact(forNumber: detail) { return byNumber }
        let wanted = caller.lowercased().split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard !wanted.isEmpty else { return nil }
        let named = contacts.filter { $0.name.lowercased().split(whereSeparator: \.isWhitespace).joined(separator: " ") == wanted }
        return named.count == 1 ? named[0] : nil
    }

    func contact(forNumber number: String) -> PhoneContact? {
        let key = phoneNumberKey(number)
        guard !key.hasPrefix("name:") else { return nil }
        return contacts.first { $0.numbers.contains { phoneNumberKey($0.number) == key } }
    }

    func displayName(forNumber number: String, fallback: String = "") -> String {
        if let name = contact(forNumber: number)?.name, !name.isEmpty { return name }
        return fallback.isEmpty ? number : fallback
    }

    func thread(forNumber number: String) -> PhoneThread? {
        let key = phoneNumberKey(number)
        return threads.first { phoneNumberKey($0.address) == key }
    }
}
