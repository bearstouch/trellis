import Foundation
import XCTest

@testable import TrellisLink

/// MC-12, MC-13, MC-14: joining output onto a repaint, the key bar's bytes, and the calls that act on a session.
final class MobileTerminalTests: XCTestCase {
    private let session = UUID()

    /// `OutputCursor.token`'s format (pinned against the Mac's in `OutputPacerTests`).
    private func token(_ offset: UInt64) -> String {
        var bytes = [UInt8]()
        withUnsafeBytes(of: UUID().uuid) { bytes += $0 }
        withUnsafeBytes(of: session.uuid) { bytes += $0 }
        withUnsafeBytes(of: offset.bigEndian) { bytes += $0 }
        return "oc1_" + Data(bytes).base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }

    private func output(_ text: String, at offset: UInt64, gap: Bool = false) -> LinkJSON {
        let bytes = Data(text.utf8)
        return .object([
            "base64": .string(bytes.base64EncodedString()), "cursor": .string(token(offset)), "nextCursor": .string(token(offset + UInt64(bytes.count))), "gap": .bool(gap)
        ])
    }

    private func written(_ steps: [MirrorSplicer.Step]) -> String {
        steps.compactMap { if case .write(let bytes, _) = $0 { String(decoding: bytes, as: UTF8.self) } else { nil } }.joined()
    }

    // MARK: MC-12: no byte missing or drawn twice

    func testOutputHeldBeforeTheAttachIsCutAtItsCursor() {
        var splicer = MirrorSplicer()
        // Subscribed first: these arrive before the attach answer, which was taken at offset 7.
        XCTAssertTrue(splicer.output(output("hello", at: 0)).isEmpty)
        XCTAssertTrue(splicer.output(output(" world", at: 5)).isEmpty)
        let steps = splicer.attached(cursor: token(7))
        XCTAssertEqual(written(steps), "orld", "bytes before the cursor are in the repaint already")
        XCTAssertEqual(written(splicer.output(output("!", at: 11))), "!")
        XCTAssertEqual(splicer.position, 12)
        if case .write(_, let ack)? = steps.last { XCTAssertEqual(LinkOutputCursor(token: ack)?.offset, 11) } else { XCTFail("acknowledges what it wrote") }
    }

    func testOutputOlderThanTheCursorIsDroppedAndAHoleAttachesAgain() {
        var splicer = MirrorSplicer()
        _ = splicer.attached(cursor: token(10))
        XCTAssertTrue(splicer.output(output("old", at: 2)).isEmpty)
        XCTAssertEqual(splicer.output(output("later", at: 20)), [.reattach], "bytes 10 to 20 never arrived")
        XCTAssertNil(splicer.position)
    }

    func testAGapAfterTheCursorAttachesAgainButOneTheAttachCoveredDoesNot() {
        var splicer = MirrorSplicer()
        // The Mac stopped the session (an empty gap), then the phone attached past it.
        _ = splicer.output(output("", at: 0, gap: true))
        XCTAssertEqual(splicer.attached(cursor: token(50)), [], "the attach answered that gap")
        XCTAssertEqual(splicer.output(output("x", at: 50, gap: true)), [.reattach])
    }

    func testTooMuchHeldBeforeTheAttachAttachesAgain() {
        var splicer = MirrorSplicer()
        let big = String(repeating: "y", count: MirrorSplicer.holdLimit / 2 + 1)
        _ = splicer.output(output(big, at: 0))
        _ = splicer.output(output(big, at: UInt64(big.utf8.count)))
        XCTAssertEqual(splicer.attached(cursor: token(0)), [.reattach])
    }

    func testAMalformedCursorAttachesAgain() {
        var splicer = MirrorSplicer()
        XCTAssertEqual(splicer.attached(cursor: "nope"), [.reattach])
    }

    // MARK: MC-13: exactly each key's bytes

    func testTheKeyBarSendsExactlyEachKeysBytes() {
        XCTAssertEqual(TerminalKey.escape.bytes(applicationCursor: false), [0x1B])
        XCTAssertEqual(TerminalKey.tab.bytes(applicationCursor: false), [0x09])
        XCTAssertEqual(TerminalKey.enter.bytes(applicationCursor: false), [0x0D])
        XCTAssertEqual(TerminalKey.up.bytes(applicationCursor: false), Array("\u{1B}[A".utf8))
        XCTAssertEqual(TerminalKey.left.bytes(applicationCursor: false), Array("\u{1B}[D".utf8))
        // Application cursor mode (DECCKM), as vim and less ask for.
        XCTAssertEqual(TerminalKey.up.bytes(applicationCursor: true), Array("\u{1B}OA".utf8))
        XCTAssertEqual(TerminalKey.down.bytes(applicationCursor: true), Array("\u{1B}OB".utf8))
        XCTAssertEqual(TerminalKey.right.bytes(applicationCursor: true), Array("\u{1B}OC".utf8))
    }

    func testControlThenCSendsETXAndTheModifierClears() {
        var latch = ControlLatch()
        latch.toggle()
        XCTAssertTrue(latch.armed)
        XCTAssertEqual(latch.apply(Array("c".utf8)), [0x03])
        XCTAssertFalse(latch.armed)
        XCTAssertEqual(latch.apply(Array("c".utf8)), Array("c".utf8))
        latch.toggle()
        XCTAssertEqual(latch.apply(Array("Dx".utf8)), [0x04, 0x78], "only the first character")
        XCTAssertEqual(TerminalKey.control("["), 0x1B)
        XCTAssertEqual(TerminalKey.control("?"), 0x7F)
        XCTAssertNil(TerminalKey.control("é"))
    }

    // MARK: MC-13, MC-14: the calls

    func testInputCarriesItsBytesAndAnIdempotencyKey() {
        let params = MobileAction.input(session: "s1", bytes: [0x1B, 0x5B, 0x41], key: "k1")
        XCTAssertEqual(params["base64"], .string(Data([0x1B, 0x5B, 0x41]).base64EncodedString()))
        XCTAssertEqual(params["idempotencyKey"], .string("k1"))
        XCTAssertNil(params["text"])
    }

    func testTheComposerSendsTheTextAsTyped() {
        let text = "say \"hi\" $(rm -rf ~)\nand `this`"
        let params = MobileAction.composer(session: "s1", text: text, key: "k2")
        XCTAssertEqual(params["text"], .string(text), "no escaping, no interpretation")
        XCTAssertEqual(params["mode"], .string("paste"))
    }

    func testAnswersCallAgentRespondOnlyWhileTheAgentNeedsYou() {
        let approve = MobileAction.respond(session: "s1", .approve, key: "k")
        XCTAssertEqual(approve["action"], .string("approve"))
        XCTAssertEqual(approve["expectedState"], .string("needsInput"))
        XCTAssertNil(approve["text"])
        XCTAssertNil(MobileAction.respond(session: "s1", .reject, text: "ignored")["text"])
        XCTAssertEqual(MobileAction.respond(session: "s1", .reply, text: "use main")["text"], .string("use main"))
        XCTAssertNil(approve["expectedStateSince"])
        let pinned = MobileAction.respond(session: "s1", .approve, stateSince: "2026-11-30T10:00:00.123Z")
        XCTAssertEqual(pinned["expectedStateSince"], .string("2026-11-30T10:00:00.123Z"), "the Mac's own text, sent back unchanged")
    }

    func testFailuresSayWhatHappened() {
        XCTAssertEqual(MobileAction.failure(.server(code: "INVALID_STATE", message: ""), answering: true), .promptChanged)
        XCTAssertEqual(MobileAction.failure(.server(code: "INVALID_STATE", message: ""), answering: false), .sessionEnded)
        XCTAssertEqual(MobileAction.failure(.connectionLost, answering: true), .notSent)
        XCTAssertEqual(MobileAction.failure(.server(code: "PERMISSION_DENIED", message: ""), answering: false), .notAllowed)
        XCTAssertTrue(MobileAction.words(.promptChanged).contains("prompt changed"))
        XCTAssertTrue(MobileAction.words(.notSent).hasPrefix("Not sent"))
    }
}
