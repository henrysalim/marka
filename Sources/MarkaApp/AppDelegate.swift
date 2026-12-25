import AppKit
import UniformTypeIdentifiers

public enum MarkaApplication {
    private static let delegate = AppDelegate()

    public static func run() {
        let app = NSApplication.shared
        app.setActivationPolicy(.regular)
        app.delegate = delegate
        app.mainMenu = MainMenu.build()
        app.run()
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    // Quit fully with the last window, so nothing stays in memory.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool { true }

    /// Catches file changes that arrived without a notification, on network volumes for example.
    func applicationDidBecomeActive(_ notification: Notification) {
        for case let document as MarkdownDocument in NSDocumentController.shared.documents { document.checkForExternalChange() }
    }

    @objc func zoomIn(_ sender: Any?) { Zoom.current += 0.1 }
    @objc func zoomOut(_ sender: Any?) { Zoom.current -= 0.1 }
    @objc func zoomReset(_ sender: Any?) { Zoom.current = 1 }

    @objc func makeDefault(_ sender: Any?) {
        guard let type = UTType(filenameExtension: "md") else { return }
        Task { @MainActor in
            let alert = NSAlert()
            do {
                try await NSWorkspace.shared.setDefaultApplication(at: Bundle.main.bundleURL, toOpen: type)
                alert.messageText = "Markdown files now open in Marka."
            } catch {
                alert.messageText = "The default app was not changed."
                alert.informativeText = "In Finder, select a .md file, choose File > Get Info, pick Marka under “Open with”, then click Change All.\n\n\(error.localizedDescription)"
            }
            alert.runModal()
        }
    }
}

enum MainMenu {
    static func build() -> NSMenu {
        let main = NSMenu()
        func menu(_ title: String, _ items: [NSMenuItem]) -> NSMenu {
            let holder = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            let menu = NSMenu(title: title)
            items.forEach(menu.addItem)
            holder.submenu = menu
            main.addItem(holder)
            return menu
        }
        func item(_ title: String, _ action: Selector?, _ key: String = "", _ mods: NSEvent.ModifierFlags = .command, tag: Int = 0) -> NSMenuItem {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
            item.keyEquivalentModifierMask = mods
            item.tag = tag
            return item
        }
        func submenu(_ title: String, _ items: [NSMenuItem]) -> NSMenuItem {
            let holder = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            holder.submenu = NSMenu(title: title)
            items.forEach(holder.submenu!.addItem)
            return holder
        }
        let line = { NSMenuItem.separator() }

        let services = submenu("Services", [])
        NSApp.servicesMenu = services.submenu
        _ = menu("Marka", [
            item("About Marka", #selector(NSApplication.orderFrontStandardAboutPanel(_:))),
            line(),
            item("Make Marka the Default for Markdown…", #selector(AppDelegate.makeDefault(_:))),
            line(), services, line(),
            item("Hide Marka", #selector(NSApplication.hide(_:)), "h"),
            item("Hide Others", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option]),
            item("Show All", #selector(NSApplication.unhideAllApplications(_:))),
            line(),
            item("Quit Marka", #selector(NSApplication.terminate(_:)), "q"),
        ])
        _ = menu("File", [
            item("New", #selector(NSDocumentController.newDocument(_:)), "n"),
            item("Open…", #selector(NSDocumentController.openDocument(_:)), "o"),
            // AppKit adds Open Recent below Open… by itself.
            line(),
            item("Close", #selector(NSWindow.performClose(_:)), "w"),
            item("Save…", #selector(NSDocument.save(_:)), "s"),
            item("Duplicate", #selector(NSDocument.duplicate(_:)), "s", [.command, .shift]),
            item("Rename…", #selector(NSDocument.rename(_:))),
            item("Move To…", #selector(NSDocument.move(_:))),
            item("Revert to Saved", #selector(NSDocument.revertToSaved(_:))),
            line(),
            item("Export as PDF…", #selector(DocumentWindowController.exportPDF(_:)), "e", [.command, .shift]),
            item("Print…", #selector(NSDocument.printDocument(_:)), "p"),
        ])
        _ = menu("Edit", [
            item("Undo", Selector(("undo:")), "z"),
            item("Redo", Selector(("redo:")), "z", [.command, .shift]),
            line(),
            item("Cut", #selector(NSText.cut(_:)), "x"),
            item("Copy", #selector(NSText.copy(_:)), "c"),
            item("Paste", #selector(NSText.paste(_:)), "v"),
            item("Delete", #selector(NSText.delete(_:))),
            item("Select All", #selector(NSText.selectAll(_:)), "a"),
            line(),
            submenu("Find", [
                item("Find…", #selector(DocumentWindowController.showFind(_:)), "f", tag: NSTextFinder.Action.showFindInterface.rawValue),
                item("Find and Replace…", #selector(NSTextView.performTextFinderAction(_:)), "f", [.command, .option], tag: NSTextFinder.Action.showReplaceInterface.rawValue),
                item("Find Next", #selector(DocumentWindowController.findAgain(_:)), "g", tag: NSTextFinder.Action.nextMatch.rawValue),
                item("Find Previous", #selector(DocumentWindowController.findAgain(_:)), "g", [.command, .shift], tag: NSTextFinder.Action.previousMatch.rawValue),
            ]),
        ])
        _ = menu("Format", [
            item("Bold", #selector(DocumentWindowController.toggleBoldText(_:)), "b"),
            item("Italic", #selector(DocumentWindowController.toggleItalicText(_:)), "i"),
            item("Code", #selector(DocumentWindowController.toggleCodeText(_:)), "k", [.command, .shift]),
            item("Link", #selector(DocumentWindowController.insertLinkText(_:)), "k"),
            line(),
            item("Insert Image…", #selector(DocumentWindowController.insertImage(_:)), "i", [.command, .shift]),
        ])
        let mode = #selector(DocumentWindowController.changeMode(_:))
        _ = menu("View", [
            item("Preview", mode, "1", tag: ViewMode.preview.rawValue),
            item("Split", mode, "2", tag: ViewMode.split.rawValue),
            item("Editor", mode, "3", tag: ViewMode.editor.rawValue),
            line(),
            item("Zoom In", #selector(AppDelegate.zoomIn(_:)), "+"),
            item("Zoom Out", #selector(AppDelegate.zoomOut(_:)), "-"),
            item("Actual Size", #selector(AppDelegate.zoomReset(_:)), "0"),
            line(),
            item("Enter Full Screen", #selector(NSWindow.toggleFullScreen(_:)), "f", [.command, .control]),
        ])
        NSApp.windowsMenu = menu("Window", [
            item("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m"),
            item("Zoom", #selector(NSWindow.performZoom(_:))),
            line(),
            item("Bring All to Front", #selector(NSApplication.arrangeInFront(_:))),
        ])
        return main
    }
}
