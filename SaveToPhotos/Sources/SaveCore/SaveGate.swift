import Foundation

/// Every entry point that can save (in-app button, Shortcuts intent, share
/// handoff) goes through here. Without it two runs purge the same Work
/// directory and delete each other's downloads mid-save.
public actor SaveGate {
    public static let shared = SaveGate()
    private var busy = false

    private init() {}

    public func begin() -> Bool {
        if busy { return false }
        busy = true
        return true
    }

    public func end() {
        busy = false
    }

    public func isBusy() -> Bool { busy }
}
