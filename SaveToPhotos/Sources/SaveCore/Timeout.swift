import Foundation

/// A probe or a download that never returns must not leave every button dead.
public enum Timeout {
    public static func run<T>(seconds: Double, fallback: T, operation: @escaping () async -> T) async -> T {
        await withTaskGroup(of: T?.self) { group in
            group.addTask { await operation() }
            group.addTask {
                try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first ?? fallback
        }
    }
}
