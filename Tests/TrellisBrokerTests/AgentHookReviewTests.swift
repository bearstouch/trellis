import Foundation
import XCTest

@testable import TrellisBroker

/// FR-AR02: a conversation ID is accepted only when it is safe as one argument.
final class AgentHookReviewTests: XCTestCase {
    /// Shared with `AgentConversationIDTests` in TrellisCoreTests: the two checks must agree.
    static let rejected = ["", "../../x", "-rf", ".hidden", "a b", "a\u{0}b", "a\u{7}b", "a\nb", "a/b", "a;b", "a$b", "é", "a=b", String(repeating: "a", count: 129)]
    static let accepted = ["ses_01JX9ABCDEF", "5f1c2b8e-1d2a-4c3b-9e8f-0a1b2c3d4e5f", "a", "A.b_c-1", String(repeating: "a", count: 128)]

    func testConversationIdRejectsTraversalLeadingDashSpacesAndControlBytes() {
        for value in Self.rejected { XCTAssertFalse(AgentHook.isConversationID(value), value.debugDescription) }
        for value in Self.accepted { XCTAssertTrue(AgentHook.isConversationID(value), value) }
        let nonce = AgentHook.makeNonce()
        for value in ["../../x", "-rf", ".x"] {
            XCTAssertNil(AgentHook.decode(Array("TRELLIS-AGENT-1 \(nonce) info conversation=\(value)".utf8)), value)
        }
    }

    func testConversationIdLengthBoundary128() {
        XCTAssertTrue(AgentHook.isConversationID(String(repeating: "7", count: 128)))
        XCTAssertFalse(AgentHook.isConversationID(String(repeating: "7", count: 129)))
        XCTAssertNil(AgentHook.encodeConversation(nonce: AgentHook.makeNonce(), conversation: String(repeating: "7", count: 129)))
    }

    func testDuplicateConversationFieldRejected() {
        let nonce = AgentHook.makeNonce()
        XCTAssertNil(AgentHook.decode(Array("TRELLIS-AGENT-1 \(nonce) info conversation=a conversation=b".utf8)))
        XCTAssertNil(AgentHook.decode(Array("TRELLIS-AGENT-1 \(nonce) info conversation=".utf8)))
        XCTAssertNil(AgentHook.decode(Array("TRELLIS-AGENT-1 \(nonce) info effort=low model=x conversation=a extra".utf8)))
    }

    func testLongestConversationDatagramFitsLimit() throws {
        let nonce = AgentHook.makeNonce()
        XCTAssertEqual(nonce.utf8.count, 32)
        let datagram = try XCTUnwrap(AgentHook.encodeConversation(nonce: nonce, conversation: String(repeating: "z", count: 128)))
        XCTAssertEqual(datagram.count, 195)
        XCTAssertLessThanOrEqual(datagram.count, AgentHook.datagramLimit)
        XCTAssertNotNil(AgentHook.decode(datagram))
    }
}
