import Foundation

/// A game's Direct3D wrapper and Vulkan driver (`StackSpec.wrapper`, `StackSpec.vulkanDriver`),
/// as installed, and how they're put to use for a launch: only from their sources' `apply`
/// steps, which are data (files copied inside the bottle, DLL overrides, a settings file, a
/// Vulkan driver manifest), so a new wrapper or driver needs no code.
public struct StackExtras: Equatable, Sendable {
    public var wrapper: InstalledComponent?
    public var vulkan: InstalledComponent?

    public init(wrapper: InstalledComponent? = nil, vulkan: InstalledComponent? = nil) {
        self.wrapper = wrapper
        self.vulkan = vulkan
    }

    public var isEmpty: Bool { wrapper == nil && vulkan == nil }

    /// The overrides that make the launch use the wrapper's DLLs (native), and nothing else's.
    public var dllOverrides: [String: String] { wrapper?.manifest.apply?.dllOverrides ?? [:] }

    /// The Vulkan driver manifest the loader should use instead of the Wine build's.
    public var vulkanDriverFile: URL? {
        guard let vulkan, let icd = vulkan.manifest.apply?.icd, ComponentSource.Apply.isInside(icd) else { return nil }
        return vulkan.directory.appendingPathComponent(icd)
    }

    /// Sets the environment for a launch: the wrapper's DLL overrides joined with what's there,
    /// and the Vulkan loader pointed at the driver (replacing the Wine build's).
    public func apply(to environment: inout [String: String]) {
        if !dllOverrides.isEmpty {
            var overrides = WineEnvironment.parseDLLOverrides(environment["WINEDLLOVERRIDES"] ?? "")
            overrides.merge(dllOverrides) { _, wrapper in wrapper }
            environment["WINEDLLOVERRIDES"] = WineEnvironment.dllOverrideString(overrides)
        }
        if let file = vulkanDriverFile {
            environment["VK_DRIVER_FILES"] = file.path
            environment["VK_ICD_FILENAMES"] = file.path
        }
    }

    /// Puts the wrapper's files in the bottle: its DLLs in `system32`/`syswow64` (Wine can
    /// replace them when it updates a bottle, so this runs before every launch, copying only
    /// what changed) and its settings files in the Windows user's AppData\Roaming. The DLLs are
    /// used only by launches with the wrapper's overrides; others keep Wine's own.
    public func place(in prefix: URL, user: String = NSUserName()) throws {
        guard let wrapper, let apply = wrapper.manifest.apply else { return }
        let fileManager = FileManager.default
        let windows = prefix.appendingPathComponent("drive_c/windows", isDirectory: true)
        for set in apply.dlls ?? [] where ComponentSource.Apply.isInside(set.from) {
            let folder = windows.appendingPathComponent(set.to.rawValue, isDirectory: true)
            try fileManager.createDirectory(at: folder, withIntermediateDirectories: true)
            for file in set.files {
                let source = wrapper.directory.appendingPathComponent(set.from).appendingPathComponent(file)
                let target = folder.appendingPathComponent(file.lowercased())
                if fileManager.fileExists(atPath: target.path), fileManager.contentsEqual(atPath: source.path, andPath: target.path) { continue }
                try? fileManager.removeItem(at: target)
                try fileManager.copyItem(at: source, to: target)
            }
        }
        let roaming = Self.roaming(in: prefix, user: user)
        for config in apply.config ?? [] where ComponentSource.Apply.isInside(config.from) && ComponentSource.Apply.isInside(config.to) {
            let source = wrapper.directory.appendingPathComponent(config.from)
            let text = String(decoding: try Data(contentsOf: source), as: UTF8.self)
            let target = roaming.appendingPathComponent(config.to)
            try fileManager.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(INISettings.setting(config.set ?? [:], in: text).utf8).write(to: target, options: .atomic)
        }
    }

    /// The Windows user's AppData\Roaming: Wine names the user after the Mac's.
    static func roaming(in prefix: URL, user: String) -> URL {
        let users = prefix.appendingPathComponent("drive_c/users", isDirectory: true)
        let fileManager = FileManager.default
        let account = fileManager.fileExists(atPath: users.appendingPathComponent(user).path) ? user
            : ((try? fileManager.contentsOfDirectory(atPath: users.path)) ?? []).first { $0 != "Public" && !$0.hasPrefix(".") } ?? user
        return users.appendingPathComponent(account, isDirectory: true).appendingPathComponent("AppData/Roaming", isDirectory: true)
    }
}

/// Changes values in INI-style text (`[Section]` headers, `Key = value` lines, `;` comments),
/// keeping everything else as written, including the file's line endings.
public enum INISettings {
    /// `settings` as "Section.Key": value. A key that isn't in its section is added at the end of
    /// it; a section that isn't there is added at the end.
    public static func setting(_ settings: [String: String], in text: String) -> String {
        let newline = text.contains("\r\n") ? "\r\n" : "\n"
        var lines = text.components(separatedBy: newline)
        var pending = settings.reduce(into: [String: [String: String]]()) { result, entry in
            let parts = entry.key.split(separator: ".", maxSplits: 1).map(String.init)
            guard parts.count == 2 else { return }
            result[parts[0].lowercased(), default: [:]][parts[1]] = entry.value
        }
        var section = ""
        var sectionEnd: [String: Int] = [:]
        for index in lines.indices {
            let trimmed = lines[index].trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("["), let close = trimmed.firstIndex(of: "]") {
                section = String(trimmed[trimmed.index(after: trimmed.startIndex)..<close]).lowercased()
                sectionEnd[section] = index + 1
                continue
            }
            guard !trimmed.hasPrefix(";"), let equals = lines[index].firstIndex(of: "=") else {
                if !trimmed.isEmpty, !section.isEmpty { sectionEnd[section] = index + 1 }
                continue
            }
            if !section.isEmpty { sectionEnd[section] = index + 1 }
            let key = lines[index][..<equals].trimmingCharacters(in: .whitespaces)
            guard let wanted = pending[section], let match = wanted.keys.first(where: { $0.caseInsensitiveCompare(key) == .orderedSame }) else { continue }
            let afterEquals = lines[index][lines[index].index(after: equals)...]
            let spacing = afterEquals.prefix { $0 == " " || $0 == "\t" }
            lines[index] = String(lines[index][...equals]) + (spacing.isEmpty ? " " : String(spacing)) + wanted[match]!
            pending[section]?[match] = nil
        }
        // Keys not found: at the end of their section (latest first, so indexes stay right).
        for (name, values) in pending.sorted(by: { (sectionEnd[$0.key] ?? .max) > (sectionEnd[$1.key] ?? .max) }) where !values.isEmpty {
            let added = values.sorted { $0.key < $1.key }.map { "\($0.key) = \($0.value)" }
            if let end = sectionEnd[name] {
                lines.insert(contentsOf: added, at: end)
            } else {
                let original = settings.keys.first { $0.lowercased().hasPrefix(name + ".") }?.split(separator: ".").first.map(String.init) ?? name
                if lines.last == "" { lines.removeLast() }
                lines += ["", "[\(original)]"] + added + [""]
            }
        }
        return lines.joined(separator: newline)
    }
}

extension DistillerEngine {
    /// The wrapper and Vulkan driver `stack` names, installed: the pinned version, else the
    /// active one. Throws with what to get when one isn't installed, or when the wrapper draws
    /// with something the graphics layer doesn't provide.
    public func stackExtras(for stack: StackSpec) throws -> StackExtras {
        var extras = StackExtras()
        if let tag = stack.wrapper {
            let wrapper = try installedExtra(.wrapper, tag: tag, version: stack.wrapperVersion)
            if let outputs = wrapper.manifest.outputs, !stack.graphics.provides(outputs) {
                throw DistillerError.invalidRecipe("\(wrapper.manifest.displayName) draws with \(outputs.uppercased().replacingOccurrences(of: "D3D", with: "Direct3D ")), which \(stack.graphics.displayName) doesn't provide. Choose D3DMetal, or another wrapper.")
            }
            extras.wrapper = wrapper
        }
        if let tag = stack.vulkanDriver {
            extras.vulkan = try installedExtra(.vulkan, tag: tag, version: stack.vulkanDriverVersion)
        }
        return extras
    }

    func installedExtra(_ kind: ComponentKind, tag: String, version: String?) throws -> InstalledComponent {
        let installed = components.installed().filter { $0.manifest.kind == kind && $0.manifest.id == tag }
        let active = components.activeComponents()
        let match = version.map { pinned in installed.first { $0.manifest.version == pinned } }
            ?? installed.first(where: active.contains)
            ?? installed.max { VersionNumber($0.manifest.version) < VersionNumber($1.manifest.version) }
        guard let match else {
            let name = componentSources.source(tag: tag)?.name ?? tag
            throw DistillerError.componentNotFound("\(name)\(version.map { " \($0)" } ?? "") (get it in Components, or with Get What Your Games Need)")
        }
        return match
    }
}

extension GraphicsBackend {
    /// Whether a wrapper drawing with `api` ("d3d11", "d3d12") can run on this layer: every
    /// layer provides Direct3D 11; only D3DMetal provides Direct3D 12.
    public func provides(_ api: String) -> Bool {
        switch api {
        case "d3d11": return true
        case "d3d12": return self == .d3dmetal
        default: return false
        }
    }
}
