import AppKit
import SwiftUI
import UniformTypeIdentifiers
import DistillerCore

struct ComponentsView: View {
    @Environment(AppModel.self) private var model

    /// One file importer serves both imports; SwiftUI only honours one per view.
    private enum ImportKind { case gptk, wine }
    @State private var importKind: ImportKind?
    @State private var isImporting = false
    @State private var pendingWineImport: PendingImport?
    /// Components whose versions are shown.
    @State private var expanded: Set<String> = []
    /// Only components with an installed version, or everything Distiller can install.
    @AppStorage("componentsShowInstalledOnly") private var installedOnly = false

    private func shown(_ kind: ComponentKind) -> [ComponentListing] {
        model.componentListings.filter { $0.kind == kind && (!installedOnly || $0.isInstalled) }
    }

    var body: some View {
        List {
            if let hardware = model.hardware, !hardware.rosetta {
                Section {
                    Label {
                        Text("Rosetta isn't available, so x86_64 Wine builds won't run. Install it in Terminal with: softwareupdate --install-rosetta")
                    } icon: {
                        Image(systemName: "exclamationmark.triangle")
                    }
                }
            }

            if !model.libraryNeeds.isEmpty { LibraryNeedsSection() }

            ComponentUpdateNotices()

            ForEach(ComponentKind.allCases, id: \.self) { kind in
                Section(kind.displayName) {
                    let items = shown(kind)
                    if items.isEmpty {
                        Text(emptyText(for: kind)).foregroundStyle(.secondary)
                    }
                    ForEach(items) { listing in
                        ComponentListingRow(listing: listing, expanded: expanded.contains(listing.id)) {
                            withAnimation(.snappy) {
                                if expanded.contains(listing.id) { expanded.remove(listing.id) } else { expanded.insert(listing.id) }
                            }
                        }
                        if expanded.contains(listing.id) {
                            ForEach(listing.versions) { version in
                                ComponentVersionRow(listing: listing, version: version)
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle("Components")
        .navigationSubtitle(updateStatus)
        .toolbar { toolbarContent }
        .fileImporter(isPresented: $isImporting, allowedContentTypes: [.folder, .diskImage, .archive]) { result in
            guard case .success(let url) = result else { return }
            switch importKind {
            case .gptk: model.importGPTK(from: url)
            case .wine: pendingWineImport = PendingImport(url: url)
            case nil: break
            }
        }
        .sheet(item: $pendingWineImport) { pending in
            ImportWineSheet(source: pending.url)
        }
    }

    /// Check for Updates, the Setup Assistant, and Add Component (kept out of `body`, which is
    /// otherwise slow to type-check).
    @ToolbarContentBuilder private var toolbarContent: some ToolbarContent {
        ToolbarItem(placement: .principal) {
            Picker("Show", selection: $installedOnly) {
                Text("All").tag(false)
                Text("Installed").tag(true)
            }
            .pickerStyle(.segmented)
            .help("Everything Distiller can install, or only what's on this Mac")
        }
        ToolbarItemGroup {
            Button {
                model.checkForComponentUpdates()
            } label: {
                if model.isCheckingForUpdates {
                    ProgressView().controlSize(.small)
                } else {
                    Label("Check for Updates", systemImage: "arrow.clockwise")
                }
            }
            .help("Check for newer Wine builds, graphics layers and winetricks")
            .disabled(model.isCheckingForUpdates || model.busyMessage != nil)
            Button {
                model.isShowingSetup = true
            } label: {
                Label("Setup Assistant", systemImage: "wand.and.stars")
            }
            .help("Check what's installed and install what's missing")
            Menu {
                Section("Download") {
                    ForEach(GraphicsLayerSource.all, id: \.id) { source in
                        let item = SetupItem(graphics: source.provides)
                        Button("Download \(source.displayName)") { if let item { model.install(item) } }
                            .disabled(model.busyMessage != nil)
                    }
                }
                Section("Import") {
                Button("Import D3DMetal from Game Porting Toolkit…") {
                    importKind = .gptk
                    isImporting = true
                }
                Button("Import Wine Build…") {
                    importKind = .wine
                    isImporting = true
                }
                }
            } label: {
                Label("Add Component", systemImage: "square.and.arrow.down")
            }
            .help("Download DXMT or DXVK, or import D3DMetal or a Wine build")
        }
    }

    /// Under the title: what the last check found, and when.
    private var updateStatus: String {
        if model.isCheckingForUpdates { return "Checking for updates…" }
        let count = model.componentUpdates.count
        if count > 0 { return count == 1 ? "1 update available" : "\(count) updates available" }
        let needed = model.libraryNeeds.count
        if needed > 0 { return needed == 1 ? "Your games need 1 component" : "Your games need \(needed) components" }
        guard let date = model.lastComponentCheck else { return "" }
        return "Up to date · checked \(date.formatted(.relative(presentation: .named)))"
    }

    private func emptyText(for kind: ComponentKind) -> String {
        if installedOnly { return "None installed. Choose All to see what Distiller can install." }
        switch kind {
        case .wine: return "No Wine builds are known yet. Import one from the Add Component menu."
        case .graphics: return "Import D3DMetal from Apple's Game Porting Toolkit from the Add Component menu."
        case .winetricks: return "No winetricks source is known yet."
        case .wrapper: return "No Direct3D wrappers are known yet. They take older games' DirectDraw and Direct3D 8 or 9 to Direct3D 11 for the graphics layer."
        case .vulkan: return "No Vulkan drivers are known yet. Wine builds ship their own."
        }
    }
}

/// A component in the catalogue: a source (or something imported), what's installed of it,
/// and what's newer. Its chevron shows every version.
struct ComponentListingRow: View {
    @Environment(AppModel.self) private var model
    let listing: ComponentListing
    let expanded: Bool
    let toggle: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Button(action: toggle) {
                HStack(spacing: 10) {
                    Image(systemName: "chevron.right")
                        .rotationEffect(.degrees(expanded ? 90 : 0))
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 14)
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(listing.name)
                            if listing.origin == .yours { badge("Added by you") }
                        }
                        Text(listing.details).font(.caption).foregroundStyle(.secondary)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            Spacer()
            status
        }
        .contextMenu { menu }
    }

    @ViewBuilder private var status: some View {
        if listing.updatesPaused {
            Label("Updates paused", systemImage: "pause.circle")
                .labelStyle(.titleAndIcon).font(.caption).foregroundStyle(.secondary)
                .help("New versions aren't offered or installed. Right-click to take them again.")
        }
        if let newer = listing.newerVersion, !listing.updatesPaused {
            Text("\(newer.version) available").font(.caption).foregroundStyle(.secondary)
            Button("Update") {
                // Through the update path, which also removes versions nothing needs.
                if let update = model.componentUpdates.first(where: { $0.id == listing.id }) {
                    model.installComponentUpdate(update)
                } else {
                    model.installVersion(listing, newer)
                }
            }
                .controlSize(.small).disabled(model.busyMessage != nil)
        } else if listing.isInstalled {
            Text(listing.installedVersions.map(\.version).joined(separator: ", "))
                .font(.caption).foregroundStyle(.secondary)
        } else if let newest = listing.versions.first(where: { $0.listed != nil && $0.problem == nil }) {
            Button("Install \(newest.version)") { model.installVersion(listing, newest) }
                .controlSize(.small).disabled(model.busyMessage != nil)
        } else {
            Text("No versions listed yet").font(.caption).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private var menu: some View {
        if listing.source != nil {
            Toggle("Take New Versions", isOn: Binding(
                get: { !listing.updatesPaused },
                set: { model.setUpdatesPaused(listing, !$0) }
            ))
        }
        if let homepage = listing.source.flatMap({ URL(string: $0.homepage) }) {
            Button("Open Publisher's Page") { NSWorkspace.shared.open(homepage) }
        }
    }

    private func badge(_ text: String) -> some View {
        Text(text).font(.caption2).padding(.horizontal, 5).padding(.vertical, 1)
            .background(.quaternary, in: Capsule())
    }
}

/// One version of a component: installed or listed, active, kept, kept for games, or with a
/// known problem; Install, or (installed) Make Active, Keep and Move to Trash.
struct ComponentVersionRow: View {
    @Environment(AppModel.self) private var model
    let listing: ComponentListing
    let version: ComponentListing.Version

    var body: some View {
        HStack(spacing: 8) {
            Text(version.version).monospacedDigit()
            if let published = version.published {
                Text(published).font(.caption).foregroundStyle(.tertiary)
            }
            if let problem = version.problem {
                Image(systemName: "exclamationmark.triangle").foregroundStyle(.orange)
                    .help("Not chosen automatically: \(problem)")
            }
            Spacer()
            markers
            if !version.isInstalled, version.listed != nil {
                Button("Install") { model.installVersion(listing, version) }
                    .controlSize(.small).disabled(model.busyMessage != nil)
                    .help(version.problem.map { "Known problem: \($0)" } ?? "Download it from \(listing.source?.publisher ?? "its publisher") and check it against its published checksum.")
            }
        }
        .padding(.leading, 34)
        .contextMenu { menu }
    }

    @ViewBuilder private var markers: some View {
        if version.isActive && listing.installedVersions.count > 1 {
            Label("Active", systemImage: "checkmark.circle.fill").labelStyle(.iconOnly).foregroundStyle(.tint)
                .help("Active: new games use this version, and games that follow updates move to it.")
        }
        if version.isKept {
            Label("Kept", systemImage: "pin.fill").labelStyle(.iconOnly).foregroundStyle(.secondary)
                .help("Kept: stays installed even when no game needs it.")
        }
        if version.isSkipped {
            Text("Skipped").font(.caption).foregroundStyle(.secondary)
                .help("You skipped this version: it isn't installed as an update. Right-click to stop skipping it.")
        }
        if !version.games.isEmpty {
            Text("Kept for \(version.games.joined(separator: ", "))").font(.caption).foregroundStyle(.secondary)
                .help("These games stay on this version (Bottle ▸ Versions in the workshop), so it isn't removed.")
        } else if version.isUnused {
            Text("Not needed").font(.caption).foregroundStyle(.secondary)
                .help("No game needs this version. It's removed after the next update unless you keep it (right-click ▸ Keep).")
        } else if version.isInstalled && !version.isActive {
            Text("Installed").font(.caption).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private var menu: some View {
        if let installed = version.installed {
            if !version.isActive {
                Button("Make Active") { model.makeActive(installed) }
            }
            Toggle("Keep Even When No Game Needs It", isOn: Binding(
                get: { version.isKept },
                set: { model.setKept(installed, $0) }
            ))
            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([installed.directory]) }
            Divider()
            if listing.source != nil {
                Button("Skip This Version…") { model.skipVersion(listing, version) }
                    .help("Remove it and never install it as an update; newer versions still install.")
            }
            Button("Move to Trash", role: .destructive) { model.removeComponent(installed) }
        } else if version.listed != nil {
            Button("Install") { model.installVersion(listing, version) }
            if version.isSkipped {
                Button("Stop Skipping") { model.unskipVersion(listing, version) }
            } else {
                Button("Skip This Version") { model.skipVersion(listing, version) }
            }
        }
    }
}

/// Shown above the component list only when there's something to act on: several updates at
/// once, a source that couldn't be checked, the result of an update, or old versions to remove.
struct ComponentUpdateNotices: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if hasNotices {
            Section {
                if model.componentUpdates.count > 1 {
                    HStack {
                        Text("\(model.componentUpdates.count) updates available")
                        Spacer()
                        Button("Update All") { model.installComponentUpdates(model.componentUpdates) }
                            .disabled(model.busyMessage != nil)
                    }
                }
                ForEach(model.componentCheckFailures.sorted(by: { $0.key < $1.key }), id: \.key) { name, reason in
                    Label("Couldn't check \(name) for updates", systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.orange)
                        .help(reason)
                }
                if let message = model.componentUpdateMessage, message != "Everything is up to date." {
                    Text(message).foregroundStyle(.secondary)
                }
                if !model.unusedComponents.isEmpty {
                    HStack {
                        Text(model.unusedComponents.count == 1 ? "1 old version no game needs" : "\(model.unusedComponents.count) old versions no game needs")
                            .foregroundStyle(.secondary)
                            .help(model.unusedComponents.map(\.manifest.displayName).joined(separator: ", "))
                        Spacer()
                        Button("Remove") { model.removeUnusedComponents() }
                            .disabled(model.busyMessage != nil)
                    }
                }
            }
        }
    }

    private var hasNotices: Bool {
        model.componentUpdates.count > 1 || !model.componentCheckFailures.isEmpty || !model.unusedComponents.isEmpty
            || (model.componentUpdateMessage.map { $0 != "Everything is up to date." } ?? false)
    }
}

/// Settings ▸ Updates ▸ Distiller: this copy's version, and a newer release from the repository
/// it was built from.
struct AppUpdateSettingsSection: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Section {
            LabeledContent("Version", value: DistillerVersion.current)
            if let release = model.appUpdate {
                LabeledContent("Distiller \(release.version) is available") {
                    HStack {
                        Link("Release Notes", destination: release.page)
                        Button("Install and Relaunch") { model.installAppUpdate(release) }
                            .disabled(model.isInstallingAppUpdate)
                    }
                }
            }
            if let status = model.appUpdateStatus {
                HStack {
                    if model.isInstallingAppUpdate { ProgressView().controlSize(.small) }
                    Text(status).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
        } header: {
            Text("Distiller")
        } footer: {
            Group {
                if let repository = model.appUpdateRepository {
                    Text("Updates come from the releases of github.com/\(repository). Before installing one, Distiller checks the download against the release's checksums, and that it's signed by the same developer as this copy and notarized by Apple. The copy it replaces goes to the Trash.")
                } else {
                    Text("This build doesn't say where its updates come from (it wasn't built from a GitHub repository), so it can't check for them.")
                }
            }
            .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// Settings ▸ Updates: how Distiller keeps Wine builds, graphics layers and winetricks up to date.
struct ComponentUpdateSettingsSection: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Section {
            Picker("Component updates", selection: Binding(get: { model.componentUpdateMode }, set: { model.setComponentUpdateMode($0) })) {
                ForEach(ComponentUpdateMode.allCases, id: \.self) { mode in
                    Text(mode.displayName).tag(mode)
                }
            }
            .pickerStyle(.radioGroup)
            Picker("Keep restore points", selection: Binding(get: { model.restorePointDays }, set: { model.setRestorePointDays($0) })) {
                ForEach(RestorePointRetention.choices, id: \.self) { days in
                    Text(RestorePointRetention.describe(days)).tag(days)
                }
            }
            .help("Before a game moves to a newer Wine, Distiller saves a copy of its bottle so the move can be undone.")
            LabeledContent("Last checked") {
                HStack {
                    Text(model.lastComponentCheck.map { $0.formatted(.relative(presentation: .named)) } ?? "Not yet")
                        .foregroundStyle(.secondary)
                    Button("Check Now") { model.checkForComponentUpdates() }
                        .disabled(model.isCheckingForUpdates || model.busyMessage != nil)
                }
            }
        } header: {
            Text("Wine builds, graphics layers and winetricks")
        } footer: {
            Text("Distiller checks for these and for itself when it starts and once a day (a new Distiller always waits for you to install it, since that restarts the app). An update installs next to the version it replaces and becomes the active one: new games use it, and games move to it the next time they start. Before a game moves to a newer Wine, Distiller saves a copy of its bottle (a restore point) and asks after its first session whether it works; It Works removes the copy, Roll Back puts it back. A copy takes almost no space at first and grows only as the game's bottle changes. Versions no game needs are then removed. D3DMetal and Wine builds you imported aren't checked, since they come from your own downloads.")
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

struct ImportWineSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let source: URL

    @State private var id = "winehq"
    @State private var family = "winehq"
    @State private var version = ""
    @State private var arch: CPUArch = .x86_64

    var body: some View {
        Form {
            Section {
                LabeledContent("Source", value: source.lastPathComponent)
                TextField("Identifier", text: $id)
                Picker("Family", selection: $family) {
                    Text("WineHQ").tag("winehq")
                    Text("CrossOver source").tag("crossover")
                    Text("Game Porting Toolkit").tag("gptk")
                }
                TextField("Version", text: $version, prompt: Text("11.0"))
                Picker("Architecture", selection: $arch) {
                    ForEach(CPUArch.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
            } header: {
                Text("Import Wine build")
            } footer: {
                Text("Recipes ask for a family and a minimum version, so match the build you downloaded.")
            }
        }
        .formStyle(.grouped)
        .frame(width: 440)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel") { dismiss() }
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("Import") {
                    let manifest = ComponentManifest(
                        id: id, kind: .wine, version: version,
                        displayName: "Wine \(version) (\(family))", arch: arch, family: family
                    )
                    model.importComponent(from: source, manifest: manifest)
                    dismiss()
                }
                .disabled(id.isEmpty || version.isEmpty)
            }
        }
    }
}

/// A chosen file waiting for the import sheet.
struct PendingImport: Identifiable {
    let url: URL
    var id: String { url.absoluteString }
}

/// What the library's games need that isn't installed, with a way to get it: shown in
/// Components and the setup assistant.
struct LibraryNeedsSection: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Section {
            ForEach(model.libraryNeeds) { need in
                VStack(alignment: .leading, spacing: 2) {
                    if let (source, version) = need.need.download {
                        Text("\(source.name) \(version.version)").font(.headline)
                        Text("For \(need.gameNames) (\(need.need.title))").font(.caption).foregroundStyle(.secondary)
                    } else {
                        Text(need.need.title).font(.headline)
                        if case .unavailable(let reason) = need.need.state {
                            Text("\(need.gameNames): \(reason)").font(.caption).foregroundStyle(.orange)
                        } else if case .describe(let missing) = need.need.state {
                            Text("\(need.gameNames): no source provides the \(missing.tag) family. Install a recipe that names it to describe where it comes from.")
                                .font(.caption).foregroundStyle(.orange)
                        }
                    }
                }
            }
            if model.libraryNeeds.contains(where: { $0.need.download != nil }) {
                Button("Get What Your Games Need") { model.getLibraryNeeds() }
                    .disabled(model.busyMessage != nil)
            }
        } header: {
            Text("Your games need")
        } footer: {
            Text("Downloaded from each component's publisher and checked against its published checksum.")
        }
    }
}
