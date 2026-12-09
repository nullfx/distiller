import SwiftUI
import DistillerCore

/// Workshop ▸ Bottle ▸ Setups: the game's own setup and the others being tried (another Wine,
/// another graphics layer), each playable and recordable, with its best recording, to choose
/// the one that runs best.
struct SetupsSection: View {
    @Environment(AppModel.self) private var model
    let game: Game
    @State private var isChoosing = false

    /// Whose setups these are: a launcher's game shares the launcher's bottle.
    private var owner: Game { model.engine?.trialOwner(for: game) ?? game }
    /// Everyone else a change affects (the launcher and its other games).
    private var sharing: [Game] { model.engine?.gamesSharingSetup(with: game) ?? [] }
    private var isBusy: Bool {
        model.running[owner.id] != nil || model.running[game.id] != nil || model.isLauncherActive(owner) || model.busyMessage != nil
    }

    private var current: (wine: String, graphics: String)? {
        guard let engine = model.engine, let stack = try? engine.selectStack(for: game) else { return nil }
        let wine = stack.wine.manifest.composedFrom?.first ?? stack.wine.id
        let extras = (engine.extraIDs(for: game) ?? []).map(GameTrial.extraName)
        return (wine, ([stack.graphics?.manifest.displayName ?? GraphicsBackend.wined3d.displayName] + extras).joined(separator: " + "))
    }

    static func names(_ games: [Game]) -> String {
        let titles = games.map(\.title)
        switch titles.count {
        case 0: return ""
        case 1: return titles[0]
        case 2...4: return titles.dropLast().joined(separator: ", ") + " and " + titles.last!
        default: return titles.prefix(3).joined(separator: ", ") + " and \(titles.count - 3) more"
        }
    }

    var body: some View {
        Section {
            if let current {
                SetupRow(title: "\(current.wine.replacingOccurrences(of: "@", with: " ")) + \(current.graphics)",
                         detail: "The game's setup",
                         result: model.bestResult(for: game))
            }
            if !sharing.isEmpty {
                Label("These are \(owner.title)'s setups: \(owner.title) and its games share one bottle, so a setup used here changes \(SetupsSection.names(sharing)) too.",
                      systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ForEach(owner.trials ?? []) { trial in
                TrialRow(game: game, owner: owner, sharing: sharing, trial: trial)
            }
            Button("Try Another Setup…") { isChoosing = true }
                .disabled(isBusy || owner.rebuild != nil)
        } header: {
            Text("Setups")
        } footer: {
            Text(owner.rebuild != nil
                 ? "Keep the new bottle or switch back (above\(owner.id == game.id ? "" : ", in \(owner.title)'s settings")) before trying more setups."
                 : sharing.isEmpty
                    ? "Try the game with another Wine or graphics layer, play it, and choose Record Performance… to compare frame rates. Another Wine gets a copy of this bottle; your game's own setup isn't touched until you use another."
                    : "Try \(owner.title) with another Wine or graphics layer and play \(game.title) with it. Another Wine gets a copy of the whole bottle, with every game in it; nothing changes for them until you use a setup. Quit \(owner.title) before trying one.")
                .fixedSize(horizontal: false, vertical: true)
        }
        .sheet(isPresented: $isChoosing) {
            TrySetupSheet(game: game, owner: owner, sharing: sharing)
        }
    }
}

private struct SetupRow<Actions: View>: View {
    let title: String
    let detail: String
    let result: PerformanceSummary?
    @ViewBuilder var actions: Actions

    init(title: String, detail: String, result: PerformanceSummary?, @ViewBuilder actions: () -> Actions = { EmptyView() }) {
        self.title = title
        self.detail = detail
        self.result = result
        self.actions = actions()
    }

    var body: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                Text(detail).font(.caption).foregroundStyle(.secondary)
                if let result {
                    Text("Best recording: \(Int(result.fpsAverage.rounded())) FPS average, \(Int(result.fps1PercentLow.rounded())) FPS 1% low")
                        .font(.caption)
                } else {
                    Text("Not recorded yet").font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer()
            actions
        }
    }
}

private struct TrialRow: View {
    @Environment(AppModel.self) private var model
    let game: Game
    let owner: Game
    let sharing: [Game]
    let trial: GameTrial
    @State private var isConfirmingUse = false

    var body: some View {
        SetupRow(title: trial.label, detail: method, result: model.bestResult(for: game, trial: trial)) {
            if model.running[game.id] != nil {
                Button("Stop") { model.stop(game) }
            } else {
                if sharing.isEmpty {
                    Menu("Play") {
                        Button("Play") { model.playTrial(game, trial) }
                        Button("Record Performance…") { model.recordTrial(game, trial) }
                    }
                    .fixedSize()
                } else {
                    Button(model.isLauncher(game) ? "Open" : "Play") { model.playTrial(game, trial) }
                        .help("Starts \(game.title) with this setup\(model.isLauncher(game) ? "" : ", through \(owner.title)")")
                }
                Menu {
                    Button("Use This Setup") {
                        if sharing.isEmpty { model.useTrial(game, trial) } else { isConfirmingUse = true }
                    }
                    Button("Discard", role: .destructive) { model.discardTrial(game, trial) }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .help("Use this setup for the game, or discard it")
                .confirmationDialog("Use this setup for \(owner.title) and all its games?", isPresented: $isConfirmingUse) {
                    Button("Use for \(owner.title) and Its Games") { model.useTrial(game, trial) }
                } message: {
                    Text("\(owner.title) and its games share one bottle, so \(SetupsSection.names(sharing.filter { $0.id != owner.id } + (game.id == owner.id ? [] : [game]))) will also use \(trial.label). Its previous bottle is kept until you choose Keep New Bottle or Switch Back in \(owner.title)'s settings.")
                }
            }
        }
    }

    private var method: String {
        switch trial.method {
        case .sameBottle: return "Another graphics layer, in the game's bottle"
        case .clone: return "A copy of the game's bottle"
        case .reinstall: return "The recipe installed again"
        }
    }
}

/// Choosing a Wine build and graphics layer to try.
private struct TrySetupSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let game: Game
    let owner: Game
    let sharing: [Game]
    @State private var wineID: String?
    @State private var graphics: GraphicsBackend = .wined3d
    /// `GameTrial.graphicsBuild`: nil for the latest version (follows updates).
    @State private var graphicsBuild: String?
    /// `GameTrial.wrapper` and `.vulkanDriver`: nil for none (the Wine build's own driver).
    @State private var wrapper: String?
    @State private var vulkanDriver: String?

    private var wrappers: [TrialExtra] { model.engine?.trialExtras(.wrapper) ?? [] }
    private var vulkanDrivers: [TrialExtra] { model.engine?.trialExtras(.vulkan) ?? [] }
    /// A launcher starts its games with its own environment, so its setups can't use these yet.
    private var canUseExtras: Bool { sharing.isEmpty && !(model.engine?.isLauncher(owner) ?? false) }

    private var wines: [TrialWine] { model.engine?.trialWines() ?? [] }
    private var wine: TrialWine? { wines.first { $0.id == wineID } }
    private var builds: [TrialGraphicsBuild] { model.engine?.trialGraphicsBuilds(graphics, wine: wine) ?? [] }
    private var included: TrialIncludedLayer? { model.engine?.trialIncludedLayer(graphics, wine: wine) }

    /// Says whether the chosen Wine ships its own build of the layer, so the choice is visible
    /// even when it isn't there.
    private var includedNote: String? {
        let layer = graphics.displayName
        switch included {
        case .included(let wine)?: return "\(wine) ships its own \(layer): choose it under Included with \(wine) to compare it with the separate builds."
        case .none(let wine)?: return "\(wine) doesn't ship its own \(layer), so only separate builds are listed."
        case .unknown(let wine)?: return "Whether \(wine) ships its own \(layer) shows once it's installed (try it once with a separate build)."
        case nil: return wine == nil ? "Choose a Wine build to see whether it ships its own \(layer)." : nil
        }
    }

    /// Older Direct3D (a wrapper, for any layer) and, with DXVK, the Vulkan driver.
    @ViewBuilder private var extraPickers: some View {
        if !wrappers.isEmpty {
            Picker("Older Direct3D", selection: $wrapper) {
                Text("As the game draws (no wrapper)").tag(String?.none)
                ForEach(wrappers) { extra in
                    Text(extra.problem == nil ? extra.displayName : "\(extra.displayName) (known problem)").tag(Optional(extra.id))
                }
            }
            .help("For games made for DirectDraw or Direct3D 8 or 9: a wrapper draws them with Direct3D 11, which \(graphics == .wined3d ? "a graphics layer such as DXMT" : graphics.displayName) takes to Metal.")
        }
        if graphics == .dxvk, !vulkanDrivers.isEmpty {
            Picker("Vulkan driver", selection: $vulkanDriver) {
                Text("Included with the Wine").tag(String?.none)
                ForEach(vulkanDrivers) { extra in
                    Text(extra.problem == nil ? extra.displayName : "\(extra.displayName) (known problem)").tag(Optional(extra.id))
                }
            }
            .help("DXVK draws with Vulkan, which MoltenVK turns into Metal. Another MoltenVK can fix or break a game; recordings are kept apart.")
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(sharing.isEmpty ? "Try \(game.title) with another setup" : "Try \(owner.title) with another setup").font(.headline)
            if !sharing.isEmpty {
                Text("\(game.title) shares \(owner.title)'s bottle, so this setup is \(owner.title)'s. Trying it doesn't change anything yet; using it would change \(SetupsSection.names(sharing)) as well.")
                    .font(.callout).foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Form {
                Picker("Wine", selection: $wineID) {
                    Text("Choose…").tag(String?.none)
                    ForEach(wines) { wine in
                        Text("\(wine.displayName) (\(wine.family))\(wine.isInstalled ? "" : ", to download")").tag(Optional(wine.id))
                    }
                }
                Picker("Graphics", selection: $graphics) {
                    ForEach([GraphicsBackend.wined3d, .dxvk, .dxmt, .d3dmetal], id: \.self) { backend in
                        Text(backend.displayName).tag(backend)
                    }
                }
                if graphics != .wined3d {
                    Picker("Build", selection: $graphicsBuild) {
                        Section("Separate downloads") {
                            ForEach(builds.filter { $0.build != BundledGraphics.build }) { build in
                                Text(build.problem == nil ? build.displayName : "\(build.displayName) (known problem)").tag(build.build)
                            }
                        }
                        if case .included(let name)? = included {
                            Section("Included with \(name)") {
                                ForEach(builds.filter { $0.build == BundledGraphics.build }) { build in
                                    Text(build.displayName).tag(build.build)
                                }
                            }
                        }
                    }
                    .help("Latest version follows updates; Stay on keeps one version. A Wine build that ships its own \(graphics.displayName), which its publisher may have tuned for it, is listed under Included with.")
                    if let includedNote {
                        Text(includedNote).font(.caption).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                if canUseExtras { extraPickers }
            }
            .formStyle(.grouped)
            .onChange(of: graphics) {
                graphicsBuild = nil
                if graphics != .dxvk { vulkanDriver = nil }
            }
            .onChange(of: wineID) { if !builds.contains(where: { $0.build == graphicsBuild }) { graphicsBuild = nil } }
            if let problem = builds.first(where: { $0.build == graphicsBuild })?.problem {
                Label(problem, systemImage: "exclamationmark.triangle")
                    .font(.caption).foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text("DXMT and D3DMetal need a CrossOver-based Wine, such as Sikarugir's. D3DMetal comes from your own Game Porting Toolkit download. Anything missing is downloaded from its publisher and checked first.")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Try It") {
                    if let wine {
                        model.createTrial(for: game, wine: wine, graphics: graphics, graphicsBuild: graphicsBuild,
                                          wrapper: canUseExtras ? wrapper : nil, vulkanDriver: canUseExtras ? vulkanDriver : nil)
                    }
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(wine == nil)
            }
        }
        .padding(20)
        .frame(width: 480)
    }
}
