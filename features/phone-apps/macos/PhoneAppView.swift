import AppKit
import SwiftUI

/// What the two apps ask of Telun: calls go through `calls.request` (the phone dials; you tap Call
/// there unless direct calls are on), a message opens the Messages window on that conversation.
struct PhoneAppsActions {
    /// [subID]: the SIM to call from (dual SIM); nil lets the phone choose.
    var dial: (_ number: String, _ subID: Int?) -> Void
    var message: (_ number: String) -> Void
    /// A button of the call in progress (Hang Up, Speaker, Answer…), as the phone offers them.
    var callAction: (RemoteCallAction) -> Void = { _ in }
    /// The window's subtitle: the phone, and your next meeting.
    var subtitle: (_ text: String) -> Void = { _ in }

    func call(_ number: String, sim: Int? = nil) { dial(number, sim) }
}

/// A SIM's slot number in its colour, as Samsung marks them; its name on hover.
struct SimBadge: View {
    let sim: PhoneSim

    var body: some View {
        Text("\(sim.slot + 1)")
            .font(.system(size: 9, weight: .bold)).foregroundStyle(.white)
            .frame(width: 13, height: 13)
            .background(RoundedRectangle(cornerRadius: 3).fill(Color(nsColor: NSColor(hex: sim.color))))
            .help(sim.name)
            .accessibilityLabel("SIM \(sim.slot + 1), \(sim.name)")
    }
}

/// Call buttons for a number: one, or one per SIM with two SIMs (like the phone's dialer).
struct CallMenu<Label: View>: View {
    @ObservedObject var store: PhoneAppsStore
    let number: String
    let actions: PhoneAppsActions
    /// The SIM this number was last called or texted from, offered first.
    var preferred: Int? = nil
    @ViewBuilder let label: () -> Label

    var body: some View {
        if store.dualSIM {
            Menu {
                ForEach(store.sims.sorted { a, b in (a.subID == preferred) && (b.subID != preferred) }) { sim in
                    Button("Call from \(sim.name)") { actions.call(number, sim: sim.subID) }
                }
            } label: { label() }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        } else {
            Button { actions.call(number) } label: { label() }.buttonStyle(.borderless)
        }
    }
}

extension NSColor {
    convenience init(hex: String) {
        let value = UInt32(hex.dropFirst(), radix: 16) ?? 0x8E8E93
        self.init(srgbRed: CGFloat((value >> 16) & 0xFF) / 255, green: CGFloat((value >> 8) & 0xFF) / 255,
                  blue: CGFloat(value & 0xFF) / 255, alpha: 1)
    }
}

private func copyToPasteboard(_ text: String) {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(text, forType: .string)
}

/// The phone's Phone app as a compact Mac window: Recents, Contacts and Keypad in a segmented
/// control (⌘1–⌘3); a click selects, a double-click or Return calls (or opens a contact).
struct PhoneAppView: View {
    @ObservedObject var store: PhoneAppsStore
    @ObservedObject var calendar: CalendarAvailability
    let actions: PhoneAppsActions

    enum Tab: Hashable { case recents, contacts, keypad }

    @State private var tab = Tab.recents
    @State private var number = ""
    @State private var search = ""
    @State private var openContact: PhoneContact?
    @State private var selectedCall: Int64?
    @State private var selectedContact: Int64?
    @State private var hoveredCall: Int64?
    @State private var missedOnly = false
    @State private var recentsSearch = ""
    @State private var qrContact: PhoneContact?
    @FocusState private var numberFocused: Bool
    @FocusState private var searchFocused: Bool
    @FocusState private var recentsSearchFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            if store.call != nil || store.dialing != nil {
                InCallView(store: store, actions: actions)
            } else if let contact = openContact {
                ContactDetailView(contact: contact, store: store, calendar: calendar, actions: actions) { openContact = nil }
            } else {
                bar
                Divider()
                switch tab {
                case .recents: recents
                case .contacts: contacts
                case .keypad: keypad
                }
            }
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .background { shortcuts }
        .sheet(item: $qrContact) { ContactQRSheet(contact: $0, card: store.cards[$0.id]) }
        .onAppear {
            ContactVCardFiles.purge()
            store.refresh("sims")
            store.refresh("calls")
            store.refresh("contacts")
            updateSubtitle()
        }
        .onChange(of: calendar.revision) { updateSubtitle() }
        .onChange(of: store.contacts) { updateSubtitle() }
        .onChange(of: store.phoneName) { updateSubtitle() }
        // QA D4: "Standup in 10 min" follows the clock.
        .onReceive(Timer.publish(every: 60, on: .main, in: .common).autoconnect()) { _ in updateSubtitle() }
    }

    private func updateSubtitle() {
        let theirs = Set(store.contacts.flatMap(\.emails))
        actions.subtitle(PhoneAppsFormat.windowSubtitle(phone: store.phoneName, meeting: calendar.nextMeeting(excludingEmails: theirs)))
    }

    /// ⌘1–⌘3 for the tabs, ⌘F for search (hidden buttons carry the shortcuts).
    private var shortcuts: some View {
        Group {
            Button("") { tab = .recents }.keyboardShortcut("1", modifiers: .command)
            Button("") { tab = .contacts }.keyboardShortcut("2", modifiers: .command)
            Button("") { tab = .keypad }.keyboardShortcut("3", modifiers: .command)
            Button("") {
                if tab == .recents { recentsSearchFocused = true } else { tab = .contacts; searchFocused = true }
            }
            .keyboardShortcut("f", modifiers: .command)
        }
        .hidden()
    }

    private var bar: some View {
        HStack {
            Spacer()
            Picker("", selection: $tab) {
                Text("Recents").tag(Tab.recents)
                Text("Contacts").tag(Tab.contacts)
                Text("Keypad").tag(Tab.keypad)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            Spacer()
        }
        .overlay(alignment: .trailing) {
            if calendar.access == .unknown {
                Button { calendar.requestAccess() } label: { Image(systemName: "calendar.badge.plus") }
                    .buttonStyle(.borderless)
                    .help("Show Availability from Calendar")
                    .accessibilityLabel("Show Availability from Calendar")
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
    }

    private func dial(_ value: String, sim: Int? = nil) {
        let trimmed = value.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return }
        actions.call(trimmed, sim: sim)
    }

    private func availabilityLine(emails: [String]) -> String? {
        calendar.availability(emails: emails).map { CalendarMath.describe($0) }
    }

    // MARK: Recents

    private var recents: some View {
        VStack(spacing: 0) {
            if store.calls.isEmpty {
                PhoneAppsStatusView(phone: store.phoneName, status: store.status(of: "calls"), empty: "No Recent Calls") { store.refresh("calls") }
            } else {
                HStack(spacing: 8) {
                    PhoneSearchField(prompt: "Search Recents", text: $recentsSearch, focus: $recentsSearchFocused)
                    Picker("", selection: $missedOnly) {
                        Text("All").tag(false)
                        Text("Missed").tag(true)
                    }
                    .pickerStyle(.segmented).labelsHidden().fixedSize()
                }
                .padding(10)
                let groups = groupedCalls
                if groups.isEmpty {
                    PhoneAppsStatusView(phone: store.phoneName, status: .ready,
                                        empty: recentsSearch.isEmpty ? "No Missed Calls" : "No results for “\(recentsSearch)”") {}
                } else {
                List(selection: $selectedCall) {
                    ForEach(groups, id: \.day) { group in
                        Section(PhoneAppsFormat.dayHeader(group.day)) {
                            ForEach(group.entries) { entry in recentRow(entry.call, count: entry.count).tag(entry.id) }
                        }
                    }
                }
                .listStyle(.inset)
                .contextMenu(forSelectionType: Int64.self) { ids in
                    if let call = store.calls.first(where: { ids.contains($0.id) }) { recentMenu(call) }
                } primaryAction: { ids in
                    if let call = store.calls.first(where: { ids.contains($0.id) }) { dial(call.number, sim: call.subID) }
                }
                }
            }
        }
    }

    /// PROD-67: repeated calls are one row with a count; All / Missed and a search by name or number.
    private var groupedCalls: [(day: Date, entries: [RecentEntry])] {
        RecentsGrouping.entries(store.calls, missedOnly: missedOnly, query: recentsSearch) { call in
            call.name.isEmpty ? store.displayName(forNumber: call.number, fallback: "") : call.name
        }
    }

    private static func kindWord(_ kind: PhoneCall.Kind) -> String {
        switch kind {
        case .incoming: "Incoming"
        case .outgoing: "Outgoing"
        case .missed: "Missed"
        case .rejected: "Declined"
        case .other: "Call"
        }
    }

    @ViewBuilder private func recentMenu(_ call: PhoneCall) -> some View {
        if store.dualSIM {
            ForEach(store.sims) { sim in Button("Call from \(sim.name)") { dial(call.number, sim: sim.subID) } }
        } else {
            Button("Call") { dial(call.number) }
        }
        Button("Message") { actions.message(call.number) }
        if let contact = store.contact(forNumber: call.number) {
            Button("View Contact") { openContact = contact }
        } else if !phoneNumberKey(call.number).hasPrefix("name:") {
            Button("Add to Contacts on This Mac…") { ContactSharing.addNumberToMacContacts(call.number) }
        }
        Button("Copy Number") { copyToPasteboard(call.number) }
    }

    private func recentRow(_ call: PhoneCall, count: Int = 1) -> some View {
        let name = call.name.isEmpty ? store.displayName(forNumber: call.number) : call.name
        let contact = store.contact(forNumber: call.number)
        var detail = Self.kindWord(call.kind)
        if call.duration > 0 { detail += " · \(PhoneAppsFormat.duration(call.duration))" }
        let availability = contact.flatMap { availabilityLine(emails: $0.emails) }
        return HStack(spacing: 10) {
            PhoneAvatar(name: name)
            VStack(alignment: .leading, spacing: 1) {
                (Text(name.isEmpty ? call.number : name).foregroundStyle(call.kind == .missed ? PhoneAppsStyle.missed : Color.primary)
                    + Text(count > 1 ? " (\(count))" : "").foregroundStyle(PhoneAppsStyle.secondary))
                    .font(.body).lineLimit(1)
                HStack(spacing: 4) {
                    Text(detail)
                    if let availability { Text("·"); Image(systemName: "calendar"); Text(availability) }
                }
                .font(.subheadline).foregroundStyle(PhoneAppsStyle.secondary).lineLimit(1)
            }
            Spacer(minLength: 6)
            if store.dualSIM, let sim = store.sim(call.subID) { SimBadge(sim: sim) }
            Text(call.date.formatted(date: .omitted, time: .shortened)).font(.subheadline).foregroundStyle(PhoneAppsStyle.secondary)
            if let contact, hoveredCall == call.id || selectedCall == call.id {
                Button { openContact = contact } label: { Image(systemName: "info.circle") }
                    .buttonStyle(.borderless).foregroundStyle(Color.accentColor)
                    .help("Details").accessibilityLabel("Details for \(name)")
            }
        }
        .padding(.vertical, 4)
        .onHover { hoveredCall = $0 ? call.id : (hoveredCall == call.id ? nil : hoveredCall) }
        .accessibilityElement(children: .combine)
        .accessibilityLabel([name.isEmpty ? call.number : name, count > 1 ? "\(count) \(Self.kindWord(call.kind).lowercased()) calls" : "\(Self.kindWord(call.kind).lowercased()) call",
                             call.date.formatted(date: .omitted, time: .shortened), availability].compactMap { $0 }.joined(separator: ", "))
    }

    // MARK: Contacts

    private var filteredContacts: [PhoneContact] {
        let query = search.trimmingCharacters(in: .whitespaces).lowercased()
        guard !query.isEmpty else { return store.contacts }
        let digits = query.filter(\.isNumber)
        return store.contacts.filter { contact in
            contact.name.lowercased().contains(query) || (!digits.isEmpty && contact.numbers.contains { $0.number.filter(\.isNumber).contains(digits) })
        }
    }

    private var contacts: some View {
        VStack(spacing: 0) {
            PhoneSearchField(prompt: "Search Contacts", text: $search, focus: $searchFocused).padding(10)
            if store.contacts.isEmpty {
                PhoneAppsStatusView(phone: store.phoneName, status: store.status(of: "contacts"), empty: "No Contacts") { store.refresh("contacts") }
            } else if filteredContacts.isEmpty {
                PhoneAppsStatusView(phone: store.phoneName, status: .ready, empty: "No results for “\(search)”") {}
            } else {
                let list = filteredContacts
                List(selection: $selectedContact) {
                    let favorites = search.isEmpty ? list.filter(\.starred) : []
                    if !favorites.isEmpty {
                        Section("Favorites") { ForEach(favorites) { contactRow($0).tag($0.id) } }
                    }
                    ForEach(letterGroups(list), id: \.letter) { group in
                        Section(group.letter) { ForEach(group.contacts) { contactRow($0).tag($0.id) } }
                    }
                }
                .listStyle(.inset)
                .contextMenu(forSelectionType: Int64.self) { ids in
                    if let contact = store.contacts.first(where: { ids.contains($0.id) }) {
                        ForEach(contact.numbers, id: \.self) { number in
                            Button("Call \(number.label.isEmpty ? number.number : number.label)") { dial(number.number) }
                        }
                        if let first = contact.numbers.first {
                            Button("Message") { actions.message(first.number) }
                            Button("Copy Number") { copyToPasteboard(first.number) }
                        }
                        Divider()
                        Button("Share…") { ContactSharing.share(contact, card: store.cards[contact.id]) }
                        Button("Show QR Code") { store.loadCard(contact.id); qrContact = contact }
                        Button("Add to Contacts on This Mac…") { ContactSharing.addToMacContacts(contact, card: store.cards[contact.id]) }
                    }
                } primaryAction: { ids in
                    openContact = store.contacts.first { ids.contains($0.id) }
                }
                // User 2026-11-25: a click opens the card, as on the phone (arrow keys only select).
                .onChange(of: selectedContact) { _, id in
                    guard let id, let event = NSApp.currentEvent, event.type == .leftMouseUp || event.type == .leftMouseDown else { return }
                    openContact = store.contacts.first { $0.id == id }
                    selectedContact = nil
                }
            }
        }
    }

    private func letterGroups(_ contacts: [PhoneContact]) -> [(letter: String, contacts: [PhoneContact])] {
        var groups: [(letter: String, contacts: [PhoneContact])] = []
        for contact in contacts {
            let letter = contact.name.first.map { $0.isLetter ? String($0).uppercased() : "#" } ?? "#"
            if groups.last?.letter == letter { groups[groups.count - 1].contacts.append(contact) } else { groups.append((letter, [contact])) }
        }
        return groups
    }

    private func contactRow(_ contact: PhoneContact) -> some View {
        let availability = availabilityLine(emails: contact.emails)
        return HStack(spacing: 10) {
            PhoneAvatar(name: contact.name)
            VStack(alignment: .leading, spacing: 1) {
                Text(contact.name).font(.body).lineLimit(1)
                if let availability { AvailabilityLabel(text: availability) }
            }
            Spacer()
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }

    // MARK: Keypad

    private static let keys: [(String, String)] = [
        ("1", ""), ("2", "ABC"), ("3", "DEF"), ("4", "GHI"), ("5", "JKL"), ("6", "MNO"),
        ("7", "PQRS"), ("8", "TUV"), ("9", "WXYZ"), ("*", ""), ("0", "+"), ("#", ""),
    ]

    private var keypad: some View {
        VStack(spacing: 12) {
            Spacer(minLength: 8)
            TextField("Number", text: Binding(get: { number }, set: { number = String($0.filter { "0123456789*#+".contains($0) }.prefix(32)) }))
                .textFieldStyle(.plain)
                .font(.system(size: 28, weight: .light).monospacedDigit())
                .multilineTextAlignment(.center)
                .focused($numberFocused)
                .onSubmit { dial(number) } // Return dials; the one path (ux 2026-11-23)
                .padding(.horizontal, 24)
            Group {
                if let match = keypadMatch {
                    Button { number = match.contact.numbers.first { $0.number.filter(\.isNumber).contains(number.filter(\.isNumber)) }?.number ?? number } label: {
                        HStack(spacing: 4) {
                            Text(match.contact.name).foregroundStyle(Color.primary)
                            if let line = availabilityLine(emails: match.contact.emails) { Text("· \(line)") }
                        }
                    }
                    .buttonStyle(.plain)
                } else {
                    Text(" ")
                }
            }
            .font(.subheadline).foregroundStyle(PhoneAppsStyle.secondary).frame(height: 18)
            Grid(horizontalSpacing: 12, verticalSpacing: 12) {
                ForEach(0..<4) { row in
                    GridRow {
                        ForEach(0..<3) { column in
                            let key = Self.keys[row * 3 + column]
                            Button { number.append(key.0) } label: {
                                VStack(spacing: -1) {
                                    Text(key.0).font(.title2.weight(.light))
                                    Text(key.1.isEmpty ? " " : key.1).font(.system(size: 9, weight: .semibold)).foregroundStyle(PhoneAppsStyle.secondary)
                                }
                                .frame(width: 60, height: 60)
                                .background(Circle().fill(PhoneAppsStyle.key))
                                .contentShape(Circle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(key.1.isEmpty ? key.0 : "\(key.0) \(key.1)")
                        }
                    }
                }
                GridRow {
                    Color.clear.frame(width: 60, height: 60)
                    if store.dualSIM {
                        // One green button per SIM, as on the phone's dialer.
                        HStack(spacing: 6) {
                            ForEach(store.sims.prefix(2)) { sim in
                                Button { dial(number, sim: sim.subID) } label: {
                                    VStack(spacing: 1) {
                                        Image(systemName: "phone.fill").font(.body)
                                        Text("\(sim.slot + 1)").font(.system(size: 10, weight: .bold))
                                    }
                                    .foregroundStyle(.white)
                                    .frame(width: 44, height: 60).background(Capsule().fill(PhoneAppsStyle.call))
                                }
                                .buttonStyle(.plain)
                                .help("Call from \(sim.name)")
                                .accessibilityLabel("Call from \(sim.name)")
                            }
                        }
                        .frame(width: 100)
                        .disabled(number.isEmpty)
                    } else {
                    Button { dial(number) } label: {
                        Image(systemName: "phone.fill").font(.title2).foregroundStyle(.white)
                            .frame(width: 60, height: 60).background(Circle().fill(PhoneAppsStyle.call))
                    }
                    .buttonStyle(.plain)
                    .disabled(number.isEmpty)
                    .accessibilityLabel("Call")
                    }
                    Button { if !number.isEmpty { number.removeLast() } } label: {
                        Image(systemName: "delete.left").font(.title3).foregroundStyle(PhoneAppsStyle.secondary).frame(width: 60, height: 60)
                    }
                    .buttonStyle(.plain)
                    .opacity(number.isEmpty ? 0 : 1)
                    .accessibilityLabel("Delete")
                }
            }
            Spacer(minLength: 8)
        }
        .onAppear { numberFocused = true }
    }

    private var keypadMatch: (contact: PhoneContact, Void)? {
        let digits = number.filter(\.isNumber)
        guard digits.count >= 3 else { return nil }
        return store.contacts.first { $0.numbers.contains { $0.number.filter(\.isNumber).contains(digits) } }.map { ($0, ()) }
    }
}

/// One contact: avatar, name, whether they are in a meeting, the actions, then their numbers.
struct ContactDetailView: View {
    let contact: PhoneContact
    @ObservedObject var store: PhoneAppsStore
    @ObservedObject var calendar: CalendarAvailability
    let actions: PhoneAppsActions
    var onBack: (() -> Void)?
    @State private var showQR = false

    /// The whole card once the phone sent it; until then what the list knows.
    private var card: PhoneContactCard? { store.cards[contact.id] }
    private var numbers: [PhoneContactCard.Labeled] {
        card.map(\.numbers).flatMap { $0.isEmpty ? nil : $0 } ?? contact.numbers.map { .init(value: $0.number, label: $0.label) }
    }
    private var emails: [PhoneContactCard.Labeled] {
        card.map(\.emails).flatMap { $0.isEmpty ? nil : $0 } ?? contact.emails.map { .init(value: $0, label: "") }
    }
    /// Nickname, job title and company, as the phone shows them under the name.
    private var subtitle: String? {
        guard let card else { return nil }
        let work = [card.jobTitle, card.company].filter { !$0.isEmpty }.joined(separator: " · ")
        let parts = [card.nickname.isEmpty ? "" : "“\(card.nickname)”", work].filter { !$0.isEmpty }
        return parts.isEmpty ? nil : parts.joined(separator: "\n")
    }
    /// The Calendar section: the rest of their day, when their calendar is in Calendar on this Mac.
    private var schedule: [CalendarSpan]? { calendar.schedule(emails: contact.emails) }
    private var formHeight: CGFloat {
        let calendarRows = calendar.access == .granted ? max(1, schedule?.count ?? 2) : 2
        let rows = numbers.count + emails.count + calendarRows + (card.map { $0.addresses.count * 2 + $0.events.count + $0.websites.count } ?? 0)
        let sections = 2 + (emails.isEmpty ? 0 : 1) + (card.map { ($0.addresses.isEmpty ? 0 : 1) + ($0.events.isEmpty && $0.websites.isEmpty ? 0 : 1) } ?? 0)
        let note = card.map { $0.note.isEmpty ? 0 : CGFloat(min(12, $0.note.count / 40 + 2)) * 18 + 30 } ?? 0
        return CGFloat(rows) * 36 + CGFloat(sections) * 24 + note + 40
    }

    private func open(_ link: String) {
        // Only mail and web links leave Telun (a contact's text is the phone's, not ours to trust).
        guard let url = URL(string: link), ["mailto", "http", "https"].contains(url.scheme?.lowercased() ?? "") else { return }
        NSWorkspace.shared.open(url)
    }

    /// Their day from Calendar on this Mac, or why there is none: no access yet, access off, or no
    /// calendar named with one of their e-mails.
    @ViewBuilder private var calendarRows: some View {
        switch calendar.access {
        case .unknown:
            LabeledContent {
                Button("Allow Calendar Access") { calendar.requestAccess() }
            } label: {
                Text("See if they are busy")
                Text("From Calendar on this Mac. It stays here.")
            }
        case .denied:
            LabeledContent {
                Button("Open System Settings") {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Calendars") { NSWorkspace.shared.open(url) }
                }
            } label: {
                Text("Telun has no access to Calendar")
                Text("Turn on Telun in Privacy & Security ▸ Calendars.")
            }
        case .granted:
            if let schedule {
                if schedule.isEmpty {
                    Text("Nothing more today").foregroundStyle(PhoneAppsStyle.secondary)
                }
                ForEach(Array(schedule.enumerated()), id: \.offset) { _, span in
                    LabeledContent(span.allDay ? "All day" : "\(CalendarMath.clock(span.start, now: Date()))–\(CalendarMath.clock(span.end, now: Date()))") {
                        Text(span.title).textSelection(.enabled)
                    }
                }
            } else {
                Text("No calendar for them on this Mac").foregroundStyle(PhoneAppsStyle.secondary)
                Text("Shown when Calendar has a calendar named with one of their e-mails, as a shared Google or Exchange calendar is.")
                    .font(.caption).foregroundStyle(PhoneAppsStyle.secondary)
            }
        }
    }

    private func openInMaps(_ address: String) {
        var components = URLComponents(string: "maps://")
        components?.queryItems = [URLQueryItem(name: "q", value: address)]
        if let url = components?.url { NSWorkspace.shared.open(url) }
    }

    var body: some View {
        VStack(spacing: 0) {
            if let onBack {
                HStack {
                    Button(action: onBack) { Label("Back", systemImage: "chevron.left") }
                        .buttonStyle(.borderless)
                        .keyboardShortcut(.escape, modifiers: [])
                    Button("") { onBack() }.keyboardShortcut("[", modifiers: .command).hidden()
                    Spacer()
                }
                .padding(.horizontal, 12).padding(.vertical, 8)
                Divider()
            }
            ScrollView {
                VStack(spacing: 10) {
                    Group {
                        if let data = card?.photo, let image = NSImage(data: data) {
                            Image(nsImage: image).resizable().aspectRatio(contentMode: .fill).frame(width: 72, height: 72).clipShape(Circle())
                        } else {
                            PhoneAvatar(name: contact.name, size: 72)
                        }
                    }
                    // Drag the picture out for a .vcf (Finder, Mail, Messages).
                    .draggable(ContactVCardFile(name: contact.name, text: ContactVCard.make(contact, card: card)))
                    .padding(.top, 18)
                    Text(contact.name).font(.title).multilineTextAlignment(.center).textSelection(.enabled)
                    if let subtitle { Text(subtitle).font(.subheadline).foregroundStyle(PhoneAppsStyle.secondary).multilineTextAlignment(.center) }
                    if let availability = calendar.availability(emails: contact.emails) {
                        AvailabilityLabel(text: CalendarMath.describe(availability))
                    }
                    HStack(spacing: 8) {
                        if let first = contact.numbers.first {
                            CallMenu(store: store, number: first.number, actions: actions) { Label("Call", systemImage: "phone.fill") }
                            Button { actions.message(first.number) } label: { Label("Message", systemImage: "message.fill") }
                            if let email = emails.first {
                                Button { open("mailto:\(email.value)") } label: { Label("Mail", systemImage: "envelope.fill") }
                            } else {
                                Button { copyToPasteboard(first.number) } label: { Label("Copy Number", systemImage: "doc.on.doc") }
                            }
                        }
                        Menu {
                            Button("Share…") { ContactSharing.share(contact, card: card) }
                            Button("Show QR Code") { showQR = true }
                            Button("Save vCard…") { ContactSharing.save(contact, card: card) }
                            Divider()
                            Button("Add to Contacts on This Mac…") { ContactSharing.addToMacContacts(contact, card: card) }
                        } label: { Label("Share", systemImage: "square.and.arrow.up") }
                        .menuIndicator(.hidden).fixedSize()
                        .help("Share, QR code, vCard")
                    }
                    .buttonStyle(.bordered).controlSize(.large)
                    .padding(.vertical, 6)
                    Form {
                        Section {
                            ForEach(numbers, id: \.self) { number in
                                LabeledContent(number.label.isEmpty ? "phone" : number.label) {
                                    HStack(spacing: 12) {
                                        Text(number.value).textSelection(.enabled)
                                        Button { actions.message(number.value) } label: { Image(systemName: "message") }
                                            .buttonStyle(.borderless).accessibilityLabel("Message \(number.value)")
                                        CallMenu(store: store, number: number.value, actions: actions) { Image(systemName: "phone") }
                                            .accessibilityLabel("Call \(number.value)")
                                    }
                                }
                            }
                        }
                        if !emails.isEmpty {
                            Section {
                                ForEach(emails, id: \.self) { email in
                                    LabeledContent(email.label.isEmpty ? "email" : email.label) {
                                        Button(email.value) { open("mailto:\(email.value)") }.buttonStyle(.link).help("New email")
                                    }
                                }
                            }
                        }
                        Section("Calendar") { calendarRows }
                        if let card, !card.addresses.isEmpty {
                            Section {
                                ForEach(card.addresses, id: \.self) { address in
                                    LabeledContent(address.label.isEmpty ? "address" : address.label) {
                                        Button(address.value) { openInMaps(address.value) }.buttonStyle(.link)
                                            .multilineTextAlignment(.trailing).help("Show in Maps")
                                    }
                                }
                            }
                        }
                        if let card, !card.events.isEmpty || !card.websites.isEmpty {
                            Section {
                                ForEach(card.events, id: \.self) { event in
                                    LabeledContent(event.label.isEmpty ? "date" : event.label) { Text(PhoneAppsFormat.contactDate(event.value)).textSelection(.enabled) }
                                }
                                ForEach(card.websites, id: \.self) { site in
                                    LabeledContent("homepage") { Button(site) { open(PhoneAppsFormat.webURL(site)) }.buttonStyle(.link) }
                                }
                            }
                        }
                        if let card, !card.note.isEmpty {
                            Section("Notes") { Text(card.note).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }
                        }
                    }
                    .formStyle(.grouped)
                    .scrollDisabled(true)
                    .frame(minHeight: formHeight)
                    if store.status(of: "contact:\(contact.id)") == .wifiOnly {
                        Text("The whole card needs Wi‑Fi.").font(.caption).foregroundStyle(PhoneAppsStyle.secondary)
                    }
                    Text("Change a contact in Contacts on your phone.").font(.caption).foregroundStyle(PhoneAppsStyle.secondary)
                        .padding(.bottom, 12)
                }
                .padding(.horizontal, 8)
            }
        }
        .onAppear { store.loadCard(contact.id) }
        .sheet(isPresented: $showQR) { ContactQRSheet(contact: contact, card: card) }
        .background(Color(nsColor: .windowBackgroundColor))
    }
}

/// The call in progress, as on the phone: who, how long (or what it is doing), and the phone's own
/// buttons for it (Hang Up, Speaker, Mute, Answer…). The audio stays on the phone.
struct InCallView: View {
    @ObservedObject var store: PhoneAppsStore
    let actions: PhoneAppsActions

    private var name: String {
        if let call = store.call { return call.caller.isEmpty ? "Unknown" : call.caller }
        return store.dialing.map { store.displayName(forNumber: $0.number) } ?? ""
    }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            VStack(spacing: 10) {
                Spacer()
                PhoneAvatar(name: name, size: 88)
                Text(name).font(.title2.weight(.semibold)).lineLimit(1).padding(.horizontal, 20)
                Text(status(at: context.date))
                    .font(.body).monospacedDigit().foregroundStyle(store.dialing?.failed != nil ? PhoneAppsStyle.missed : PhoneAppsStyle.secondary)
                    .multilineTextAlignment(.center).padding(.horizontal, 24)
                Spacer()
                buttons
                Text("Audio stays on your phone").font(.caption).foregroundStyle(PhoneAppsStyle.secondary).padding(.top, 6)
            }
            .frame(maxWidth: .infinity)
            .padding(.bottom, 24)
        }
        .accessibilityElement(children: .contain)
    }

    private func status(at now: Date) -> String {
        if let call = store.call {
            let app = call.applicationName.isEmpty || call.applicationName == "Phone" ? "" : "\(call.applicationName) · "
            switch call.type {
            case "incoming": return app + "Incoming call"
            case "ongoing":
                let time = store.callStartedAt.map { PhoneAppsFormat.duration(now.timeIntervalSince($0)) } ?? ""
                let detail = call.detail.trimmingCharacters(in: .whitespaces)
                return app + ([detail, time].filter { !$0.isEmpty }.joined(separator: " · "))
            default: return app + "Call"
            }
        }
        if let dialing = store.dialing { return dialing.failed ?? "Calling \(dialing.number)…" }
        return ""
    }

    @ViewBuilder private var buttons: some View {
        if let call = store.call {
            HStack(spacing: 22) {
                ForEach(call.actions) { action in
                    let style = InCallButtonStyle.of(action.title)
                    Button { actions.callAction(action) } label: {
                        VStack(spacing: 6) {
                            Image(systemName: style.symbol)
                                .font(.system(size: 22, weight: .semibold))
                                .foregroundStyle(style.tint == nil ? Color.primary : .white)
                                .frame(width: 58, height: 58)
                                .background(Circle().fill(style.tint ?? Color(nsColor: .quaternaryLabelColor)))
                            Text(action.title).font(.caption).lineLimit(1)
                        }
                    }
                    .buttonStyle(.plain)
                    .disabled(call.actionSent)
                    .keyboardShortcut(style.isHangUp ? .cancelAction : nil)
                    .accessibilityLabel(action.title)
                }
            }
            .opacity(call.actionSent ? 0.5 : 1)
        } else if store.dialing?.failed != nil {
            Button("Close") { store.dismissDialing() }.keyboardShortcut(.cancelAction)
        } else {
            // The phone has not reported the call yet: nothing to hang up here, the phone shows it.
            ProgressView().controlSize(.small)
            Button("Hide") { store.dismissDialing() }.buttonStyle(.link)
        }
    }
}

/// How a phone's call button looks, from its title (the phone's language: English and Czech).
struct InCallButtonStyle: Equatable {
    let symbol: String
    let tint: Color?
    let isHangUp: Bool

    static func of(_ title: String) -> InCallButtonStyle {
        let t = title.lowercased()
        func has(_ words: String...) -> Bool { words.contains { t.contains($0) } }
        if has("hang", "end", "decline", "reject", "ukonč", "zavěs", "odmít") {
            return InCallButtonStyle(symbol: "phone.down.fill", tint: Color(nsColor: .systemRed), isHangUp: true)
        }
        if has("answer", "accept", "přijm", "přijí") { return InCallButtonStyle(symbol: "phone.fill", tint: PhoneAppsStyle.call, isHangUp: false) }
        if has("speaker", "reproduktor") { return InCallButtonStyle(symbol: "speaker.wave.2.fill", tint: nil, isHangUp: false) }
        if has("mute", "ztlum", "vypnout mikrofon") { return InCallButtonStyle(symbol: "mic.slash.fill", tint: nil, isHangUp: false) }
        if has("video") { return InCallButtonStyle(symbol: "video.fill", tint: nil, isHangUp: false) }
        return InCallButtonStyle(symbol: "circle.grid.2x2", tint: nil, isHangUp: false)
    }
}
