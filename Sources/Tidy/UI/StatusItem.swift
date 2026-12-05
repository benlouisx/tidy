import AppKit
import SwiftUI

/// Tidy in the menu bar. Click: the Tidy panel drops down (switches, what's waiting, recent).
/// Right-click (or Control-click): a plain menu of things to do right now, Tidy Desktop first.
/// SwiftUI's MenuBarExtra can't tell the two clicks apart, so this is a regular status item with
/// its own panel and menu.
@MainActor
final class StatusItemController: NSObject, NSMenuDelegate, NSWindowDelegate {
    static let shared = StatusItemController()
    private var item: NSStatusItem?
    private var panel: StatusPanel?
    private var outsideClicks: Any?

    func install() {
        guard item == nil else { return }
        let it = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let b = it.button {
            b.image = Brand.menuBarImage
            b.setAccessibilityLabel("Tidy")
            b.target = self
            b.action = #selector(clicked(_:))
            b.sendAction(on: [.leftMouseDown, .rightMouseDown])
        }
        item = it
    }

    @objc private func clicked(_ sender: NSStatusBarButton) {
        let e = NSApp.currentEvent
        if e?.type == .rightMouseDown || e?.modifierFlags.contains(.control) == true {
            showMenu()
        } else {
            togglePanel()
        }
    }

    // MARK: right-click menu

    static func makeMenu() -> NSMenu {
        let m = NSMenu()
        m.addItem(DockMenuItem("Tidy Desktop") { AppModel.shared.tidyDesktopNow() })
        m.addItem(DockMenuItem("Tidy Downloads") { DownloadsNow.run() })
        m.addItem(DockMenuItem("Tidy Storage") { WindowManager.shared.showStorage() })
        m.addItem(DockMenuItem("Tidy Notes") { WindowManager.shared.showNotes() })
        m.addItem(DockMenuItem("Merge Finder Windows") { AppModel.shared.tidyWindows() })
        m.addItem(.separator())
        m.addItem(DockMenuItem("Quit Tidy") { NSApp.terminate(nil) })
        return m
    }

    private func showMenu() {
        closePanel()
        guard let it = item else { return }
        let m = Self.makeMenu()
        m.delegate = self
        // the system's own way to drop a menu from a status item (position, highlight, dark appearance)
        it.menu = m
        it.button?.performClick(nil)
    }

    nonisolated func menuDidClose(_ menu: NSMenu) {
        // the next left click opens the panel again, not the menu
        MainActor.assumeIsolated { item?.menu = nil }
    }

    // MARK: click panel

    private func togglePanel() {
        if let p = panel, p.isVisible { closePanel(); return }
        guard let button = item?.button, let bw = button.window else { return }
        let host = NSHostingController(rootView: PanelSurface { MenuContent().environment(AppModel.shared) })
        // measured once as it opens, then fixed: a window that keeps re-fitting its SwiftUI content can
        // loop AppKit's layout until it throws
        let fitted = host.view.fittingSize
        host.sizingOptions = []
        let p = StatusPanel(contentViewController: host)
        if fitted.width > 0 && fitted.height > 0 { p.setContentSize(fitted) }
        p.delegate = self
        panel = p
        let anchor = bw.convertToScreen(button.convert(button.bounds, to: nil))
        place(p, under: anchor)
        p.makeKeyAndOrderFront(nil)
        button.highlight(true)
        // a click anywhere else closes it, like a menu
        outsideClicks = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { _ in
            MainActor.assumeIsolated { StatusItemController.shared.closePanel() }
        }
    }

    /// Under the icon, its right edge kept on screen, 4 pt below the menu bar.
    private func place(_ p: NSPanel, under anchor: NSRect) {
        let size = p.frame.size
        let screen = NSScreen.screens.first { $0.frame.contains(anchor.origin) } ?? NSScreen.main
        let vf = screen?.visibleFrame ?? .zero
        var x = anchor.midX - 22
        x = min(x, vf.maxX - size.width - 6)
        x = max(x, vf.minX + 6)
        p.setFrameTopLeftPoint(NSPoint(x: x, y: anchor.minY - 4))
    }

    func closePanel() {
        if let m = outsideClicks { NSEvent.removeMonitor(m); outsideClicks = nil }
        panel?.orderOut(nil)
        panel = nil
        item?.button?.highlight(false)
    }

    nonisolated func windowDidResignKey(_ notification: Notification) {
        // opening Settings, a cleanup or another app closes it, as a menu bar panel does
        MainActor.assumeIsolated { closePanel() }
    }

    nonisolated func windowDidResize(_ notification: Notification) {
        // the content grew or shrank (Recent filled in): keep the top edge under the menu bar
        MainActor.assumeIsolated {
            guard let p = panel, let button = item?.button, let bw = button.window else { return }
            place(p, under: bw.convertToScreen(button.convert(button.bounds, to: nil)))
        }
    }
}

/// The drop-down's window: no title bar, takes typing without bringing Tidy's other windows forward.
final class StatusPanel: NSPanel {
    init(contentViewController vc: NSViewController) {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 330, height: 300),
                   styleMask: [.borderless, .nonactivatingPanel, .fullSizeContentView], backing: .buffered, defer: false)
        contentViewController = vc
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        level = .popUpMenu
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary, .ignoresCycle]
    }
    override var canBecomeKey: Bool { true }
    override func cancelOperation(_ sender: Any?) { StatusItemController.shared.closePanel() }
}

/// The menu material behind the panel's content, with the rounded corners of a menu bar panel.
struct PanelSurface<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View {
        content
            .background(MenuMaterial())
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.primary.opacity(0.1), lineWidth: 0.5))
    }
}

struct MenuMaterial: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let v = NSVisualEffectView()
        v.material = .menu
        v.blendingMode = .behindWindow
        v.state = .active
        return v
    }
    func updateNSView(_ v: NSVisualEffectView, context: Context) {}
}
