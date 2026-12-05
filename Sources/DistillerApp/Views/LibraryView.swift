import AppKit
import SwiftUI
import DistillerCommunity
import DistillerCore

/// How the library shows games. Remembered between launches.
enum LibraryLayout: String, CaseIterable, Identifiable {
    case list, icons
    var id: Self { self }
}

struct LibraryView: View {
    @Environment(AppModel.self) private var model
    @AppStorage("libraryLayout") private var layout: LibraryLayout = .list

    var body: some View {
        Group {
            if model.games.isEmpty {
                ContentUnavailableView {
                    Label("No games yet", systemImage: "gamecontroller")
                } description: {
                    Text("Create a recipe for a game you have, add one from a recipe file, or pick one other players have shared in Community.")
                } actions: {
                    Button("Create Recipe…") { model.isCreatingRecipe = true }
                        .buttonStyle(.borderedProminent)
                    Button("Add from Recipe File…") { model.isImportingRecipe = true }
                }
            } else if layout == .icons {
                LibraryGrid()
            } else {
                LibraryList()
            }
        }
        // A floating card rather than a bar inset at the top: changing a list's insets while
        // the window is open (a bar appearing and going) can leave the list, and the sidebar,
        // drawn under the toolbar until the window is resized.
        .overlay(alignment: .bottom) {
            if let notice = model.libraryNotice {
                LibraryNoticeCard(text: notice) { model.libraryNotice = nil }
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.easeInOut(duration: 0.2), value: model.libraryNotice)
        .navigationTitle("My Library")
        .toolbar {
            Picker("View", selection: $layout) {
                Label("List", systemImage: "list.bullet").tag(LibraryLayout.list)
                Label("Icons", systemImage: "square.grid.2x2").tag(LibraryLayout.icons)
            }
            .pickerStyle(.segmented)
            .help("Show games as a list or as icons")
            Menu {
                Button("Create Recipe…") { model.isCreatingRecipe = true }
                Button("Add from Recipe File…") { model.isImportingRecipe = true }
            } label: {
                Label("Add Game", systemImage: "plus")
            }
            .help("Create a recipe or add a game from a recipe file")
        }
    }
}

/// What a launcher just added to or removed from the library.
private struct LibraryNoticeCard: View {
    let text: String
    let dismiss: () -> Void

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: "info.circle").foregroundStyle(.tint)
            Text(text).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            Button(action: dismiss) {
                Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Dismiss")
        }
        .padding(12)
        .frame(maxWidth: 560)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.separator))
        .shadow(color: .black.opacity(0.15), radius: 8, y: 2)
        .padding(16)
    }
}

/// The list: games, and launchers whose games are indented beneath them (A to Z), which open
/// and close. Drawn as plain rows rather than a DisclosureGroup: in a macOS List that keeps
/// its own open/closed state, which drifts from the player's choice when the list reloads.
private struct LibraryList: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        // Room for a launcher's chevron, so every top-level icon lines up.
        let hasLaunchers = model.topLevelGames.contains { !model.launcherGames($0).isEmpty }
        List {
            ForEach(model.topLevelGames) { game in
                let children = model.launcherGames(game)
                if children.isEmpty {
                    GameRow(game: game)
                        .padding(.leading, hasLaunchers ? 20 : 0)
                } else {
                    let expanded = model.isExpanded(game)
                    HStack(spacing: 4) {
                        Button {
                            withAnimation(.snappy) { model.setExpanded(game, !expanded) }
                        } label: {
                            Image(systemName: "chevron.right")
                                .rotationEffect(.degrees(expanded ? 90 : 0))
                                .font(.callout.weight(.semibold))
                                .foregroundStyle(.secondary)
                                .frame(width: 16, height: 28)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help(expanded ? "Hide \(game.title)'s games" : "Show \(game.title)'s games")
                        GameRow(game: game)
                    }
                    if expanded {
                        ForEach(children) { child in
                            GameRow(game: child)
                                .padding(.leading, 34)
                        }
                    }
                }
            }
        }
    }
}

/// The icon grid in sections: games that don't use a launcher, then one section per launcher,
/// headed by the launcher itself (its icon, name, Open and right-click menu) with its games
/// beneath, which opens and closes.
private struct LibraryGrid: View {
    @Environment(AppModel.self) private var model
    static let columns = [GridItem(.adaptive(minimum: 150, maximum: 190), spacing: 18)]

    var body: some View {
        let launchers = model.topLevelGames.filter { model.isLauncher($0) }
        let standalone = model.topLevelGames.filter { !model.isLauncher($0) }
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                if !standalone.isEmpty {
                    VStack(alignment: .leading, spacing: 12) {
                        if !launchers.isEmpty {
                            Text("Games").font(.headline)
                        }
                        TileGrid(games: standalone)
                    }
                }
                ForEach(launchers) { launcher in
                    LauncherSection(launcher: launcher)
                }
            }
            .padding(20)
        }
    }
}

private struct TileGrid: View {
    let games: [Game]

    var body: some View {
        LazyVGrid(columns: LibraryGrid.columns, spacing: 22) {
            ForEach(games) { game in
                GameTile(game: game)
            }
        }
    }
}

/// A launcher's section: the launcher as its heading row, then its games' tiles.
private struct LauncherSection: View {
    @Environment(AppModel.self) private var model
    let launcher: Game

    var body: some View {
        let expanded = model.isExpanded(launcher)
        let games = model.launcherGames(launcher)
        VStack(alignment: .leading, spacing: 12) {
            LauncherHeading(launcher: launcher, count: games.count, expanded: expanded)
            if expanded {
                if games.isEmpty {
                    Text("Games you install in \(launcher.title) appear here.")
                        .font(.callout).foregroundStyle(.secondary)
                        .padding(.leading, 4)
                } else {
                    TileGrid(games: games)
                }
            }
        }
    }
}

private struct LauncherHeading: View {
    @Environment(AppModel.self) private var model
    let launcher: Game
    let count: Int
    let expanded: Bool

    var body: some View {
        let state = GameState(launcher, model: model)
        HStack(spacing: 10) {
            Button {
                withAnimation(.snappy) { model.setExpanded(launcher, !expanded) }
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "chevron.right")
                        .rotationEffect(.degrees(expanded ? 90 : 0))
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 14)
                    GameIcon(image: model.icons[launcher.id], size: 32)
                        .opacity(state.unavailable == nil ? 1 : 0.45)
                        .saturation(state.unavailable == nil ? 1 : 0)
                    Text(launcher.title).font(.headline)
                    Text(count == 1 ? "1 game" : "\(count) games")
                        .font(.callout).foregroundStyle(.secondary)
                    if state.isRunning {
                        Image(systemName: "play.circle.fill")
                            .foregroundStyle(.white, .green)
                            .help("\(launcher.title) is running")
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(expanded ? "Hide \(launcher.title)'s games" : "Show \(launcher.title)'s games")
            Spacer()
            GamePrimaryButton(game: launcher, state: state)
                .controlSize(.small)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(RoundedRectangle(cornerRadius: 10).fill(.quaternary.opacity(0.4)))
        .modifier(GameInteractions(game: launcher, state: state))
        .help(state.unavailable ?? launcher.title)
    }
}

/// What a game's row or tile shows and allows, shared by both library layouts.
private struct GameState {
    let isRunning: Bool
    let needsSetup: Bool
    /// Why it can't be played now, if it can't.
    let unavailable: String?

    @MainActor init(_ game: Game, model: AppModel) {
        isRunning = model.running[game.id] != nil || model.isLauncherActive(game) || model.externallyRunning.contains(game.id)
        needsSetup = game.recipe.launch == nil
        unavailable = isRunning ? nil : model.availability(of: game).reason
    }

    var canPlay: Bool { !isRunning && !needsSetup && unavailable == nil }
}

/// Play, Stop or Finish Setup, as fits the game's state.
private struct GamePrimaryButton: View {
    @Environment(AppModel.self) private var model
    let game: Game
    let state: GameState

    var body: some View {
        if state.isRunning {
            Button("Stop") { model.stop(game) }
        } else if state.needsSetup {
            Button("Finish Setup…") { model.gameInWorkshop = game }
                .help("Choose the program to launch")
        } else if state.unavailable != nil, let need = model.downloadNeed(for: game), let (source, version) = need.need.download {
            Button("Get \(source.name) \(version.version)") { model.getLibraryNeeds([need]) }
                .buttonStyle(.borderedProminent)
                .disabled(model.busyMessage != nil)
                .help("\(need.gameNames) \(need.games.count == 1 ? "needs" : "need") \(source.name), whose version \(version.version) Distiller can download and check")
        } else {
            Button(model.isLauncher(game) ? "Open" : "Play") { model.launch(game) }
                .buttonStyle(.borderedProminent)
                .disabled(state.unavailable != nil)
                .help(state.unavailable ?? (game.launchedBy.map { "Start \(game.title) through \($0.kind.displayName)" } ?? "Start \(game.title)"))
        }
    }
}

/// The right-click menu, and double-click to play, for both layouts.
private struct GameInteractions: ViewModifier {
    @Environment(AppModel.self) private var model
    let game: Game
    let state: GameState

    func body(content: Content) -> some View {
        content
            .contentShape(Rectangle())
            .onTapGesture(count: 2) {
                if state.canPlay { model.launch(game) }
            }
            .contextMenu {
                if state.canPlay {
                    Button("Play") { model.launch(game) }
                    Divider()
                }
                Button("Choose Icon…") { model.chooseIcon(for: game) }
                Button("Create Shortcut App…") { model.createShortcut(for: game) }
                    .help("A Mac app with \(game.title)'s icon that starts it without opening Distiller")
                if model.engine?.hasCustomIcon(game) == true {
                    Button("Use the Program's Icon") { model.useProgramIcon(for: game) }
                }
                Divider()
                Button("Edit Recipe…") { model.gameInWorkshop = game }
                // Browsing and installing work signed out; submitting needs a GitHub account.
                Button(model.isSignedInToGitHub ? "Submit to Community…" : "Submit to Community… (Sign In with GitHub First)") {
                    model.gameToSubmit = game
                }
                .disabled(!model.isSignedInToGitHub)
                if game.isAuthored {
                    Toggle("Just for Me", isOn: Binding(
                        get: { game.isJustForMe },
                        set: { model.setJustForMe($0, for: game) }
                    ))
                    .help("Don't suggest sharing this recipe with the community")
                }
                Divider()
                Button("Show Log") { model.showLog(for: game) }
                Button("Show Bottle in Finder") { model.revealBottle(id: game.bottleID) }
                Button("Report How It Ran…") { model.gameToReport = game }
                if !model.isLauncher(game) {
                    Button(game.launchedBy.map { "Record Performance… (Not Yet for \($0.kind.displayName) Games)" } ?? "Record Performance…") {
                        model.recordPerformance(game)
                    }
                    .disabled(game.launchedBy != nil)
                    .help("Measure the frame rate while you play: start when the game is set up and past loading screens")
                }
                Divider()
                Button(game.launchedBy.map { "Uninstall in \($0.kind.displayName)…" } ?? "Remove from Library…", role: .destructive) { model.removeGame(game) }
            }
    }
}

struct GameRow: View {
    @Environment(AppModel.self) private var model
    let game: Game

    var body: some View {
        let state = GameState(game, model: model)
        let resolved = model.resolved(game)
        HStack(alignment: .center, spacing: 14) {
            GameIcon(image: model.icons[game.id])
                .opacity(state.unavailable == nil ? 1 : 0.45)
                .saturation(state.unavailable == nil ? 1 : 0)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(game.title)
                        .font(.headline)
                        .foregroundStyle(state.unavailable == nil ? .primary : .secondary)
                    CommunityBadge(game: game)
                }
                Text(details(resolved))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                if let unavailable = state.unavailable {
                    Label(unavailable, systemImage: "externaldrive.badge.exclamationmark")
                        .font(.caption)
                        .foregroundStyle(.orange)
                } else if let notes = resolved?.appliedOverlayNotes, !notes.isEmpty {
                    Text("Tuned for this Mac: \(notes.joined(separator: "; "))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer()
            GamePrimaryButton(game: game, state: state)
        }
        .padding(.vertical, 6)
        .modifier(GameInteractions(game: game, state: state))
    }

    private func details(_ resolved: ResolvedRecipe?) -> String {
        var parts: [String] = []
        if model.isLauncher(game) {
            let count = model.games.filter { $0.launchedBy?.launcherID == game.id }.count
            parts.append(count == 0 ? "Launcher" : "Launcher · \(count) game\(count == 1 ? "" : "s")")
        } else if let link = game.launchedBy {
            parts.append("Through \(link.kind.displayName)")
        }
        if let resolved { parts.append(resolved.graphics.displayName) }
        if let name = game.recipe.name { parts.append(name) }
        if let community = communityDescription { parts.append(community) }
        if let last = game.lastPlayedAt {
            parts.append("Last played \(last.formatted(.relative(presentation: .named)))")
        } else {
            parts.append("Not played yet")
        }
        return parts.joined(separator: " · ")
    }

    private var communityDescription: String? {
        guard game.isAuthored else { return nil }
        let status = model.communityStatus(for: game)
        if game.isJustForMe, status != .published, status != .inReview { return "Your recipe, just for you" }
        switch status {
        case .notAuthored: return nil
        case .unknown: return game.submission.map { "Submitted as pull request #\($0.pullRequest)" } ?? "Your recipe"
        case .newGame: return "Your recipe · not in the community catalogue yet"
        case .newRecipe: return "Your recipe · new to the community catalogue"
        case .changed: return "Your recipe · changed since it was published"
        case .inReview: return game.submission.map { "Submitted as pull request #\($0.pullRequest)" } ?? "Submitted"
        case .published: return "Published in the community catalogue"
        }
    }
}

/// A small share button on games the community catalogue doesn't have (or has differently),
/// unless the player keeps the recipe just for themselves.
private struct CommunityBadge: View {
    @Environment(AppModel.self) private var model
    let game: Game

    var body: some View {
        if model.suggestsSharing(game) {
            Button {
                model.gameToSubmit = game
            } label: {
                Image(systemName: "square.and.arrow.up.circle.fill")
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(Color.accentColor)
            }
            .buttonStyle(.plain)
            .disabled(!model.isSignedInToGitHub)
            .help(help)
            .accessibilityLabel("Submit \(game.title) to the community")
        }
    }

    private var help: String {
        let reason: String
        switch model.communityStatus(for: game) {
        case .newGame: reason = "The community catalogue doesn't have this game yet."
        case .newRecipe: reason = "The community catalogue doesn't have this recipe for the game."
        case .changed: reason = "Your recipe differs from the one in the community catalogue."
        default: reason = ""
        }
        let action = model.isSignedInToGitHub
            ? "Click to submit it."
            : "Sign in with GitHub (in the toolbar) to submit it."
        return "\(reason) \(action) To stop suggesting it, choose Just for Me from the game's menu."
    }
}

/// A game in the icon layout: a large icon, the title, and its Play button.
struct GameTile: View {
    @Environment(AppModel.self) private var model
    let game: Game

    var body: some View {
        let state = GameState(game, model: model)
        VStack(spacing: 8) {
            GameIcon(image: model.icons[game.id], size: 96)
                .opacity(state.unavailable == nil ? 1 : 0.45)
                .saturation(state.unavailable == nil ? 1 : 0)
                .overlay(alignment: .bottomTrailing) {
                    if state.isRunning {
                        Image(systemName: "play.circle.fill")
                            .font(.title2)
                            .foregroundStyle(.white, .green)
                            .offset(x: 6, y: 6)
                    } else if state.unavailable != nil {
                        Image(systemName: "externaldrive.badge.exclamationmark")
                            .font(.title3)
                            .foregroundStyle(.orange)
                            .offset(x: 6, y: 6)
                    }
                }
                .overlay(alignment: .topTrailing) {
                    CommunityBadge(game: game)
                        .font(.title3)
                        .offset(x: 6, y: -6)
                }
                .help(state.unavailable ?? (state.canPlay ? "Double-click to play" : game.title))
            Text(game.title)
                .font(.callout.weight(.medium))
                .lineLimit(2)
                .multilineTextAlignment(.center)
                .foregroundStyle(state.unavailable == nil ? .primary : .secondary)
            GamePrimaryButton(game: game, state: state)
                .controlSize(.small)
        }
        .frame(maxWidth: .infinity)
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 12).fill(.quaternary.opacity(0.4)))
        .modifier(GameInteractions(game: game, state: state))
    }
}

/// A game's icon, or a placeholder while there is none.
struct GameIcon: View {
    let image: NSImage?
    var size: CGFloat = 44

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
            } else {
                RoundedRectangle(cornerRadius: size * 0.22)
                    .fill(.quaternary)
                    .overlay {
                        Image(systemName: "gamecontroller.fill")
                            .font(.system(size: size * 0.45))
                            .foregroundStyle(.secondary)
                    }
            }
        }
        .frame(width: size, height: size)
    }
}

/// Report How It Ran…: the player's rating, whether it crashed, and a recorded session
/// (measured). Signed in, Distiller files it as an issue with everything; otherwise it opens
/// the web form (rating and crashes, not measured).
struct ReportSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let game: Game

    @State private var stars = 4
    @State private var crashed = false
    @State private var recordingID: String?
    @State private var notes = ""
    @State private var isFiling = false
    @State private var filed: URL?
    @State private var error: String?

    private var draft: ReportDraft {
        let versions = model.componentVersions(for: game)
        let recording = model.engine?.performanceRecords(for: game.id).first { $0.id == recordingID }
        var revision: String?
        if case .published(let entry) = model.reportTarget(for: game) { revision = entry.revision }
        return ReportDraft(stars: stars, crashed: crashed, recording: recording, notes: notes,
                           wineVersion: versions.wine, graphicsVersion: versions.graphics, revision: revision)
    }

    private var target: ReportTarget { model.reportTarget(for: game) }

    var body: some View {
        Form {
            ReportTargetSection(game: game, target: target) {
                dismiss()
                model.gameToSubmit = game
            }
            Section {
                ReportFields(game: game, stars: $stars, crashed: $crashed, recordingID: $recordingID, notes: $notes)
                LabeledContent("Score") {
                    Text("\(Int(draft.score.rounded())) of 100\(draft.measured == nil ? " (not measured)" : "")").monospacedDigit()
                }
                if let error { Text(error).foregroundStyle(.red) }
                if let filed { Link("Filed: view it on GitHub", destination: filed) }
            } header: {
                Text("Report \(game.title)")
            } footer: {
                Text(model.isSignedInToGitHub
                     ? "Filed as an issue on the community repository with your GitHub account. It includes \(model.hardware?.summary ?? "your Mac"), the Wine build and graphics layer, and the session you chose; a maintainer adds it to the catalogue."
                     : "You're not signed in to GitHub, so this opens a pre-filled form in your browser: your rating, crashes and Mac, without the measured frame rates. Sign in from the toolbar to include them.")
            }
        }
        .formStyle(.grouped)
        .frame(width: 520)
        .onAppear {
            recordingID = ReportFields.latestRecordingID(for: game, engine: model.engine)
            model.loadMissingPublishedRecipes()
        }
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button(filed == nil ? "Not Now" : "Done") { dismiss() }
            }
            ToolbarItem(placement: .confirmationAction) {
                Button(model.isSignedInToGitHub ? "File Report" : "Open Report Form") { file() }
                    .disabled(isFiling || filed != nil || !isPublished)
            }
        }
    }

    private var isPublished: Bool {
        if case .published = target { return true }
        return false
    }

    private func file() {
        let draft = self.draft
        guard model.isSignedInToGitHub else {
            if let url = model.reportURL(for: game, draft: draft) { NSWorkspace.shared.open(url) }
            dismiss()
            return
        }
        isFiling = true
        error = nil
        Task {
            defer { isFiling = false }
            do {
                filed = try await model.fileReport(for: game, draft: draft)
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}

/// After a game's first session: share it with the community? Asked once per game; the
/// player can stop it for every game. Sharing later is in the game's right-click menu.
struct ShareQuestionSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let game: Game
    @State private var dontAskAgain = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(game.shareKind == .submitRecipe ? "Share \(game.title) with other players?" : "Tell other players how \(game.title) ran?")
                .font(.headline)
            Text(game.shareKind == .submitRecipe
                 ? "Your recipe for \(game.title) can go to the community catalogue, so other players can install the game the same way. You'll check it once more before it's sent."
                 : "A report with how \(game.title) ran on this Mac helps other players choose a setup.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Toggle("Don't ask after setting up games", isOn: $dontAskAgain)
            Text("You can always share a game later: right-click it in your library.")
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("Not Now") { finish() }
                    .keyboardShortcut(.cancelAction)
                Button(game.shareKind == .submitRecipe ? "Submit Recipe…" : "Report How It Ran…") {
                    finish()
                    if game.shareKind == .submitRecipe { model.gameToSubmit = game } else { model.gameToReport = game }
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 440)
    }

    private func finish() {
        if dontAskAgain { model.setAskToShare(false) }
        dismiss()
    }
}

/// Which recipe a report is about: the published one the game runs, or why it can't be
/// reported on yet (its setup isn't published as it is: share it with Submit, which can
/// include the report).
private struct ReportTargetSection: View {
    @Environment(AppModel.self) private var model
    let game: Game
    let target: ReportTarget
    let submit: () -> Void

    var body: some View {
        switch target {
        case .published(let entry):
            Section {
                LabeledContent("Recipe") {
                    Text(entry.heading(gameTitle: game.title)).multilineTextAlignment(.trailing)
                }
            } footer: {
                Text("\(entry.id), as published. The report counts toward this recipe's score.")
            }
        case .notPublished:
            Section {
                Label("\(game.title)'s setup isn't in the community catalogue as it is now: it's new, or its settings differ from the published recipes. A report has to say which recipe it ran, so share yours with Submit Recipe…, which can include this report.",
                      systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
                Button("Submit Recipe…", action: submit)
            }
        case .unknown:
            Section {
                Label(model.index == nil ? "Download the community catalogue (Community tab) to report on this game." : "Checking the community catalogue…",
                      systemImage: "arrow.triangle.2.circlepath")
                    .foregroundStyle(.secondary)
            }
        }
    }
}
