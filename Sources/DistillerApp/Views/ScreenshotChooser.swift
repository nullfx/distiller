import AppKit
import SwiftUI
import DistillerCore

/// Choosing the screenshots a submission shares, in the Submit window: the three that are
/// shared (the cover and two more) above every capture the check and Play and Capture took.
/// Click a capture to share it or stop sharing it; double-click (or View Larger) to look at it
/// closely; right-click to make it the cover or remove it.
struct ScreenshotChooser: View {
    let captures: [(name: String, url: URL)]
    let shared: [String]
    let automatic: Set<String>
    let setShared: ([String]) -> Void
    let remove: (String) -> Void
    @State private var preview: ScreenshotPreviewItem?

    private let columns = [GridItem(.adaptive(minimum: 118, maximum: 160), spacing: 8)]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Shared with your recipe").font(.subheadline.weight(.semibold))
            HStack(alignment: .top, spacing: 10) {
                ForEach(0..<CommunityMedia.maxSharedScreenshots, id: \.self) { slot in
                    sharedSlot(slot)
                }
            }
            Text(shared.isEmpty
                 ? "Nothing is shared yet. Click screenshots below: the first you pick is the cover."
                 : "The cover is the game's picture in the catalogue. Click a screenshot below to add or remove it; right-click one to make it the cover.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            Divider()
            HStack {
                Text("All captures (\(captures.count) of up to \(CommunityMedia.maxCaptures))").font(.subheadline.weight(.semibold))
                Spacer()
                if !automatic.isEmpty {
                    Text("Auto: taken automatically").font(.caption).foregroundStyle(.secondary)
                }
            }
            LazyVGrid(columns: columns, alignment: .leading, spacing: 8) {
                ForEach(Array(captures.enumerated()), id: \.element.name) { index, capture in
                    CaptureTile(url: capture.url, number: index + 1, position: shared.firstIndex(of: capture.name),
                                isAutomatic: automatic.contains(capture.name))
                        .onTapGesture(count: 2) { preview = ScreenshotPreviewItem(index: index) }
                        .onTapGesture { toggle(capture.name) }
                        .contextMenu { menu(for: capture.name, index: index) }
                }
            }
        }
        .padding(.vertical, 4)
        .sheet(item: $preview) { item in
            ScreenshotPreview(
                captures: captures, shared: shared, automatic: automatic, index: item.index,
                setShared: setShared, remove: remove
            )
        }
    }

    @ViewBuilder private func sharedSlot(_ slot: Int) -> some View {
        let size = slot == 0 ? CGSize(width: 220, height: 124) : CGSize(width: 140, height: 79)
        VStack(alignment: .leading, spacing: 4) {
            if slot < shared.count, let capture = captures.first(where: { $0.name == shared[slot] }) {
                Thumbnail(url: capture.url)
                    .frame(width: size.width, height: size.height)
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                    .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.accentColor, lineWidth: 2))
                    .overlay(alignment: .topTrailing) {
                        Button { setShared(shared.filter { $0 != capture.name }) } label: {
                            Image(systemName: "xmark.circle.fill").symbolRenderingMode(.palette)
                                .foregroundStyle(.white, .black.opacity(0.6))
                        }
                        .buttonStyle(.plain)
                        .padding(4)
                        .help("Stop sharing this screenshot")
                    }
                    .onTapGesture(count: 2) {
                        if let index = captures.firstIndex(where: { $0.name == capture.name }) { preview = ScreenshotPreviewItem(index: index) }
                    }
            } else {
                RoundedRectangle(cornerRadius: 6)
                    .strokeBorder(style: StrokeStyle(lineWidth: 1, dash: [4]))
                    .foregroundStyle(.secondary)
                    .frame(width: size.width, height: size.height)
                    .overlay { Image(systemName: "photo").foregroundStyle(.tertiary) }
            }
            Text(slot == 0 ? "Cover" : "Screenshot \(slot + 1)").font(.caption).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private func menu(for name: String, index: Int) -> some View {
        Button("View Larger") { preview = ScreenshotPreviewItem(index: index) }
        Button("Make Cover") { setShared([name] + shared.filter { $0 != name }) }
            .disabled(shared.first == name)
        Button(shared.contains(name) ? "Stop Sharing" : "Share") { toggle(name) }
        Divider()
        Button("Remove") { remove(name) }
    }

    private func toggle(_ name: String) {
        if shared.contains(name) {
            setShared(shared.filter { $0 != name })
        } else if shared.count < CommunityMedia.maxSharedScreenshots {
            setShared(shared + [name])
        } else {
            NSSound.beep()
        }
    }
}

private struct ScreenshotPreviewItem: Identifiable {
    let index: Int
    var id: Int { index }
}

/// A picture loaded from a local file, filling its frame.
private struct Thumbnail: View {
    let url: URL
    var body: some View {
        if let image = NSImage(contentsOf: url) {
            Image(nsImage: image).resizable().aspectRatio(contentMode: .fill)
        } else {
            Color.secondary.opacity(0.2)
        }
    }
}

/// One capture in the grid: its number in the order taken, and its place when it's shared.
private struct CaptureTile: View {
    let url: URL
    let number: Int
    let position: Int?
    let isAutomatic: Bool

    var body: some View {
        Thumbnail(url: url)
            .frame(minWidth: 118, maxWidth: 160)
            .aspectRatio(16 / 9, contentMode: .fit)
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .overlay {
                RoundedRectangle(cornerRadius: 6)
                    .strokeBorder(position != nil ? Color.accentColor : Color.secondary.opacity(0.3), lineWidth: position != nil ? 3 : 1)
            }
            .overlay(alignment: .topLeading) {
                if let position {
                    Badge(text: position == 0 ? "Cover" : "\(position + 1)", fill: .accentColor)
                }
            }
            .overlay(alignment: .bottomLeading) {
                Badge(text: isAutomatic ? "#\(number) Auto" : "#\(number)", fill: .black.opacity(0.6))
            }
            .contentShape(Rectangle())
            .help(position == nil ? "Click to share, double-click to view larger" : "Click to stop sharing, double-click to view larger")
    }
}

private struct Badge: View {
    let text: String
    let fill: Color
    var body: some View {
        Text(text)
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .background(Capsule().fill(fill))
            .foregroundStyle(.white)
            .padding(5)
    }
}

/// One capture, large, to look at before choosing: step through them, share it, make it the
/// cover or remove it.
private struct ScreenshotPreview: View {
    let captures: [(name: String, url: URL)]
    let shared: [String]
    let automatic: Set<String>
    @State var index: Int
    let setShared: ([String]) -> Void
    let remove: (String) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let capture = captures[min(index, captures.count - 1)]
        let position = shared.firstIndex(of: capture.name)
        VStack(spacing: 10) {
            Thumbnail(url: capture.url)
                .aspectRatio(contentMode: .fit)
                .frame(width: 900, height: 506)
                .background(Color.black)
                .pagingArrows(index: $index, count: captures.count)
            HStack {
                Button { index -= 1 } label: { Image(systemName: "chevron.left") }
                    .disabled(index == 0)
                    .keyboardShortcut(.leftArrow, modifiers: [])
                Text("#\(index + 1) of \(captures.count)\(automatic.contains(capture.name) ? " · taken automatically" : "")\(position.map { $0 == 0 ? " · cover" : " · shared as \($0 + 1)" } ?? "")")
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                Button { index += 1 } label: { Image(systemName: "chevron.right") }
                    .disabled(index >= captures.count - 1)
                    .keyboardShortcut(.rightArrow, modifiers: [])
                Spacer()
                Button("Remove") {
                    remove(capture.name)
                    dismiss()
                }
                Button(position == nil ? "Share" : "Stop Sharing") {
                    if position == nil {
                        if shared.count < CommunityMedia.maxSharedScreenshots { setShared(shared + [capture.name]) } else { NSSound.beep() }
                    } else {
                        setShared(shared.filter { $0 != capture.name })
                    }
                }
                Button("Make Cover") { setShared([capture.name] + shared.filter { $0 != capture.name }) }
                    .disabled(position == 0)
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(14)
    }
}
