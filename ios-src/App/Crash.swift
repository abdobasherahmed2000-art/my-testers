import Foundation

/** When the app closes by itself, keep where it was, and show it in «السجل» on the next start. */
enum CrashNote {
    static let file = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("last-crash.txt")

    static func install() {
        NSSetUncaughtExceptionHandler { e in CrashNote.write("\(e.name.rawValue): \(e.reason ?? "")") }
        for s in [SIGABRT, SIGSEGV, SIGBUS, SIGTRAP, SIGILL, SIGFPE] { signal(s, crashSignal) }
    }

    static func write(_ what: String) {
        // shortcut: not signal-safe, good enough to read a stack once; a real crash reporter if this misses
        let text = what + "\n" + Thread.callStackSymbols.prefix(25).joined(separator: "\n")
        try? text.write(to: file, atomically: false, encoding: .utf8)
    }

    /** The note left by the last run, once. */
    static func takeLast() -> String? {
        guard let t = try? String(contentsOf: file, encoding: .utf8) else { return nil }
        try? FileManager.default.removeItem(at: file); return t
    }
}

private func crashSignal(_ s: Int32) {
    CrashNote.write("signal \(s)")
    signal(s, SIG_DFL); raise(s)
}
