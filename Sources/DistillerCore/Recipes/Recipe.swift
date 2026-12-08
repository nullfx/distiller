import Foundation

public enum GraphicsBackend: String, Codable, CaseIterable, Sendable {
    case d3dmetal, dxmt, dxvk, wined3d

    public var displayName: String {
        switch self {
        case .d3dmetal: return "D3DMetal"
        case .dxmt: return "DXMT"
        case .dxvk: return "DXVK + MoltenVK"
        case .wined3d: return "WineD3D"
        }
    }
}

public enum SyncMode: String, Codable, CaseIterable, Sendable {
    case msync, esync, none
}

public enum CPUArch: String, Codable, CaseIterable, Sendable {
    case x86_64, arm64, universal
}

/// A shareable, declarative description of how to install and run one game.
/// The JSON Schema in the distiller-recipes repository is the reference for this format.
public struct Recipe: Codable, Equatable, Sendable {
    /// The newest recipe schema this version of Distiller reads: 6, which has a Direct3D wrapper
    /// and a Vulkan driver (`stack.wrapper`, `stack.vulkan_driver`).
    public static let supportedSchema = 6
    /// The schema of every recipe shared with the community: 4, which has configuration IDs
    /// (`ConfigurationID`), `target` and `stack.graphics_version`; 5 for a staged recipe
    /// (`sharedSchemaVersion`), so Distiller 1.2 still reads every other one.
    public static let sharedSchema = 4
    /// The schema new recipes start at: 1, unless they use something newer (`requiredSchema`),
    /// so older versions of Distiller can still read them.
    public static let baseSchema = 1

    public var schema: Int
    public var id: String
    public var name: String?
    /// "<game-slug>/<recipe-id>" of the recipe this one was forked from.
    public var forkedFrom: String?
    public var authors: [String]?
    public var notes: String?
    /// The Macs this configuration is built for (schema 4); nil for any Mac.
    public var target: RecipeTarget?
    public var game: GameInfo
    /// The launcher stages a game a launcher installs runs through (schema 5), outermost first:
    /// the first is the bottle stage whose bottle it shares. Such a recipe, as shared, has no
    /// stack, prefix or install of its own (`stack` is `StackSpec.inherited` until
    /// `StagedRecipe.resolved` fills them in from the bottle stage, as the library keeps it).
    public var stages: [StageUse]?
    public var stack: StackSpec
    public var prefix: PrefixSpec?
    public var install: [InstallStep]?
    public var env: [String: String]?
    public var launch: LaunchSpec?
    public var overlays: [Overlay]?

    enum CodingKeys: String, CodingKey {
        case schema, id, name, authors, notes, target, game, stages, stack, prefix, install, env, launch, overlays
        case forkedFrom = "forked_from"
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        schema = try container.decode(Int.self, forKey: .schema)
        id = try container.decode(String.self, forKey: .id)
        name = try container.decodeIfPresent(String.self, forKey: .name)
        forkedFrom = try container.decodeIfPresent(String.self, forKey: .forkedFrom)
        authors = try container.decodeIfPresent([String].self, forKey: .authors)
        notes = try container.decodeIfPresent(String.self, forKey: .notes)
        target = try container.decodeIfPresent(RecipeTarget.self, forKey: .target)
        game = try container.decode(GameInfo.self, forKey: .game)
        stages = try container.decodeIfPresent([StageUse].self, forKey: .stages)
        // A staged recipe's stack is its bottle stage's.
        if stages != nil, !container.contains(.stack) {
            stack = .inherited
        } else {
            stack = try container.decode(StackSpec.self, forKey: .stack)
        }
        prefix = try container.decodeIfPresent(PrefixSpec.self, forKey: .prefix)
        install = try container.decodeIfPresent([InstallStep].self, forKey: .install)
        env = try container.decodeIfPresent([String: String].self, forKey: .env)
        launch = try container.decodeIfPresent(LaunchSpec.self, forKey: .launch)
        overlays = try container.decodeIfPresent([Overlay].self, forKey: .overlays)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(schema, forKey: .schema)
        try container.encode(id, forKey: .id)
        try container.encodeIfPresent(name, forKey: .name)
        try container.encodeIfPresent(forkedFrom, forKey: .forkedFrom)
        try container.encodeIfPresent(authors, forKey: .authors)
        try container.encodeIfPresent(notes, forKey: .notes)
        try container.encodeIfPresent(target, forKey: .target)
        try container.encode(game, forKey: .game)
        try container.encodeIfPresent(stages, forKey: .stages)
        if stack != .inherited { try container.encode(stack, forKey: .stack) }
        try container.encodeIfPresent(prefix, forKey: .prefix)
        try container.encodeIfPresent(install, forKey: .install)
        try container.encodeIfPresent(env, forKey: .env)
        try container.encodeIfPresent(launch, forKey: .launch)
        try container.encodeIfPresent(overlays, forKey: .overlays)
    }

    /// The schema it's shared with: 5 if it has stages, else `sharedSchema`.
    /// 6 if it uses a wrapper or Vulkan driver, so versions of Distiller that can't apply them
    /// refuse it rather than run the game without them.
    public var sharedSchemaVersion: Int { isStaged ? 5 : stack.hasExtras ? 6 : Recipe.sharedSchema }

    /// Whether the recipe runs through launcher stages (schema 5).
    public var isStaged: Bool { !(stages ?? []).isEmpty }

    public init(
        schema: Int = Recipe.baseSchema,
        id: String,
        name: String? = nil,
        forkedFrom: String? = nil,
        authors: [String]? = nil,
        notes: String? = nil,
        target: RecipeTarget? = nil,
        game: GameInfo,
        stages: [StageUse]? = nil,
        stack: StackSpec,
        prefix: PrefixSpec? = nil,
        install: [InstallStep]? = nil,
        env: [String: String]? = nil,
        launch: LaunchSpec? = nil,
        overlays: [Overlay]? = nil
    ) {
        self.schema = schema
        self.id = id
        self.name = name
        self.forkedFrom = forkedFrom
        self.authors = authors
        self.notes = notes
        self.target = target
        self.game = game
        self.stages = stages
        self.stack = stack
        self.prefix = prefix
        self.install = install
        self.env = env
        self.launch = launch
        self.overlays = overlays
    }
}

public struct GameInfo: Codable, Equatable, Sendable {
    public var title: String
    public var slug: String
    public var publisher: String?
    public var website: String?
    /// The publisher's official, publicly downloadable installer. Needed to share a recipe:
    /// community recipes install from it, and Distiller proves that works first (`CommunityCheck`).
    public var installer: PublicInstaller?

    public init(title: String, slug: String, publisher: String? = nil, website: String? = nil, installer: PublicInstaller? = nil) {
        self.title = title
        self.slug = slug
        self.publisher = publisher
        self.website = website
        self.installer = installer
    }
}

/// Where anyone can download a game's installer from its publisher. Only the official URL
/// belongs here, never a mirror or re-hosted copy. It has a direct link (`url`), the
/// publisher's download page (`page`), or both; one with only a page (schema 2) is downloaded
/// by the player from that page, because the publisher has no link that works on its own.
public struct PublicInstaller: Codable, Equatable, Sendable {
    /// HTTPS URL of the installer (.exe or .msi) on the publisher's own servers.
    public var url: String?
    /// The publisher's download page (HTTPS), where a player can always get the installer.
    /// Distiller records it when the installer is downloaded from the page.
    public var page: String?
    /// The installer changes with every update (a game launcher's, for example), so it's
    /// verified by its publisher's signature rather than a fixed checksum. Schema 2.
    public var updates: Bool?
    /// Arguments for the installer, such as a silent-install switch.
    public var args: [String]?

    public init(url: String?, page: String? = nil, updates: Bool? = nil, args: [String]? = nil) {
        self.url = url
        self.page = page
        self.updates = updates
        self.args = args
    }
}

public struct RunnerRequirement: Codable, Equatable, Hashable, Sendable {
    /// The Wine family, such as "winehq", "crossover" or "sikarugir" (a published source provides
    /// it), or "any".
    public var family: String
    public var minVersion: String?
    public var arch: CPUArch?
    /// Pins a Wine source of the family (its tag, such as "wine-staging"); without it the
    /// family's recommended source.
    public var source: String?
    /// Pins an exact version the source lists, for games that only work with it.
    public var version: String?

    enum CodingKeys: String, CodingKey {
        case family, arch, source, version
        case minVersion = "min_version"
    }

    public init(family: String, minVersion: String? = nil, arch: CPUArch? = nil, source: String? = nil, version: String? = nil) {
        self.family = family
        self.minVersion = minVersion
        self.arch = arch
        self.source = source
        self.version = version
    }
}

public struct StackSpec: Codable, Equatable, Hashable, Sendable {
    public var runner: RunnerRequirement
    public var graphics: GraphicsBackend
    /// Pins an exact version of the graphics layer, as its source lists it (schema 4).
    public var graphicsVersion: String?
    public var sync: SyncMode?
    /// Schema 6: a Direct3D wrapper's source tag (components/wrapper/), such as dgvoodoo2, that
    /// takes the game's older graphics API to what `graphics` takes. Part of the configuration.
    public var wrapper: String?
    /// Pins the wrapper's version, as its source lists it.
    public var wrapperVersion: String?
    /// Schema 6: a Vulkan driver's source tag (components/vulkan/), such as moltenvk, used
    /// instead of the Wine build's. Part of the configuration.
    public var vulkanDriver: String?
    /// Pins the Vulkan driver's version, as its source lists it.
    public var vulkanDriverVersion: String?

    enum CodingKeys: String, CodingKey {
        case runner, graphics, sync, wrapper
        case graphicsVersion = "graphics_version"
        case wrapperVersion = "wrapper_version"
        case vulkanDriver = "vulkan_driver"
        case vulkanDriverVersion = "vulkan_driver_version"
    }

    public init(runner: RunnerRequirement, graphics: GraphicsBackend, graphicsVersion: String? = nil, sync: SyncMode? = nil,
                wrapper: String? = nil, wrapperVersion: String? = nil, vulkanDriver: String? = nil, vulkanDriverVersion: String? = nil) {
        self.runner = runner
        self.graphics = graphics
        self.graphicsVersion = graphicsVersion
        self.sync = sync
        self.wrapper = wrapper
        self.wrapperVersion = wrapperVersion
        self.vulkanDriver = vulkanDriver
        self.vulkanDriverVersion = vulkanDriverVersion
    }

    /// Whether it uses a wrapper or a Vulkan driver (schema 6).
    public var hasExtras: Bool { wrapper != nil || vulkanDriver != nil }

    /// The stack of a staged recipe as shared: its bottle stage's, which isn't in the file.
    public static let inherited = StackSpec(runner: RunnerRequirement(family: "inherited"), graphics: .wined3d)
}

/// The Macs a configuration is built for (schema 4). Every field is optional; a Mac matches
/// when it meets all that are given. Part of the configuration ID.
public struct RecipeTarget: Codable, Equatable, Hashable, Sendable {
    public var minMemoryGB: Int?
    public var maxMemoryGB: Int?
    /// "Base", "Pro", "Max", "Ultra". Written as a list; a single tier is read too.
    public var chipTier: [String]?
    public var minGPUCores: Int?

    public static let tiers = ["Base", "Pro", "Max", "Ultra"]

    enum CodingKeys: String, CodingKey {
        case minMemoryGB = "min_memory_gb"
        case maxMemoryGB = "max_memory_gb"
        case chipTier = "chip_tier"
        case minGPUCores = "min_gpu_cores"
    }

    public init(minMemoryGB: Int? = nil, maxMemoryGB: Int? = nil, chipTier: [String]? = nil, minGPUCores: Int? = nil) {
        self.minMemoryGB = minMemoryGB
        self.maxMemoryGB = maxMemoryGB
        self.chipTier = chipTier
        self.minGPUCores = minGPUCores
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        minMemoryGB = try container.decodeIfPresent(Int.self, forKey: .minMemoryGB)
        maxMemoryGB = try container.decodeIfPresent(Int.self, forKey: .maxMemoryGB)
        minGPUCores = try container.decodeIfPresent(Int.self, forKey: .minGPUCores)
        if let one = try? container.decodeIfPresent(String.self, forKey: .chipTier) {
            chipTier = [one]
        } else {
            chipTier = try container.decodeIfPresent([String].self, forKey: .chipTier)
        }
    }

    public var isEmpty: Bool { minMemoryGB == nil && maxMemoryGB == nil && (chipTier ?? []).isEmpty && minGPUCores == nil }

    /// Whether `hardware` is one of the Macs this is built for. A GPU core count the Mac
    /// doesn't report doesn't rule it out.
    public func matches(_ hardware: HardwareProfile) -> Bool {
        if let min = minMemoryGB, hardware.memoryGB < min { return false }
        if let max = maxMemoryGB, hardware.memoryGB > max { return false }
        if let tiers = chipTier, !tiers.isEmpty, !tiers.contains(hardware.chipTier) { return false }
        if let min = minGPUCores, let cores = hardware.gpuCores, cores < min { return false }
        return true
    }

    /// "Macs with 8 GB of memory or less", for the app's lists.
    public var summary: String {
        var parts: [String] = []
        switch (minMemoryGB, maxMemoryGB) {
        case let (min?, max?): parts.append("\(min)–\(max) GB of memory")
        case let (min?, nil): parts.append("\(min) GB of memory or more")
        case let (nil, max?): parts.append("\(max) GB of memory or less")
        case (nil, nil): break
        }
        if let tiers = chipTier, !tiers.isEmpty { parts.append(tiers.joined(separator: " or ") + " chips") }
        if let cores = minGPUCores { parts.append("\(cores)+ GPU cores") }
        return parts.isEmpty ? "Any Mac" : "Macs with " + parts.joined(separator: ", ")
    }
}

public struct PrefixSpec: Codable, Equatable, Sendable {
    /// A winecfg version name such as "win10", "win11" or "win7".
    public var windows: String?
    public var retina: Bool?
    public var winetricks: [String]?
    public var dllOverrides: [String: String]?
    public var registry: [RegistryEdit]?

    enum CodingKeys: String, CodingKey {
        case windows, retina, winetricks, registry
        case dllOverrides = "dll_overrides"
    }

    public init(
        windows: String? = nil,
        retina: Bool? = nil,
        winetricks: [String]? = nil,
        dllOverrides: [String: String]? = nil,
        registry: [RegistryEdit]? = nil
    ) {
        self.windows = windows
        self.retina = retina
        self.winetricks = winetricks
        self.dllOverrides = dllOverrides
        self.registry = registry
    }
}

public struct RegistryEdit: Codable, Equatable, Sendable {
    /// For example `HKCU\Software\Wine\Mac Driver`.
    public var key: String
    public var values: [String: RegistryValue]

    public init(key: String, values: [String: RegistryValue]) {
        self.key = key
        self.values = values
    }
}

/// A registry value: a plain string, or `{ dword: 1 }` for a DWORD.
/// The explicit DWORD form avoids guessing whether "1" was meant as text or a number.
public enum RegistryValue: Codable, Equatable, Sendable {
    case string(String)
    case dword(UInt32)

    private enum Keys: String, CodingKey { case dword }

    public init(from decoder: Decoder) throws {
        if let keyed = try? decoder.container(keyedBy: Keys.self), keyed.contains(.dword) {
            self = .dword(try keyed.decode(UInt32.self, forKey: .dword))
        } else {
            self = .string(try decoder.singleValueContainer().decode(String.self))
        }
    }

    public func encode(to encoder: Encoder) throws {
        switch self {
        case .string(let value):
            var container = encoder.singleValueContainer()
            try container.encode(value)
        case .dword(let value):
            var container = encoder.container(keyedBy: Keys.self)
            try container.encode(value, forKey: .dword)
        }
    }
}

public struct LaunchSpec: Codable, Equatable, Sendable {
    /// A Windows path such as `C:\Games\Example\Game.exe`. Empty in a staged recipe as
    /// shared (its launcher starts the game); in the library, the launcher's program.
    public var exe: String
    public var args: [String]?
    public var workingDir: String?
    /// Schema 5: the game's own program, in the folder its launcher installed it to.
    public var program: String?

    enum CodingKeys: String, CodingKey {
        case exe, args, program
        case workingDir = "working_dir"
    }

    public init(exe: String, args: [String]? = nil, workingDir: String? = nil, program: String? = nil) {
        self.exe = exe
        self.args = args
        self.workingDir = workingDir
        self.program = program
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        program = try container.decodeIfPresent(String.self, forKey: .program)
        exe = try program == nil ? container.decode(String.self, forKey: .exe) : container.decodeIfPresent(String.self, forKey: .exe) ?? ""
        args = try container.decodeIfPresent([String].self, forKey: .args)
        workingDir = try container.decodeIfPresent(String.self, forKey: .workingDir)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        if !exe.isEmpty { try container.encode(exe, forKey: .exe) }
        try container.encodeIfPresent(args, forKey: .args)
        try container.encodeIfPresent(workingDir, forKey: .workingDir)
        try container.encodeIfPresent(program, forKey: .program)
    }
}

/// A patch applied only when `when` matches the Mac's hardware fingerprint.
public struct Overlay: Codable, Equatable, Sendable {
    public var when: OverlayCondition
    public var note: String?
    public var stack: StackPatch?
    public var env: [String: String]?
    public var dllOverrides: [String: String]?
    /// Appended to the recipe's registry edits.
    public var registry: [RegistryEdit]?
    /// Replaces the recipe's winetricks list.
    public var winetricks: [String]?
    /// Added to the end of the winetricks list.
    public var appendWinetricks: [String]?
    /// Replaces the launch arguments.
    public var args: [String]?

    enum CodingKeys: String, CodingKey {
        case when, note, stack, env, registry, winetricks, args
        case dllOverrides = "dll_overrides"
        case appendWinetricks = "append_winetricks"
    }

    public init(
        when: OverlayCondition,
        note: String? = nil,
        stack: StackPatch? = nil,
        env: [String: String]? = nil,
        dllOverrides: [String: String]? = nil,
        registry: [RegistryEdit]? = nil,
        winetricks: [String]? = nil,
        appendWinetricks: [String]? = nil,
        args: [String]? = nil
    ) {
        self.when = when
        self.note = note
        self.stack = stack
        self.env = env
        self.dllOverrides = dllOverrides
        self.registry = registry
        self.winetricks = winetricks
        self.appendWinetricks = appendWinetricks
        self.args = args
    }
}

public struct StackPatch: Codable, Equatable, Sendable {
    public var runner: RunnerRequirement?
    public var graphics: GraphicsBackend?
    public var sync: SyncMode?

    public init(runner: RunnerRequirement? = nil, graphics: GraphicsBackend? = nil, sync: SyncMode? = nil) {
        self.runner = runner
        self.graphics = graphics
        self.sync = sync
    }
}

/// Every field that is present must match.
public struct OverlayCondition: Codable, Equatable, Sendable {
    /// A glob against the chip name, such as "Apple M1*".
    public var chip: String?
    public var chipFamily: StringList?
    public var chipTier: StringList?
    public var memoryGB: Comparison?
    public var gpuCores: Comparison?
    public var macos: Comparison?
    public var rosetta: Bool?

    enum CodingKeys: String, CodingKey {
        case chip, macos, rosetta
        case chipFamily = "chip_family"
        case chipTier = "chip_tier"
        case memoryGB = "memory_gb"
        case gpuCores = "gpu_cores"
    }

    public init(
        chip: String? = nil,
        chipFamily: StringList? = nil,
        chipTier: StringList? = nil,
        memoryGB: Comparison? = nil,
        gpuCores: Comparison? = nil,
        macos: Comparison? = nil,
        rosetta: Bool? = nil
    ) {
        self.chip = chip
        self.chipFamily = chipFamily
        self.chipTier = chipTier
        self.memoryGB = memoryGB
        self.gpuCores = gpuCores
        self.macos = macos
        self.rosetta = rosetta
    }
}

/// Decodes either `M1` or `[M1, M2]`.
public struct StringList: Codable, Equatable, Sendable, ExpressibleByArrayLiteral {
    public var values: [String]

    public init(_ values: [String]) { self.values = values }
    public init(arrayLiteral elements: String...) { self.values = elements }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let list = try? container.decode([String].self) {
            values = list
        } else {
            values = [try container.decode(String.self)]
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        if values.count == 1 {
            try container.encode(values[0])
        } else {
            try container.encode(values)
        }
    }
}

extension Recipe {
    /// The oldest schema that can describe this recipe: 6 if it uses a wrapper or Vulkan driver, 5
    /// if it has stages, 4 if it has a target or pins a graphics
    /// layer's version, 3 if a download carries both a checksum
    /// and a signer (either may pass), 2 if anything is verified by a publisher's signature (a
    /// `signer` download, or an installer that `updates`), else 1.
    public var requiredSchema: Int {
        if isStaged { return 5 }
        if stack.hasExtras { return 6 }
        if target != nil || stack.graphicsVersion != nil { return 4 }
        let both = (install ?? []).contains { step in
            switch step {
            case .download(let download): return download.sha256 != nil && download.signer != nil
            case .userDownload(let download): return download.sha256 != nil && download.signer != nil
            default: return false
            }
        }
        if both { return 3 }
        let newer = (install ?? []).contains { step in
            switch step {
            case .download(let download): return download.signer != nil
            case .userDownload: return true
            default: return false
            }
        }
        let pageOnly = game.installer.map { $0.url == nil } ?? false
        return newer || pageOnly || game.installer?.updates == true ? 2 : 1
    }
}
