import AppKit
import SwiftUI

// Menu bar icon: left click opens the mixer popup, right click (or Ctrl + click) opens the menu.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let model = MixerModel()
    private let popover = NSPopover()
    private var statusItem: NSStatusItem?
    private var overridesWindow: NSWindow?

    func applicationDidFinishLaunching(_ notification: Notification) {
        setUpPopover()
        setUpStatusItem()
    }

    // MARK: - Setup

    private func setUpPopover() {
        let rootView = MixerView().environmentObject(model)
        let hostingController = NSHostingController(rootView: rootView)
        hostingController.sizingOptions = .preferredContentSize

        popover.contentViewController = hostingController
        popover.behavior = .transient
        popover.animates = true
    }

    private func setUpStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)

        if let button = item.button {
            button.image = NSImage(systemSymbolName: "slider.vertical.3", accessibilityDescription: "AudioBlender")
            button.image?.isTemplate = true
            button.target = self
            button.action = #selector(statusItemClicked(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }

        statusItem = item
    }

    // MARK: - Clicks

    @objc private func statusItemClicked(_ button: NSStatusBarButton) {
        if isRightClick(NSApp.currentEvent) {
            showContextMenu(from: button)
        } else {
            togglePopover(from: button)
        }
    }

    private func isRightClick(_ event: NSEvent?) -> Bool {
        guard let event else { return false }

        let isRightMouse = event.type == .rightMouseUp
        let isControlClick = event.modifierFlags.contains(.control)
        return isRightMouse || isControlClick
    }

    private func togglePopover(from button: NSStatusBarButton) {
        if popover.isShown {
            popover.performClose(nil)
            return
        }

        model.checkCapturePermission()
        NSApp.activate()
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        popover.contentViewController?.view.window?.makeKey()
    }

    // MARK: - Context menu

    private func showContextMenu(from button: NSStatusBarButton) {
        popover.performClose(nil)

        let menu = NSMenu()
        menu.addItem(makeOverridesItem())
        menu.addItem(makeResetItem())
        menu.addItem(.separator())
        menu.addItem(makeLaunchAtLoginItem())
        menu.addItem(.separator())
        menu.addItem(makeQuitItem())

        let belowButton = NSPoint(x: 0, y: button.bounds.height + 4)
        menu.popUp(positioning: nil, at: belowButton, in: button)
    }

    private func makeOverridesItem() -> NSMenuItem {
        let item = NSMenuItem(title: "Volume Overrides…", action: #selector(showOverridesWindow), keyEquivalent: "o")
        item.image = NSImage(systemSymbolName: "slider.horizontal.3", accessibilityDescription: nil)
        item.target = self
        return item
    }

    private func makeResetItem() -> NSMenuItem {
        let item = NSMenuItem(title: "Reset All to 100 %", action: #selector(resetAllVolumes), keyEquivalent: "r")
        item.image = NSImage(systemSymbolName: "arrow.counterclockwise", accessibilityDescription: nil)
        item.target = self
        return item
    }

    private func makeLaunchAtLoginItem() -> NSMenuItem {
        let item = NSMenuItem(title: "Launch at Login", action: #selector(toggleLaunchAtLogin), keyEquivalent: "")
        item.state = model.launchAtLogin ? .on : .off
        item.target = self
        return item
    }

    private func makeQuitItem() -> NSMenuItem {
        let item = NSMenuItem(title: "Quit AudioBlender", action: #selector(quitApp), keyEquivalent: "q")
        item.target = self
        return item
    }

    // MARK: - Menu actions

    @objc private func showOverridesWindow() {
        // A fresh window drops rows of apps that are back at 100 % since the last time.
        if overridesWindow?.isVisible != true {
            overridesWindow = makeOverridesWindow()
        }
        guard let window = overridesWindow else { return }

        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
    }

    private func makeOverridesWindow() -> NSWindow {
        let rootView = OverridesView().environmentObject(model)
        let hostingController = NSHostingController(rootView: rootView)
        hostingController.sizingOptions = .preferredContentSize

        let window = NSWindow(contentViewController: hostingController)
        window.title = "Volume Overrides"
        window.styleMask = [.titled, .closable]
        window.isReleasedWhenClosed = false
        window.center()
        return window
    }

    @objc private func resetAllVolumes() {
        model.resetAllVolumes()
    }

    @objc private func toggleLaunchAtLogin() {
        model.launchAtLogin.toggle()
    }

    @objc private func quitApp() {
        NSApp.terminate(nil)
    }
}
