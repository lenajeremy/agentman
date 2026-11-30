import SwiftUI

/// The main window: agents on the left, and on the right either Today or
/// the agent you picked.
struct ContentView: View {
    @Environment(AgentsStore.self) private var store
    @Environment(\.openSettings) private var openSettings
    @Environment(\.openWindow) private var openWindow
    @State private var headerLeading: CGFloat = 82
    @AppStorage("settingsTab") private var settingsTab = "general"
    /// The sidebar's width, as dragged, and whether it is hidden (⌃⌘S).
    @AppStorage(Sidebar.widthKey) private var sidebarWidth = Sidebar.defaultWidth
    @AppStorage(Sidebar.hiddenKey) private var sidebarHidden = false

    var body: some View {
        GeometryReader { geometry in
            // The sidebar, or folded, the rail; beside it the page, raised.
            // (The Board used to take the whole window; it sits in the page
            // like everything else now.)
            HStack(spacing: 0) {
                if sidebarHidden {
                    // Above the page: a project's agents show over it.
                    SidebarRail()
                        .zIndex(1)
                        .transition(.move(edge: .leading))
                } else {
                    Sidebar()
                        .frame(width: Sidebar.clamp(sidebarWidth, window: geometry.size.width))
                        .transition(.move(edge: .leading))
                }
                Detail()
                    .environment(\.detailHeaderLeading, 0)
                    .modifier(MainPanel())
                    // Under the page's top bar while am serve can't be reached.
                    .overlay(alignment: .top) {
                        ConnectionBanner()
                            .padding(.top, 44)
                    }
                    .animation(.easeOut(duration: 0.2), value: store.status)
            }
            .animation(.easeOut(duration: 0.18), value: sidebarHidden)
            // The edge between the sidebar and the page, to drag: one for
            // both the sidebar and the rail, so a drag that folds or opens it
            // goes on through.
            .overlay(alignment: .leading) {
                SidebarEdge(width: $sidebarWidth, folded: $sidebarHidden, clamp: { Sidebar.clamp($0, window: geometry.size.width) })
                    .offset(x: (sidebarHidden ? SidebarRail.width : Sidebar.clamp(sidebarWidth, window: geometry.size.width)) - 4)
            }
            .confirmationDialog("End this session?", isPresented: Binding(get: { store.confirmEnd != nil }, set: { if !$0 { store.confirmEnd = nil } }),
                                presenting: store.confirmEnd.flatMap { store.session($0) }) { session in
                Button("End Session") { Task { store.actionError[session.id] = await store.end(session.id) } }
                Button("Cancel", role: .cancel) {}
            } message: { session in
                Text(AgentThreadView.endNote(session))
            }
        }
        // What the open agent does while it is on screen is seen as it
        // happens: no tick for it in the sidebar afterwards.
        .onChange(of: openActivity) { _, _ in
            if case .agent(let id) = store.selection, let session = store.session(id) {
                SeenAgents.shared.mark(session)
            }
        }
        // A Settings page a notification asked for.
        .onChange(of: store.settingsRequested) { _, page in
            guard let page else { return }
            store.settingsRequested = nil
            if SettingsPage(rawValue: page) != nil { settingsTab = page }
            openSettings()
        }
        // Agentman's news, small, over whatever is open.
        .overlayPreferenceValue(MessageBoxFrame.self) { box in
            GeometryReader { proxy in
                AgentmanToasts(messageBox: box.map { proxy[$0] })
            }
        }
        .environment(\.windowHeaderLeading, headerLeading)
        .background(Palette.sidebar)
        .background(WindowReader { window in
            WindowChrome.configure(window)
            headerLeading = WindowChrome.leading(window)
        })
        .ignoresSafeArea(.container, edges: .top)
        .animation(.spring(duration: 0.3), value: store.manager.noteSuggestions.first?.id)
        .overlay {
            if store.showPalette, store.paletteEditor == nil {
                CommandPalette()
            }
        }
        // What happened while the user was away, on their return.
        .overlay {
            if let digest = store.away.digest {
                AwaySummary(digest: digest)
            }
        }
        .animation(.easeOut(duration: 0.2), value: store.away.digest?.id)
        .overlay {
            if let box = store.lightbox, box.place == nil {
                LightboxView(box: box)
            }
        }
        .animation(.easeOut(duration: 0.15), value: store.lightbox?.id)
        // The first run, over everything; setting up am serve again later
        // (a repair, a newer am) in its small dialog.
        .overlay {
            if store.onboarding.active {
                OnboardingView()
                    .transition(.opacity)
            } else if store.setup.showsScreen {
                SetupScreen()
            }
        }
        .onChange(of: store.setup.showsScreen, initial: true) { _, shows in
            // Never set up on this Mac: the welcome, not the dialog.
            if shows, !store.setup.welcomed, store.setup.phase == .ready, !store.onboarding.active {
                store.onboarding.begin(replaying: false)
            }
        }
        .animation(.easeOut(duration: 0.2), value: store.setup.showsScreen)
        .animation(.easeOut(duration: 0.25), value: store.onboarding.active)
        // am serve was updated past the app: update to match? Setting up
        // comes first when both would show.
        .overlay {
            if let version = store.catchUp.asking, !store.setup.showsScreen {
                CatchUpPrompt(version: version)
            }
        }
        .animation(.easeOut(duration: 0.2), value: store.catchUp.asking)
        .onOpenURL(perform: open)
        .task {
            // AGENTMAN_OPEN names a link to open at launch, so a copy started
            // for a screenshot or a test opens where it is needed.
            let environment = ProcessInfo.processInfo.environment
            if let link = environment["AGENTMAN_OPEN"], let url = URL(string: link) {
                open(url)
            }
            if let folder = environment["AGENTMAN_FOLDER"] {
                store.folderFilter = folder
            }
            if let session = environment["AGENTMAN_RENAMING"] {
                store.renaming = session
            }
            if let path = environment["AGENTMAN_LIGHTBOX"], let image = NSImage(contentsOfFile: path) {
                store.lightbox = Lightbox(image: image, title: (path as NSString).lastPathComponent)
            }
            #if DEBUG
            // A comparison run (TestSnapshot.swift) opens the palette, typed into.
            if environment["AGENTMAN_TEST_PALETTE"] != nil {
                store.showPalette = true
            }
            #endif
        }
    }

    /// The open agent's last activity, to see what it does as it does it.
    private var openActivity: Int64? {
        guard case .agent(let id) = store.selection else { return nil }
        return store.session(id)?.lastActivityAt
    }

    /// Files from Finder and the editor's links open an editor;
    /// agentman://settings opens Settings, at a tab with
    /// agentman://settings/keys; the rest are the store's to open.
    private func open(_ url: URL) {
        if EditorOpener.open(link: url, with: openWindow) {
            return
        } else if url.host() == "settings" {
            let tab = url.path().trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            if SettingsPage(rawValue: tab) != nil { settingsTab = tab }
            openSettings()
        } else {
            store.open(url)
        }
    }
}

/// Today, or the agent picked, beside the sidebar. A view of its own,
/// as it reads the agents' sessions: news of any agent redraws it alone,
/// not the window around it, and the thread only when its own agent
/// changed.
private struct Detail: View {
    @Environment(AgentsStore.self) private var store

    var body: some View {
        Group {
            switch store.selection {
            case .agent(let id):
                if let session = store.session(id) {
                    AgentThreadView(session: session)
                        .equatable()
                        .id(session.id)
                } else {
                    GoneView()
                }
            case .newAgent:
                NewAgentView()
            case .usage:
                UsageView()
            case .manager, nil:
                TodayView()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Palette.paper)
    }
}

/// The page raised on the sidebar's ground: kept off the window's edges,
/// rounded, and edged, in New with the warm ink edge and a hard shadow, in
/// Classic with a hairline and a soft one.
private struct MainPanel: ViewModifier {
    static let radius: CGFloat = 12

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: Self.radius, style: .continuous)
        content
            .clipShape(shape)
            .background(shape.hardShadowFill(Palette.paper, shadow: Palette.edge, depth: 3))
            .overlay(shape.strokeBorder(Palette.edge, lineWidth: Palette.edgeWidth))
            .classicShadow(color: .black.opacity(0.07), radius: 3, y: 1)
            .padding(.top, 8)
            .padding(.trailing, 8)
            .padding(.bottom, Look.site ? 11 : 8)
    }
}

/// An agent that ended while it was open.
private struct GoneView: View {
    @Environment(AgentsStore.self) private var store

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: "moon.zzz")
                .font(.system(size: 28))
                .foregroundStyle(Palette.faint)
            Text("This agent has ended")
                .font(TextStyle.title)
                .foregroundStyle(Palette.text)
            Button("Back to Agentman") { store.selection = .manager }
                .buttonStyle(.link)
        }
    }
}
