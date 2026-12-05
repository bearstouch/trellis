import Foundation
import XCTest

@testable import TrellisCore

/// FR-AG01–FR-AG03: the agent catalog, bundled and from the user's Agents folder.
final class AgentCatalogTests: XCTestCase {
    func testTheBundledAgentsAreClaudeCodePiAndCodex() {
        let agents = AgentCatalog.bundled()
        XCTAssertEqual(agents.map(\.id), ["trellis-claude-code", "trellis-pi", "trellis-codex", "trellis-opencode"])
        XCTAssertEqual(agents.map(\.executable), ["claude", "pi", "codex", "opencode"])
        XCTAssertEqual(agents.map(\.integration), [.claudeHooks, .piExtension, .codexNotify, .opencodePlugin])
        XCTAssertTrue(agents.allSatisfy { $0.isBuiltIn && $0.install["darwin"] != nil && $0.install["linux"] != nil && !$0.resumeArguments.isEmpty })
        XCTAssertNotNil(AgentCatalog.bundledFile(AgentCommand.piExtensionName), "The pi extension ships beside the definitions")
        XCTAssertNotNil(AgentCatalog.bundledFile(AgentCommand.opencodePluginName), "So does OpenCode's plugin, in its own folder")
    }

    func testACommandNameMatchesAnAgentOnlyExactly() {
        let catalog = AgentCatalogSnapshot(definitions: AgentCatalog.bundled())
        XCTAssertEqual(catalog.definition(forCommand: "claude")?.id, "trellis-claude-code")
        XCTAssertEqual(catalog.definition(forCommand: "codex")?.id, "trellis-codex")
        for name in ["claude-foo", "Claude", "laude", "trellis-claude-code", ""] { XCTAssertNil(catalog.definition(forCommand: name), name) }
        let absolute = AgentCatalogSnapshot(definitions: [AgentDefinition(id: "mine", name: "Mine", executable: "/opt/tools/mine")])
        XCTAssertEqual(absolute.definition(forCommand: "mine")?.id, "mine", "a program name has no path to compare")
    }

    func testUserDefinitionsAreValidatedAndAnUnusableFileNeverHidesTheOthers() throws {
        let good = AgentDefinition(id: "aider", name: "Aider", executable: "aider", integration: .none, icon: .monogram("A"))
        let files = FakeFiles(files: [
            "aider.agent.json": try JSONEncoder().encode(good),
            "wrong-name.agent.json": try JSONEncoder().encode(AgentDefinition(id: "other", name: "Other", executable: "other")),
            "trellis-mine.agent.json": try JSONEncoder().encode(AgentDefinition(id: "trellis-mine", name: "Mine", executable: "mine")),
            "broken.agent.json": Data("{".utf8),
            "path.agent.json": try JSONEncoder().encode(AgentDefinition(id: "path", name: "Path", executable: "../../bin/sh"))
        ])
        let snapshot = AgentCatalog.load(userDirectory: URL(fileURLWithPath: "/agents"), bundled: AgentCatalog.bundled(), files: files)
        XCTAssertEqual(snapshot.definitions.map(\.id), ["trellis-claude-code", "trellis-pi", "trellis-codex", "trellis-opencode", "aider"])
        XCTAssertEqual(snapshot.iconDirectories["aider"], URL(fileURLWithPath: "/agents"))
        XCTAssertEqual(Set(snapshot.issues.map(\.filename)), ["wrong-name.agent.json", "trellis-mine.agent.json", "broken.agent.json", "path.agent.json"])
        XCTAssertTrue(snapshot.issues.first { $0.filename == "trellis-mine.agent.json" }!.message.contains("reserved"))
    }

    func testTheValidatorRefusesWhatCouldRunSomethingElse() {
        func refused(_ change: (inout AgentDefinition) -> Void) -> Bool {
            var definition = AgentDefinition(id: "ok", name: "OK", executable: "ok")
            change(&definition)
            return (try? AgentDefinitionValidator.validate(definition)) == nil
        }
        XCTAssertFalse(refused { _ in })
        XCTAssertFalse(refused { $0.executable = "/opt/homebrew/bin/codex" })
        XCTAssertTrue(refused { $0.executable = "claude; rm -rf ~" })
        XCTAssertTrue(refused { $0.executable = "-c" })
        XCTAssertTrue(refused { $0.executable = "/opt/../bin/sh" })
        XCTAssertTrue(refused { $0.arguments = ["--x\nrm"] })
        XCTAssertTrue(refused { $0.id = "Has Spaces" })
        XCTAssertTrue(refused { $0.name = "" })
        XCTAssertTrue(refused { $0.install = ["spaces": AgentInstallRecipe(command: "x")] })
        XCTAssertTrue(refused { $0.install = ["linux": AgentInstallRecipe(command: "a\nb")] })
        XCTAssertTrue(refused { $0.install = ["linux": AgentInstallRecipe(command: "x", requires: ["npm; curl"])] })
        XCTAssertTrue(refused { $0.icon = .image("../logo.svg") })
        XCTAssertTrue(refused { $0.icon = .image("logo.exe") })
        XCTAssertTrue(refused { $0.icon = .monogram("ABC") })
        XCTAssertTrue(refused { $0.homepage = "http://example.com" })
        XCTAssertTrue(refused { $0.version = 3 })
        XCTAssertThrowsError(try AgentDefinitionValidator.validate(Data(count: AgentDefinitionValidator.maximumBytes + 1)))
    }

    func testAnUnknownIntegrationOrIconFromANewerBuildDegradesInsteadOfFailing() throws {
        let json = #"{"version":1,"id":"new","name":"New","executable":"new","integration":"future-hooks","icon":{"emoji":"x"}}"#
        let definition = try AgentDefinitionValidator.validate(Data(json.utf8))
        XCTAssertEqual(definition.integration, AgentIntegration.none)
        XCTAssertEqual(definition.icon, .fallback)
    }

    func testBuiltInLogosShipInTheBundleAndOnlyClaudeCodeKeepsItsColors() throws {
        let icons = Dictionary(uniqueKeysWithValues: AgentCatalog.bundled().map { ($0.id, $0.icon) })
        XCTAssertEqual(icons["trellis-claude-code"], .image("trellis-claude-code.svg", fullColor: true))
        XCTAssertEqual(icons["trellis-codex"], .image("trellis-codex.svg"), "The OpenAI mark is black alone, so it takes the tab's tint")
        XCTAssertEqual(icons["trellis-pi"], .monogram("π"))
        XCTAssertEqual(icons["trellis-opencode"], .image("trellis-opencode.svg"))
        let directory = try XCTUnwrap(AgentCatalog.bundledDirectory)
        for file in ["trellis-claude-code.svg", "trellis-codex.svg", "trellis-opencode.svg"] {
            let data = try Data(contentsOf: directory.appendingPathComponent(file))
            XCTAssertLessThanOrEqual(data.count, 32_768, file)
            XCTAssertFalse(String(decoding: data, as: UTF8.self).lowercased().contains("<script"), file)
        }
    }

    func testFullColorIsAnImageOptionThatRoundTrips() throws {
        let colored = #"{"version":1,"id":"c","name":"C","executable":"c","icon":{"image":"c.svg","fullColor":true}}"#
        let definition = try AgentDefinitionValidator.validate(Data(colored.utf8))
        XCTAssertEqual(definition.icon, .image("c.svg", fullColor: true))
        XCTAssertEqual(try JSONDecoder().decode(AgentDefinition.self, from: try JSONEncoder().encode(definition)).icon, definition.icon)
        let plain = try JSONEncoder().encode(AgentIcon.image("p.svg"))
        XCTAssertFalse(String(decoding: plain, as: UTF8.self).contains("fullColor"), "Only a colored icon writes the option")
        let misplaced = #"{"version":1,"id":"m","name":"M","executable":"m","icon":{"monogram":"M","fullColor":true}}"#
        XCTAssertEqual(try AgentDefinitionValidator.validate(Data(misplaced.utf8)).icon, .fallback, "fullColor without an image is the default icon")
    }

    func testATileColorRoundTripsAndABadOneIsRefusedOrIgnored() throws {
        let json = ##"{"version":1,"id":"t","name":"T","executable":"t","tile":"#D97757"}"##
        let definition = try AgentDefinitionValidator.validate(Data(json.utf8))
        XCTAssertEqual(definition.tile, "#D97757")
        XCTAssertEqual(try JSONDecoder().decode(AgentDefinition.self, from: try JSONEncoder().encode(definition)).tile, "#D97757")
        let plain = try JSONEncoder().encode(AgentDefinition(id: "p", name: "P", executable: "p"))
        XCTAssertFalse(String(decoding: plain, as: UTF8.self).contains("tile"), "No tile writes no key")
        let bad = #"{"version":1,"id":"t","name":"T","executable":"t","tile":"orange"}"#
        XCTAssertThrowsError(try AgentDefinitionValidator.validate(Data(bad.utf8))) { XCTAssertEqual($0 as? AgentDefinitionError, .invalid("tile")) }
        let future = ##"{"version":1,"id":"t","name":"T","executable":"t","tile":{"light":"#FFFFFF"}}"##
        XCTAssertNil(try AgentDefinitionValidator.validate(Data(future.utf8)).tile, "A tile shape from a newer build is the neutral tile")
    }

    func testTheTileIsLitFromAboveAndItsMarkReadsOnIt() {
        XCTAssertEqual(
            Dictionary(uniqueKeysWithValues: AgentCatalog.bundled().map { ($0.id, $0.tile) }), ["trellis-claude-code": "#D97757", "trellis-codex": "#1A1C20", "trellis-pi": "#F1E9DA", "trellis-opencode": "#211E1E"])
        let clay = AgentTileStyle(tile: "#D97757"), cream = AgentTileStyle(tile: "#F1E9DA")
        XCTAssertEqual(clay.mark.hex, "#FFFFFF"); XCTAssertEqual(cream.mark.hex, "#2B2622")
        XCTAssertGreaterThan(clay.top.relativeLuminance, clay.bottom.relativeLuminance)
        XCTAssertEqual(AgentTileStyle(tile: nil), AgentTileStyle(tile: AgentTileStyle.neutral.hex), "No tile, or an unreadable one, is the neutral tile")
        XCTAssertEqual(AgentTileStyle(tile: "nope"), AgentTileStyle(tile: nil))
    }

    func testANewerSchemaIsRefusedWithItsVersionEvenWhenItsShapeChanged() {
        let json = #"{"version":3,"id":"new","name":{"en":"New"},"run":["new"]}"#
        XCTAssertThrowsError(try AgentDefinitionValidator.validate(Data(json.utf8))) { XCTAssertEqual($0 as? AgentDefinitionError, .unsupportedVersion(3)) }
    }

    // MARK: FR-AR04: resuming one conversation

    private func definition(_ version: Int, _ arguments: String) -> Data {
        Data(#"{"version":\#(version),"id":"mine","name":"Mine","executable":"mine","resumeConversationArguments":\#(arguments)}"#.utf8)
    }

    func testVersion2DefinitionWithConversationPlaceholderLoads() throws {
        let loaded = try AgentDefinitionValidator.validate(definition(2, #"["--resume","{conversation}"]"#))
        XCTAssertEqual(loaded.resumeConversationArguments, ["--resume", "{conversation}"])
        XCTAssertEqual(loaded.resumeArguments(conversation: "abc-1"), ["--resume", "abc-1"])
        XCTAssertNil(loaded.resumeArguments(conversation: "-rf"), "An unsafe ID never reaches the command line")
        let claude = try XCTUnwrap(AgentCatalog.bundled().first { $0.id == "trellis-claude-code" })
        XCTAssertEqual(claude.version, 2)
        XCTAssertEqual(claude.resumeConversationArguments, ["--resume", "{conversation}"])
        XCTAssertTrue(
            AgentCatalog.bundled().filter { $0.id != "trellis-claude-code" }.allSatisfy { $0.resumeConversationArguments == nil },
            "An agent whose ID source isn't verified keeps Resume Last Conversation")
        XCTAssertNoThrow(try AgentDefinitionValidator.validate(Data(#"{"version":2,"id":"plain","name":"P","executable":"p"}"#.utf8)), "The key is optional")
        let encoded = try JSONEncoder().encode(loaded)
        XCTAssertEqual(try JSONDecoder().decode(AgentDefinition.self, from: encoded), loaded)
    }

    func testPlaceholderMustBeWholeArgument() {
        for arguments in [#"["--session={conversation}"]"#, #"["--resume"]"#, #"["{conversation}x"]"#, #"["{Conversation}"]"#] {
            XCTAssertThrowsError(try AgentDefinitionValidator.validate(definition(2, arguments)), arguments) {
                XCTAssertEqual($0 as? AgentDefinitionError, .conversationPlaceholder)
            }
        }
        XCTAssertEqual(AgentDefinitionError.conversationPlaceholder.errorDescription, "{conversation} must be a whole argument")
        let tooMany = "[" + Array(repeating: #""-x""#, count: 32).joined(separator: ",") + #","{conversation}"]"#
        XCTAssertThrowsError(try AgentDefinitionValidator.validate(definition(2, tooMany))) {
            XCTAssertEqual($0 as? AgentDefinitionError, .invalid("resumeConversationArguments"))
        }
    }

    func testTwoPlaceholdersRefused() {
        XCTAssertThrowsError(try AgentDefinitionValidator.validate(definition(2, #"["{conversation}","{conversation}"]"#))) {
            XCTAssertEqual($0 as? AgentDefinitionError, .conversationPlaceholder)
        }
        XCTAssertThrowsError(try AgentDefinitionValidator.validate(definition(2, #"["{conversation}","--x={conversation}"]"#))) {
            XCTAssertEqual($0 as? AgentDefinitionError, .conversationPlaceholder)
        }
    }

    func testVersion1WithNewKeyRefused() throws {
        XCTAssertThrowsError(try AgentDefinitionValidator.validate(definition(1, #"["--resume","{conversation}"]"#))) {
            XCTAssertEqual($0 as? AgentDefinitionError, .needsVersion2)
        }
        let files = FakeFiles(files: ["mine.agent.json": definition(1, #"["--resume","{conversation}"]"#)])
        let snapshot = AgentCatalog.load(userDirectory: URL(fileURLWithPath: "/agents"), bundled: [], files: files)
        XCTAssertTrue(snapshot.definitions.isEmpty)
        XCTAssertEqual(snapshot.issues.map(\.message), ["resumeConversationArguments needs version 2"])
    }

    func testVersion3Refused() {
        XCTAssertThrowsError(try AgentDefinitionValidator.validate(definition(3, #"["--resume","{conversation}"]"#))) {
            XCTAssertEqual($0 as? AgentDefinitionError, .unsupportedVersion(3))
        }
    }

    private struct FakeFiles: AgentCatalogFiles {
        let files: [String: Data]
        func filenames(in directory: URL) throws -> [String] { files.keys.sorted() }
        func read(_ file: URL) throws -> Data { try files[file.lastPathComponent].orThrow() }
    }
}

/// FR-AG04, FR-AG08: the command line an agent starts with, and its hook wiring.
final class AgentCommandTests: XCTestCase {
    private let helper = "/Applications/Trellis Beta.app/Contents/Helpers/trellis-broker"
    private func agent(_ id: String) throws -> AgentDefinition { try XCTUnwrap(AgentCatalog.bundled().first { $0.id == id }) }

    func testClaudeCodeGetsItsHooksThroughSettingsWithoutTouchingTheUsersFiles() throws {
        let command = AgentCommand(definition: try agent("trellis-claude-code"), hookHelper: helper)
        XCTAssertEqual(command.words.prefix(3), ["env", "claude", "--settings"])
        let settings = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(command.words[3].utf8)) as? [String: Any])
        let hooks = try XCTUnwrap(settings["hooks"] as? [String: [[String: Any]]])
        XCTAssertEqual(
            Set(hooks.keys),
            ["SessionStart", "UserPromptSubmit", "PreToolUse", "PostToolUse", "PermissionRequest", "Notification", "Stop", "StopFailure", "SessionEnd", "PostModelSwitch"])
        let modelSwitch = try XCTUnwrap((hooks["PostModelSwitch"]?.first?["hooks"] as? [[String: Any]])?.first?["command"] as? String)
        XCTAssertEqual(modelSwitch, "'\(helper)' agent-hook info", "A model switch reports settings, never a state")
        let stop = try XCTUnwrap((hooks["Stop"]?.first?["hooks"] as? [[String: Any]])?.first?["command"] as? String)
        XCTAssertEqual(stop, "'\(helper)' agent-hook done", "A helper path with spaces stays one word")
        XCTAssertEqual(hooks["Notification"]?.first?["matcher"] as? String, "permission_prompt|elicitation_dialog", "The idle reminder never reads as Needs you")
        XCTAssertTrue(command.line.hasPrefix("exec env claude --settings '{"))
    }

    func testCodexReportsTurnsThroughNotifyAndPiThroughItsExtension() throws {
        let codex = AgentCommand(definition: try agent("trellis-codex"), resume: true, hookHelper: helper)
        XCTAssertEqual(codex.words, ["env", "codex", "-c", #"notify=["\#(helper)","agent-hook","done"]"#, "resume", "--last"])
        let pi = AgentCommand(definition: try agent("trellis-pi"), hookHelper: helper, integrationFile: "/b/trellis-pi-extension.ts")
        XCTAssertEqual(pi.words, ["env", "TRELLIS_AGENT_HOOK=" + helper, "pi", "-e", "/b/trellis-pi-extension.ts"])
        XCTAssertEqual(AgentCommand(definition: try agent("trellis-pi")).words, ["env", "pi"], "Without the helper the agent runs plain")
    }

    /// FR-AR04, FR-AR05: the conversation's ID is one whole argument, quoted, and wins over the last conversation.
    func testResumeLineSubstitutesOneQuotedArgument() throws {
        let claude = try agent("trellis-claude-code")
        XCTAssertEqual(AgentCommand(definition: claude, resume: true, conversation: "5f1c2b8e-1d2a").words, ["env", "claude", "--resume", "5f1c2b8e-1d2a"])
        XCTAssertEqual(AgentCommand(definition: claude, resume: true).words, ["env", "claude", "--continue"])
        XCTAssertEqual(AgentCommand(definition: claude, conversation: "x;rm -rf ~").words, ["env", "claude"], "An unsafe ID is never used")
        let codex = AgentCommand(definition: try agent("trellis-codex"), resume: true, conversation: "abc")
        XCTAssertEqual(codex.words, ["env", "codex", "resume", "--last"], "A definition without the key keeps the last conversation")
        var odd = claude
        odd.resumeConversationArguments = ["--resume", "{conversation}", "--fork-session"]
        let line = AgentCommand(definition: odd, conversation: "a.b_c-1").line
        XCTAssertEqual(line, "exec env claude --resume a.b_c-1 --fork-session")
        for shell in ["/bin/sh", "/bin/zsh"] {
            let output = try run(shell, ["-c", line.replacingOccurrences(of: "exec env ", with: "printf '%s\\n' ")])
            XCTAssertEqual(output.split(separator: "\n").map(String.init), ["claude", "--resume", "a.b_c-1", "--fork-session"], shell)
        }
    }

    func testTheWiringAloneIsWhatATypedAgentsFunctionAdds() throws {
        let claude = AgentCommand(definition: try agent("trellis-claude-code"), hookHelper: helper)
        XCTAssertEqual(claude.wiring.environment, [])
        XCTAssertEqual(claude.wiring.arguments, Array(claude.words[2...3]))
        let pi = AgentCommand(definition: try agent("trellis-pi"), hookHelper: helper, integrationFile: "/b/trellis-pi-extension.ts").wiring
        XCTAssertEqual(pi.environment, ["TRELLIS_AGENT_HOOK=" + helper])
        XCTAssertEqual(pi.arguments, ["-e", "/b/trellis-pi-extension.ts"])
        XCTAssertTrue(AgentCommand(definition: try agent("trellis-codex")).wiring == ([], []), "no helper, no wiring")
        XCTAssertTrue(AgentCommand(definition: try agent("trellis-pi"), hookHelper: helper).wiring == ([], []), "pi needs its extension")
    }

    func testARemotePiWritesItsExtensionFirstAndEveryWordIsQuoted() throws {
        let command = AgentCommand(
            definition: try agent("trellis-pi"), hookHelper: "/home/me/.trellis/remote/abc/trellis-broker", integrationFile: "/home/me/.trellis/agents/x.ts",
            integrationFileSource: "a 'quoted' $HOME")
        XCTAssertEqual(
            command.line,
            "mkdir -p /home/me/.trellis/agents; printf '%s' 'a '\\''quoted'\\'' $HOME' > /home/me/.trellis/agents/x.ts; exec env TRELLIS_AGENT_HOOK=/home/me/.trellis/remote/abc/trellis-broker pi -e /home/me/.trellis/agents/x.ts"
        )
        XCTAssertEqual(AgentCommand.quote("it's"), #"'it'\''s'"#)
        XCTAssertEqual(AgentCommand.quote(""), "''")
        XCTAssertEqual(AgentCommand.quote("--continue"), "--continue")
    }

    func testOpenCodeRunsItsOwnServerWithTrellisPluginWithoutTouchingTheUsersConfig() throws {
        let plugin = "/b/Agents/trellis-opencode/index.js"
        let command = AgentCommand(definition: try agent("trellis-opencode"), resume: true, hookHelper: helper, integrationFile: plugin)
        XCTAssertEqual(
            command.words,
            ["env", "TRELLIS_AGENT_HOOK=" + helper, #"OPENCODE_CONFIG_CONTENT={"plugins":["/b/Agents/trellis-opencode"]}"#, "opencode", "--standalone", "--continue"])
        XCTAssertEqual(command.wiring.arguments, ["--standalone"], "A private server per pane inherits the pane's hook channel")
        XCTAssertEqual(AgentCommand(definition: try agent("trellis-opencode")).words, ["env", "opencode"], "Without the helper the agent runs plain")
        XCTAssertTrue(AgentCommand(definition: try agent("trellis-opencode"), hookHelper: helper).wiring == ([], []), "OpenCode needs its plugin")
        XCTAssertEqual(AgentCommand.integrationFileName(.opencodePlugin), AgentCommand.opencodePluginName)
        XCTAssertNil(AgentCommand.integrationFileName(.claudeHooks))
        XCTAssertTrue(AgentIntegration.opencodePlugin.reportsPrompts, "Return never counts as working: the plugin says when a turn starts")
        // A folder with spaces and quotes stays valid JSON and one shell word.
        let odd = AgentCommand(definition: try agent("trellis-opencode"), hookHelper: helper, integrationFile: #"/Apps/Trellis "Beta"/it's/index.js"#)
        let config = try XCTUnwrap(odd.wiring.environment.last?.split(separator: "=", maxSplits: 1).last)
        let plugins = try XCTUnwrap((try JSONSerialization.jsonObject(with: Data(config.utf8)) as? [String: [String]])?["plugins"])
        XCTAssertEqual(plugins, [#"/Apps/Trellis "Beta"/it's"#])
        for shell in ["/bin/sh", "/bin/zsh", "/bin/bash"] {
            let output = try run(shell, ["-c", odd.line.replacingOccurrences(of: "exec env ", with: "printf '%s\\n' ")])
            XCTAssertEqual(output.split(separator: "\n").map(String.init), Array(odd.words.dropFirst()), shell)
        }
    }

    func testARemoteOpenCodeWritesItsPluginFolderFirst() throws {
        let command = AgentCommand(
            definition: try agent("trellis-opencode"), hookHelper: "/home/me/.trellis/remote/abc/trellis-broker",
            integrationFile: "/home/me/.trellis/agents/trellis-opencode/index.js", integrationFileSource: "export default {}")
        XCTAssertTrue(
            command.line.hasPrefix(
                "mkdir -p /home/me/.trellis/agents/trellis-opencode; printf '%s' 'export default {}' > /home/me/.trellis/agents/trellis-opencode/index.js; exec env "),
            command.line)
        XCTAssertTrue(command.line.hasSuffix(" opencode --standalone"))
    }

    func testTheLoginShellReadsItsInteractiveFilesWhereAgentsUsuallyGetOnPath() {
        XCTAssertEqual(AgentShell.arguments(shell: "/bin/zsh", line: "exec env claude").arguments, ["-l", "-i", "-c", "exec env claude"])
        XCTAssertEqual(AgentShell.arguments(shell: "/opt/homebrew/bin/fish", line: "x").arguments, ["-l", "-i", "-c", "x"])
        XCTAssertEqual(AgentShell.arguments(shell: "/bin/tcsh", line: "x").executable, "/bin/sh", "csh and tcsh take -l only alone")
        XCTAssertEqual(AgentShell.arguments(shell: "/bin/dash", line: "x").arguments, ["-l", "-c", "x"])
        XCTAssertEqual(AgentShell.remoteCommand(shell: "/usr/bin/bash", line: "exec env pi"), "exec /usr/bin/bash -i -c 'exec env pi'")
        XCTAssertEqual(AgentShell.remoteCommand(shell: "/bin/sh", line: "exec env pi"), "exec env pi")
    }

    func testTheLaunchLineParsesTheSameInPosixShells() throws {
        let command = AgentCommand(definition: try agent("trellis-claude-code"), hookHelper: helper)
        for shell in ["/bin/sh", "/bin/zsh", "/bin/bash"] {
            // `printf` stands in for `exec env`: each word must arrive intact.
            let line = command.line.replacingOccurrences(of: "exec env ", with: "printf '%s\\n' ")
            let output = try run(shell, ["-c", line])
            XCTAssertEqual(output.split(separator: "\n").map(String.init), Array(command.words.dropFirst()), shell)
        }
    }

    func testTheLoginPathProbeReadsOnlyItsMarkedLine() {
        let path = AgentPathProbe.loginPath(shell: "/bin/zsh") { executable, arguments, _ in
            XCTAssertEqual(executable, "/bin/zsh")
            XCTAssertEqual(arguments.prefix(3), ["-l", "-i", "-c"])
            return "Welcome!\nTRELLIS-PATH:fake\n\nTRELLIS-PATH:/usr/bin:relative:/opt/homebrew/bin\n"
        }
        XCTAssertEqual(path, ["/usr/bin", "/opt/homebrew/bin"])
        XCTAssertNil(AgentPathProbe.loginPath(shell: "/bin/zsh") { _, _, _ in "no marker" })
        XCTAssertNil(AgentPathProbe.loginPath(shell: "/bin/zsh") { _, _, _ in nil }, "A timed-out shell says nothing, never 'missing'")
        XCTAssertEqual(AgentPathProbe.resolve("sh", path: ["/nonexistent", "/bin"]), "/bin/sh")
        XCTAssertNil(AgentPathProbe.resolve("definitely-not-an-agent", path: ["/bin"]))
    }

    private func run(_ executable: String, _ arguments: [String]) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(decoding: data, as: UTF8.self)
    }
}

/// FR-AG10, FR-AG11: what a tab shows for its agent.
final class AgentStateReducerTests: XCTestCase {
    func testHooksDriveTheStateAndDoneShowsUntilSeen() {
        var reducer = AgentStateReducer(integration: .claudeHooks)
        XCTAssertNil(reducer.badge, "Ready shows no badge")
        XCTAssertTrue(reducer.apply(.hook(.working)))
        XCTAssertEqual(reducer.badge, .working)
        reducer.apply(.hook(.needsInput))
        XCTAssertEqual(reducer.badge, .needsInput)
        reducer.apply(.hook(.done))
        XCTAssertEqual(reducer.badge, .done)
        XCTAssertTrue(reducer.apply(.viewed))
        XCTAssertNil(reducer.badge, "Seen, Done goes quiet")
        XCTAssertEqual(reducer.state, .done)
        reducer.apply(.hook(.done), visible: true)
        reducer.apply(.hook(.working), visible: true)
        reducer.apply(.hook(.done), visible: true)
        XCTAssertNil(reducer.badge, "Finishing in view needs no badge")
    }

    /// FR-AG19.
    func testSettingsAreReadOnlyFromTheInfoEventAndMergeWithoutTouchingTheState() {
        XCTAssertEqual(AgentSettings(infoEvent: "info effort=high model=claude-opus-5-5"), AgentSettings(model: "claude-opus-5-5", effort: "high"))
        for bad in ["working", "info", "info effort=turbo", "info model=a b", "info model=x;y", "info effort=low model=x extra"] { XCTAssertNil(AgentSettings(infoEvent: bad), bad) }
        var reducer = AgentStateReducer(integration: .claudeHooks)
        reducer.apply(.hook(.working))
        XCTAssertTrue(reducer.apply(.settings(AgentSettings(model: "claude-opus-5-5"))))
        XCTAssertTrue(reducer.apply(.settings(AgentSettings(effort: "low"))))
        XCTAssertFalse(reducer.apply(.settings(AgentSettings(effort: "low"))), "The same settings change nothing")
        XCTAssertEqual(reducer.settings, AgentSettings(model: "claude-opus-5-5", effort: "low"), "A value not reported keeps the last")
        XCTAssertEqual(reducer.state, .working)
    }

    func testModelIDsReadAsTheirFamilyAndVersion() {
        let names = ["claude-opus-5-5", "claude-sonnet-5-5[1m]", "claude-haiku-4-5-20251001", "claude-fable-5", "opus", "gpt-5.1-codex", "claude-3-5-sonnet-20241022"]
            .map { AgentSettings(model: $0).modelName }
        XCTAssertEqual(names, ["Opus 5.5", "Sonnet 5.5 1M", "Haiku 4.5", "Fable 5", "Opus", "gpt-5.1-codex", "claude-3-5-sonnet-20241022"])
        XCTAssertNil(AgentSettings().modelName)
    }

    func testABellNeverTurnsAFinishedTurnBackIntoAQuestion() {
        var codex = AgentStateReducer(integration: .codexNotify)
        codex.apply(.inputSubmitted)
        XCTAssertEqual(codex.state, .working, "Codex has no prompt hook: Return means working")
        codex.apply(.attention)
        XCTAssertEqual(codex.state, .needsInput, "An approval rings the bell")
        codex.apply(.inputSubmitted)
        codex.apply(.hook(.done))
        codex.apply(.attention)
        XCTAssertEqual(codex.state, .done, "Its own turn-complete notification follows notify")
    }

    func testReturnInAHookedAgentWaitsForTheAgentToSaySo() {
        var claude = AgentStateReducer(integration: .claudeHooks)
        claude.apply(.hook(.start))
        claude.apply(.inputSubmitted)
        XCTAssertEqual(claude.state, .ready, "Return in a menu isn't a prompt")
        claude.apply(.hook(.working))
        XCTAssertEqual(claude.state, .working)
    }

    func testAnAgentWithoutHooksStillReadsProgressAndBells() {
        var plain = AgentStateReducer(integration: .none)
        plain.apply(.progress(active: true))
        XCTAssertEqual(plain.state, .working)
        plain.apply(.progress(active: false))
        XCTAssertEqual(plain.state, .done)
        plain.apply(.inputSubmitted)
        plain.apply(.attention)
        XCTAssertEqual(plain.badge, .needsInput)
        plain.apply(.progress(active: true))
        XCTAssertEqual(plain.state, .needsInput, "Progress doesn't answer a question")
    }
}

/// FR-AG04, FR-AG06: agent panes in the workspace and on disk.
final class AgentWorkspaceTests: XCTestCase {
    func testAnAgentPaneIsSavedByIDAndDirectoryAndRestoresStoppedAndFresh() async throws {
        let store = try WorkspaceStore()
        let made = try await store.execute(.createSpace(name: "Agents")).snapshot
        let pane = try XCTUnwrap(made.panes.keys.first)
        _ = try await store.execute(
            .configureStoppedSession(paneID: pane, launch: .agent(AgentLaunch(agentID: "trellis-claude-code", directory: "/tmp", resume: true, conversation: "conv-secret-1"))))
        let snapshot = await store.snapshot()
        let data = try WorkspaceSnapshotCodec.encode(snapshot, settings: WorkspaceSettings())
        let header = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(header["schemaVersion"] as? Int, WorkspaceSnapshotCodec.currentVersion, "Older builds open it read-only")
        XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("resume"), "A restored agent never continues a conversation by itself")
        XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("conv-secret-1"), "The conversation lives only in agent-conversations.json (FR-AR11)")
        let restored = try WorkspaceSnapshotCodec.decode(data).snapshot
        let session = try XCTUnwrap(restored.panes[pane].flatMap { restored.sessions[$0.sessionID] })
        XCTAssertEqual(session.state, .stopped)
        XCTAssertEqual(session.launch, .agent(AgentLaunch(agentID: "trellis-claude-code", directory: "/tmp")))
    }

    /// A restart starts the agent fresh: a resume, of the last conversation or of the pane's own, is never carried over.
    func testRestartingAnAgentSessionNeverCarriesItsResumeOver() async throws {
        let store = try WorkspaceStore()
        let made = try await store.execute(.createSpace(name: "Agents")).snapshot
        let pane = try XCTUnwrap(made.panes.keys.first)
        let resumed = AgentLaunch(agentID: "trellis-claude-code", directory: "/tmp", resume: true, conversation: "conv-1")
        _ = try await store.execute(.configureStoppedSession(paneID: pane, launch: .agent(resumed)))
        let started = try await store.execute(.startSession(paneID: pane))
        guard case .start(let request) = try XCTUnwrap(started.effects.first) else { return XCTFail("No launch") }
        _ = try await store.execute(.completeLaunch(sessionID: request.sessionID, attemptID: request.attemptID, outcome: .started(processID: 4242)))
        _ = try await store.execute(.recordSessionExit(sessionID: request.sessionID, code: 0))
        let restarted = try await store.execute(.restartSession(paneID: pane)).snapshot
        let launch = try XCTUnwrap(restarted.panes[pane].flatMap { restarted.sessions[$0.sessionID] }?.launch.agent)
        XCTAssertEqual(launch, AgentLaunch(agentID: "trellis-claude-code", directory: "/tmp"))
    }

    func testAnAgentRunsOnlyWhereItsSpaceRuns() async throws {
        let host = UUID()
        let store = try WorkspaceStore()
        let remote = try await store.execute(.createRemoteSpace(name: "box", hostID: host)).snapshot
        let remotePane = try XCTUnwrap(remote.panes.keys.first)
        let localAgent = SessionLaunch.agent(AgentLaunch(agentID: "trellis-pi", directory: nil))
        let result = try? await store.execute(.configureStoppedSession(paneID: remotePane, launch: localAgent))
        XCTAssertNil(result, "A local agent in a remote space")
        _ = try await store.execute(.configureStoppedSession(paneID: remotePane, launch: .agent(AgentLaunch(agentID: "trellis-pi", directory: "/srv", hostID: host))))
        let local = try await store.execute(.createSpace(name: "Local")).snapshot
        let localPane = try XCTUnwrap(local.panes.keys.first { $0 != remotePane })
        let misplaced = try? await store.execute(.configureStoppedSession(paneID: localPane, launch: .agent(AgentLaunch(agentID: "trellis-pi", directory: nil, hostID: host))))
        XCTAssertNil(misplaced, "A remote agent in a local space")
    }

    func testOnlyTheAppPlannedHookVariablesReachAnAgent() throws {
        let files = AllowAll()
        var configuration = LocalLaunchConfiguration(
            executable: "/bin/zsh", arguments: ["-l"], directory: "/tmp",
            inheritedEnvironment: ["TRELLIS_AGENT_NONCE": "stale", "TRELLIS_AGENT_SOCKET": "/stale", "HOME": "/Users/me"])
        configuration.agentHook = AgentHookEnvironment(socket: "/tmp/b/agent.sock", nonce: "0123456789abcdef0123456789abcdef")
        let launch = try LocalLaunchValidator(files: files).validate(configuration)
        XCTAssertEqual(launch.environment["TRELLIS_AGENT_SOCKET"], "/tmp/b/agent.sock")
        XCTAssertEqual(launch.environment["TRELLIS_AGENT_NONCE"], "0123456789abcdef0123456789abcdef")
        configuration.agentHook = nil
        XCTAssertNil(try LocalLaunchValidator(files: files).validate(configuration).environment["TRELLIS_AGENT_NONCE"], "An inherited nonce never leaks into a session")
        configuration.environmentOverrides = ["TRELLIS_AGENT_NONCE": "forged"]
        XCTAssertThrowsError(try LocalLaunchValidator(files: files).validate(configuration), "Automation can't name a session's nonce")
        XCTAssertEqual(AgentHookEnvironment.socketVariable, "TRELLIS_AGENT_SOCKET")
        XCTAssertEqual(AgentHookEnvironment.nonceVariable, "TRELLIS_AGENT_NONCE")
    }

    func testASessionIsToldItsOwnPaneAndNeverAnInheritedOne() throws {
        let files = AllowAll()
        let pane = UUID()
        var configuration = LocalLaunchConfiguration(executable: "/bin/zsh", arguments: ["-l"], directory: "/tmp", inheritedEnvironment: ["TRELLIS_PANE_ID": "stale", "HOME": "/Users/me"])
        XCTAssertNil(try LocalLaunchValidator(files: files).validate(configuration).environment["TRELLIS_PANE_ID"], "A Trellis started from a pane doesn't pass that pane's ID on")
        configuration.paneID = pane
        XCTAssertEqual(try LocalLaunchValidator(files: files).validate(configuration).environment["TRELLIS_PANE_ID"], pane.uuidString.lowercased())
        configuration.environmentOverrides = ["TRELLIS_PANE_ID": UUID().uuidString]
        XCTAssertThrowsError(try LocalLaunchValidator(files: files).validate(configuration), "A launch can't name another pane as its own") {
            XCTAssertEqual($0 as? LocalLaunchError, .reservedEnvironmentKey)
        }
        XCTAssertEqual(LocalLaunchValidator.paneVariable, "TRELLIS_PANE_ID")
    }

    func testEnclosingSplitSaysWhichSideHoldsThePane() {
        let a = UUID(), b = UUID(), c = UUID(), outer = UUID(), inner = UUID()
        let layout = PaneLayout.split(id: outer, axis: .x, ratio: 0.4, children: [.pane(a), .split(id: inner, axis: .y, ratio: 0.7, children: [.pane(b), .pane(c)])])
        XCTAssertTrue(layout.enclosingSplit(paneID: a, axis: .x).map { $0.id == outer && $0.ratio == 0.4 && $0.inFirst } ?? false)
        XCTAssertTrue(layout.enclosingSplit(paneID: c, axis: .x).map { $0.id == outer && !$0.inFirst } ?? false, "The nearest left/right split is an ancestor's")
        XCTAssertTrue(layout.enclosingSplit(paneID: b, axis: .y).map { $0.id == inner && $0.inFirst } ?? false)
        XCTAssertTrue(layout.enclosingSplit(paneID: c, axis: .y).map { $0.id == inner && $0.ratio == 0.7 && !$0.inFirst } ?? false)
        XCTAssertNil(layout.enclosingSplit(paneID: a, axis: .y))
    }

    private struct AllowAll: LaunchFileAccess {
        func isExecutableFile(_ path: String) -> Bool { true }
        func isAccessibleDirectory(_ path: String) -> Bool { true }
    }
}

extension Optional {
    fileprivate func orThrow() throws -> Wrapped {
        guard let value = self else { throw CocoaError(.fileNoSuchFile) }
        return value
    }
}

/// FR-PL10: agent panes in library projects.
final class ProjectAgentTests: XCTestCase {
    private func project(_ pane: ProjectPane) -> ProjectDefinition {
        ProjectDefinition(name: "Shop", tabs: [ProjectTab(title: "API", directory: "api", root: .split(axis: .x, ratio: 0.5, first: .pane(pane), second: .pane(ProjectPane())))])
    }

    func testAnAgentPaneRoundTripsAndIsValidatedLikeTheCatalog() throws {
        let stored = project(ProjectPane(title: "Claude", agent: "trellis-claude-code"))
        let decoded = try JSONDecoder().decode(ProjectDefinition.self, from: JSONEncoder().encode(stored))
        XCTAssertEqual(decoded, stored)
        XCTAssertTrue(stored.issues.isEmpty)
        XCTAssertEqual(stored.agentCount, 1)
        XCTAssertEqual(project(ProjectPane(agent: "  trellis-pi ")).normalized.tabs[0].root.panes[0].pane.agent, "trellis-pi")
        XCTAssertEqual(project(ProjectPane(agent: "Not An ID")).issues.map(\.field), [.agent])
        XCTAssertEqual(project(ProjectPane(command: "make dev", agent: "trellis-pi")).issues.map(\.field), [.command], "An agent or a command, not both")
    }

    func testOnlyALibraryWithAnAgentPaneIsSavedAsVersionTwo() throws {
        func version(_ data: Data) throws -> Int? { (try JSONSerialization.jsonObject(with: data) as? [String: Any])?["schemaVersion"] as? Int }
        let plain = try ProjectLibraryCodec.encode([project(ProjectPane(command: "make dev"))], revision: 1)
        XCTAssertEqual(try version(plain), 1, "Older builds keep reading it")
        let agents = try ProjectLibraryCodec.encode([project(ProjectPane(agent: "trellis-codex"))], revision: 1)
        XCTAssertEqual(try version(agents), 2, "Older builds open it read-only instead of dropping the agent")
        XCTAssertEqual(try ProjectLibraryCodec.decode(plain).projects.count, 1)
        XCTAssertEqual(try ProjectLibraryCodec.decode(agents).projects.first?.agentCount, 1)
        var future = try XCTUnwrap(JSONSerialization.jsonObject(with: agents) as? [String: Any])
        future["schemaVersion"] = ProjectLibraryCodec.currentVersion + 1
        XCTAssertThrowsError(try ProjectLibraryCodec.decode(JSONSerialization.data(withJSONObject: future)))
    }

    func testALaunchNamesItsAgentPanesAndTypesNoCommandIntoThem() throws {
        let launch = try XCTUnwrap(ProjectLaunch.resolve(project(ProjectPane(agent: "trellis-pi")), target: .local, folder: "/tmp/shop", home: "/Users/me"))
        XCTAssertEqual(launch.agents, ["t1-1": "trellis-pi"])
        XCTAssertTrue(launch.commands.isEmpty)
    }

    func testCapturingASpaceKeepsItsAgentPanes() async throws {
        let store = try WorkspaceStore()
        let made = try await store.execute(.createSpace(name: "Agents")).snapshot
        let space = try XCTUnwrap(made.spaces.first)
        let pane = try XCTUnwrap(made.panes.keys.first)
        _ = try await store.execute(.configureStoppedSession(paneID: pane, launch: .agent(AgentLaunch(agentID: "trellis-claude-code", directory: "/tmp/shop"))))
        let snapshot = await store.snapshot()
        let capture = try XCTUnwrap(ProjectCapture.capture(space: space.id, snapshot: snapshot, home: "/Users/me") { _ in "/tmp/shop" })
        XCTAssertEqual(capture.project.tabs.first?.root.panes.first?.pane.agent, "trellis-claude-code")
        XCTAssertTrue(capture.warnings.isEmpty)
    }
}

/// FR-AG21: OpenCode's plugin, run under Node against a fake OpenCode and a fake helper. Skipped where Node isn't
/// installed; the binary itself was checked by hand (docs/features/agents.md, Known limits).
final class OpenCodePluginTests: XCTestCase {
    private func node() throws -> String {
        let path = (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":").map(String.init) + ["/opt/homebrew/bin", "/usr/local/bin"]
        guard let node = AgentPathProbe.resolve("node", path: path) else { throw XCTSkip("Node isn't installed") }
        return node
    }

    func testTheRootSessionsTurnsReachTheHelperInOrderAndSubagentsOnlyAskForYou() throws {
        let node = try node()
        let plugin = try XCTUnwrap(AgentCatalog.bundledFile(AgentCommand.opencodePluginName))
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("trellis-opencode-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let log = folder.appendingPathComponent("hook.log").path
        let helper = folder.appendingPathComponent("helper").path
        // The helper sleeps on "working" so an unordered plugin would log "done" first.
        try "#!/bin/sh\n[ \"$2\" = working ] && sleep 0.15\nprintf '%s %s\\n' \"$2\" \"$(cat)\" >> '\(log)'\n".write(toFile: helper, atomically: true, encoding: .utf8)
        chmod(helper, 0o700)
        let script = folder.appendingPathComponent("run.mjs")
        try """
        import plugin, { trellisEvent } from \(String(reflecting: plugin.path));
        const e = (type, data) => ({ type, data });
        const events = [
          e("session.execution.started", { sessionID: "root" }), e("session.execution.started", { sessionID: "child" }),
          e("permission.asked", { sessionID: "root", id: "per_1" }), e("permission.replied", { sessionID: "root" }),
          e("form.created", { form: { sessionID: "root" } }), e("form.cancelled", { sessionID: "root" }),
          e("session.text.delta", { sessionID: "root" }), e("permission.asked", { sessionID: "child", id: "per_2" }),
          e("permission.replied", { sessionID: "child" }), e("session.execution.succeeded", { sessionID: "child" }),
          e("session.execution.succeeded", { sessionID: "root" }), e("session.execution.failed", { sessionID: "root" }),
        ];
        const sessions = { root: { model: { id: "claude-opus-5-5", variant: "high" } }, child: { parentID: "root" } };
        await plugin.setup({
          session: { get: async ({ sessionID }) => sessions[sessionID] },
          event: { subscribe: () => (async function* () { for (const x of events) yield x; })() },
        });
        const reasons = ["user", "shutdown", "superseded", "inactivity"].map((reason) => trellisEvent(e("session.execution.interrupted", { reason })));
        console.log(JSON.stringify(reasons));
        """.write(to: script, atomically: true, encoding: .utf8)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: node)
        process.arguments = [script.path]
        process.environment = ["TRELLIS_AGENT_HOOK": helper, "TRELLIS_AGENT_NONCE": String(repeating: "a", count: 32), "PATH": "/usr/bin:/bin"]
        let output = Pipe()
        process.standardOutput = output
        try process.run()
        let printed = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0)
        XCTAssertEqual(printed.trimmingCharacters(in: .whitespacesAndNewlines), #"["start","end",null,"done"]"#, "You stopping a turn isn't Done")
        let lines = try String(contentsOfFile: log, encoding: .utf8).split(separator: "\n").map(String.init)
        XCTAssertEqual(
            lines,
            [
                "start ", #"working {"session_id":"root"}"#, #"info {"model":"claude-opus-5-5","effort":{"level":"high"}}"#, "needs-input ", "working ", "needs-input ", "working ",
                "needs-input ", "working ", "done ", "error "
            ])
    }

    func testThePluginDoesNothingOutsideATrellisPane() throws {
        let node = try node()
        let plugin = try XCTUnwrap(AgentCatalog.bundledFile(AgentCommand.opencodePluginName))
        let process = Process()
        process.executableURL = URL(fileURLWithPath: node)
        process.arguments = [
            "--input-type=module", "-e",
            "const p = (await import(\(String(reflecting: plugin.path)))).default; console.log(await p.setup({ event: { subscribe() { throw new Error('subscribed'); } } }) === undefined);"
        ]
        process.environment = ["PATH": "/usr/bin:/bin"]
        let output = Pipe()
        process.standardOutput = output
        try process.run()
        let printed = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        XCTAssertEqual(printed.trimmingCharacters(in: .whitespacesAndNewlines), "true")
    }
}
