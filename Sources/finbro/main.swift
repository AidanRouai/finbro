import AppKit
import FinbroCore
import SwiftUI

/// Borderless windows refuse keyboard focus by default, which would break the controls.
final class WidgetPanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let model = AppModel(demo: CommandLine.arguments.contains("--demo"))
    private var panel: WidgetPanel!
    private var settings: NSWindow?
    private var status: NSStatusItem!
    private var timer: Timer?

    func applicationDidFinishLaunching(_ n: Notification) {
        NSApp.mainMenu = editMenu()
        makePanel()
        makeStatusItem()
        model.openSettings = { [weak self] in self?.showSettings() }
        model.tick()
        timer = Timer.scheduledTimer(withTimeInterval: 300, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.model.tick() }
        }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(10)) // Let Wi-Fi reconnect.
                self?.model.tick()
            }
        }
    }

    func applicationShouldHandleReopen(_ s: NSApplication, hasVisibleWindows: Bool) -> Bool {
        panel.orderFrontRegardless()
        return false
    }

    private func makePanel() {
        panel = WidgetPanel(contentRect: NSRect(origin: .zero, size: widgetSize),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.contentView = NSHostingView(rootView: WidgetView(model: model))
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.isMovableByWindowBackground = true
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        setOnTop(UserDefaults.standard.bool(forKey: "onTop"))
        if panel.setFrameUsingName("widget") {
            // The saved frame may be from a version with a different size. Keep its top-right corner.
            let f = panel.frame
            panel.setFrame(NSRect(x: f.maxX - widgetSize.width, y: f.maxY - widgetSize.height,
                                  width: widgetSize.width, height: widgetSize.height), display: false)
        } else if let s = NSScreen.main?.visibleFrame {
            panel.setFrameTopLeftPoint(NSPoint(x: s.maxX - widgetSize.width - 20, y: s.maxY - 20))
        }
        panel.setFrameAutosaveName("widget")
        panel.orderFrontRegardless()
    }

    /// Normally just above the desktop icons, so every ordinary window covers it.
    private func setOnTop(_ on: Bool) {
        panel.level = on ? .floating : NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopIconWindow)) + 1)
    }

    private func makeStatusItem() {
        status = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        status.button?.image = NSImage(systemSymbolName: "dollarsign.circle", accessibilityDescription: "finbro")
        let m = NSMenu()
        m.addItem(withTitle: "Show or Hide Widget", action: #selector(toggle), keyEquivalent: "").target = self
        m.addItem(withTitle: "Refresh Now", action: #selector(refresh), keyEquivalent: "").target = self
        m.addItem(withTitle: "Settings…", action: #selector(showSettings), keyEquivalent: ",").target = self
        m.addItem(.separator())
        m.addItem(withTitle: "Quit finbro", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        status.menu = m
    }

    @objc private func toggle() { panel.isVisible ? panel.orderOut(nil) : panel.orderFrontRegardless() }
    @objc private func refresh() { Task { await model.refresh() } }

    @objc private func showSettings() {
        if settings == nil {
            let w = NSWindow(contentViewController: NSHostingController(
                rootView: SettingsView(model: model) { [weak self] in self?.setOnTop($0) }))
            w.title = "finbro Settings"
            w.styleMask = [.titled, .closable]
            w.isReleasedWhenClosed = false
            w.center()
            settings = w
        }
        NSApp.activate(ignoringOtherApps: true)
        settings?.makeKeyAndOrderFront(nil)
    }

    /// Menu bar apps have no Edit menu, and without one ⌘V doesn't work in text fields.
    private func editMenu() -> NSMenu {
        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        edit.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        let main = NSMenu(), slot = NSMenuItem()
        main.addItem(NSMenuItem())
        slot.submenu = edit
        main.addItem(slot)
        return main
    }
}

/// Renders each tab with sample data to PNGs, for checking the design: finbro --render <folder>
@MainActor func render(to folder: URL) throws {
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let model = AppModel(demo: true)
    let over = AppModel(demo: true), unset = AppModel(demo: true)
    over.editPlan { $0.budget?.pay = 80 }
    unset.editPlan { $0.budget = nil }
    let views = Tab.allCases.map { ($0.rawValue.lowercased(), model, $0) }
        + [("budget-over", over, Tab.budget), ("budget-setup", unset, Tab.budget)]
    for look in [NSAppearance.Name.aqua, .darkAqua] {
        for (title, model, tab) in views {
            let w = NSWindow(contentRect: NSRect(origin: .zero, size: widgetSize), styleMask: .borderless, backing: .buffered, defer: false)
            w.appearance = NSAppearance(named: look)
            let v = NSHostingView(rootView: WidgetView(model: model, tab: tab))
            w.contentView = v
            v.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.2))
            let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds)!
            v.cacheDisplay(in: v.bounds, to: rep)
            let name = "\(title)-\(look == .aqua ? "light" : "dark").png"
            try rep.representation(using: .png, properties: [:])!.write(to: folder.appendingPathComponent(name))
        }
    }
}

MainActor.assumeIsolated {
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    let args = CommandLine.arguments
    if let i = args.firstIndex(of: "--render"), args.count > i + 1 {
        do { try render(to: URL(fileURLWithPath: args[i + 1])); exit(0) }
        catch { print(error.localizedDescription); exit(1) }
    }
    let delegate = AppDelegate()
    app.delegate = delegate
    withExtendedLifetime(delegate) { app.run() }
}
