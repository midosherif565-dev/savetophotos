import Foundation
import Darwin

public enum PythonStatus: Equatable {
    case notStarted
    case unavailable(String)
    case ready(String)
    case failed(String)

    public var isReady: Bool {
        if case .ready = self { return true }
        return false
    }

    public var arabic: String {
        switch self {
        case .notStarted: return "لسه ما اشتغلش"
        case .unavailable(let reason): return "مش متاح: \(reason)"
        case .ready: return "اشتغل (لازم تتأكد بالفحص تحت)"
        case .failed(let reason): return "فشل: \(reason)"
        }
    }

    public var english: String {
        switch self {
        case .notStarted: return "not started"
        case .unavailable(let reason): return "unavailable: \(reason)"
        case .ready(let home): return "ready at \(home)"
        case .failed(let reason): return "failed: \(reason)"
        }
    }
}

/// CPython is loaded with dlopen at runtime and never linked, so a signing
/// failure degrades to the Swift extractor instead of a dead app.
///
/// The one thing this cannot survive is calling Py_InitializeEx with a wrong
/// home: that calls fatal_error and aborts the process. So every precondition is
/// checked on disk first, and Python is only initialised when the stdlib, the
/// encodings package and lib-dynload are all present.
public final class PythonRuntime {
    public static let shared = PythonRuntime()

    private typealias InitFn = @convention(c) (Int32) -> Void
    private typealias RunFn = @convention(c) (UnsafePointer<CChar>) -> Int32
    private typealias SaveThreadFn = @convention(c) () -> UnsafeMutableRawPointer?
    private typealias GilEnsureFn = @convention(c) () -> Int32
    private typealias GilReleaseFn = @convention(c) (Int32) -> Void
    private typealias IsInitFn = @convention(c) () -> Int32

    private let lock = NSLock()
    private var _status: PythonStatus = .notStarted
    private var bootstrapped = false
    private var runFn: RunFn?
    private var gilEnsureFn: GilEnsureFn?
    private var gilReleaseFn: GilReleaseFn?
    private var home = ""

    private init() {}

    public var status: PythonStatus {
        lock.lock(); defer { lock.unlock() }
        return _status
    }

    private func setStatus(_ value: PythonStatus) {
        lock.lock(); _status = value; lock.unlock()
    }

    // MARK: - Layout

    public var pythonRoot: String? {
        guard let resources = Bundle.main.resourcePath else { return nil }
        let root = resources + "/python"
        return FileManager.default.fileExists(atPath: root) ? root : nil
    }

    /// Derived, not hardcoded: a tarball bump must not silently degrade the app
    /// to the Swift extractor.
    public var stdlibDirectoryName: String? {
        guard let root = pythonRoot else { return nil }
        let libRoot = root + "/lib"
        let entries = (try? FileManager.default.contentsOfDirectory(atPath: libRoot)) ?? []
        var best: (version: [Int], name: String)?
        for entry in entries where entry.hasPrefix("python3.") {
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: libRoot + "/" + entry, isDirectory: &isDirectory),
                  isDirectory.boolValue else { continue }
            let version = entry.dropFirst("python".count).split(separator: ".").compactMap { Int($0) }
            guard !version.isEmpty else { continue }
            if best == nil || Self.versionIsNewer(version, than: best!.version) {
                best = (version, entry)
            }
        }
        return best?.name
    }

    /// Component-wise, zero-padded comparison. Arrays are not Comparable in
    /// Swift, so "3.13" > "3.9" has to be decided by number, not by string or
    /// array order. Padding means "3.13" and "3.13.0" tie.
    static func versionIsNewer(_ candidate: [Int], than current: [Int]) -> Bool {
        let count = max(candidate.count, current.count)
        for index in 0..<count {
            let left = index < candidate.count ? candidate[index] : 0
            let right = index < current.count ? current[index] : 0
            if left != right { return left > right }
        }
        return false
    }

    public var stdlibPath: String? {
        guard let root = pythonRoot, let name = stdlibDirectoryName else { return nil }
        let lib = root + "/lib/" + name
        return FileManager.default.fileExists(atPath: lib + "/os.py") ? lib : nil
    }

    public var libDynloadPath: String? {
        guard let stdlib = stdlibPath else { return nil }
        let path = stdlib + "/lib-dynload"
        return FileManager.default.fileExists(atPath: path) ? path : nil
    }

    public func binaryPath() -> String? {
        var candidates: [String] = []
        if let frameworks = Bundle.main.privateFrameworksPath {
            candidates.append(frameworks + "/Python.framework/Python")
            candidates.append(frameworks + "/Python.framework/Versions/Current/Python")
        }
        candidates.append(Bundle.main.bundlePath + "/Frameworks/Python.framework/Python")
        return candidates.first(where: { FileManager.default.fileExists(atPath: $0) })
    }

    // MARK: - Start

    @discardableResult
    public func start() -> PythonStatus {
        // The lock is held for the whole initialisation: releasing it early let a
        // second caller read ".notStarted" while the first was still working and
        // silently drop to the Swift extractor.
        lock.lock()
        defer { lock.unlock() }
        if bootstrapped {
            return _status
        }
        bootstrapped = true

        guard let binary = binaryPath() else {
            return finishStart(.unavailable("Frameworks/Python.framework/Python مش موجود في الحزمة"))
        }
        guard let stdlib = stdlibPath else {
            return finishStart(.unavailable("stdlib مش موجود (python/lib/python3.13/os.py)"))
        }
        guard FileManager.default.fileExists(atPath: stdlib + "/encodings/__init__.py") else {
            return finishStart(.unavailable("encodings ناقص في الـstdlib"))
        }
        guard libDynloadPath != nil else {
            return finishStart(.unavailable("lib-dynload ناقص — ssl و_socket مش هيتحملوا"))
        }
        guard let root = pythonRoot else {
            return finishStart(.unavailable("مجلد python مش موجود في الحزمة"))
        }

        guard let loaded = dlopen(binary, RTLD_NOW | RTLD_GLOBAL) else {
            let reason = dlerror().map { String(cString: $0) } ?? "dlopen refused the framework"
            return finishStart(.unavailable("dlopen: \(reason)"))
        }
        guard let initSym = dlsym(loaded, "Py_InitializeEx"),
              let runSym = dlsym(loaded, "PyRun_SimpleString"),
              let ensureSym = dlsym(loaded, "PyGILState_Ensure"),
              let releaseSym = dlsym(loaded, "PyGILState_Release") else {
            return finishStart(.unavailable("Python.framework ناقص رموز أساسية"))
        }
        let initFn = unsafeBitCast(initSym, to: InitFn.self)
        runFn = unsafeBitCast(runSym, to: RunFn.self)
        gilEnsureFn = unsafeBitCast(ensureSym, to: GilEnsureFn.self)
        gilReleaseFn = unsafeBitCast(releaseSym, to: GilReleaseFn.self)
        if let isInitSym = dlsym(loaded, "Py_IsInitialized") {
            let isInitFn = unsafeBitCast(isInitSym, to: IsInitFn.self)
            if isInitFn() != 0 { return finishStart(.ready(root)) }
        }

        home = root
        setenv("PYTHONHOME", root, 1)
        setenv("PYTHONDONTWRITEBYTECODE", "1", 1)
        setenv("PYTHONUTF8", "1", 1)
        setenv("PYTHONNOUSERSITE", "1", 1)

        initFn(0)

        if let isInitSym = dlsym(loaded, "Py_IsInitialized") {
            let isInitFn = unsafeBitCast(isInitSym, to: IsInitFn.self)
            if isInitFn() == 0 {
                return finishStart(.failed("Py_InitializeEx رجع من غير ما يشتغل"))
            }
        }
        if let saveThreadSym = dlsym(loaded, "PyEval_SaveThread") {
            let saveThread = unsafeBitCast(saveThreadSym, to: SaveThreadFn.self)
            _ = saveThread()
        }
        return finishStart(.ready(root))
    }

    private func finishStart(_ value: PythonStatus) -> PythonStatus {
        _status = value
        return value
    }

    // MARK: - Run

    /// Runs Python on its own thread so a long download never blocks a caller
    /// and never sits on the main thread.
    public func runAsync(_ script: String) async -> String {
        if status.isReady == false { _ = start() }
        guard status.isReady, let runFn = runFn, let ensure = gilEnsureFn, let release = gilReleaseFn else {
            return status.english
        }
        return await withCheckedContinuation { continuation in
            let thread = Thread {
                let state = ensure()
                let code = script.withCString { runFn($0) }
                release(state)
                continuation.resume(returning: code == 0 ? "" : "PyRun_SimpleString returned \(code)")
            }
            thread.stackSize = 8 * 1024 * 1024
            thread.name = "savetophotos.python"
            thread.start()
        }
    }

    /// What the diagnostics screen shows: does Python actually work here, with
    /// ssl and yt-dlp importable, not merely "initialised".
    public func probe() async -> String {
        let current = start()
        guard current.isReady else { return "python not ready: \(current.english)" }
        guard let probeDir = DocumentsDirectory.subdirectory("Probe") else { return "no probe directory" }
        let out = probeDir.appendingPathComponent("probe.txt")
        try? FileManager.default.removeItem(at: out)
        let script = """
        import sys
        lines = []
        lines.append("python " + sys.version.split()[0])
        lines.append("home " + str(sys.base_prefix))
        for name in ("encodings", "ssl", "_ctypes", "_socket", "_hashlib", "yt_dlp", "gallery_dl"):
            try:
                module = __import__(name)
                version = getattr(getattr(module, "version", None), "__version__", "")
                lines.append(name + " ok " + (version or ""))
            except Exception as exc:
                lines.append(name + " FAILED " + type(exc).__name__ + ": " + str(exc))
        lines.append("sys.path " + " | ".join(sys.path))
        open(r"\(out.path)", "w", encoding="utf-8").write("\\n".join(lines))
        """
        let failure = await runAsync(script)
        if let text = try? String(contentsOf: out, encoding: .utf8), text.isEmpty == false {
            return text
        }
        return failure.isEmpty ? "python ran but wrote no probe file" : failure
    }
}
