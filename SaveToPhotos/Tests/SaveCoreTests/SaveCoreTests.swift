import XCTest
@testable import SaveCore

final class SaveCoreTests: XCTestCase {

    func testFindsFirstURLInArabicText() {
        let text = "بص اللينك ده https://www.instagram.com/reel/Cxyz123/?igsh=abc وحاول تنزله"
        let url = LinkIntake.firstURL(in: text)
        XCTAssertNotNil(url)
        XCTAssertEqual(url?.host, "www.instagram.com")
        XCTAssertEqual(url?.query, nil, "tracking parameters must be stripped")
    }

    func testTrimsTrailingPunctuation() {
        let url = LinkIntake.firstURL(in: "شوف (https://example.com/a.jpg).")
        XCTAssertEqual(url?.absoluteString, "https://example.com/a.jpg")
    }

    func testRejectsNonHTTPText() {
        XCTAssertNil(LinkIntake.firstURL(in: "مفيش لينك هنا خالص"))
        XCTAssertNil(LinkIntake.firstURL(in: "ftp://example.com/file"))
    }

    func testSnapchatIsReportedUnsupported() {
        let url = URL(string: "https://www.snapchat.com/spotlight/abc")!
        XCTAssertEqual(LinkIntake.isUnsupported(url), "Snapchat")
    }

    func testMetaMapReadsPropertyAndName() {
        let html = """
        <html><head>
        <meta property="og:video" content="https://cdn.example.com/v.mp4?a=1&amp;b=2" />
        <meta name='og:image' content='https://cdn.example.com/i.jpg' />
        <meta name="twitter:image" content="https://cdn.example.com/t.jpg">
        </head></html>
        """
        let map = HTMLScan.metaMap(html)
        XCTAssertEqual(map["og:video"], "https://cdn.example.com/v.mp4?a=1&b=2")
        XCTAssertEqual(map["og:image"], "https://cdn.example.com/i.jpg")
        XCTAssertEqual(map["twitter:image"], "https://cdn.example.com/t.jpg")
    }

    func testJSONEscapesAreDecoded() {
        let raw = "https:\\/\\/cdn.example.com\\/v.mp4?x=1\\u0026y=2"
        XCTAssertEqual(HTMLScan.unescapeJSON(raw), "https://cdn.example.com/v.mp4?x=1&y=2")
    }

    func testJSONValuesPullEmbeddedURLs() {
        let html = "<script>var x = {\"playAddr\":\"https:\\/\\/v16.tiktokcdn.com\\/a.mp4\"};</script>"
        let values = HTMLScan.jsonValues(html, keys: ["playAddr"])
        XCTAssertEqual(values.first, "https://v16.tiktokcdn.com/a.mp4")
    }

    func testSniffRecognisesCommonContainers() {
        XCTAssertEqual(MediaInspector.describe(Data([0xFF, 0xD8, 0xFF, 0xE0, 0, 0, 0, 0])), "jpeg")
        XCTAssertEqual(MediaInspector.describe(Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])), "png")
        let mp4 = Data([0, 0, 0, 0x18] + Array("ftypisom".utf8))
        XCTAssertTrue(MediaInspector.describe(mp4).hasPrefix("mp4"))
        let mov = Data([0, 0, 0, 0x14] + Array("ftypqt  ".utf8))
        XCTAssertEqual(MediaInspector.describe(mov), "mov")
    }

    func testKindMappingPrefersContentType() {
        XCTAssertEqual(MediaInspector.kind(forSniff: "jpeg", contentType: nil), .image)
        XCTAssertEqual(MediaInspector.kind(forSniff: "", contentType: "video/mp4"), .video)
        XCTAssertEqual(MediaInspector.kind(forSniff: "html/text", contentType: "text/html"), .unknown)
    }

    func testExtensionForSniff() {
        XCTAssertEqual(MediaInspector.fileExtension(for: "jpeg", kind: .image), "jpg")
        XCTAssertEqual(MediaInspector.fileExtension(for: "mp4 (isom)", kind: .video), "mp4")
        XCTAssertEqual(MediaInspector.fileExtension(for: "", kind: .video), "mp4")
    }

    func testPhotoAccessText() {
        XCTAssertTrue(PhotoAccess.authorized.canAdd)
        XCTAssertTrue(PhotoAccess.limited.canAdd)
        XCTAssertFalse(PhotoAccess.denied.canAdd)
        XCTAssertFalse(PhotoAccess.notDetermined.canAdd)
    }
}
