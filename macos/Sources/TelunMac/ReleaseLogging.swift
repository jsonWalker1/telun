import Foundation

#if !DEBUG
/// REL-15: a release build writes no debug log lines. This module-level `NSLog` shadows
/// Foundation's for every call in TelunMac, so the ~70 diagnostic lines (peer prefixes, state,
/// ports) are not compiled into the system log. The bounded, redacted export log
/// ("Export Diagnostics…") is a separate path and stays.
@inline(__always)
func NSLog(_ format: String, _ args: CVarArg...) {}
#endif
