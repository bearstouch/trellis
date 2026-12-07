import SwiftUI
import TrellisLink
import TrellisMobileTerminal

/// **Terminal** (MC-12 to MC-16): a live mirror of the pane, sized for the phone while it's open here (FR-MC21). A split tab shows its panes in a strip, and
/// the title's menu switches to another tab of the space. An agent pane adds the agent bar; **Type into sessions** adds the
/// key bar and the composer. Without either, it is read-only. While the Mac isn't live, nothing can be sent.
struct TerminalScreen: View {
    let macID: String
    let paneID: String
    @Environment(AppModel.self) private var model
    @Environment(\.scenePhase) private var scenePhase
    @State private var mirror: MirrorController?

    var body: some View {
        let workspace = model.workspace(macID)
        let spaces = workspace?.model
        let pane = spaces?.pane(paneID)
        let tab = pane.flatMap { spaces?.tab($0.tabID) }
        let permissions = spaces?.permissions ?? .none
        let live = workspace?.live ?? false
        VStack(spacing: 0) {
            if let entry = model.entry(macID), let banner = LinkWords.banner(entry) {
                OfflineBanner(title: banner.title, detail: banner.detail).frame(maxWidth: .infinity, alignment: .leading).padding(10).background(.bar)
            }
            if let tab, tab.isSplit { PaneStrip(tab: tab, selected: paneID, live: live) { model.openTerminal(mac: macID, pane: $0) } }
            terminal(pane: pane, tab: tab, permissions: permissions, live: live)
            if let notice = mirror?.notice {
                Label(notice, systemImage: "exclamationmark.circle").font(.footnote).frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal).padding(.vertical, 6)
                    .background(.bar)
            }
            if let mirror, let pane, let agent = pane.agent {
                AgentBar(agent: agent, live: live, canAnswer: permissions.answerAgents, mirror: mirror)
            }
            if let mirror, permissions.typeInput, permissions.viewOutput {
                KeyBar(mirror: mirror, live: live && mirror.phase == .live)
                Composer(mirror: mirror, live: live && mirror.phase == .live)
            }
        }
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .principal) { TitleMenu(macID: macID, tab: tab, spaces: spaces) }
            if let mirror, permissions.viewOutput {
                // FR-MC21: after the Mac took its size back, give the session the phone's grid again.
                ToolbarItem(placement: .primaryAction) {
                    Button { mirror.fitToScreen() } label: { Label("Fit to Screen", systemImage: "arrow.down.right.and.arrow.up.left") }
                        .disabled(!live || mirror.phase == .ended)
                }
            }
        }
        .task(id: paneID) {
            guard let workspace, mirror == nil else { return }
            let next = workspace.mirror(pane: paneID)
            next.feed.typingAllowed = permissions.typeInput
            mirror = next
            if permissions.viewOutput { next.open(session: pane?.sessionID) }
        }
        .onChange(of: pane?.sessionID) { _, session in
            // A restarted pane has a new session: follow it.
            if permissions.viewOutput { mirror?.open(session: session) }
        }
        .onChange(of: permissions) { _, now in
            mirror?.feed.typingAllowed = now.typeInput
            if now.viewOutput, mirror?.phase == .notAllowed { mirror?.reattach() }
        }
        .onChange(of: spaces) { _, now in
            // Closed on the Mac while open here: back to its space, which says so (MC-11). Only a live snapshot can tell.
            guard live, let now, now.pane(paneID) == nil else { return }
            model.terminalClosed(mac: macID, notice: "That tab or pane closed on your Mac.")
        }
        .onDisappear { mirror?.close() }
    }

    @ViewBuilder
    private func terminal(pane: MobileWorkspace.Pane?, tab: MobileWorkspace.Tab?, permissions: MobileWorkspace.Permissions, live: Bool) -> some View {
        if model.workspace(macID)?.model != nil, !permissions.viewOutput {
            ContentUnavailableView(
                "Output isn't allowed", systemImage: "eye.slash",
                description: Text("This device may not view output. On your Mac, turn on View output for it in Settings → Remote Access."))
        } else if let mirror {
            ZStack {
                MirrorTerminal(feed: mirror.feed, label: "Terminal, \(pane?.agent?.name ?? tab?.title ?? "pane")")
                if scenePhase != .active {
                    // The app switcher's snapshot is saved to disk: it never holds terminal output.
                    Rectangle().fill(.background).overlay { Label("Hidden while Trellis isn't in front", systemImage: "eye.slash").foregroundStyle(.secondary) }
                } else if mirror.phase == .ended {
                    overlay("This session has ended", symbol: "stop.circle")
                } else if mirror.phase == .notAllowed {
                    overlay("Output isn't allowed", symbol: "eye.slash")
                } else if !live {
                    overlay("Not live: this is the last screen received", symbol: "moon.zzz", dim: false)
                } else if mirror.phase == .attaching {
                    ProgressView().padding().background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10)).accessibilityLabel("Attaching to the session")
                }
            }
        } else {
            Spacer()
        }
    }

    private func overlay(_ text: String, symbol: String, dim: Bool = true) -> some View {
        VStack {
            Spacer()
            Label(text, systemImage: symbol).font(.callout).padding(10).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10)).padding()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(dim ? Color.black.opacity(0.35) : .clear)
    }
}

/// The title, and a menu of the space's other tabs.
private struct TitleMenu: View {
    let macID: String
    let tab: MobileWorkspace.Tab?
    let spaces: MobileWorkspace?
    @Environment(AppModel.self) private var model

    var body: some View {
        let others = tab.flatMap { spaces?.space($0.spaceID)?.tabs } ?? []
        Menu {
            ForEach(others) { other in
                Button {
                    if let pane = other.focusedPane { model.openTerminal(mac: macID, pane: pane.id) }
                } label: {
                    if other.id == tab?.id { Label(other.title, systemImage: "checkmark") } else { Text(other.title) }
                }
            }
        } label: {
            HStack(spacing: 4) {
                Text(tab?.title ?? "Terminal").font(.headline).lineLimit(1)
                Image(systemName: "chevron.down").font(.caption2.weight(.bold)).accessibilityHidden(true)
            }
        }
        .accessibilityLabel("\(tab?.title ?? "Terminal"), switch tab")
    }
}

/// A split tab's panes, to switch between them without going back. The current one is marked by a check and bold text.
private struct PaneStrip: View {
    let tab: MobileWorkspace.Tab
    let selected: String
    let live: Bool
    let open: (String) -> Void

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(Array(tab.panes.enumerated()), id: \.element.id) { index, pane in
                    let title = pane.agent?.name ?? pane.title ?? "Pane \(index + 1)"
                    let current = pane.id == selected
                    Button {
                        open(pane.id)
                    } label: {
                        HStack(spacing: 4) {
                            if current { Image(systemName: "checkmark").font(.caption2.weight(.bold)) }
                            Text(title).fontWeight(current ? .semibold : .regular)
                            if let agent = pane.agent { Text("· \(AgentWords.state(agent.phase, live: live))").foregroundStyle(.secondary) }
                        }
                        .font(.footnote)
                    }
                    .buttonStyle(.bordered)
                    .accessibilityLabel(pane.agent.map { AgentWords.spoken($0, in: tab.title, live: live) } ?? title)
                    .accessibilityAddTraits(current ? .isSelected : [])
                }
            }
            .padding(.horizontal).padding(.vertical, 6)
        }
        .background(.bar)
    }
}

/// The agent bar (MC-14): the agent, its state in words and for how long; while it needs you, **Approve**, **Reject** and
/// **Reply**, which call `agent.respond` and nothing else.
private struct AgentBar: View {
    let agent: MobileWorkspace.AgentRun
    let live: Bool
    let canAnswer: Bool
    let mirror: MirrorController
    @State private var replying = false
    @State private var reply = ""
    @State private var busy = false

    var body: some View {
        // The answers stay whole words on one line: beside the agent when they fit, under it when they don't (a narrow
        // iPhone, larger text).
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) {
                info
                Spacer(minLength: 4)
                answers
            }
            VStack(alignment: .leading, spacing: 8) {
                info
                HStack(spacing: 10) { answers }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .disabled(!live || busy)
        .padding(.horizontal).padding(.vertical, 8)
        .background(.bar)
        .alert("Reply to \(agent.name)", isPresented: $replying) {
            TextField("Reply", text: $reply)
            Button("Send") { send(.reply, text: reply) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Sent as one line, then Return, only while the agent still needs you.")
        }
    }

    private var info: some View {
        HStack(spacing: 10) {
            Image(systemName: AgentWords.symbol(agent.agentID)).font(.title3).foregroundStyle(.tint).accessibilityHidden(true)
            TimelineView(.periodic(from: .now, by: 1)) { context in
                VStack(alignment: .leading, spacing: 1) {
                    Text(agent.name).font(.subheadline.weight(.semibold)).lineLimit(1)
                    Text([AgentWords.state(agent.phase, live: live), live ? AgentWords.duration(since: agent.since, now: context.date) : nil].compactMap { $0 }.joined(separator: " "))
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                .fixedSize()
                .accessibilityElement(children: .combine)
            }
        }
    }

    @ViewBuilder private var answers: some View {
        if agent.phase == .needsInput, canAnswer {
            Button("Approve") { send(.approve) }.buttonStyle(.borderedProminent).fixedSize()
            Button("Reject") { send(.reject) }.buttonStyle(.bordered).fixedSize()
            Button("Reply") { replying = true }.buttonStyle(.bordered).fixedSize()
        }
    }

    private func send(_ answer: MobileAction.Answer, text: String? = nil) {
        busy = true
        Task {
            let failure = await mirror.answer(answer, text: text, stateSince: agent.stateSince)
            mirror.notice = failure
            if failure == nil, answer == .reply { reply = "" }
            busy = false
        }
    }
}

/// The key bar (MC-13): `Esc`, `Tab`, `⌃`, the arrows, `↩` and the keyboard. Each sends exactly its bytes.
private struct KeyBar: View {
    let mirror: MirrorController
    let live: Bool

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                key("esc", label: "Escape") { mirror.press(.escape) }
                key("tab", label: "Tab") { mirror.press(.tab) }
                Button {
                    mirror.toggleControl()
                } label: {
                    Text(mirror.controlArmed ? "⌃ on" : "⌃").font(.body.monospaced().weight(mirror.controlArmed ? .bold : .regular)).frame(minWidth: 36)
                }
                .buttonStyle(.bordered)
                .accessibilityLabel("Control")
                .accessibilityValue(mirror.controlArmed ? "on, applies to the next key" : "off")
                key("←", label: "Left arrow") { mirror.press(.left) }
                key("↑", label: "Up arrow") { mirror.press(.up) }
                key("↓", label: "Down arrow") { mirror.press(.down) }
                key("→", label: "Right arrow") { mirror.press(.right) }
                key("↩", label: "Return") { mirror.press(.enter) }
                Button {
                    if mirror.feed.keyboardShown { mirror.feed.hideKeyboard() } else { mirror.feed.showKeyboard() }
                } label: {
                    Image(systemName: "keyboard").frame(minWidth: 36)
                }
                .buttonStyle(.bordered)
                .accessibilityLabel("Keyboard")
            }
            .padding(.horizontal).padding(.vertical, 6)
        }
        .disabled(!live)
        .background(.bar)
    }

    private func key(_ title: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { Text(title).font(.body.monospaced()).frame(minWidth: 36) }
            .buttonStyle(.bordered)
            .accessibilityLabel(label)
    }
}

/// The composer (MC-14): a prompt sent as typed, then Return. Dictation fills it and sends nothing until **Send**; a text
/// that wasn't sent stays here.
private struct Composer: View {
    let mirror: MirrorController
    let live: Bool
    @State private var text = ""
    @State private var busy = false

    var body: some View {
        HStack(alignment: .bottom, spacing: 8) {
            TextField("Message", text: $text, axis: .vertical)
                .lineLimit(1...5)
                .textFieldStyle(.roundedBorder)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .accessibilityLabel("Message to the session")
            Button {
                send()
            } label: {
                Image(systemName: "arrow.up.circle.fill").font(.title2)
            }
            .disabled(text.isEmpty || busy)
            .accessibilityLabel("Send")
        }
        .disabled(!live)
        .padding(.horizontal).padding(.bottom, 8).padding(.top, 2)
        .background(.bar)
    }

    private func send() {
        let prompt = text
        busy = true
        Task {
            let failure = await mirror.sendPrompt(prompt)
            mirror.notice = failure
            if failure == nil, text == prompt { text = "" }
            busy = false
        }
    }
}
