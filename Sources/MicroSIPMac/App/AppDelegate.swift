import AppKit
import MicroSIPCore
import Observation
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    static weak var shared: AppDelegate?
    static var sharedContainer: AppContainer?
    static var openWindowHandler: ((String) -> Void)?
    static var openSettingsHandler: (() -> Void)?

    private var container: AppContainer?
    private var statusItem: NSStatusItem?
    private var statusDotView: NSView?
    private weak var mainWindow: NSWindow?
    private var incomingPanel: NSPanel?
    private var isObservationActive = false
    private var isShuttingDown = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        Self.shared = self
        applyDockIcon()

        let resolvedContainer = Self.sharedContainer ?? AppContainer()
        Self.sharedContainer = resolvedContainer
        self.container = resolvedContainer

        setupStatusItem()
        isObservationActive = true
        observePhoneState()

        Task { @MainActor in
            await resolvedContainer.phoneState.bootstrap()
        }
    }

    private func applyDockIcon() {
        if let icon = NSImage(named: NSImage.Name("AppIcon")) {
            NSApp.applicationIconImage = icon
        } else if let url = Bundle.main.url(forResource: "AppIcon", withExtension: "icns"),
                  let icon = NSImage(contentsOf: url) {
            NSApp.applicationIconImage = icon
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag {
            showMainWindow()
        }
        return true
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard !isShuttingDown else { return .terminateNow }
        guard let phoneState = container?.phoneState else { return .terminateNow }

        isShuttingDown = true
        isObservationActive = false
        incomingPanel?.orderOut(nil)

        Task { @MainActor in
            await phoneState.shutdown()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    func applicationWillTerminate(_ notification: Notification) {
        isObservationActive = false
        incomingPanel?.close()
        incomingPanel = nil
        if let statusItem {
            NSStatusBar.system.removeStatusItem(statusItem)
            self.statusItem = nil
        }
    }

    // MARK: - Window Coordination

    func registerMainWindow(_ window: NSWindow) {
        mainWindow = window
        if let alwaysOnTop = container?.phoneState.settings.alwaysOnTop {
            updateMainWindowLevel(alwaysOnTop: alwaysOnTop)
        }
    }

    func showMainWindow() {
        NSApp.activate()
        if let mainWindow {
            mainWindow.makeKeyAndOrderFront(nil)
        } else {
            Self.openWindowHandler?("main")
        }
    }

    func toggleMainWindow() {
        if let mainWindow, mainWindow.isVisible, NSApp.isActive {
            mainWindow.orderOut(nil)
        } else {
            showMainWindow()
        }
    }

    func openSipLogWindow() {
        NSApp.activate()
        Self.openWindowHandler?("sip-log")
    }

    func openSettingsWindow() {
        NSApp.activate()
        if let handler = Self.openSettingsHandler {
            handler()
        } else {
            NSApp.sendAction(Selector(("showSettingsWindow:")), to: nil, from: nil)
        }
    }

    // MARK: - Status Bar Setup

    private func setupStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: 28)
        statusItem = item

        guard let button = item.button else { return }
        button.imagePosition = .imageOnly
        button.target = self
        button.action = #selector(handleStatusItemClick(_:))
        button.sendAction(on: [.leftMouseUp, .rightMouseUp])

        let dot = NSView()
        dot.translatesAutoresizingMaskIntoConstraints = false
        dot.wantsLayer = true
        dot.layer?.cornerRadius = 3.5
        dot.layer?.borderWidth = 1.0
        dot.layer?.borderColor = NSColor.windowBackgroundColor.withAlphaComponent(0.85).cgColor
        dot.layer?.backgroundColor = NSColor.systemGray.cgColor
        button.addSubview(dot)

        NSLayoutConstraint.activate([
            dot.widthAnchor.constraint(equalToConstant: 7),
            dot.heightAnchor.constraint(equalToConstant: 7),
            dot.trailingAnchor.constraint(equalTo: button.trailingAnchor, constant: -3),
            dot.bottomAnchor.constraint(equalTo: button.bottomAnchor, constant: -3)
        ])
        statusDotView = dot
    }

    @objc private func handleStatusItemClick(_ sender: NSStatusBarButton) {
        let event = NSApp.currentEvent
        let isRightClick = event?.type == .rightMouseUp
            || (event?.modifierFlags.contains(.control) ?? false)

        if isRightClick {
            presentQuickMenu()
        } else {
            toggleMainWindow()
        }
    }

    private func presentQuickMenu() {
        guard let statusItem else { return }
        let menu = buildQuickMenu()
        statusItem.menu = menu
        statusItem.button?.performClick(nil)
        statusItem.menu = nil
    }

    private func buildQuickMenu() -> NSMenu {
        let menu = NSMenu(title: "MicroSIP")
        let phoneState = container?.phoneState

        let isMainVisible = mainWindow?.isVisible == true
        let toggleTitle = isMainVisible ? "Hide MicroSIP" : "Show MicroSIP"
        let toggleItem = NSMenuItem(
            title: toggleTitle,
            action: #selector(menuToggleMainWindow),
            keyEquivalent: ""
        )
        toggleItem.target = self
        menu.addItem(toggleItem)

        menu.addItem(.separator())

        // Switch Active Account submenu
        let accountMenuItem = NSMenuItem(title: "Active Account", action: nil, keyEquivalent: "")
        let accountSubmenu = NSMenu(title: "Active Account")

        let localOnlyItem = NSMenuItem(
            title: "Local Only",
            action: #selector(menuSelectAccount(_:)),
            keyEquivalent: ""
        )
        localOnlyItem.target = self
        localOnlyItem.representedObject = nil
        localOnlyItem.state = (phoneState?.activeAccountID == nil) ? .on : .off
        accountSubmenu.addItem(localOnlyItem)

        if let accounts = phoneState?.accounts, !accounts.isEmpty {
            accountSubmenu.addItem(.separator())
            for account in accounts {
                let item = NSMenuItem(
                    title: account.title,
                    action: #selector(menuSelectAccount(_:)),
                    keyEquivalent: ""
                )
                item.target = self
                item.representedObject = account.id
                item.state = (phoneState?.activeAccountID == account.id) ? .on : .off
                accountSubmenu.addItem(item)
            }
        }
        accountMenuItem.submenu = accountSubmenu
        menu.addItem(accountMenuItem)

        menu.addItem(.separator())

        let dndItem = NSMenuItem(
            title: "Do Not Disturb",
            action: #selector(menuToggleDND),
            keyEquivalent: ""
        )
        dndItem.target = self
        dndItem.state = (phoneState?.settings.dndEnabled == true) ? .on : .off
        menu.addItem(dndItem)

        let autoAnswerItem = NSMenuItem(
            title: "Auto-Answer",
            action: #selector(menuToggleAutoAnswer),
            keyEquivalent: ""
        )
        autoAnswerItem.target = self
        autoAnswerItem.state = (phoneState?.settings.autoAnswerEnabled == true) ? .on : .off
        menu.addItem(autoAnswerItem)

        menu.addItem(.separator())

        let logItem = NSMenuItem(
            title: "Open Live SIP Log",
            action: #selector(menuOpenSipLog),
            keyEquivalent: "l"
        )
        logItem.target = self
        menu.addItem(logItem)

        let settingsItem = NSMenuItem(
            title: "Settings…",
            action: #selector(menuOpenSettings),
            keyEquivalent: ","
        )
        settingsItem.target = self
        menu.addItem(settingsItem)

        menu.addItem(.separator())

        let quitItem = NSMenuItem(
            title: "Quit MicroSIP",
            action: #selector(menuQuit),
            keyEquivalent: "q"
        )
        quitItem.target = self
        menu.addItem(quitItem)

        return menu
    }

    // MARK: - Menu Actions

    @objc private func menuToggleMainWindow() {
        toggleMainWindow()
    }

    @objc private func menuSelectAccount(_ sender: NSMenuItem) {
        guard let phoneState = container?.phoneState else { return }
        let accountID = sender.representedObject as? UUID
        Task { @MainActor in
            await phoneState.selectAccount(accountID)
        }
    }

    @objc private func menuToggleDND() {
        guard let phoneState = container?.phoneState else { return }
        Task { @MainActor in
            await phoneState.toggleDND()
        }
    }

    @objc private func menuToggleAutoAnswer() {
        guard let phoneState = container?.phoneState else { return }
        Task { @MainActor in
            await phoneState.toggleAutoAnswer()
        }
    }

    @objc private func menuOpenSipLog() {
        openSipLogWindow()
    }

    @objc private func menuOpenSettings() {
        openSettingsWindow()
    }

    @objc private func menuQuit() {
        NSApp.terminate(nil)
    }

    // MARK: - Reactive State Observation

    private func observePhoneState() {
        guard isObservationActive, let phoneState = container?.phoneState else { return }

        withObservationTracking {
            let registrationState = phoneState.registrationState
            let dndEnabled = phoneState.settings.dndEnabled
            let autoAnswerEnabled = phoneState.settings.autoAnswerEnabled
            let activeCallCount = phoneState.activeCalls.count
            let incomingCall = phoneState.incomingCall
            let _ = phoneState.autoAnswerCountdown
            let alwaysOnTop = phoneState.settings.alwaysOnTop
            let accountTitle = phoneState.activeAccount?.title

            updateStatusItemAppearance(
                registrationState: registrationState,
                dndEnabled: dndEnabled,
                autoAnswerEnabled: autoAnswerEnabled,
                activeCallCount: activeCallCount,
                incomingCall: incomingCall,
                accountTitle: accountTitle
            )
            updateIncomingCallPanel(incomingCall: incomingCall)
            updateMainWindowLevel(alwaysOnTop: alwaysOnTop)
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                self?.observePhoneState()
            }
        }
    }

    private func updateStatusItemAppearance(
        registrationState: RegistrationState,
        dndEnabled: Bool,
        autoAnswerEnabled: Bool,
        activeCallCount: Int,
        incomingCall: CallSession?,
        accountTitle: String?
    ) {
        guard let button = statusItem?.button else { return }

        let symbolName: String
        let dotColor: NSColor

        if activeCallCount > 0 || incomingCall != nil {
            symbolName = "phone.badge.waveform.fill"
            dotColor = .systemOrange
        } else if dndEnabled {
            symbolName = "moon.fill"
            dotColor = .systemPurple
        } else {
            symbolName = "phone.fill"
            switch registrationState {
            case .registered:
                dotColor = .systemGreen
            case .registering:
                dotColor = .systemOrange
            case .failed:
                dotColor = .systemRed
            case .offline, .localOnly:
                dotColor = .systemGray
            }
        }

        let config = NSImage.SymbolConfiguration(pointSize: 13, weight: .medium)
        if let image = NSImage(systemSymbolName: symbolName, accessibilityDescription: "MicroSIP")?
            .withSymbolConfiguration(config) {
            image.isTemplate = true
            button.image = image
        }

        statusDotView?.layer?.backgroundColor = dotColor.cgColor

        var tooltipLines: [String] = []
        let header = accountTitle.map { "MicroSIP — \($0)" } ?? "MicroSIP — Local Only"
        tooltipLines.append(header)
        tooltipLines.append("Status: \(registrationState.label)")
        if activeCallCount > 0 {
            tooltipLines.append("Active Calls: \(activeCallCount)")
        }
        if let incomingCall {
            tooltipLines.append("Incoming: \(incomingCall.remoteDisplayName)")
        }
        var flags: [String] = []
        if dndEnabled { flags.append("DND") }
        if autoAnswerEnabled { flags.append("Auto-Answer") }
        if !flags.isEmpty {
            tooltipLines.append("Modes: \(flags.joined(separator: ", "))")
        }
        button.toolTip = tooltipLines.joined(separator: "\n")
    }

    private func updateMainWindowLevel(alwaysOnTop: Bool) {
        guard let mainWindow else { return }
        let desiredLevel: NSWindow.Level = alwaysOnTop ? .floating : .normal
        if mainWindow.level != desiredLevel {
            mainWindow.level = desiredLevel
        }
    }

    // MARK: - Floating Non-Activating Incoming Call Panel

    private func updateIncomingCallPanel(incomingCall: CallSession?) {
        if incomingCall != nil {
            let panel = ensureIncomingPanel()
            positionPanelTopRight(panel)
            if !panel.isVisible {
                panel.orderFrontRegardless()
            }
        } else if let panel = incomingPanel, panel.isVisible {
            panel.orderOut(nil)
        }
    }

    private func ensureIncomingPanel() -> NSPanel {
        if let existing = incomingPanel {
            return existing
        }

        let panelSize = NSSize(width: 340, height: 164)
        let panel = NSPanel(
            contentRect: NSRect(origin: .zero, size: panelSize),
            styleMask: [.nonactivatingPanel, .titled, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.isMovableByWindowBackground = true
        panel.hidesOnDeactivate = false
        panel.isFloatingPanel = true
        panel.becomesKeyOnlyIfNeeded = true
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        panel.standardWindowButton(.closeButton)?.isHidden = true
        panel.standardWindowButton(.miniaturizeButton)?.isHidden = true
        panel.standardWindowButton(.zoomButton)?.isHidden = true

        if let container {
            let rootView = IncomingCallPanelView()
                .environment(container.phoneState)
                .environment(container.logStore)
            let hostingController = NSHostingController(rootView: rootView)
            hostingController.sizingOptions = .preferredContentSize
            hostingController.view.wantsLayer = true
            hostingController.view.layer?.backgroundColor = NSColor.clear.cgColor
            panel.contentViewController = hostingController
        }

        incomingPanel = panel
        return panel
    }

    private func positionPanelTopRight(_ panel: NSPanel) {
        let screen = NSScreen.main ?? NSScreen.screens.first
        guard let visibleFrame = screen?.visibleFrame else { return }

        let size = panel.frame.size
        let margin: CGFloat = 16
        let origin = NSPoint(
            x: visibleFrame.maxX - size.width - margin,
            y: visibleFrame.maxY - size.height - margin
        )
        panel.setFrameOrigin(origin)
    }
}
