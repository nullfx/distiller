import AppKit
import SwiftUI
import DistillerCore

/// For a launcher's game: the launchers it runs through after its own, such as the launcher a
/// game comes with that Steam starts (a launch stage). Shared with the recipe, they let
/// Distiller tell the game from its launcher, and skip that launcher when it can be.
struct LaunchStagesSection: View {
    @Environment(AppModel.self) private var model
    let game: Game
    @State private var adding = false

    var body: some View {
        let link = game.launchedBy
        let chain = model.engine?.launchStages(of: game).stages ?? []
        Section {
            LabeledContent("1", value: "\(link?.kind.displayName ?? "Its launcher") (its bottle)")
            ForEach(Array(chain.enumerated()), id: \.offset) { index, item in
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(index + 2). \(item.stage.launcher.title)")
                        Text(item.stage.program ?? "")
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    if item.stage.skipArgs != nil {
                        Toggle("Skip it", isOn: Binding(
                            get: { item.use.with?.skip == true },
                            set: { skip in update(chain, changing: index) { $0.skip = skip } }
                        ))
                        .help("Start \(game.title) without \(item.stage.launcher.title): \((item.stage.skipArgs ?? []).joined(separator: " "))")
                    }
                    Button(role: .destructive) { remove(chain, at: index) } label: { Image(systemName: "minus.circle") }
                        .buttonStyle(.borderless)
                        .help("\(game.title) doesn't run through \(item.stage.launcher.title)")
                }
            }
            Button("Add the Game's Own Launcher…") { adding = true }
        } header: {
            Text("Runs through")
        } footer: {
            Text("Some games start through a launcher of their own, which \(link?.kind.displayName ?? "the launcher") starts first (Baldur's Gate 3's Larian Launcher, for example). Name it here, with the arguments that skip it if the game has them. It's shared with the recipe as a launch stage, so Distiller and other players know which program is the game.")
                .fixedSize(horizontal: false, vertical: true)
        }
        .sheet(isPresented: $adding) {
            AddLaunchStageSheet(game: game) { stage, skip in
                var items = chain.map { (stage: $0.stage, skip: $0.use.with?.skip == true) }
                items.append((stage, skip))
                model.setLaunchStages(items, for: game)
            }
        }
    }

    private func update(_ chain: [(use: StageUse, stage: Stage)], changing index: Int, _ change: (inout (stage: Stage, skip: Bool)) -> Void) {
        var items = chain.map { (stage: $0.stage, skip: $0.use.with?.skip == true) }
        change(&items[index])
        model.setLaunchStages(items, for: game)
    }

    private func remove(_ chain: [(use: StageUse, stage: Stage)], at index: Int) {
        var items = chain.map { (stage: $0.stage, skip: $0.use.with?.skip == true) }
        items.remove(at: index)
        model.setLaunchStages(items, for: game)
    }
}

/// Names a launcher the game comes with: its program in the game's folder, the arguments it
/// adds, and the ones that skip it.
private struct AddLaunchStageSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let game: Game
    let add: (Stage, Bool) -> Void

    @State private var title = ""
    @State private var program = ""
    @State private var argsText = ""
    @State private var skipArgsText = ""
    @State private var skip = false
    @State private var problem: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Add \(game.title)'s Own Launcher").font(.headline)
            Form {
                TextField("Name", text: $title, prompt: Text("Larian Launcher"))
                HStack {
                    TextField("Program", text: $program, prompt: Text("Launcher/LariLauncher.exe"))
                    Button("Choose…") { choose() }
                }
                TextField("Arguments it adds", text: $argsText, prompt: Text("Optional"))
                TextField("Arguments that skip it", text: $skipArgsText, prompt: Text("--skip-launcher (optional)"))
                Toggle("Skip it when \(game.title) starts", isOn: $skip)
                    .disabled(skipArgsText.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            .formStyle(.grouped)
            if let problem {
                Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Add") { save() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(title.trimmingCharacters(in: .whitespaces).isEmpty || program.isEmpty)
            }
        }
        .padding(20)
        .frame(width: 520)
    }

    /// Picks the launcher's program inside the game's folder, as a path relative to it.
    private func choose() {
        guard let folder = model.engine?.installFolderURL(of: game) else {
            problem = "Distiller can't find \(game.title)'s folder."
            return
        }
        let panel = NSOpenPanel()
        panel.directoryURL = folder
        panel.allowedContentTypes = [.exe]
        panel.message = "Choose the launcher \(game.title) comes with, in its folder."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let base = folder.standardizedFileURL.path + "/"
        guard url.standardizedFileURL.path.hasPrefix(base) else {
            problem = "Choose a program inside \(game.title)'s folder."
            return
        }
        program = String(url.standardizedFileURL.path.dropFirst(base.count))
        if title.isEmpty { title = url.deletingPathExtension().lastPathComponent }
        problem = nil
    }

    private func save() {
        let skipArgs = RecipeSettings.splitArguments(skipArgsText)
        let args = RecipeSettings.splitArguments(argsText)
        let slug = RecipeDraft.makeSlug(title)
        do {
            let stage = try Stage(kind: .launch, launcher: Stage.Launcher(title: title.trimmingCharacters(in: .whitespaces), slug: RecipePolicy.isValidSlug(slug) ? slug : "game-launcher"),
                                  program: program, args: args.isEmpty ? nil : args, skipArgs: skipArgs.isEmpty ? nil : skipArgs).identified()
            try StagedRecipe.validate(stage)
            add(stage, skip && !skipArgs.isEmpty)
            dismiss()
        } catch {
            problem = error.localizedDescription
        }
    }
}
