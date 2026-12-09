import Foundation

/// Graphics layers a Wine build ships inside itself (a build made from Apple's Game Porting
/// Toolkit with D3DMetal, or an engine built with DXMT or DXVK), as opposed to the separate
/// graphics components Distiller merges in. A game or trial can choose the build's own layer
/// (`LocalOverrides.graphicsBuild` = `bundled`) to compare it with a separate one: the
/// publisher may have tuned it for their Wine.
///
/// The bundled layer is presented as a graphics component whose files are the Wine build's
/// own (`layer(_:in:)`), so launching, prefix DLLs and recordings treat it like any other;
/// `StackComposer` isn't needed, because there's nothing to merge.
public enum BundledGraphics {
    /// The `graphics_build` value that means "the layer included with the Wine build".
    public static let build = "bundled"
    /// Prefix of a bundled layer's component id: `bundled-<backend>-<wine id>@<wine version>`.
    static let idPrefix = "bundled-"

    /// The layers `wine` includes. Checks the files, not names: Wine builds that export the macOS
    /// driver's functions often have a `winemetal.dll` of their own, but only a build with DXMT
    /// has a `d3d11.dll` that loads it.
    public static func backends(in wine: InstalledComponent) -> [GraphicsBackend] {
        guard wine.manifest.kind == .wine else { return [] }
        let lib = wine.directory.appendingPathComponent("lib/wine", isDirectory: true)
        let d3d11 = (try? Data(contentsOf: lib.appendingPathComponent("x86_64-windows/d3d11.dll"), options: .mappedIfSafe)) ?? Data()
        var found: [GraphicsBackend] = []
        if MachODependencies.containsD3DMetal(wine.directory) { found.append(.d3dmetal) }
        if d3d11.range(of: Data("winemetal".utf8)) != nil,
           FileManager.default.fileExists(atPath: lib.appendingPathComponent("x86_64-unix/winemetal.so").path) {
            found.append(.dxmt)
        }
        if d3d11.range(of: Data("DXVK".utf8)) != nil { found.append(.dxvk) }
        return found
    }

    /// `backend` as `wine` includes it, or nil when it doesn't.
    public static func layer(_ backend: GraphicsBackend, in wine: InstalledComponent) -> InstalledComponent? {
        guard backend != .wined3d, backends(in: wine).contains(backend) else { return nil }
        let base = wine.manifest.composedFrom == nil ? wine.manifest.id : (wine.manifest.composedFrom?.first?.split(separator: "@").first.map(String.init) ?? wine.manifest.id)
        let manifest = ComponentManifest(
            id: "\(idPrefix)\(backend.rawValue)-\(base)", kind: .graphics, version: wine.manifest.version,
            displayName: "\(backend.displayName) included with \(wine.manifest.displayName)", arch: wine.manifest.arch,
            provides: backend, placement: .wineLib, license: wine.manifest.license, source: wine.manifest.source
        )
        return InstalledComponent(manifest: manifest, directory: wine.directory)
    }

    /// Whether `component` is a Wine build's own layer (made by `layer(_:in:)`).
    public static func isBundled(_ component: InstalledComponent) -> Bool {
        component.manifest.kind == .graphics && component.manifest.id.hasPrefix(idPrefix)
    }
}
