import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Which conversation the Messages window shows: a known thread, or a number with no thread yet.
struct MessagesTarget: Equatable, Hashable {
    let address: String
    var threadID: Int64?
}

/// Shared by the window and Telun's other entry points ("Message" in Phone).
@MainActor
final class MessagesNavigation: ObservableObject {
    @Published var target: MessagesTarget?

    func open(_ address: String, store: PhoneAppsStore) {
        target = MessagesTarget(address: address, threadID: store.thread(forNumber: address)?.threadID)
    }
}

/// The phone's text messages in the Mac Messages layout: conversations in a sidebar, the selected
/// one beside it. SMS only (MMS and RCS chats are not readable by another app).
struct MessagesAppView: View {
    @ObservedObject var store: PhoneAppsStore
    @ObservedObject var calendar: CalendarAvailability
    @ObservedObject var navigation: MessagesNavigation
    let actions: PhoneAppsActions

    @State private var search = ""
    @State private var composing = false
    @State private var newNumber = ""
    @FocusState private var searchFocused: Bool
    @FocusState private var toFocused: Bool

    var body: some View {
        NavigationSplitView {
            sidebar.navigationSplitViewColumnWidth(min: 260, ideal: 300, max: 340)
        } detail: {
            if let target = navigation.target {
                ConversationView(target: target, store: store, calendar: calendar, actions: actions)
                    .id(target.threadID.map { "thread:\($0)" } ?? target.address)
            } else {
                Text(store.threads.isEmpty ? "" : "Select a conversation").font(.subheadline).foregroundStyle(PhoneAppsStyle.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background {
            Group {
                Button("") { startComposing() }.keyboardShortcut("n", modifiers: .command)
                Button("") { searchFocused = true }.keyboardShortcut("f", modifiers: .command)
            }
            .hidden()
        }
        .onAppear {
            store.refresh("sims")
            store.refresh("threads")
            if store.contacts.isEmpty { store.refresh("contacts") }
            actions.subtitle(store.phoneName)
        }
    }

    private func startComposing() {
        composing = true
        toFocused = true
    }

    private var filtered: [PhoneThread] {
        let query = search.trimmingCharacters(in: .whitespaces).lowercased()
        guard !query.isEmpty else { return store.threads }
        return store.threads.filter { thread in
            name(of: thread).lowercased().contains(query) || thread.snippet.lowercased().contains(query) || thread.address.contains(query)
        }
    }

    private func name(of thread: PhoneThread) -> String {
        store.displayName(forNumber: thread.address, fallback: thread.name.isEmpty ? thread.address : thread.name)
    }

    /// One row per conversation, by its thread id (QA 2026-11-24: by number, every sender without
    /// digits shared one key and a click selected them all).
    private var selection: Binding<Int64?> {
        Binding(get: { navigation.target?.threadID ?? navigation.target.flatMap { store.thread(forNumber: $0.address)?.threadID } },
                set: { id in
                    guard let id, let thread = store.threads.first(where: { $0.threadID == id }) else { return }
                    store.markSeen(thread)
                    navigation.target = MessagesTarget(address: thread.address, threadID: thread.threadID)
                })
    }

    private var sidebar: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                PhoneSearchField(prompt: "Search", text: $search, focus: $searchFocused)
                Button { composing ? (composing = false) : startComposing() } label: { Image(systemName: "square.and.pencil") }
                    .buttonStyle(.borderless)
                    .help("New Message (⌘N)")
                    .accessibilityLabel("New Message")
            }
            .padding(.horizontal, 10).padding(.vertical, 8)
            if composing { newConversation }
            if store.threads.isEmpty {
                PhoneAppsStatusView(phone: store.phoneName, status: store.status(of: "threads"), empty: "No Messages") { store.refresh("threads") }
            } else if filtered.isEmpty {
                PhoneAppsStatusView(phone: store.phoneName, status: .ready, empty: "No results for “\(search)”") {}
            } else {
                List(selection: selection) {
                    ForEach(filtered) { thread in row(thread).tag(thread.threadID) }
                }
                .listStyle(.sidebar)
                .contextMenu(forSelectionType: Int64.self) { ids in
                    if let thread = store.threads.first(where: { ids.contains($0.threadID) }) {
                        if store.dualSIM {
                            ForEach(store.sims) { sim in Button("Call from \(sim.name)") { actions.call(thread.address, sim: sim.subID) } }
                        } else {
                            Button("Call") { actions.call(thread.address) }
                        }
                        Button("Copy Number") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(thread.address, forType: .string)
                        }
                    }
                }
            }
            Text("Texts (SMS and MMS). Chats (RCS) stay on your phone.")
                .font(.caption).foregroundStyle(PhoneAppsStyle.secondary)
                .multilineTextAlignment(.center).padding(10)
        }
    }

    private var newConversation: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Text("To:").foregroundStyle(PhoneAppsStyle.secondary)
                TextField("Name or number", text: $newNumber).textFieldStyle(.plain).focused($toFocused).onSubmit { startNew() }
                    .onExitCommand { composing = false; newNumber = "" }
            }
            .padding(.horizontal, 12).padding(.vertical, 6)
            ForEach(suggestions, id: \.number) { suggestion in
                Button { open(suggestion.number) } label: {
                    HStack(spacing: 8) {
                        PhoneAvatar(name: suggestion.name, size: 22)
                        Text(suggestion.name)
                        Text(suggestion.number).foregroundStyle(PhoneAppsStyle.secondary)
                        Spacer()
                    }
                    .font(.subheadline).padding(.horizontal, 12).padding(.vertical, 4).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            Divider().padding(.top, 4)
        }
    }

    private var suggestions: [(name: String, number: String)] {
        let query = newNumber.trimmingCharacters(in: .whitespaces).lowercased()
        guard query.count >= 2 else { return [] }
        let digits = query.filter(\.isNumber)
        return store.contacts.compactMap { contact -> (name: String, number: String)? in
            if contact.name.lowercased().contains(query) { return (contact.name, contact.numbers[0].number) }
            if !digits.isEmpty, let hit = contact.numbers.first(where: { $0.number.filter(\.isNumber).contains(digits) }) { return (contact.name, hit.number) }
            return nil
        }
        .prefix(5).map { $0 }
    }

    private func open(_ number: String) {
        navigation.open(number, store: store)
        composing = false
        newNumber = ""
    }

    private func startNew() {
        let value = suggestions.first?.number ?? newNumber
        guard !value.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        open(value)
    }

    private func row(_ thread: PhoneThread) -> some View {
        let title = name(of: thread)
        let unread = store.unread(thread)
        return HStack(alignment: .top, spacing: 6) {
            Circle().fill(unread > 0 ? Color(nsColor: .controlAccentColor) : .clear).frame(width: 9, height: 9).padding(.top, 13)
            PhoneAvatar(name: title, size: 34)
            VStack(alignment: .leading, spacing: 2) {
                HStack {
                    Text(title).font(unread > 0 ? .headline : .body).lineLimit(1)
                    Spacer(minLength: 4)
                    Text(PhoneAppsFormat.time(thread.date)).font(.subheadline).foregroundStyle(PhoneAppsStyle.secondary)
                }
                Text(thread.snippet).font(.subheadline).foregroundStyle(PhoneAppsStyle.secondary).lineLimit(2)
            }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(unread > 0 ? "\(title), \(unread) unread, \(thread.snippet)" : "\(title), \(thread.snippet)")
    }
}

struct ConversationView: View {
    let target: MessagesTarget
    @ObservedObject var store: PhoneAppsStore
    @ObservedObject var calendar: CalendarAvailability
    let actions: PhoneAppsActions

    @State private var showInfo = false
    /// A request to put the cursor in the composer (an NSTextView, so not a FocusState).
    @State private var composerFocused = false
    /// A photo, GIF, voice message or video waiting to go with the text (MMS).
    @State private var attachment: OutgoingAttachment?
    @State private var attachmentProblem: String?
    @State private var dropTargeted = false
    @StateObject private var recorder = VoiceRecorder()
    /// The SIM chosen here for the next message; nil follows the conversation.
    @State private var chosenSIM: Int?

    /// The SIM this conversation last used (as the phone's Messages app does), else the phone's SMS SIM.
    private var conversationSIM: Int? {
        messages.first { $0.subID != nil && store.sim($0.subID) != nil }?.subID ?? store.sims.first(where: \.defaultSMS)?.subID
    }
    private var sendingSIM: Int? { store.dualSIM ? (chosenSIM ?? conversationSIM ?? store.sims.first(where: \.defaultSMS)?.subID ?? store.sims.first?.subID) : nil }

    /// A new number gets its thread once the first text is in the phone's provider.
    private var threadID: Int64? { target.threadID ?? store.thread(forNumber: target.address)?.threadID }
    private var messages: [PhoneMessage] {
        let real = threadID.flatMap { store.messages[$0] } ?? []
        let local = (store.messages[0] ?? []).filter { phoneNumberKey($0.address) == phoneNumberKey(target.address) }
        return (real + local).sorted { $0.date > $1.date }
    }
    private var contact: PhoneContact? { store.contact(forNumber: target.address) }
    private var title: String { store.displayName(forNumber: target.address) }
    /// Unsent text per conversation, kept when you switch away (ux 2026-11-23).
    private var draft: Binding<String> {
        Binding(get: { store.drafts[phoneNumberKey(target.address)] ?? "" },
                set: { store.drafts[phoneNumberKey(target.address)] = $0 })
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 0) {
                        if let threadID, let hidden = store.hiddenCount[threadID], hidden > 0 {
                            Label(hidden == 1 ? "1 message here shows only on your phone. Open Samsung Messages to see it."
                                              : "\(hidden) messages here show only on your phone. Open Samsung Messages to see them.",
                                  systemImage: "smartphone")
                                .font(.caption).foregroundStyle(PhoneAppsStyle.secondary)
                                .padding(.horizontal, 10).padding(.vertical, 6)
                                .background(RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: .quaternaryLabelColor).opacity(0.35)))
                                .padding(.vertical, 6)
                                .help("Samsung keeps some messages (for example a chat that went out as MMS) where only its own Messages app can read them.")
                        }
                        if let threadID, store.hasEarlier.contains(threadID) {
                            Button("Load Earlier Messages") { store.loadEarlier(threadID: threadID) }
                                .buttonStyle(.link).font(.caption).padding(.vertical, 8)
                        }
                        let ordered = Array(messages.reversed())
                        ForEach(Array(ordered.enumerated()), id: \.element.id) { index, message in
                            let previous = index > 0 ? ordered[index - 1] : nil
                            let next = index + 1 < ordered.count ? ordered[index + 1] : nil
                            if previous == nil || !Calendar.current.isDate(previous!.date, inSameDayAs: message.date) {
                                Text("\(PhoneAppsFormat.dayHeader(message.date)) \(message.date.formatted(date: .omitted, time: .shortened))")
                                    .font(.caption).foregroundStyle(PhoneAppsStyle.secondary).padding(.vertical, 10)
                            }
                            bubble(message, grouped: Self.sameGroup(previous, message), lastInGroup: !Self.sameGroup(message, next))
                                .id(message.id)
                        }
                        if messages.isEmpty, let threadID {
                            PhoneAppsStatusView(phone: store.phoneName, status: store.status(of: "messages:\(threadID)"), empty: "No Messages") {
                                store.refresh("messages", threadID: threadID)
                            }
                        }
                    }
                    .padding(.horizontal, 14).padding(.vertical, 10)
                }
                .onAppear { proxy.scrollTo(messages.first?.id, anchor: .bottom) }
                .onChange(of: messages.first?.id) { _, id in withAnimation { proxy.scrollTo(id, anchor: .bottom) } }
            }
            composer
        }
        .background(Color(nsColor: .textBackgroundColor))
        .overlay {
            if dropTargeted {
                RoundedRectangle(cornerRadius: 10).stroke(Color.accentColor, lineWidth: 3).padding(4).allowsHitTesting(false)
            }
        }
        .onDrop(of: [.fileURL, .image], isTargeted: $dropTargeted) { MessagesMedia.read($0, completion: attach) }
        .onPasteCommand(of: [.fileURL, .image]) { providers in _ = MessagesMedia.read(providers, completion: attach) }
        .onAppear {
            if let threadID { store.refresh("messages", threadID: threadID) }
            composerFocused = true
        }
        .onChange(of: threadID) { _, id in if let id { store.refresh("messages", threadID: id) } }
    }

    /// Same side and within two minutes: one group (2 pt apart, one time under the last).
    static func sameGroup(_ a: PhoneMessage?, _ b: PhoneMessage?) -> Bool {
        guard let a, let b else { return false }
        return a.sent == b.sent && abs(b.date.timeIntervalSince(a.date)) < 120
    }

    private var header: some View {
        HStack(spacing: 10) {
            PhoneAvatar(name: title, size: 28)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.headline).lineLimit(1)
                // QA D9: the number stays under the name; the calendar line comes in addition.
                if title != target.address {
                    Text(target.address).font(.subheadline).foregroundStyle(PhoneAppsStyle.secondary).lineLimit(1)
                }
                if let availability = contact.flatMap({ calendar.availability(emails: $0.emails) }) {
                    AvailabilityLabel(text: CalendarMath.describe(availability))
                }
            }
            Spacer()
            CallMenu(store: store, number: target.address, actions: actions, preferred: conversationSIM) { Image(systemName: "phone") }
                .help("Call \(target.address)").accessibilityLabel("Call \(title)")
            if let contact {
                Button { showInfo.toggle() } label: { Image(systemName: "info.circle") }
                    .buttonStyle(.borderless).help("Details").accessibilityLabel("Details for \(title)")
                    .popover(isPresented: $showInfo, arrowEdge: .bottom) {
                        ContactDetailView(contact: contact, store: store, calendar: calendar, actions: actions, onBack: nil)
                            .frame(width: 340, height: 440)
                    }
            }
        }
        .font(.title3)
        .padding(.horizontal, 14).padding(.vertical, 8)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private func bubble(_ message: PhoneMessage, grouped: Bool, lastInGroup: Bool) -> some View {
        HStack {
            if message.sent { Spacer(minLength: 90) }
            VStack(alignment: message.sent ? .trailing : .leading, spacing: 3) {
                ForEach(message.attachments, id: \.part) { attachment in
                    AttachmentView(attachment: attachment, store: store)
                        .opacity(message.pending == .sending ? 0.6 : 1)
                }
                if !message.body.isEmpty || message.attachments.isEmpty {
                Text(message.body)
                    .font(.body)
                    .foregroundStyle(message.sent ? Color.white : Color.primary)
                    .textSelection(.enabled)
                    .padding(.horizontal, 12).padding(.vertical, 7)
                    .background {
                        RoundedRectangle(cornerRadius: 18, style: .continuous)
                            .fill(message.sent ? PhoneAppsStyle.sentBubble : PhoneAppsStyle.receivedBubble)
                        if PhoneAppsStyle.increasedContrast {
                            RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(Color(nsColor: .separatorColor))
                        }
                    }
                    .opacity(message.pending == .sending ? 0.6 : 1)
                }
                switch message.pending {
                case .sending:
                    Text("Sending…").font(.caption).foregroundStyle(PhoneAppsStyle.secondary)
                case let .failed(reason):
                    HStack(spacing: 4) {
                        Image(systemName: "exclamationmark.circle").foregroundStyle(PhoneAppsStyle.missed)
                        Text(PhoneAppsStore.canRetry(reason) ? "Not Delivered" : reason).foregroundStyle(PhoneAppsStyle.missed)
                        if PhoneAppsStore.canRetry(reason) { Button("Try Again") { store.retry(message) }.buttonStyle(.link) }
                    }
                    .font(.caption)
                    .help(reason)
                case nil:
                    if lastInGroup {
                        HStack(spacing: 4) {
                            if store.dualSIM, let sim = store.sim(message.subID) { SimBadge(sim: sim) }
                            Text(message.date.formatted(date: .omitted, time: .shortened)).font(.caption).foregroundStyle(PhoneAppsStyle.secondary)
                        }
                    }
                }
            }
            .frame(maxWidth: 520, alignment: message.sent ? .trailing : .leading)
            if !message.sent { Spacer(minLength: 90) }
        }
        .padding(.top, grouped ? 2 : 8)
        .accessibilityElement(children: .combine)
    }

    private var canSend: Bool {
        attachment != nil || !draft.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var composer: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let attachmentProblem {
                Label(attachmentProblem, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(PhoneAppsStyle.missed)
            }
            if let attachment { attachmentChip(attachment) }
            if recorder.recording { recordingBar } else { composerRow }
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
        .background(Color(nsColor: .windowBackgroundColor))
        .onChange(of: recorder.recording) { _, recording in
            // Ninety seconds reached: the recording waits to be sent like one you stopped.
            if !recording, let data = recorder.stop() { attachVoice(data) }
        }
        .onChange(of: recorder.problem) { _, problem in if let problem { attachmentProblem = problem; recorder.problem = nil } }
        // P6: another conversation or a closed window ends the recording; nothing stays on disk.
        .onDisappear { if recorder.recording { recorder.cancel() } }
    }

    private var composerRow: some View {
        HStack(alignment: .bottom, spacing: 8) {
            Button(action: chooseFile) { Image(systemName: "paperclip") }
                .buttonStyle(.borderless).font(.title3).padding(.bottom, 4)
                .help("Attach a photo, GIF, voice message or video (MMS)").accessibilityLabel("Attach")
            Button { attachmentProblem = nil; recorder.start() } label: { Image(systemName: "mic") }
                .buttonStyle(.borderless).font(.title3).padding(.bottom, 4)
                .help("Record a voice message").accessibilityLabel("Record a voice message")
            // Return sends; Option-Return adds a line. Spelling and grammar as in Apple's Messages.
            ComposerTextView(text: draft, placeholder: attachment == nil ? "Text Message · SMS" : "Add a message · MMS",
                             focus: $composerFocused, onSubmit: send)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 12).padding(.vertical, 6)
                .background(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(Color(nsColor: .separatorColor)))
            if store.dualSIM {
                Menu {
                    ForEach(store.sims) { sim in
                        Button { chosenSIM = sim.subID } label: {
                            Text(sim.subID == sendingSIM ? "✓ \(sim.name)" : sim.name)
                        }
                    }
                } label: {
                    if let sim = store.sim(sendingSIM) { SimBadge(sim: sim) } else { Image(systemName: "simcard") }
                }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().padding(.bottom, 6)
                .help("Send from \(store.sim(sendingSIM)?.name ?? "SIM")")
                .accessibilityLabel("SIM: \(store.sim(sendingSIM)?.name ?? "default")")
            }
            Button { composerFocused = true; NSApp.orderFrontCharacterPalette(nil) } label: { Image(systemName: "face.smiling") }
                .buttonStyle(.borderless).font(.title3).padding(.bottom, 4)
                .help("Emoji & Symbols (⌃⌘Space)").accessibilityLabel("Emoji")
            if canSend {
                Button(action: send) {
                    Image(systemName: "arrow.up.circle.fill").font(.system(size: 24)).foregroundStyle(Color.accentColor)
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("Send")
            }
        }
    }

    private var recordingBar: some View {
        HStack(spacing: 10) {
            Circle().fill(Color.red).frame(width: 10, height: 10)
            Text("Recording \(PhoneAppsFormat.duration(recorder.elapsed)) / \(PhoneAppsFormat.duration(VoiceRecorder.maxSeconds))")
                .monospacedDigit()
            Spacer()
            Button("Cancel") { recorder.cancel() }.keyboardShortcut(.cancelAction)
            Button("Done") { if let data = recorder.stop() { attachVoice(data) } }.keyboardShortcut(.defaultAction)
        }
        .padding(.vertical, 4)
    }

    private func attachmentChip(_ attachment: OutgoingAttachment) -> some View {
        HStack(spacing: 8) {
            if attachment.type.hasPrefix("image/") {
                AnimatedImage(data: attachment.data).frame(maxWidth: 56, maxHeight: 56).clipShape(RoundedRectangle(cornerRadius: 6))
            } else {
                Image(systemName: attachment.type.hasPrefix("audio/") ? "waveform" : "video").font(.title2)
            }
            Text("\(attachment.type.hasPrefix("audio/") ? "Voice message" : attachment.type.hasPrefix("video/") ? "Video" : attachment.type == "image/gif" ? "GIF" : "Photo") · \(attachment.data.count / 1_024) kB")
                .font(.caption).foregroundStyle(PhoneAppsStyle.secondary)
            Button { self.attachment = nil } label: { Image(systemName: "xmark.circle.fill") }
                .buttonStyle(.borderless).foregroundStyle(PhoneAppsStyle.secondary).accessibilityLabel("Remove attachment")
        }
        .padding(6)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color(nsColor: .quaternaryLabelColor).opacity(0.4)))
    }

    private func chooseFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image, .gif, .audio, .movie]
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url, let data = try? Data(contentsOf: url) else { return }
        attach(data, UTType(filenameExtension: url.pathExtension) ?? .data)
    }

    private func attach(_ data: Data, _ type: UTType) {
        switch MessagesMedia.prepare(data: data, type: type, limit: store.mmsLimit) {
        case let .success(prepared): attachment = prepared; attachmentProblem = nil; composerFocused = true
        case let .failure(problem): attachmentProblem = problem.message
        }
    }

    private func attachVoice(_ data: Data) {
        attach(data, .mpeg4Audio)
    }

    private func send() {
        let text = draft.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if let attachment {
            store.sendAttachment(attachment.data, type: attachment.type, name: attachment.name, text: text, to: target.address,
                                 threadID: threadID, subID: sendingSIM)
            self.attachment = nil
            draft.wrappedValue = ""
            return
        }
        guard !text.isEmpty else { return }
        store.sendText(text, to: target.address, threadID: threadID, subID: sendingSIM)
        draft.wrappedValue = ""
    }
}
