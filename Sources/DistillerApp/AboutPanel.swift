import AppKit
import DistillerCore
import DistillerCommunity

/// Distiller ▸ About Distiller: the standard panel with credits saying what Distiller is, where
/// its website, wiki, source and recipes are (from the repository this build updates from, so
/// forks point at themselves), this Mac, the command-line tool's state and the licences.
@MainActor
enum AboutPanel {
    static func show(model: AppModel) {
        var options: [NSApplication.AboutPanelOptionKey: Any] = [.credits: credits(model: model)]
        if let copyright = Bundle.main.object(forInfoDictionaryKey: "NSHumanReadableCopyright") as? String {
            options[NSApplication.AboutPanelOptionKey(rawValue: "Copyright")] = copyright
        }
        NSApp.activate()
        NSApp.orderFrontStandardAboutPanel(options: options)
    }

    static func credits(model: AppModel) -> NSAttributedString {
        let text = NSMutableAttributedString()
        let centred = NSMutableParagraphStyle()
        centred.alignment = .center
        centred.paragraphSpacing = 6
        let body: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: NSFont.smallSystemFontSize),
            .foregroundColor: NSColor.labelColor, .paragraphStyle: centred,
        ]
        let quiet = body.merging([.foregroundColor: NSColor.secondaryLabelColor]) { $1 }

        func line(_ string: String, _ attributes: [NSAttributedString.Key: Any] = body) {
            text.append(NSAttributedString(string: string + "\n", attributes: attributes))
        }
        func links(_ items: [(String, URL)]) {
            for (index, item) in items.enumerated() {
                if index > 0 { text.append(NSAttributedString(string: "  ·  ", attributes: quiet)) }
                text.append(NSAttributedString(string: item.0, attributes: body.merging([.link: item.1]) { $1 }))
            }
            text.append(NSAttributedString(string: "\n", attributes: body))
        }

        line("Windows games on your Mac with Wine, set up from recipes players share.")
        let community = CommunityRepository.default
        if let repository = AppUpdater.configuredRepository, let site = siteURL(for: repository) {
            links([("Website", site), ("Game Catalogue", site.appendingPathComponent("games/")),
                   ("Wiki", URL(string: "https://github.com/\(repository)/wiki")!)])
            links([("Source Code", URL(string: "https://github.com/\(repository)")!),
                   ("Recipes", community.webURL),
                   ("Report a Problem", URL(string: "https://github.com/\(repository)/issues")!)])
        } else {
            links([("Recipes", community.webURL)])
        }

        if let hardware = model.hardware { line("This Mac: \(hardware.summary)", quiet) }
        switch model.commandLineToolStatus {
        case .installed?: line("Command-line tool: distiller, in /usr/local/bin", quiet)
        case .notInstalled?: line("Command-line tool: not installed (Distiller ▸ Install Command-Line Tool…)", quiet)
        case .some: line("Command-line tool: needs repair (Distiller ▸ Repair Command-Line Tool…)", quiet)
        case nil: break
        }
        line("Distiller is open source under the MIT License. Wine (LGPL-2.1) and the graphics layers are separate downloads from their publishers, under their own licences; D3DMetal comes only from your own Game Porting Toolkit download. Wine is not a sandbox: Windows programs run with your permissions.", quiet)
        text.deleteCharacters(in: NSRange(location: text.length - 1, length: 1))
        return text
    }

    /// GitHub Pages' address for `owner/name`.
    static func siteURL(for repository: String) -> URL? {
        let parts = repository.split(separator: "/")
        guard parts.count == 2 else { return nil }
        return URL(string: "https://\(parts[0].lowercased()).github.io/\(parts[1])/")
    }
}
