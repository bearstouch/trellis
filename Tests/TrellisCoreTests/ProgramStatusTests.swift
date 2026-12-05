import XCTest
@testable import TrellisCore

/// FR-PS01, FR-PS02, FR-PS05: OSC 7501 payloads (the bytes after `7501;`) parse into records, and a pane shows its most urgent.
final class ProgramStatusTests: XCTestCase {
    private let now = Date(timeIntervalSinceReferenceDate: 1_000)

    private func parse(_ payload: String) -> ProgramStatusMessage? { ProgramStatusMessage.parse(Array(payload.utf8)) }
    private func b64(_ text: String) -> String { Data(text.utf8).base64EncodedString() }

    private func records(_ payloads: String...) -> PaneProgramStatus {
        var status = PaneProgramStatus()
        for (index, payload) in payloads.enumerated() {
            guard let message = parse(payload) else { continue }
            status.apply(message, at: now.addingTimeInterval(TimeInterval(index)))
        }
        return status
    }

    func testWorkingReportCreatesRecord() {
        let status = records("state=working:id=build:progress=40")
        XCTAssertEqual(status.records["build"]?.report, ProgramStatusReport(id: "build", state: .working, progress: 40))
        XCTAssertEqual(status.shown?.state, .working)
        XCTAssertEqual(status.shown?.progress, 40)
        XCTAssertEqual(status.shown?.recordID, "build")
        XCTAssertEqual(parse("?"), .query)
    }

    func testReportReplacesRecordEntirely() {
        let status = records("state=blocked:kind=permission:app=deploy:title=\(b64("Prod"))", "state=working")
        XCTAssertEqual(status.records[""]?.report, ProgramStatusReport(state: .working), "Kind, app and title are gone with the new report")
    }

    func testUnknownStateDiscardsReport() {
        XCTAssertNil(parse("state=sleeping"))
        XCTAssertNil(parse("state=WORKING"))
        XCTAssertTrue(records("state=sleeping").isEmpty)
    }

    func testMissingStateDiscards() {
        XCTAssertNil(parse("id=build:progress=10"))
        XCTAssertNil(parse(""))
        XCTAssertNil(parse("state"), "A pair without = is invalid")
        XCTAssertNil(parse("state=working:"), "An empty pair is invalid")
    }

    func testDuplicateKeyDiscards() {
        XCTAssertNil(parse("state=working:state=done"))
        XCTAssertNil(parse("state=working:id=a:id=b"))
        XCTAssertNil(parse("state=working:x=1:x=2"), "Unknown keys can't repeat either")
        XCTAssertNil(parse("state=working:\(String(repeating: "k", count: 17))=1"), "A key over 16 bytes")
        XCTAssertNotNil(parse("state=working:\(String(repeating: "k", count: 16))=1"))
    }

    func testKindOnlyWithBlocked() {
        XCTAssertNil(parse("state=done:kind=auth"))
        XCTAssertNil(parse("state=blocked:kind=other"))
        for kind in ProgramStatusKind.allCases {
            guard case .report(let report)? = parse("state=blocked:kind=\(kind.rawValue)") else { return XCTFail(kind.rawValue) }
            XCTAssertEqual(report.kind, kind)
        }
        XCTAssertNotNil(parse("state=blocked"), "A blocked report needs no kind")
    }

    func testProgressOnlyWithWorkingOrBlocked() {
        XCTAssertNotNil(parse("state=working:progress=5"))
        XCTAssertNotNil(parse("state=blocked:progress=5"))
        for state in ["done", "error", "idle", "clear"] { XCTAssertNil(parse("state=\(state):progress=5"), state) }
    }

    func testProgressBounds0And100() {
        XCTAssertNotNil(parse("state=working:progress=0"))
        XCTAssertNotNil(parse("state=working:progress=100"))
        for value in ["101", "-1", "", "4.5", "1000", "0x1", " 5"] { XCTAssertNil(parse("state=working:progress=\(value)"), value) }
    }

    func testIdSegmentAndDepthLimits() {
        let segment = String(repeating: "a", count: 32)
        XCTAssertNotNil(parse("state=working:id=\(segment)"))
        XCTAssertNil(parse("state=working:id=\(segment)a"), "A segment over 32 bytes")
        XCTAssertNotNil(parse("state=working:id=\(Array(repeating: "s", count: 8).joined(separator: "/"))"))
        XCTAssertNil(parse("state=working:id=\(Array(repeating: "s", count: 9).joined(separator: "/"))"), "Over 8 levels")
        XCTAssertNil(parse("state=working:id=\(Array(repeating: String(repeating: "b", count: 20), count: 7).joined(separator: "/"))"), "Over 128 bytes")
        for bad in ["", "a//b", "/a", "a/", "a b", "a;b", "é"] { XCTAssertNil(parse("state=working:id=\(bad)"), bad) }
        XCTAssertNotNil(parse("state=working:id=A-z_0.9/x"))
    }

    func testAppInheritedFromParent() {
        let status = records("state=working:app=cargo", "state=working:id=build:app=make", "state=error:id=build/test/unit", "state=working:id=lint")
        XCTAssertEqual(status.app(for: "build/test/unit"), "make", "The nearest ancestor with an app")
        XCTAssertEqual(status.app(for: "lint"), "cargo", "The root's")
        XCTAssertEqual(status.shown?.app, "make")
        XCTAssertNil(parse("state=working:app=\(String(repeating: "a", count: 33))"))
        XCTAssertNil(parse("state=working:app=my app"))
        XCTAssertNil(parse("state=working:app="))
    }

    func testTitleAndMsgBase64Utf8Limits() {
        guard case .report(let report)? = parse("state=done:title=\(b64("Tests")):msg=\(b64("212 passed ✓"))") else { return XCTFail() }
        XCTAssertEqual(report.title, "Tests")
        XCTAssertEqual(report.message, "212 passed ✓")
        XCTAssertNotNil(parse("state=done:title=\(b64(String(repeating: "t", count: 192)))"))
        XCTAssertNil(parse("state=done:title=\(b64(String(repeating: "t", count: 193)))"), "Over 192 bytes decoded")
        XCTAssertNotNil(parse("state=done:msg=\(b64(String(repeating: "m", count: 2_048)))"))
        XCTAssertNil(parse("state=done:msg=\(b64(String(repeating: "m", count: 2_049)))"), "Over 2,048 bytes decoded")
        XCTAssertNil(parse("state=done:title=not*base64"))
        XCTAssertNil(parse("state=done:title=\(Data([0xff, 0xfe]).base64EncodedString())"), "Not UTF-8")
        guard case .report(let unpadded)? = parse("state=done:title=\(b64("Deploy prod").replacingOccurrences(of: "=", with: ""))") else { return XCTFail() }
        XCTAssertEqual(unpadded.title, "Deploy prod", "Unpadded base64 is accepted")
        XCTAssertNil(parse("state=done:title=QUJDR"), "A length of 4n+1 is never base64")
        guard case .report(let empty)? = parse("state=done:title=") else { return XCTFail() }
        XCTAssertNil(empty.title, "Empty text is no text")
    }

    func testControlCharacterInTextDiscards() {
        for text in ["a\u{1b}[31m", "line\nbreak", "tab\there", "del\u{7f}", "c1\u{9b}x"] {
            XCTAssertNil(parse("state=done:title=\(b64(text))"), text.debugDescription)
            XCTAssertNil(parse("state=done:msg=\(b64(text))"), text.debugDescription)
        }
    }

    func testUnknownKeyIgnored() {
        XCTAssertEqual(parse("state=done:future=1"), .report(ProgramStatusReport(state: .done)))
        XCTAssertEqual(parse("future=x:state=done"), .report(ProgramStatusReport(state: .done)))
    }

    func testSequenceOver4096Discards() {
        // The sequence after ESC ] is "7501;" plus the payload: 4,096 bytes in all is the most allowed.
        let fits = "state=done:pad=" + String(repeating: "x", count: 4_096 - 5 - 15)
        XCTAssertEqual(fits.utf8.count + 5, 4_096)
        XCTAssertNotNil(parse(fits))
        XCTAssertNil(parse(fits + "x"))
        XCTAssertNil(parse("state=done:pad=" + String(repeating: "x", count: 5_000)))
    }

    func testClearRemovesSubtree() {
        var status = records("state=working:id=build", "state=working:id=build/test", "state=working:id=lint", "state=working:id=builder")
        XCTAssertEqual(parse("state=clear:id=build"), .clear(id: "build"))
        XCTAssertTrue(status.apply(.clear(id: "build"), at: now))
        XCTAssertEqual(Set(status.records.keys), ["lint", "builder"], "A sibling sharing the prefix stays")
        XCTAssertFalse(status.apply(.clear(id: "missing"), at: now))
    }

    func testClearWithoutIdRemovesAll() {
        var status = records("state=working:id=build", "state=done", "state=working:id=lint")
        XCTAssertEqual(parse("state=clear"), .clear(id: ""))
        XCTAssertTrue(status.apply(.clear(id: ""), at: now))
        XCTAssertTrue(status.isEmpty)
        XCTAssertNil(status.shown)
        XCTAssertNil(parse("state=clear:kind=auth"))
    }

    func testRecordCapAt256() {
        var status = PaneProgramStatus()
        for index in 0..<300 { status.apply(.report(ProgramStatusReport(id: "r\(index)", state: .working)), at: now) }
        XCTAssertEqual(status.records.count, PaneProgramStatus.recordLimit)
        XCTAssertNil(status.records["r256"])
        XCTAssertTrue(status.apply(.report(ProgramStatusReport(id: "r0", state: .done)), at: now), "An existing record still updates")
        XCTAssertEqual(status.records["r0"]?.report.state, .done)
    }

    func testShownStatusPrecedence() {
        XCTAssertEqual(records("state=idle:id=a", "state=done:id=b", "state=working:id=c", "state=error:id=d", "state=blocked:id=e").shown?.recordID, "e")
        XCTAssertEqual(records("state=blocked:id=e", "state=error:id=d", "state=working:id=c", "state=done:id=b", "state=idle:id=a").shown?.recordID, "e")
        XCTAssertEqual(records("state=idle:id=a", "state=done:id=b", "state=working:id=c", "state=error:id=d").shown?.state, .error)
        XCTAssertEqual(records("state=idle:id=a", "state=done:id=b", "state=working:id=c").shown?.state, .working)
        XCTAssertEqual(records("state=idle:id=a", "state=done:id=b").shown?.state, .done)
        XCTAssertEqual(records("state=working:id=a", "state=working:id=b").shown?.recordID, "b", "Ties go to the most recently updated")
        XCTAssertEqual(records("state=working:id=b", "state=working:id=a", "state=working:id=b:progress=3").shown?.recordID, "b")
        // Words for each state and kind, never color alone (FR-PS11).
        XCTAssertEqual(ProgramStatusShown(state: .blocked, kind: .permission).label, "Needs approval")
        XCTAssertEqual(ProgramStatusShown(state: .blocked, kind: .question).label, "Question")
        XCTAssertEqual(ProgramStatusShown(state: .blocked, kind: .auth).label, "Sign-in needed")
        XCTAssertEqual(ProgramStatusShown(state: .blocked).label, "Needs you")
        XCTAssertEqual(ProgramStatusShown(state: .blocked, kind: .permission, title: "Deploy prod").headerText, "Needs approval · Deploy prod")
        XCTAssertEqual(ProgramStatusShown(state: .blocked, kind: .permission, title: "Deploy prod").spokenText, "needs approval: Deploy prod")
        XCTAssertEqual(ProgramStatusShown(state: .working, progress: 40).spokenText, "progress 40 percent")
        XCTAssertEqual(ProgramStatusShown(state: .working, progress: 40).headerText, "Working 40%")
        let long = ProgramStatusShown(state: .done, title: String(repeating: "x", count: 192)).headerText
        XCTAssertEqual(long.count, 80, "One line of at most 80 characters (FR-PS08)")
        XCTAssertEqual(ProgramStatusShown(state: .done, title: "a\u{202E}b").headerText, "Done · a b", "Bidi overrides are cleaned")
    }
}
