import AppKit
import ApplicationServices
import Carbon.HIToolbox

/// Closes duplicate Finder windows, then gathers the rest into one window with tabs.
/// Needs Automation permission for Finder (asked the first time). Merging into tabs also needs
/// Accessibility; without it the windows are laid out in a grid instead.
@MainActor
enum WindowTidier {
    static func closeWindows(_ ids: [Int]) {
        let list = ids.map(String.init).joined(separator: ", ")
        let src = """
        tell application "Finder"
            repeat with i in {\(list)}
                try
                    close (every Finder window whose id is (i as integer))
                end try
            end repeat
        end tell
        """
        var err: NSDictionary?
        NSAppleScript(source: src)?.executeAndReturnError(&err)
    }

    /// Presses Window > Merge All Windows in Finder through Accessibility.
    static func mergeAllWindows() -> Bool {
        guard let finder = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first else { return false }
        finder.activate()
        let app = AXUIElementCreateApplication(finder.processIdentifier)
        func attr(_ el: AXUIElement, _ name: String) -> AnyObject? {
            var v: CFTypeRef?
            return AXUIElementCopyAttributeValue(el, name as CFString, &v) == .success ? v : nil
        }
        func children(_ el: AXUIElement) -> [AXUIElement] { (attr(el, kAXChildrenAttribute) as? [AXUIElement]) ?? [] }
        func title(_ el: AXUIElement) -> String { (attr(el, kAXTitleAttribute) as? String) ?? "" }

        for _ in 0..<10 {
            if NSWorkspace.shared.frontmostApplication?.bundleIdentifier == "com.apple.finder" { break }
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        }
        guard let barObj = attr(app, kAXMenuBarAttribute) else { return false }
        let bar = barObj as! AXUIElement
        guard let windowMenu = children(bar).first(where: { title($0) == "Window" }), let menu = children(windowMenu).first else { return false }
        guard let item = children(menu).first(where: { title($0) == "Merge All Windows" }) else { return false }
        return AXUIElementPerformAction(item, kAXPressAction as CFString) == .success
    }

    /// One id per real window (tabs share their window's frame, so one tab stands for all).
    static func arrangeInGrid(ids: [Int], gap: CGFloat = 12) {
        let n = ids.count
        guard n > 0, let screen = NSScreen.screens.first else { return }
        let f = screen.frame, v = screen.visibleFrame
        // Finder bounds are top-left based
        let vx = v.minX, vy = f.maxY - v.maxY, vw = v.width, vh = v.height
        var cols = Int((Double(n) * Double(vw) / Double(vh) / 1.4).squareRoot().rounded(.up))
        cols = max(1, min(n, cols))
        let rows = Int((Double(n) / Double(cols)).rounded(.up))
        let cw = (vw - gap * CGFloat(cols + 1)) / CGFloat(cols)
        let ch = (vh - gap * CGFloat(rows + 1)) / CGFloat(rows)
        var bounds: [String] = []
        for i in 0..<n {
            let r = i / cols, c = i % cols
            let l = vx + gap + CGFloat(c) * (cw + gap), t = vy + gap + CGFloat(r) * (ch + gap)
            bounds.append("{\(Int(l)), \(Int(t)), \(Int(l + cw)), \(Int(t + ch))}")
        }
        let src = """
        set bs to {\(bounds.joined(separator: ", "))}
        set ids to {\(ids.map(String.init).joined(separator: ", "))}
        repeat with i from 1 to (count of ids)
            set wid to item i of ids
            set wb to item i of bs
            tell application "Finder"
                try
                    set bounds of (first Finder window whose id is wid) to wb
                end try
            end tell
        end repeat
        """
        var err: NSDictionary?
        NSAppleScript(source: src)?.executeAndReturnError(&err)
    }
}

/// A system-wide shortcut through Carbon, which needs no extra permission.
final class GlobalShortcut {
    private var ref: EventHotKeyRef?
    private var handler: EventHandlerRef?
    private static var actions: [UInt32: () -> Void] = [:]
    private static var nextID: UInt32 = 1
    private let id: UInt32

    init(keyCode: UInt32, control: Bool = false, option: Bool = false, command: Bool = false, shift: Bool = false, action: @escaping () -> Void) {
        id = GlobalShortcut.nextID
        GlobalShortcut.nextID += 1
        GlobalShortcut.actions[id] = action
        var mods: UInt32 = 0
        if control { mods |= UInt32(controlKey) }
        if option { mods |= UInt32(optionKey) }
        if command { mods |= UInt32(cmdKey) }
        if shift { mods |= UInt32(shiftKey) }

        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
            var hk = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
                              MemoryLayout<EventHotKeyID>.size, nil, &hk)
            GlobalShortcut.actions[hk.id]?()
            return noErr
        }, 1, &spec, nil, &handler)
        let hkID = EventHotKeyID(signature: OSType(0x5449_4459) /* TIDY */, id: id)
        RegisterEventHotKey(keyCode, mods, hkID, GetApplicationEventTarget(), 0, &ref)
    }

    deinit {
        if let ref { UnregisterEventHotKey(ref) }
        if let handler { RemoveEventHandler(handler) }
        GlobalShortcut.actions[id] = nil
    }
}
