import SwiftUI
import DistillerCore

/// Workshop ▸ Bottle ▸ Setups: the game's own setup and the others being tried (another Wine,
/// another graphics layer), each playable and recordable, with its best recording, to choose
/// the one that runs best.
struct SetupsSection: View {
    @Environment(AppModel.self) private var model
    let game: Game
    @State private var isChoosing = false

    private var current: (wine: String, graphics: GraphicsBackend)? {
        guard let engine = model.engine, let stack = try? engine.selectStack(for: game) else { return nil }
        let wine = stack.wine.manifest.composedFrom?.first ?? stack.wine.id
        return (wine, engine.resolve(game.recipe, overrides: game.overrides).graphics)
    }

    var body: some View {
        Section {
            if let current {
                SetupRow(title: "\(current.wine.replacingOccurrences(of: "@", with: " ")) + \(current.graphics.displayName)",
                         detail: "The game's setup",
                         result: model.bestResult(for: game, wine: current.wine, graphics: current.graphics))
            }
            ForEach(game.trials ?? []) { trial in
                TrialRow(game: game, trial: trial)
            }
            Button("Try Another Setup…") { isChoosing = true }
                .disabled(model.running[game.id] != nil || model.busyMessage != nil || game.rebuild != nil)
        } header: {
            Text("Setups")
        } footer: {
            Text(game.rebuild != nil
                 ? "Keep the new bottle or switch back (above) before trying more setups."
                 : "Try the game with another Wine or graphics layer, play it, and choose Record Performance… to compare frame rates. Another Wine gets a copy of this bottle; your game's own setup isn't touched until you use another.")
                .fixedSize(horizontal: false, vertical: true)
        }
        .sheet(isPresented: $isChoosing) {
            TrySetupSheet(game: game)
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
    let trial: GameTrial

    var body: some View {
        SetupRow(title: trial.label, detail: method, result: model.bestResult(for: game, wine: trial.wine, graphics: trial.graphics)) {
            if model.running[game.id] != nil {
                Button("Stop") { model.stop(game) }
            } else {
                Menu("Play") {
                    Button("Play") { model.playTrial(game, trial) }
                    Button("Record Performance…") { model.recordTrial(game, trial) }
                }
                .fixedSize()
                Menu {
                    Button("Use This Setup") { model.useTrial(game, trial) }
                    Button("Discard", role: .destructive) { model.discardTrial(game, trial) }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .help("Use this setup for the game, or discard it")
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
    @State private var wineID: String?
    @State private var graphics: GraphicsBackend = .wined3d

    private var wines: [TrialWine] { model.engine?.trialWines() ?? [] }
    private var wine: TrialWine? { wines.first { $0.id == wineID } }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Try \(game.title) with another setup").font(.headline)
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
            }
            .formStyle(.grouped)
            Text("DXMT and D3DMetal need a CrossOver-based Wine, such as Sikarugir's. D3DMetal comes from your own Game Porting Toolkit download. Anything missing is downloaded from its publisher and checked first.")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Try It") {
                    if let wine { model.createTrial(for: game, wine: wine, graphics: graphics) }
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
