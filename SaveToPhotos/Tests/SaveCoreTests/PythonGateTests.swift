import XCTest
@testable import SaveCore

/// This is the test that would have caught a stdlib copied from include/, a
/// missing lib-dynload, or a framework that never got embedded: it loads the
/// real runtime and imports the modules the downloader cannot work without.
final class PythonGateTests: XCTestCase {

    func testPythonRuntimeLoadsSSLCtypesAndYtDlp() async throws {
        let status = PythonRuntime.shared.start()
        XCTAssertTrue(status.isReady, "python runtime is not usable: \(status.english)")

        let script = """
        import ssl
        import _ctypes
        import _socket
        import _hashlib
        import yt_dlp
        """
        let failure = await PythonRuntime.shared.runAsync(script)
        XCTAssertEqual(failure, "", "python imports failed: \(failure)")
    }

    func testStdlibAndLibDynloadExist() throws {
        XCTAssertNotNil(PythonRuntime.shared.stdlibPath, "python/lib/python3.13/os.py is missing from the app bundle")
        XCTAssertNotNil(PythonRuntime.shared.libDynloadPath, "lib-dynload is missing from the app bundle")
    }
}
