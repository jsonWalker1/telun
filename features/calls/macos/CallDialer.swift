import Foundation

/// What the Mac shows while it places a call on the phone: the status line, the call number waiting for a connection,
/// and the request waiting for the phone's answer. It sends nothing; Pairing does, and tells this what happened.
@MainActor
final class CallDialer {
    static let transientSeconds: TimeInterval = 6
    static let answerSeconds: TimeInterval = 10
    static let connectionSeconds: TimeInterval = 30

    /// Starts `action` after a delay; the result cancels it. Injected so tests need not wait.
    typealias Schedule = (TimeInterval, @escaping @MainActor () -> Void) -> () -> Void

    private(set) var status: String? {
        didSet { onStatus(status) }
    }
    private var pendingNumber: String?
    private var request: (id: String, phone: String)?
    private var cancelStatusTimer: (() -> Void)?
    private var cancelAnswerTimer: (() -> Void)?
    private var cancelConnectionTimer: (() -> Void)?
    private let schedule: Schedule
    private let onStatus: (String?) -> Void

    init(schedule: @escaping Schedule = CallDialer.dispatchQueueSchedule, onStatus: @escaping (String?) -> Void) {
        self.schedule = schedule
        self.onStatus = onStatus
    }

    /// A message that fades after a few seconds.
    func showBriefly(_ text: String) {
        cancelStatusTimer?()
        status = text
        cancelStatusTimer = schedule(Self.transientSeconds) { [weak self] in
            self?.status = nil
            self?.cancelStatusTimer = nil
        }
    }

    /// Ends whatever the line was about: the wait for an answer, the message, the status.
    func clear() {
        cancelAnswerTimer?()
        cancelAnswerTimer = nil
        cancelStatusTimer?()
        cancelStatusTimer = nil
        request = nil
        status = nil
    }

    /// A call to a number the phone was not ready for (a phone link opened while it was away): `dispatch` runs
    /// as soon as `isReady` says so, at the latest when the connection arrives; after 30 s it gives up.
    func queue(_ number: String, isReady: @escaping () -> Bool, dispatch: @escaping (String) -> Void) {
        cancelConnectionTimer?()
        pendingNumber = number
        self.isReady = isReady
        self.dispatch = dispatch
        if flush() { return }
        cancelStatusTimer?()
        cancelStatusTimer = nil
        status = "Waiting for Android connection…"
        cancelConnectionTimer = schedule(Self.connectionSeconds) { [weak self] in
            guard let self, self.pendingNumber == number else { return }
            self.dropQueued()
            self.showBriefly("Android did not connect in time")
        }
    }

    private var isReady: () -> Bool = { false }
    private var dispatch: (String) -> Void = { _ in }

    /// Runs the queued call if the phone is ready now; true when it did.
    @discardableResult
    func flush() -> Bool {
        guard let number = pendingNumber, isReady() else { return false }
        dropQueued()
        dispatch(number)
        return true
    }

    func dropQueued() {
        pendingNumber = nil
        cancelConnectionTimer?()
        cancelConnectionTimer = nil
    }

    /// The call request is on its way to `phone`; no answer in 10 s ends the wait.
    func requestSent(id: String, to phone: String) {
        cancelStatusTimer?()
        cancelStatusTimer = nil
        request = (id, phone)
        status = "Sending call request…"
        cancelAnswerTimer?()
        cancelAnswerTimer = schedule(Self.answerSeconds) { [weak self] in
            guard self?.request?.id == id else { return }
            self?.request = nil
            self?.showBriefly("Android did not confirm the call request")
        }
    }

    /// The phone's answer, by the id of the request and the phone that sent it; anything else is not ours.
    func answered(kind: String, requestID: String?, from phone: String) {
        guard let requestID, request?.id == requestID, request?.phone == phone else { return }
        request = nil
        cancelAnswerTimer?()
        cancelAnswerTimer = nil
        switch kind {
        case "calls.started": showBriefly("Call started on Android")
        case "calls.confirmation_required": showBriefly("Confirm the call from the Android notification")
        default: showBriefly("Android rejected the call request")
        }
    }

    nonisolated static func dispatchQueueSchedule(_ delay: TimeInterval, _ action: @escaping @MainActor () -> Void) -> () -> Void {
        let work = DispatchWorkItem { MainActor.assumeIsolated { action() } }
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
        return { work.cancel() }
    }
}
