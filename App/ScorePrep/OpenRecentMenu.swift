import AppKit
import UniformTypeIdentifiers

/// Scans added to projects recently, newest first, saved in user defaults as bookmarks so they're
/// found again if moved. Listed under File ▸ Open Recent ▸ Scans.
@MainActor
final class RecentScans {
    static let shared = RecentScans()

    private static let key = "RecentScans"
    private static let maxCount = 20

    private struct Entry: Codable {
        var bookmark: Data?
        var path: String
    }

    private var entries: [Entry] {
        get {
            guard let data = UserDefaults.standard.data(forKey: Self.key) else { return [] }
            return (try? JSONDecoder().decode([Entry].self, from: data)) ?? []
        }
        set {
            UserDefaults.standard.set(try? JSONEncoder().encode(newValue), forKey: Self.key)
        }
    }

    /// Records scans that were just added to a project.
    func noteAdded(_ urls: [URL]) {
        var list = entries
        for url in urls {
            list.removeAll { $0.path == url.path }
            let bookmark = try? url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
            list.insert(Entry(bookmark: bookmark, path: url.path), at: 0)
        }
        entries = Array(list.prefix(Self.maxCount))
    }

    /// The recent scans that can still be found.
    var urls: [URL] {
        var seen = Set<String>()
        return entries.compactMap { entry -> URL? in
            var url: URL?
            if let bookmark = entry.bookmark {
                var stale = false
                url = try? URL(resolvingBookmarkData: bookmark, options: [.withoutUI], relativeTo: nil,
                               bookmarkDataIsStale: &stale)
            }
            if url.map({ !FileManager.default.fileExists(atPath: $0.path) }) ?? true {
                url = URL(fileURLWithPath: entry.path)
            }
            guard let url, FileManager.default.fileExists(atPath: url.path),
                  seen.insert(url.standardizedFileURL.path).inserted else { return nil }
            return url
        }
    }

    func clear() {
        entries = []
    }
}

/// File ▸ Open Recent in two sections, modelled on BBEdit's: "Projects" (the system's recent
/// documents) and "Scans" (`RecentScans`), each sorted by name, then Clear Menu. Choosing a scan
/// adds it to the project in the front window, or to a new project if none is open.
///
/// SwiftUI's document menu lists only documents, so this replaces the submenu of AppKit's Open
/// Recent item. It is put back whenever a menu opens, in case SwiftUI rebuilt the menu bar.
///
/// The submenu is kept filled in, not only filled when it opens: macOS leaves out an item whose
/// submenu is empty when its menu opens, so with no recent projects the whole Open Recent item
/// was missing from the File menu (Steve, 2026-12-17).
@MainActor
final class OpenRecentMenu: NSObject, NSMenuDelegate {
    static let shared = OpenRecentMenu()

    private let menu = NSMenu(title: "Open Recent")

    func install() {
        menu.delegate = self
        menu.autoenablesItems = false
        NotificationCenter.default.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil,
                                               queue: .main) { _ in
            MainActor.assumeIsolated {
                OpenRecentMenu.shared.attach()
                OpenRecentMenu.shared.rebuild()
            }
        }
        attach()
        rebuild()
    }

    /// Puts this menu in place of AppKit's Open Recent submenu (the one with Clear Menu).
    func attach() {
        for top in NSApp.mainMenu?.items ?? [] {
            for item in top.submenu?.items ?? [] {
                guard let submenu = item.submenu, submenu !== menu else { continue }
                if submenu.items.contains(where: { $0.action == #selector(NSDocumentController.clearRecentDocuments(_:)) }) {
                    item.submenu = menu
                }
            }
        }
    }

    // MARK: Building the menu

    func menuNeedsUpdate(_ menu: NSMenu) {
        rebuild()
    }

    /// Fills the menu with the current recent projects and scans; always at least Clear Menu.
    func rebuild() {
        menu.removeAllItems()
        let projects = NSDocumentController.shared.recentDocumentURLs
            .filter { FileManager.default.fileExists(atPath: $0.path) }
        let scans = RecentScans.shared.urls
        if !projects.isEmpty {
            addSection("Projects", icon: NSWorkspace.shared.icon(for: .scorePrepProject), urls: projects,
                       action: #selector(openProject(_:)))
        }
        if !scans.isEmpty {
            if !projects.isEmpty { menu.addItem(.separator()) }
            addSection("Scans", icon: NSWorkspace.shared.icon(for: .pdf), urls: scans,
                       action: #selector(addScan(_:)))
        }
        if !menu.items.isEmpty { menu.addItem(.separator()) }
        let clear = NSMenuItem(title: "Clear Menu", action: #selector(clearMenu(_:)), keyEquivalent: "")
        clear.target = self
        clear.isEnabled = !projects.isEmpty || !scans.isEmpty
        menu.addItem(clear)
    }

    /// A header with an icon, then the files sorted by name. A name that appears more than once
    /// is followed by its folder, as BBEdit does.
    private func addSection(_ title: String, icon: NSImage, urls: [URL], action: Selector) {
        let header = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        icon.size = NSSize(width: 16, height: 16)
        header.image = icon
        header.isEnabled = false
        menu.addItem(header)

        let names = urls.map(\.lastPathComponent)
        let repeated = Set(names.filter { name in names.count(where: { $0 == name }) > 1 })
        let sorted = urls.sorted {
            let order = $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent)
            return order == .orderedSame ? $0.path < $1.path : order == .orderedAscending
        }
        for url in sorted {
            let item = NSMenuItem(title: url.lastPathComponent, action: action, keyEquivalent: "")
            item.target = self
            item.representedObject = url
            item.indentationLevel = 1
            item.toolTip = (url.path as NSString).abbreviatingWithTildeInPath
            if repeated.contains(url.lastPathComponent) {
                item.attributedTitle = Self.titleWithFolder(url)
            }
            menu.addItem(item)
        }
    }

    /// "name — 📁 ~/its/folder", with the folder icon drawn inline.
    private static func titleWithFolder(_ url: URL) -> NSAttributedString {
        let font = NSFont.menuFont(ofSize: 0)
        let attributes: [NSAttributedString.Key: Any] = [.font: font]
        let title = NSMutableAttributedString(string: url.lastPathComponent + " — ", attributes: attributes)
        let folderIcon = NSWorkspace.shared.icon(for: .folder)
        let side = font.pointSize
        folderIcon.size = NSSize(width: side, height: side)
        let attachment = NSTextAttachment()
        attachment.image = folderIcon
        attachment.bounds = CGRect(x: 0, y: font.descender / 2, width: side, height: side)
        title.append(NSAttributedString(attachment: attachment))
        let folder = (url.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath
        title.append(NSAttributedString(string: " " + folder, attributes: attributes))
        return title
    }

    // MARK: Actions

    @objc private func openProject(_ sender: NSMenuItem) {
        guard let url = sender.representedObject as? URL else { return }
        NSDocumentController.shared.openDocument(withContentsOf: url, display: true) { _, _, error in
            if let error { NSApp.presentError(error) }
        }
    }

    @objc private func addScan(_ sender: NSMenuItem) {
        guard let url = sender.representedObject as? URL else { return }
        ProjectWindows.shared.addScansToFrontProject([url])
    }

    @objc private func clearMenu(_ sender: NSMenuItem) {
        NSDocumentController.shared.clearRecentDocuments(nil)
        RecentScans.shared.clear()
    }
}
