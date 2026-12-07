import Foundation
import XCTest

/// MC-1: the link library stays portable (no AppKit, UIKit, SwiftUI or TrellisCore), and SwiftTerm is imported only by
/// `TrellisTerminal` on the Mac and the iOS app's terminal module.
final class LinkPortabilityTests: XCTestCase {
    private let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    /// CryptoKit (Noise, MC-2), Security (the Keychain, MC-3) and Network (the phone's TCP transport, MC-9 and MC-19) ship on
    /// macOS and iOS; the Linux manifest never builds this library.
    func testLinkLibraryImportsOnlyFoundation() throws {
        let files = try swiftFiles(in: "Sources/TrellisLink")
        XCTAssertFalse(files.isEmpty)
        for file in files {
            let imports = try imports(of: file)
            XCTAssertTrue(imports.isSubset(of: ["Foundation", "FoundationEssentials", "CryptoKit", "Security", "Network"]), "\(file.lastPathComponent) imports \(imports.sorted())")
        }
    }

    func testSwiftTermIsImportedOnlyByTheTerminalModules() throws {
        // WorkspaceRootView imports `class SwiftTerm.TerminalView` since MAC-16 (e3e4b4f), against CLAUDE.md's rule;
        // it is a known exception to move behind TrellisTerminal, listed by name so no other file can join it.
        let allowed = ["Sources/TrellisTerminal/", "Mobile/TrellisMobileTerminal/", "Sources/TrellisUI/WorkspaceRootView.swift"]
        let files = try swiftFiles(in: "Sources") + swiftFiles(in: "Mobile")
        XCTAssertTrue(files.contains { $0.path.contains("/Mobile/TrellisMobileTerminal/") }, "the iOS terminal module exists")
        for file in files where try imports(of: file).contains("SwiftTerm") {
            let relative = String(file.path.dropFirst(root.path.count + 1))
            XCTAssertTrue(allowed.contains { relative.hasPrefix($0) }, "\(relative) imports SwiftTerm")
        }
    }

    private func swiftFiles(in directory: String) throws -> [URL] {
        let base = root.appendingPathComponent(directory)
        guard let enumerator = FileManager.default.enumerator(at: base, includingPropertiesForKeys: nil) else { return [] }
        return enumerator.compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" && !$0.path.contains(".xcodeproj/") }
    }

    /// Module names from `import X`, `@testable import X`, `import struct X.Y` and `@preconcurrency import X` lines.
    private func imports(of file: URL) throws -> Set<String> {
        var modules: Set<String> = []
        for line in try String(contentsOf: file, encoding: .utf8).split(separator: "\n") {
            let words = line.split(separator: " ").filter { !$0.hasPrefix("@") }
            guard words.first == "import", words.count >= 2 else { continue }
            let name = words.count >= 3 && ["struct", "class", "enum", "protocol", "func", "var", "let", "typealias"].contains(String(words[1])) ? words[2] : words[1]
            modules.insert(String(name.split(separator: ".")[0]))
        }
        return modules
    }
}
