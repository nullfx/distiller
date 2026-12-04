import AppKit
import Foundation
import Observation
import DistillerCommunity
import DistillerCore

/// A recipe names a Wine build Distiller doesn't have and has no source for (or has a source
/// the player added but hasn't installed): the player describes where it comes from, Distiller
/// downloads, checks and installs it, and the player can submit the source so others get it.
@MainActor
@Observable
final class MissingSourceSession: Identifiable {
    let id = UUID()
    let recipeTitle: String
    let missing: MissingComponent
    private let engine: DistillerEngine
    private let submitter: RecipeSubmitter?
    private let finish: (Bool) -> Void

    // The source, as the player describes it.
    var name = ""
    var publisher = ""
    var homepage = ""
    var license = "LGPL-2.1-or-later"
    var repository = ""
    var assetPattern = ""
    var librariesFrom: String?
    var summary = ""

    private(set) var files: [ReleaseFile] = []
    var selectedFileID: ReleaseFile.ID?
    private(set) var isFinding = false
    private(set) var isWorking = false
    private(set) var progress: String?
    private(set) var error: String?
    private(set) var result: SourceInstallResult?
    private(set) var pullRequest: URL?
    /// Wine builds whose libraries can complete this one.
    let libraryDonors: [String]

    init(recipeTitle: String, missing: MissingComponent, engine: DistillerEngine, submitter: RecipeSubmitter?,
         finish: @escaping (Bool) -> Void) {
        self.recipeTitle = recipeTitle
        self.missing = missing
        self.engine = engine
        self.submitter = submitter
        self.finish = finish
        let donors = engine.components.installed()
            .filter { $0.manifest.kind == .wine && $0.manifest.composedFrom == nil && $0.manifest.id != missing.tag }
            .map(\.manifest.id)
        libraryDonors = Array(Set(donors + engine.componentSources.all.filter { $0.kind == .wine && !$0.versions.isEmpty }.map(\.tag))).sorted()
        if let known = missing.source {
            name = known.name
            publisher = known.publisher
            homepage = known.homepage
            license = known.license
            repository = known.watch.githubRelease?.repository ?? ""
            assetPattern = known.watch.githubRelease?.asset ?? ""
            librariesFrom = known.librariesFrom
            summary = known.summary ?? ""
        }
    }

    var canSubmit: Bool { submitter != nil }
    var selectedFile: ReleaseFile? { files.first { $0.id == selectedFileID } }

    /// The source described so far.
    var source: ComponentSource {
        let trimmedRepository = repository.trimmingCharacters(in: .whitespaces)
        return ComponentSource(
            tag: missing.tag, kind: missing.kind,
            name: name.trimmingCharacters(in: .whitespaces),
            summary: summary.trimmingCharacters(in: .whitespaces).isEmpty ? nil : summary.trimmingCharacters(in: .whitespaces),
            publisher: publisher.trimmingCharacters(in: .whitespaces).isEmpty
                ? String(trimmedRepository.split(separator: "/").first ?? "") : publisher.trimmingCharacters(in: .whitespaces),
            homepage: homepage.trimmingCharacters(in: .whitespaces).isEmpty
                ? "https://github.com/\(trimmedRepository)" : homepage.trimmingCharacters(in: .whitespaces),
            license: license.trimmingCharacters(in: .whitespaces),
            watch: .init(githubRelease: .init(repository: trimmedRepository, asset: assetPattern)),
            provides: .init(family: missing.tag, arch: .x86_64),
            librariesFrom: librariesFrom,
            containsD3DMetal: result?.containsD3DMetal == true ? true : nil
        )
    }

    var problems: [String] { source.problems }

    /// Files in the source's releases that its pattern matches.
    var matchingFiles: [ReleaseFile] {
        files.filter { source.version(of: $0.name) != nil }
    }

    func findFiles() {
        isFinding = true
        error = nil
        let repository = source.watch.githubRelease?.repository ?? ""
        Task {
            defer { isFinding = false }
            do {
                files = try await EnvironmentSetup(engine: engine).releaseFiles(repository: repository)
                if files.isEmpty { error = "github.com/\(repository) has no releases with files." }
                if !assetPattern.isEmpty, let newest = newestMatching() { selectedFileID = newest.id }
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    /// Choosing a file sets the pattern from its name (its version as the changing part).
    func choose(_ file: ReleaseFile) {
        selectedFileID = file.id
        if source.version(of: file.name) == nil { assetPattern = ComponentSource.pattern(forFileName: file.name) }
    }

    func newestMatching() -> ReleaseFile? {
        matchingFiles.max { VersionNumber(source.version(of: $0.name) ?? "") < VersionNumber(source.version(of: $1.name) ?? "") }
    }

    func install() {
        let source = self.source
        let file = selectedFile
        isWorking = true
        error = nil
        Task {
            defer { isWorking = false; progress = nil }
            do {
                let setup = EnvironmentSetup(engine: engine)
                let result = try await setup.install(source, file: file) { message in
                    Task { @MainActor in self.progress = message }
                }
                self.result = result
                try engine.saveSource(self.source)
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    func submit() {
        guard let submitter, let result else { return }
        let notes = SourceCheckNotes(
            file: result.version.fileName, sha256: result.version.sha256, librariesFrom: result.librariesFrom,
            librariesAdded: result.librariesAdded, containsD3DMetal: result.containsD3DMetal,
            exportsMacDriverFunctions: result.exportsMacDriverFunctions, recipe: recipeTitle
        )
        let source = self.source
        isWorking = true
        error = nil
        Task {
            defer { isWorking = false; progress = nil }
            do {
                pullRequest = try await submitter.submitSource(source, notes: notes) { message in
                    Task { @MainActor in self.progress = message }
                }
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    private var finished = false

    func done(_ installed: Bool) {
        guard !finished else { return }
        finished = true
        finish(installed)
    }
}

extension AppModel {
    /// Before installing a recipe: for each Wine build it names that Distiller doesn't have,
    /// asks the player to describe (or install) its source. False if they cancelled.
    func resolveMissingComponents(for recipe: Recipe, engine target: DistillerEngine? = nil) async -> Bool {
        guard let engine = target ?? self.engine else { return false }
        for missing in engine.missingComponents(for: recipe) {
            let submitter = tokenStore.load().map { RecipeSubmitter(repository: repository, token: $0) }
            let installed = await withCheckedContinuation { continuation in
                missingSource = MissingSourceSession(recipeTitle: recipe.game.title, missing: missing, engine: engine,
                                                     submitter: submitter) { installed in
                    continuation.resume(returning: installed)
                }
            }
            missingSource = nil
            reload()
            guard installed else { return false }
        }
        return true
    }

    /// Before installing a recipe, after any source is described: downloads and installs what it
    /// needs that isn't on this Mac (Wine build, graphics layer, winetricks), from the versions
    /// their sources list, checked against their SHA-256. A source labelled as including D3DMetal
    /// is downloaded only after the player agrees. Throws with the reasons when something can't
    /// be had; false if the player declined.
    func prepareComponents(for recipe: Recipe, engine target: DistillerEngine? = nil) async throws -> Bool {
        guard let engine = target ?? self.engine else { return false }
        let plan = engine.componentPlan(for: recipe)
        guard plan.problems.isEmpty else {
            throw DistillerError.setupFailed("\(recipe.game.title) can't be installed yet. " + plan.problems.joined(separator: " "))
        }
        guard !plan.downloads.isEmpty else { return true }
        let labelled = plan.includesD3DMetal
        if !labelled.isEmpty {
            let alert = NSAlert()
            alert.messageText = "\(labelled.map(\.name).joined(separator: " and ")) includes Apple's D3DMetal"
            alert.informativeText = "\(recipe.game.title) uses it. Its publisher answers for distributing D3DMetal under Apple's terms; Distiller doesn't host or provide it. Download it from the publisher?"
            alert.addButton(withTitle: "Download")
            alert.addButton(withTitle: "Cancel")
            guard alert.runModal() == .alertFirstButtonReturn else { return false }
        }
        let names = plan.downloads.compactMap { $0.download.map { "\($0.source.name) \($0.version.version)" } }
        busyMessage = "Getting what \(recipe.game.title) needs: \(names.joined(separator: ", "))…"
        try await EnvironmentSetup(engine: engine).installDownloads(of: plan) { message in
            Task { @MainActor in self.busyMessage = message }
        }
        reload()
        return true
    }

    /// The download that would put `game` back in order, if one would.
    func downloadNeed(for game: Game) -> LibraryNeed? {
        let owner = game.launchedBy.flatMap { link in games.first { $0.id == link.launcherID } } ?? game
        return libraryNeeds.first { need in need.need.download != nil && need.games.contains { $0.id == owner.id } }
    }

    /// Downloads and installs what the library's games need (all of it, or `only`), asking
    /// first for sources labelled as including D3DMetal.
    func getLibraryNeeds(_ only: [LibraryNeed]? = nil) {
        guard let engine else { return }
        let needs = (only ?? libraryNeeds).filter { $0.need.download != nil }
        guard !needs.isEmpty else { return }
        let labelled = needs.compactMap { $0.need.download?.source }.filter { $0.containsD3DMetal == true }
        if !labelled.isEmpty {
            let alert = NSAlert()
            alert.messageText = "\(labelled.map(\.name).joined(separator: " and ")) includes Apple's D3DMetal"
            alert.informativeText = "Its publisher answers for distributing D3DMetal under Apple's terms; Distiller doesn't host or provide it. Download it from the publisher?"
            alert.addButton(withTitle: "Download")
            alert.addButton(withTitle: "Cancel")
            guard alert.runModal() == .alertFirstButtonReturn else { return }
        }
        let names = needs.compactMap { $0.need.download.map { "\($0.source.name) \($0.version.version)" } }
        perform("Getting \(names.joined(separator: ", "))…") {
            defer { self.checkEnvironment() }
            try await EnvironmentSetup(engine: engine).installLibraryNeeds(needs) { message in
                Task { @MainActor in self.busyMessage = message }
            }
        }
    }
}
