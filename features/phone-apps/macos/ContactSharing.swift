import AppKit
import CoreImage
import CoreTransferable
import SwiftUI
import UniformTypeIdentifiers

/// A phone contact as a vCard 3.0, for the QR code, Share…, Save and Add to Contacts (PROD-67).
/// Built from the whole card once the phone sent it, otherwise from what the list knows.
enum ContactVCard {
    /// What fits in a QR code a phone camera still reads well (binary mode, correction M).
    static let qrLimit = 1_200

    static func make(_ contact: PhoneContact, card: PhoneContactCard?, qr: Bool = false) -> String {
        let numbers = card.map(\.numbers).flatMap { $0.isEmpty ? nil : $0 } ?? contact.numbers.map { .init(value: $0.number, label: $0.label) }
        let emails = card.map(\.emails).flatMap { $0.isEmpty ? nil : $0 } ?? contact.emails.map { .init(value: $0, label: "") }
        var lines = ["BEGIN:VCARD", "VERSION:3.0", "N:\(escape(contact.name));;;;", "FN:\(escape(contact.name))"]
        for number in numbers { lines.append("TEL\(type(number.label, phone: true)):\(escape(number.value))") }
        for email in emails { lines.append("EMAIL\(type(email.label, phone: false)):\(escape(email.value))") }
        if let card {
            if !card.company.isEmpty { lines.append("ORG:\(escape(card.company))") }
            if !card.jobTitle.isEmpty { lines.append("TITLE:\(escape(card.jobTitle))") }
            if !qr {
                if !card.nickname.isEmpty { lines.append("NICKNAME:\(escape(card.nickname))") }
                // The phone sends an address as one line; it goes in the street part, as Contacts does with pasted ones.
                for address in card.addresses { lines.append("ADR\(type(address.label, phone: false)):;;\(escape(address.value));;;;") }
                if let birthday = card.events.first(where: { $0.label == "birthday" }) { lines.append("BDAY:\(escape(birthday.value))") }
                for site in card.websites { lines.append("URL:\(escape(site))") }
                if !card.note.isEmpty { lines.append("NOTE:\(escape(card.note))") }
                if let photo = card.photo, NSImage(data: photo) != nil {
                    lines.append("PHOTO;ENCODING=b;TYPE=\(photo.starts(with: [0x89, 0x50]) ? "PNG" : "JPEG"):\(photo.base64EncodedString())")
                }
            }
        }
        lines.append("END:VCARD")
        return lines.joined(separator: "\r\n") + "\r\n"
    }

    /// The QR code's text: name, numbers, e-mails, company and title; nil when even that is too long.
    static func qrPayload(_ contact: PhoneContact, card: PhoneContactCard?) -> String? {
        let text = make(contact, card: card, qr: true)
        return text.utf8.count <= qrLimit ? text : nil
    }

    /// "Jana Nováková.vcf": the name without characters a file name cannot have.
    static func fileName(_ name: String) -> String {
        let cleaned = name.components(separatedBy: CharacterSet(charactersIn: "/\\:?*\"<>|").union(.controlCharacters)).joined()
            .trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: ".")))
        return (cleaned.isEmpty ? "Contact" : String(cleaned.prefix(80))) + ".vcf"
    }

    static func escape(_ value: String) -> String {
        value.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: ";", with: "\\;")
            .replacingOccurrences(of: ",", with: "\\,").replacingOccurrences(of: "\r\n", with: "\\n")
            .replacingOccurrences(of: "\n", with: "\\n").replacingOccurrences(of: "\r", with: "\\n")
    }

    /// The phone's label (in the phone's language, English and Czech) as a vCard TYPE, or none.
    private static func type(_ label: String, phone: Bool) -> String {
        let l = label.lowercased()
        func has(_ words: String...) -> Bool { words.contains { l.contains($0) } }
        if phone, has("mobile", "cell", "mobil") { return ";TYPE=CELL" }
        if has("work", "prác", "prac", "zaměst") { return ";TYPE=WORK" }
        if has("home", "domů", "domov", "doma") { return ";TYPE=HOME" }
        return ""
    }
}

enum ContactQRCode {
    /// The vCard as a crisp black-on-white QR code (quiet zone included), or nil when it cannot be made.
    static func image(_ payload: String, side: CGFloat = 240) -> NSImage? {
        guard let filter = CIFilter(name: "CIQRCodeGenerator") else { return nil }
        filter.setValue(Data(payload.utf8), forKey: "inputMessage")
        filter.setValue("M", forKey: "inputCorrectionLevel")
        guard let output = filter.outputImage else { return nil }
        let scale = max(1, (side / output.extent.width).rounded(.down))
        let scaled = output.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let rep = NSCIImageRep(ciImage: scaled)
        let image = NSImage(size: rep.size)
        image.addRepresentation(rep)
        return image
    }
}

/// A vCard dragged out of the card (Finder, Mail, Messages): written only when it is dropped.
struct ContactVCardFile: Transferable {
    let name: String
    let text: String

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .vCard) { file in
            SentTransferredFile(try ContactVCardFiles.write(file.text, name: file.name))
        }
        .suggestedFileName { ContactVCardFiles.fileName($0.name) }
    }
}

/// vCards handed to Share…, Contacts or a drop live in one temporary folder and are deleted a few
/// minutes later: Telun keeps nothing of the phone on disk (README), only what you just shared.
enum ContactVCardFiles {
    static let folder = FileManager.default.temporaryDirectory.appendingPathComponent("Telun vCards", isDirectory: true)
    static let lifetime: TimeInterval = 300

    static func fileName(_ name: String) -> String { ContactVCard.fileName(name) }

    static func write(_ text: String, name: String) throws -> URL {
        purge()
        let directory = folder.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let url = directory.appendingPathComponent(fileName(name))
        try Data(text.utf8).write(to: url, options: .atomic)
        DispatchQueue.main.asyncAfter(deadline: .now() + lifetime) { try? FileManager.default.removeItem(at: directory) }
        return url
    }

    /// Removes what an earlier run left behind (quit before the timer); also when the Phone window opens.
    static func purge(olderThan age: TimeInterval = lifetime) {
        let manager = FileManager.default
        guard let items = try? manager.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.creationDateKey]) else { return }
        for item in items {
            let created = (try? item.resourceValues(forKeys: [.creationDateKey]))?.creationDate ?? .distantPast
            if Date().timeIntervalSince(created) >= age { try? manager.removeItem(at: item) }
        }
    }
}

/// Share, save and QR for one contact; the same actions sit in the card's bar and the list's menu.
@MainActor
enum ContactSharing {
    /// The Share menu (AirDrop, Mail, Messages…) near the top of the window.
    static func share(_ contact: PhoneContact, card: PhoneContactCard?) {
        guard let url = try? ContactVCardFiles.write(ContactVCard.make(contact, card: card), name: contact.name),
              let content = NSApp.keyWindow?.contentView else { return }
        NSSharingServicePicker(items: [url])
            .show(relativeTo: NSRect(x: content.bounds.midX, y: content.isFlipped ? 36 : content.bounds.maxY - 36, width: 1, height: 1), of: content, preferredEdge: .minY)
    }

    static func save(_ contact: PhoneContact, card: PhoneContactCard?) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = ContactVCard.fileName(contact.name)
        panel.allowedContentTypes = [.vCard]
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        try? Data(ContactVCard.make(contact, card: card).utf8).write(to: url, options: .atomic)
    }

    /// Opens the vCard in Contacts, which asks before it adds the contact (no Contacts access for Telun).
    static func addToMacContacts(_ contact: PhoneContact, card: PhoneContactCard?) {
        guard let url = try? ContactVCardFiles.write(ContactVCard.make(contact, card: card), name: contact.name),
              let contacts = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.AddressBook") else { return }
        NSWorkspace.shared.open([url], withApplicationAt: contacts, configuration: NSWorkspace.OpenConfiguration())
    }

    /// A number from Recents as a new contact in Contacts on this Mac (name left for you to type).
    static func addNumberToMacContacts(_ number: String) {
        addToMacContacts(PhoneContact(id: 0, name: number, starred: false, numbers: [.init(number: number, label: "")], emails: []), card: nil)
    }
}

/// The contact's QR code in a sheet: a phone camera adds it to that phone's contacts.
struct ContactQRSheet: View {
    let contact: PhoneContact
    let card: PhoneContactCard?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 12) {
            Text(contact.name).font(.title3.weight(.semibold)).lineLimit(1)
            if let payload = ContactVCard.qrPayload(contact, card: card), let image = ContactQRCode.image(payload) {
                Image(nsImage: image).interpolation(.none).resizable().frame(width: 240, height: 240)
                    .padding(12).background(RoundedRectangle(cornerRadius: 12).fill(.white))
                    .accessibilityLabel("QR code for \(contact.name)")
                Text("Scan with a phone camera to add this contact.").font(.callout).foregroundStyle(PhoneAppsStyle.secondary)
            } else {
                Text("This contact is too long for a QR code. Use Share… instead.")
                    .foregroundStyle(PhoneAppsStyle.secondary).multilineTextAlignment(.center).frame(width: 240)
            }
            Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
        }
        .padding(24)
    }
}

/// Recents as the phone's dialer shows them: calls in a row from the same number, of the same kind and
/// on the same day, are one row with a count; optionally only missed calls, or calls matching a search.
struct RecentEntry: Identifiable, Equatable {
    let call: PhoneCall
    let count: Int
    var id: Int64 { call.id }
}

enum RecentsGrouping {
    static func entries(_ calls: [PhoneCall], missedOnly: Bool = false, query: String = "", name: (PhoneCall) -> String = { $0.name })
        -> [(day: Date, entries: [RecentEntry])] {
        let calendar = Calendar.current
        let query = query.trimmingCharacters(in: .whitespaces).lowercased()
        let digits = query.filter(\.isNumber)
        let shown = calls.filter { call in
            if missedOnly, call.kind != .missed { return false }
            guard !query.isEmpty else { return true }
            return name(call).lowercased().contains(query) || (!digits.isEmpty && call.number.filter(\.isNumber).contains(digits))
        }
        var groups: [(day: Date, entries: [RecentEntry])] = []
        for call in shown {
            let day = calendar.startOfDay(for: call.date)
            if groups.last?.day == day, let last = groups[groups.count - 1].entries.last,
               last.call.kind == call.kind, phoneNumberKey(last.call.number) == phoneNumberKey(call.number) {
                groups[groups.count - 1].entries[groups[groups.count - 1].entries.count - 1] = RecentEntry(call: last.call, count: last.count + 1)
            } else if groups.last?.day == day {
                groups[groups.count - 1].entries.append(RecentEntry(call: call, count: 1))
            } else {
                groups.append((day, [RecentEntry(call: call, count: 1)]))
            }
        }
        return groups
    }
}
