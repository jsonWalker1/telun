import AppKit

// Entry point of Telun. The single-instance lock is the first thing the process does (spec 6.2, R-SI2): the
// SwiftUI app, and with it every identity, transport and observer, is created only once the lock is held.
// A second instance shows a message and quits (code 0); a lock that cannot be taken safely is a failure (code 1).
// NSAlert works here without a running NSApplication (spike S-5, 2026-12-24).
switch InstanceLock.acquireForProcess() {
case .held:
    BridgeyApp.main()
case .busy:
    InstanceLockAlert.show(title: "Telun is already running", detail: "Quit the running Telun first if you want to start another one.")
    exit(0)
case .failed(let failure):
    InstanceLockAlert.show(title: "Telun cannot start", detail: failure.message)
    exit(1)
}
