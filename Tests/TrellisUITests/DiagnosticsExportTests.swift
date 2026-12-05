import AppKit
import XCTest
import TrellisControl
import TrellisCore
@testable import TrellisUI

final class DiagnosticsExportTests: XCTestCase {
    @MainActor
    func testDiagnosticCancelCreatesNoExport() async throws {
        let h = try Harness()
        defer { h.model.terminals.values.forEach { $0.adapter.detach() }; h.discardPreferences() }
        await h.model.createSpace(name: "SECRET-SPACE", startSession: false)
        h.model.errorMessage = "Something failed for /Users/someone/private"
        let exporter = DiagnosticsExporter(model: h.model, hosts: h.hosts, grants: nil) { false }
        var presented: [String] = [], writes = 0
        let cancelled = await exporter.export(
            present: {
                presented.append($0); return nil
            }, write: { _, _ in writes += 1 })
        XCTAssertFalse(cancelled)
        XCTAssertEqual(writes, 0, "Cancel creates no export")
        XCTAssertEqual(presented.count, 1, "The user saw the exact preview first")

        let destination = FileManager.default.temporaryDirectory.appendingPathComponent("diag-\(UUID().uuidString).txt")
        defer { try? FileManager.default.removeItem(at: destination) }
        var written = Data()
        let saved = await exporter.export(
            present: { _ in destination },
            write: { data, _ in
                written = data; writes += 1
            })
        XCTAssertTrue(saved)
        XCTAssertEqual(writes, 1)
        let text = String(decoding: written, as: UTF8.self)
        XCTAssertEqual(text, presented[0], "What is saved is exactly what was previewed")
        XCTAssertFalse(text.contains("SECRET-SPACE"))
        XCTAssertFalse(text.contains("/Users/someone"))
        XCTAssertTrue(text.contains("UI_ERROR"))
    }

    @MainActor
    func testDiagnosticsOmitProgramStatusText() async throws {
        let h = try Harness()
        defer { h.model.terminals.values.forEach { $0.adapter.detach() }; h.discardPreferences() }
        await h.model.createSpace(name: "W", startSession: false)
        let pane = try XCTUnwrap(h.model.presentation.activePane?.id)
        let title = Data("SECRET-PROGRAM-TITLE".utf8).base64EncodedString(), message = Data("SECRET-PROGRAM-MSG".utf8).base64EncodedString()
        h.model.terminals[pane]?.onProgramStatus?(try XCTUnwrap(ProgramStatusMessage.parse(Array("state=blocked:app=secretapp:title=\(title):msg=\(message)".utf8))))
        XCTAssertNotNil(h.model.programStatus[pane])
        let exporter = DiagnosticsExporter(model: h.model, hosts: h.hosts, grants: nil) { false }
        var written = Data()
        _ = await exporter.export(present: { _ in FileManager.default.temporaryDirectory.appendingPathComponent("diag-\(UUID().uuidString).txt") }, write: { data, _ in written = data })
        let text = String(decoding: written, as: UTF8.self)
        XCTAssertFalse(text.isEmpty)
        for secret in ["SECRET-PROGRAM-TITLE", "SECRET-PROGRAM-MSG", "secretapp"] { XCTAssertFalse(text.contains(secret), secret) }
    }

    /// FR-AR11: a conversation ID is an identifier, never exported.
    @MainActor
    func testDiagnosticsOmitConversationIds() async throws {
        let h = try Harness()
        defer { h.model.terminals.values.forEach { $0.adapter.detach() }; h.discardPreferences() }
        await h.model.createSpace(name: "W", startSession: false)
        let pane = try XCTUnwrap(h.model.presentation.activePane?.id)
        h.model.agentConversations[pane] = AgentConversationEntry(
            paneID: pane, agentID: "trellis-claude-code", machine: .local, conversationID: "SECRET-CONVERSATION-ID", reportedAt: Date())
        let exporter = DiagnosticsExporter(model: h.model, hosts: h.hosts, grants: nil) { false }
        var written = Data()
        _ = await exporter.export(present: { _ in FileManager.default.temporaryDirectory.appendingPathComponent("diag-\(UUID().uuidString).txt") }, write: { data, _ in written = data })
        let text = String(decoding: written, as: UTF8.self)
        XCTAssertFalse(text.isEmpty)
        XCTAssertFalse(text.contains("SECRET-CONVERSATION-ID"))
    }
}
