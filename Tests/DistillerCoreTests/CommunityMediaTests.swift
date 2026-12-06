import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers
import XCTest
@testable import DistillerCore

final class CommunityMediaTests: XCTestCase {
    /// A solid image, half transparent when `alpha` is below 1, encoded as `type`.
    static func image(width: Int, height: Int, alpha: CGFloat = 1, as type: UTType = .png) -> Data {
        let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        context.setFillColor(CGColor(red: 0.8, green: 0.4, blue: 0.1, alpha: alpha))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let output = NSMutableData()
        let destination = CGImageDestinationCreateWithData(output, type.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, context.makeImage()!, nil)
        CGImageDestinationFinalize(destination)
        return output as Data
    }

    static func properties(_ data: Data) -> (type: String, width: Int, height: Int, alpha: Bool) {
        let source = CGImageSourceCreateWithData(data as CFData, nil)!
        let image = CGImageSourceCreateImageAtIndex(source, 0, nil)!
        let alpha = ![.none, .noneSkipFirst, .noneSkipLast].contains(image.alphaInfo)
        return (CGImageSourceGetType(source)! as String, image.width, image.height, alpha)
    }

    /// The icon a submission shares can be replaced (a launcher's game whose check read the
    /// launcher's icon): from an image, kept with the check.
    func testTheSharedIconCanBeChosen() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("distiller-icon-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let engine = try DistillerEngine(paths: DistillerPaths(root: root, storage: StorageSettings()), hardware: Macs.m3Pro)
        let recipe = try loadFixtureRecipe("d3dmetal")
        var game = Game(id: "g", title: "Game", bottleID: "g", recipe: recipe)
        XCTAssertThrowsError(try engine.setCommunityCheckIcon(for: game, from: root), "Needs a check first")
        game.communityCheck = CommunityCheckResult(checkedAt: Date(), recipe: recipe, sourceFingerprint: CommunityCheck.fingerprint(recipe),
                                                   installerSHA256: "", hardwareKey: "x", wine: "w", graphics: nil)
        try engine.library.upsert(game)
        let file = root.appendingPathComponent("chosen.png")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try Self.image(width: 128, height: 128).write(to: file)
        let updated = try engine.setCommunityCheckIcon(for: game, from: file)
        XCTAssertEqual(updated.communityCheck?.hasIcon, true)
        let icon = try XCTUnwrap(engine.communityCheckIcon(for: updated))
        XCTAssertEqual(Self.properties(try Data(contentsOf: icon)).width, 128)
        let text = root.appendingPathComponent("notes.txt")
        try Data("x".utf8).write(to: text)
        XCTAssertThrowsError(try engine.setCommunityCheckIcon(for: updated, from: text))
    }

    func testIconIsASquarePNGOfAtMost256Pixels() throws {
        let big = try XCTUnwrap(CommunityMedia.icon(from: Self.image(width: 512, height: 512)))
        let info = Self.properties(big)
        XCTAssertEqual(info.type, UTType.png.identifier)
        XCTAssertEqual(info.width, 256)
        XCTAssertEqual(info.height, 256)
        XCTAssertEqual(Self.properties(try XCTUnwrap(CommunityMedia.icon(from: Self.image(width: 48, height: 48)))).width, 48, "Small icons aren't enlarged")
        XCTAssertNil(CommunityMedia.icon(from: Self.image(width: 16, height: 16)), "Too small to show")
        XCTAssertNil(CommunityMedia.icon(from: Self.image(width: 300, height: 200)), "Not square")
        XCTAssertNil(CommunityMedia.icon(from: Data("not an image".utf8)))
    }

    func testScreenshotIsAnOpaqueJPEGOfAtMost1920Wide() throws {
        let shot = try XCTUnwrap(CommunityMedia.screenshot(from: Self.image(width: 3024, height: 1890, alpha: 0.5)))
        let info = Self.properties(shot)
        XCTAssertEqual(info.type, UTType.jpeg.identifier)
        XCTAssertEqual(info.width, 1920)
        XCTAssertEqual(info.height, 1200)
        XCTAssertFalse(info.alpha)
        XCTAssertLessThanOrEqual(shot.count, CommunityMedia.screenshotMaxBytes)
        XCTAssertEqual(Self.properties(try XCTUnwrap(CommunityMedia.screenshot(from: Self.image(width: 800, height: 600)))).width, 800)
        XCTAssertNil(CommunityMedia.screenshot(from: Self.image(width: 200, height: 150)), "Too small")
    }

    /// A game drawing at a smaller size than its window: its picture in the bottom-left
    /// corner, black bars above and to the right (as Guild Wars' OpenGL window did).
    static func barred(width: Int, height: Int, top: Int, right: Int, fill: CGFloat = 0.6) -> CGImage {
        let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        )!
        context.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.setFillColor(CGColor(red: fill, green: fill * 0.8, blue: fill * 0.5, alpha: 1))
        // CoreGraphics draws from the bottom-left.
        context.fill(CGRect(x: 0, y: 0, width: width - right, height: height - top))
        return context.makeImage()!
    }

    func testBlackBarsAreTrimmed() throws {
        let trimmed = CommunityMedia.trimmingBlackBorders(Self.barred(width: 1920, height: 1034, top: 71, right: 131))
        XCTAssertEqual(trimmed.width, 1789)
        XCTAssertEqual(trimmed.height, 963)
        // Through the whole screenshot path.
        let output = NSMutableData()
        let destination = CGImageDestinationCreateWithData(output, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, Self.barred(width: 1920, height: 1034, top: 71, right: 131), nil)
        CGImageDestinationFinalize(destination)
        let jpeg = try XCTUnwrap(CommunityMedia.screenshot(from: output as Data))
        XCTAssertEqual(Self.properties(jpeg).width, 1789)
        XCTAssertEqual(Self.properties(jpeg).height, 963)
    }

    func testDarkScenesAndThinLinesStay() throws {
        // Very dark, but not black: a night scene keeps its edges.
        let dark = Self.barred(width: 800, height: 450, top: 0, right: 0, fill: 0.05)
        XCTAssertEqual(CommunityMedia.trimmingBlackBorders(dark).width, 800)
        // A thin black line isn't a bar.
        XCTAssertEqual(CommunityMedia.trimmingBlackBorders(Self.barred(width: 800, height: 450, top: 4, right: 3)).height, 450)
        // Mostly black: kept as it is, not cut down to a sliver.
        XCTAssertEqual(CommunityMedia.trimmingBlackBorders(Self.barred(width: 800, height: 450, top: 400, right: 0)).height, 450)
    }

    func testFlatPicturesAreBlank() throws {
        XCTAssertTrue(CommunityMedia.isMostlyBlank(Self.image(width: 640, height: 360)), "One colour")
        let context = CGContext(
            data: nil, width: 640, height: 360, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        for column in 0..<8 {
            let level = CGFloat(column) / 7
            context.setFillColor(CGColor(red: level, green: 1 - level, blue: 0.5, alpha: 1))
            context.fill(CGRect(x: column * 80, y: 0, width: 80, height: 360))
        }
        let output = NSMutableData()
        let destination = CGImageDestinationCreateWithData(output, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, context.makeImage()!, nil)
        CGImageDestinationFinalize(destination)
        XCTAssertFalse(CommunityMedia.isMostlyBlank(output as Data), "Bands of colour")
        XCTAssertTrue(CommunityMedia.isMostlyBlank(Data("not an image".utf8)))
    }

    func testAutomaticCapturesAreSharedOnlyInPlaceOfNone() {
        let all = (1...6).map(CommunityMedia.captureFile)
        XCTAssertEqual(CommunityCheck.defaultSharedCaptures(all, automatic: Array(all.suffix(4))), ["capture-1.jpg", "capture-2.jpg"])
        XCTAssertEqual(CommunityCheck.defaultSharedCaptures(all, automatic: all), ["capture-1.jpg", "capture-2.jpg", "capture-3.jpg"])
        XCTAssertEqual(CommunityCheck.defaultSharedCaptures(all, automatic: []), ["capture-1.jpg", "capture-2.jpg", "capture-3.jpg"])
        XCTAssertNil(CommunityCheck.defaultSharedCaptures([], automatic: []))
    }

    func testAddingAndRemovingCapturesAfterTheCheck() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("distiller-media-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let engine = try DistillerEngine(paths: DistillerPaths(root: root, storage: StorageSettings()), hardware: Macs.m3Pro)
        let recipe = RecipeDraft(source: .manual, title: "Real Game").makeRecipe()
        var game = Game(id: "real-game-1", title: "Real Game", bottleID: "real-game-1", recipe: recipe, authored: true)
        let shot = Self.image(width: 800, height: 450)
        XCTAssertThrowsError(try engine.addCommunityCaptures([shot], to: game), "No check yet")

        // The check kept two automatic captures and shares them, having none of the player's.
        game.communityCheck = CommunityCheckResult(
            checkedAt: Date(), recipe: recipe, sourceFingerprint: CommunityCheck.fingerprint(recipe), installerSHA256: "", hardwareKey: "",
            wine: "wine", graphics: nil, captures: ["capture-1.jpg", "capture-2.jpg"], sharedCaptures: ["capture-1.jpg", "capture-2.jpg"],
            automaticCaptures: ["capture-1.jpg", "capture-2.jpg"]
        )
        try engine.library.upsert(game)
        let folder = engine.paths.communityMedia.appendingPathComponent(game.id)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for name in ["capture-1.jpg", "capture-2.jpg"] { try Data([1]).write(to: folder.appendingPathComponent(name)) }

        var updated = try engine.addCommunityCaptures([shot, Data("not an image".utf8)], automatic: [shot], to: game)
        XCTAssertEqual(updated.communityCheck?.captures, ["capture-1.jpg", "capture-2.jpg", "capture-3.jpg", "capture-4.jpg"], "Unreadable ones are skipped")
        XCTAssertEqual(updated.communityCheck?.automaticCaptures, ["capture-1.jpg", "capture-2.jpg", "capture-4.jpg"])
        XCTAssertEqual(updated.communityCheck?.sharedCaptures, ["capture-3.jpg"], "The player's own capture replaces the automatic ones shared by default")
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder.appendingPathComponent("capture-3.jpg").path))

        updated = try engine.setSharedScreenshots(["capture-1.jpg", "capture-3.jpg"], for: updated)
        updated = try engine.addCommunityCaptures([shot], to: updated)
        XCTAssertEqual(updated.communityCheck?.sharedCaptures, ["capture-1.jpg", "capture-3.jpg"], "The player's choice stays")

        updated = try engine.removeCommunityCapture("capture-3.jpg", from: updated)
        XCTAssertEqual(updated.communityCheck?.captures, ["capture-1.jpg", "capture-2.jpg", "capture-4.jpg", "capture-5.jpg"])
        XCTAssertEqual(updated.communityCheck?.sharedCaptures, ["capture-1.jpg"])
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.appendingPathComponent("capture-3.jpg").path))
        updated = try engine.addCommunityCaptures([shot], to: updated)
        XCTAssertEqual(updated.communityCheck?.captures?.last, "capture-3.jpg", "A removed number is reused")

        let full = (1...20).map { _ in shot }
        updated = try engine.addCommunityCaptures(full, to: updated)
        XCTAssertEqual(updated.communityCheck?.captures?.count, CommunityMedia.maxCaptures)
    }

    func testChoosingCapturesToShare() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("distiller-media-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let engine = try DistillerEngine(paths: DistillerPaths(root: root, storage: StorageSettings()), hardware: Macs.m3Pro)
        let recipe = RecipeDraft(source: .manual, title: "Real Game").makeRecipe()
        let names = (1...5).map(CommunityMedia.captureFile)
        var game = Game(id: "real-game-1", title: "Real Game", bottleID: "real-game-1", recipe: recipe, authored: true)
        game.communityCheck = CommunityCheckResult(
            checkedAt: Date(), recipe: recipe, sourceFingerprint: CommunityCheck.fingerprint(recipe), installerSHA256: "", hardwareKey: "",
            wine: "wine", graphics: nil, captures: names, sharedCaptures: Array(names.prefix(3))
        )
        try engine.library.upsert(game)
        let folder = engine.paths.communityMedia.appendingPathComponent(game.id)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for name in names.dropLast() { try Data([1]).write(to: folder.appendingPathComponent(name)) }

        XCTAssertEqual(engine.communityCheckCaptures(for: game).map(\.name), Array(names.prefix(4)), "Missing files are skipped")
        XCTAssertEqual(engine.sharedCommunityScreenshots(for: game).map(\.lastPathComponent), ["capture-1.jpg", "capture-2.jpg", "capture-3.jpg"])

        let updated = try engine.setSharedScreenshots(["capture-4.jpg", "nope.jpg", "capture-1.jpg", "capture-4.jpg", "capture-2.jpg", "capture-3.jpg"], for: game)
        XCTAssertEqual(updated.communityCheck?.sharedCaptures, ["capture-4.jpg", "capture-1.jpg", "capture-2.jpg"], "Known names only, no repeats, at most three, in order")
        XCTAssertEqual(try engine.library.game(id: game.id).communityCheck?.sharedCaptures?.first, "capture-4.jpg", "Saved; the first is the cover")

        engine.removeIcons(for: updated)
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path), "Removed with the game")
    }
}
