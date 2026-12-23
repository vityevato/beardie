//
//  AppDelegate.swift
//  Beardie
//
//  Created by Tyler Rhodes on 12/8/13.
//  Copyright (c) 2013 Tyler Rhodes / Jose Falcon. All rights reserved.
//

import AppKit
import ApplicationServices
import CocoaLumberjackSwift
import Foundation
import UserNotifications

private let volumeRelaxingTimeout: TimeInterval = 2

private enum SwitchPlayerDirection {
    case next
    case previous
}

private struct StatusMenuEntry {
    let title: String
    let tab: TabAdapter
}

@objc(AppDelegate)
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate, NSMenuItemValidation, BeardedSpiceHostAppProtocol {

    @IBOutlet var statusMenu: NSMenu!

    @objc let workingQueue = DispatchQueue(label: "com.beardedspice.working.serial")

    @objc var activeApp: BSActiveTab?

    private var statusMenuCount = 0
    private var playingTabs: [TabAdapter] = []
    /// Player order owned by the working queue. Selection and player rotation
    /// use this snapshot instead of reading the AppKit status menu off-main.
    private var orderedPlayerTabs: [TabAdapter] = []

    private var preferencesWindowControllerStorage: NSWindowController?

    private var connectionToService: NSXPCConnection?
    private var connectionGeneration: UInt = 0
    private var terminating = false
    private var readyToTerminate = false

    private var sonosRoomsController: SonosRoomsController?
    private var AXAPIEnabled = false
    private var accessibilityApiEnabled = false

    private var volumeButtonLastPressed = Date()
    private var updater: AppUpdater?
    private var watchdog: Process?

    deinit {
        removeSystemEventsCallback()
    }

    #if DEBUG
    /// Debug-only command bridge for local E2E runs. Enabled with
    /// `-BeardieDebugCommands YES`; never registered in Release builds.
    @objc func debugCommand(_ notification: Notification) {
        guard let command = notification.object as? String else {
            return
        }
        DDLogInfo("Debug command: \(command)")

        if command == "toggle" {
            playPauseToggle()
        } else if command == "next" {
            nextTrack()
        } else if command == "previous" {
            previousTrack()
        } else if command == "favorite" {
            favorite()
        } else if command == "pauseOthers" {
            let result = CommandRouter.shared.pauseOthers(except: activeApp)
            DDLogInfo("Debug pauseOthers result: \(result ? "YES" : "NO")")
        } else if command == "logState" {
            NowPlayingCoordinator.logCurrentState()
        } else if command.hasPrefix("target:") {
            let parts = command.components(separatedBy: ":")
            if parts.count >= 3 {
                let bundleIdentifier = parts[1]
                let mediaCommand = Int(parts[2]) ?? 0
                let hold = parts.count >= 4 ? (Double(parts[3]) ?? 0.25) : 0.25
                workingQueue.async {
                    let result = NowPlayingCoordinator.debugSendCommand(
                        to: bundleIdentifier,
                        command: mediaCommand,
                        hold: hold
                    )
                    DDLogInfo(
                        "Debug target \(bundleIdentifier) command=\(mediaCommand) "
                            + "hold=\(String(format: "%.2f", hold)) result=\(result ? "YES" : "NO")"
                    )
                }
            }
        }
    }
    #endif

    /////////////////////////////////////////////////////////////////////////
    // MARK: Application Delegates
    /////////////////////////////////////////////////////////////////////////

    func applicationWillFinishLaunching(_ notification: Notification) {
        if let path = Bundle.main.path(forResource: "Defaults", ofType: "plist"),
           let appDefaults = NSDictionary(contentsOfFile: path) as? [String: Any] {
            UserDefaults.standard.register(defaults: appDefaults)
        }

        volumeButtonLastPressed = Date()

        let center = NotificationCenter.default
        center.addObserver(
            self,
            selector: #selector(prefChanged(_:)),
            name: Notification.Name(rawValue: GeneralPreferencesAutoPauseChangedNoticiation),
            object: nil
        )
        center.addObserver(
            self,
            selector: #selector(shortcutsDidChange(_:)),
            name: .BSShortcutsDidChange,
            object: nil
        )
        center.addObserver(
            self,
            selector: #selector(shortcutRecordingDidChange(_:)),
            name: .BSShortcutRecordingDidChange,
            object: nil
        )
        center.addObserver(
            self,
            selector: #selector(controllerRegistryDidChange(_:)),
            name: ControllerRegistry.didChangeNotification,
            object: nil
        )

        setupSystemEventsCallback()

        activeApp = BSActiveTab()

        _ = newConnectionToControlService()
        BrowserBridgeService.startIfEnabled()

        #if DEBUG
        if UserDefaults.standard.bool(forKey: "BeardieDebugCommands") {
            DistributedNotificationCenter.default().addObserver(
                self,
                selector: #selector(debugCommand(_:)),
                name: Notification.Name(BS_BUNDLE_ID + ".debugCommand"),
                object: nil
            )
            DDLogInfo("Debug command notifications enabled")
        }
        #endif
    }

    override func awakeFromNib() {
        super.awakeFromNib()
        BSSharedResources.initLoggerForApp(withName: BS_BUNDLE_ID)

        UIController.statusBarMenu = StatusBarMenu(statusMenu)

        // Get initial count of menu items
        statusMenuCount = statusMenu.items.count

        // check accessibility enabled
        checkAccessibilityTrusted()

        resetStatusMenu(menuItemCount: 0)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        DDLogInfo("Info: \(String(describing: notification.userInfo))")

        UserNotifications.singleton.setUp(handler: { [weak self] category in
            if category == .trackInfo {
                self?.activatePlayingTab()
            }
        })

        sonosRoomsController = SonosRoomsController.singleton
        ControllerRegistry.shared.refreshDiscovery()

        updater = AppUpdater()

        repairLaunchAtLogin()
        firstRunInstall()

        // Show preferences window on start if status bar item is hidden
        if UserDefaults.standard.bool(forKey: StatusBarMenu.BSHideStatusItem),
           ProcessInfo.processInfo.environment[BS_LAUNCHER_BUNDLE_ID] == nil {
            openPreferences(self)
        }
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        // A local-network permission can be granted while Beardie is in the
        // background (System Settings). Restart Sonos discovery on every return
        // to the app so the rooms appear without a relaunch.
        sonosRoomsController?.refresh()
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        DDLogInfo("App should terminate request.")
        terminating = true
        ControllerRegistry.shared.flush()
        BrowserBridgeService.stopIfRunning()

        if readyToTerminate {
            return .terminateNow
        }

        let exitBlock: () -> Void = {
            DispatchQueue.main.async {
                self.readyToTerminate = true
                NSApp.terminate(self)
                DDLogInfo("App ready for terminating.")
            }
        }

        let stopControllerService: () -> Void = {
            if let connection = self.connectionToService {
                let proxy = connection.remoteObjectProxy as? BeardedSpiceControllersProtocol
                proxy?.prepareForClosingConnection(completion: {
                    self.invalidateControlServiceConnection()
                    exitBlock()
                })

                self.workingQueue.asyncAfter(deadline: .now() + COMMAND_EXEC_TIMEOUT) {
                    self.invalidateControlServiceConnection()
                    exitBlock()
                }
            } else {
                exitBlock()
            }
        }

        DispatchQueue.global(qos: .userInteractive).async {
            stopControllerService()
        }

        return .terminateCancel
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if NSApp.activationPolicy() != .accessory {
            return true
        }
        if UserDefaults.standard.bool(forKey: StatusBarMenu.BSHideStatusItem) {
            openPreferences(self)
        } else {
            UIController.statusBarMenu?.open()
        }

        return false
    }

    private func firstRunInstall() {
        guard accessibilityApiEnabled,
              UserDefaults.standard.bool(forKey: BeardedSpiceFirstRun)
        else {
            return
        }

        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = BSLocalizedString("fistrun-open-preference-title", "")
        alert.informativeText = BSLocalizedString("fistrun-open-preference-text", "")
        alert.addButton(withTitle: BSLocalizedString("fistrun-open-preferences-button-title", "Button title"))
        alert.addButton(withTitle: BSLocalizedString("cancel-button-title", "Button title"))

        UIController.windowWillBeVisible(alert, completion: { [weak self] in
            if alert.runModal() == .alertFirstButtonReturn {
                self?.openPreferences(self)
                if let preferences = self?.preferencesWindowController as? BSPreferencesWindowController {
                    _ = preferences.perform(
                        NSSelectorFromString("selectControllerWithIdentifier:"),
                        with: String(describing: GeneralPreferencesViewController.self)
                    )
                }
            }

            UserDefaults.standard.set(false, forKey: BeardedSpiceFirstRun)
            UIController.removeWindow(alert)
        })
    }

    /////////////////////////////////////////////////////////////////////////
    // MARK: Delegate methods
    /////////////////////////////////////////////////////////////////////////

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        return NSApp.modalWindow == nil
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        workingQueue.async { [weak self] in
            guard let self else {
                return
            }
            self.autoSelectTabWithForceFocused(false)

            let selection = self.activeApp?.activeTab
            DispatchQueue.main.async { [weak self] in
                self?.setStatusMenuItemsStatus(selectedTab: selection)
            }
        }
    }

    func menuDidClose(_ menu: NSMenu) {
        DDLogDebug("menuDidClose")
        UIController.statusBarMenu?.didClose()
    }

    /////////////////////////////////////////////////////////////////////////
    // MARK: BeardedSpiceHostAppProtocol methods
    /////////////////////////////////////////////////////////////////////////

    @objc func playPauseToggle() {
        workingQueue.async { [weak self] in
            guard let self, let selection = self.activeApp else {
                return
            }
            self.autoSelectTabWithForceFocused(true)
            if !CommandRouter.shared.performToggle(with: selection) {
                selection.toggle()
            }
        }
    }

    @objc func nextTrack() {
        workingQueue.async { [weak self] in
            guard let self, let selection = self.activeApp else {
                return
            }
            self.autoSelectTabWithForceFocused(false)
            if !CommandRouter.shared.performNext(with: selection) {
                selection.next()
            }
        }
    }

    @objc func previousTrack() {
        workingQueue.async { [weak self] in
            guard let self, let selection = self.activeApp else {
                return
            }
            self.autoSelectTabWithForceFocused(false)
            if !CommandRouter.shared.performPrevious(with: selection) {
                selection.previous()
            }
        }
    }

    @objc func favorite() {
        workingQueue.async { [weak self] in
            guard let self, let selection = self.activeApp else {
                return
            }
            self.autoSelectTabWithForceFocused(false)
            if !CommandRouter.shared.performFavorite(with: selection) {
                selection.favorite()
            }
        }
    }

    @objc func activeTab() {
        workingQueue.async { [weak self] in
            guard let self else {
                return
            }
            self.refreshTabs(self)
            _ = self.setActiveTabShortcut()
        }
    }

    @objc func notification() {
        workingQueue.async { [weak self] in
            guard let self, let selection = self.activeApp else {
                return
            }
            self.autoSelectTabWithForceFocused(false)
            selection.showNotificationNow(usingFallback: true)
        }
    }

    @objc func activatePlayingTab() {
        workingQueue.async { [weak self] in
            guard let self, let selection = self.activeApp else {
                return
            }
            self.autoSelectTabWithForceFocused(false)
            selection.activatePlayingTab()
        }
    }

    @objc func playerNext() {
        switchPlayerWithDirection(.next)
    }

    @objc func playerPrevious() {
        switchPlayerWithDirection(.previous)
    }

    @objc func volumeUp(_ event: BS_XPCEvent?) {
        handleVolume(event: event, direction: .up)
    }

    @objc func volumeDown(_ event: BS_XPCEvent?) {
        handleVolume(event: event, direction: .down)
    }

    @objc func volumeMute(_ event: BS_XPCEvent?) {
        handleVolume(event: event, direction: .mute)
    }

    @objc func headphoneUnplug() {
        workingQueue.async { [weak self] in
            guard let self else {
                return
            }
            self.activeApp?.performUserLeave()
        }
    }

    /////////////////////////////////////////////////////////////////////////
    // MARK: Actions
    /////////////////////////////////////////////////////////////////////////

    @IBAction func checkForUpdates(_ sender: Any?) {
        updater?.checkForUpdates(sender ?? self)
    }

    @IBAction func openPreferences(_ sender: Any?) {
        UIController.windowWillBeVisible(preferencesWindowController.window) { [weak self] in
            guard let self else {
                return
            }
            self.preferencesWindowController.showWindow(self)
        }
    }

    @IBAction func clickAboutFromStatusMenu(_ sender: Any?) {
        UIController.windowWillBeVisible(NSApp) {
            NSApp.orderFrontStandardAboutPanel(sender)
            UIController.windowWillBeVisible(NSApp.windows.last, completion: {
                UIController.removeWindow(NSApp)
            })
        }
    }

    @objc func updateActiveTabFromMenuItem(_ sender: Any?) {
        let selectedTab = (sender as? NSMenuItem)?.representedObject as? TabAdapter
        workingQueue.async { [weak self] in
            guard let self else {
                return
            }
            self.activeApp?.updateActiveTab(selectedTab)
            let selection = self.activeApp?.activeTab
            DispatchQueue.main.async { [weak self] in
                self?.setStatusMenuItemsStatus(selectedTab: selection)
            }
        }
    }

    /////////////////////////////////////////////////////////////////////////
    // MARK: System Key Press Methods
    /////////////////////////////////////////////////////////////////////////

    private enum VolumeDirection {
        case up
        case down
        case mute
    }

    private func handleVolume(event: BS_XPCEvent?, direction: VolumeDirection) {
        guard UserDefaults.standard.bool(forKey: BeardedSpiceCustomVolumeControl) else {
            DispatchQueue.main.async { [weak self] in
                guard let self else {
                    return
                }
                self.sendEvent(event, orPressKey: self.keyType(for: direction))
            }
            return
        }

        workingQueue.async { [weak self] in
            guard let self else {
                return
            }
            self.autoSelectTabForVolumeButtons()
            var result = BSVolumeControlResult.notSupported
            let useSystemKey: Bool
            if let event, !event.keyPressed {
                useSystemKey = true
            } else {
                switch direction {
                case .up:
                    result = self.activeApp?.volumeUp() ?? .notSupported
                case .down:
                    result = self.activeApp?.volumeDown() ?? .notSupported
                case .mute:
                    result = self.activeApp?.volumeMute() ?? .notSupported
                }
                useSystemKey = (result == .notSupported)
            }

            if useSystemKey {
                DispatchQueue.main.async { [weak self] in
                    guard let self else {
                        return
                    }
                    self.sendEvent(event, orPressKey: self.keyType(for: direction))
                }
            } else {
                let windowType = self.convertVolumeResult(result)
                let title = self.activeApp?.displayName() ?? "BeardedSpice"
                BSVolumeWindowController.singleton().show(with: windowType, title: title)
            }
        }
    }

    private func keyType(for direction: VolumeDirection) -> UInt {
        switch direction {
        case .up:
            return UInt(NX_KEYTYPE_SOUND_UP)
        case .down:
            return UInt(NX_KEYTYPE_SOUND_DOWN)
        case .mute:
            return UInt(NX_KEYTYPE_MUTE)
        }
    }

    private func sendEvent(_ event: BS_XPCEvent?, orPressKey keytype: UInt) {
        if let event {
            if let cgEvent = event.nsEvent().cgEvent {
                cgEvent.post(tap: .cghidEventTap)
            }
            return
        }
        if let down = keyEvent(keytype: keytype, state: 0xA)?.cgEvent {
            down.post(tap: .cghidEventTap)
        }
        if let up = keyEvent(keytype: keytype, state: 0xB)?.cgEvent {
            up.post(tap: .cghidEventTap)
        }
    }

    private func keyEvent(keytype: UInt, state: UInt) -> NSEvent? {
        return NSEvent.otherEvent(
            with: .systemDefined,
            location: .zero,
            modifierFlags: NSEvent.ModifierFlags(rawValue: state << 2),
            timestamp: 0,
            windowNumber: 0,
            context: nil,
            subtype: 0x8,
            data1: Int((keytype << 16) | (state << 8)),
            data2: Int(SPPassthroughEventData2Value)
        )
    }

    /////////////////////////////////////////////////////////////////////////
    // MARK: Helper methods
    /////////////////////////////////////////////////////////////////////////

    private func playerTabs() -> [TabAdapter] {
        var tabs: [TabAdapter] = []
        tabs.append(contentsOf: NowPlayingBrowserTabs.tabs())
        tabs.append(contentsOf: NowPlayingNativeTabs.tabs())
        if let sonosRoomsController {
            tabs.append(contentsOf: sonosRoomsController.tabs.map { $0 as TabAdapter })
        }
        return tabs
    }

    @discardableResult
    private func setActiveTabShortcut() -> Bool {
        var result = false
        let exception = tryBlock { [self] in
            for tab in self.playerTabs() {
                if tab.frontmost() {
                    result = self.activeApp?.updateActiveTab(tab) ?? false
                    return
                }
            }
        }
        if let exception {
            DDLogError("Exception occured: \(exception)")
        }
        return result
    }

    /// Main-thread only. Updates the checkmark state from the selection snapshot
    /// captured on the working queue; it never waits for the working queue.
    @discardableResult
    private func setStatusMenuItemsStatus(selectedTab: TabAdapter?) -> Bool {
        autoreleasepool {
            let count = statusMenu.items.count
            for i in 0..<max(0, count - statusMenuCount) {
                guard let item = statusMenu.item(at: i) else {
                    continue
                }
                let tab = item.representedObject
                let isEqual: Bool
                if let selectedTab, let tab = tab as? TabAdapter {
                    isEqual = selectedTab.isEqual(tab)
                } else {
                    isEqual = false
                }
                item.state = isEqual ? .on : .off
            }
            return false
        }
    }

    @objc func controllerRegistryDidChange(_ notification: Notification) {
        workingQueue.async { [weak self] in
            guard let self else {
                return
            }
            NowPlayingCoordinator.sendExcludedBundleIdentifiers()
            if let selection = self.activeApp {
                let dropped = ControllerExclusion.dropExcludedActiveTab(
                    in: selection,
                    registry: ControllerRegistry.shared
                )
                if dropped {
                    // The excluded tab is already cleared without pause; select the
                    // next eligible player. With nothing left, activeTab stays nil.
                    self.autoSelectTabWithForceFocused(false)
                } else {
                    self.refreshTabs(self)
                }
            } else {
                self.refreshTabs(self)
            }

            let selectedTab = self.activeApp?.activeTab
            // Mark the menu on the next main-queue turn. The menu rebuild
            // scheduled by refreshTabs runs first because both enqueue on the
            // same serial working queue.
            DispatchQueue.main.async { [weak self] in
                self?.setStatusMenuItemsStatus(selectedTab: selectedTab)
            }
        }
    }

    /// Must be invoked on the working queue. Builds the player snapshot there
    /// and applies status-menu changes on the main queue asynchronously; it
    /// never dispatches synchronously to the main queue.
    private func refreshTabs(_ sender: Any?) {
        // Keep the Controllers registry current from the same events that rebuild
        // the player menu. The registry filters its own state so disabled rows
        // still refresh their lastSeen; source composition reads the exclusions.
        ControllerRegistry.shared.refreshDiscovery()
        DDLogDebug("Refreshing tabs...")
        autoreleasepool {
            var menuEntries: [StatusMenuEntry] = []
            playingTabs = []
            guard accessibilityApiEnabled else {
                orderedPlayerTabs = []
                applyStatusMenu(entries: [])
                return
            }

            let tabs = playerTabs()
            orderedPlayerTabs = tabs

            for tab in tabs {
                let exception = tryBlock {
                    let title = (tab.title() ?? "").trim(toLength: 40)
                    menuEntries.append(StatusMenuEntry(title: title, tab: tab))

                    // We define that local mac tabs have a priority under sonos tabs,
                    // so we prevent to add sonos tab into list of the playing tabs if
                    // exists any playing local tab
                    if tab is SonosTabAdapter && !self.playingTabs.isEmpty {
                        return
                    }

                    if tab.autoSelectable() && tab.isPlaying() {
                        self.playingTabs.append(tab)
                    }
                }
                if let exception {
                    DDLogError("Exception occured: \(exception)")
                }
            }
            if let activeTab = activeApp?.activeTab {
                if !tabs.contains(activeTab) {
                    activeApp?.activeTab = nil
                }
            }

            applyStatusMenu(entries: menuEntries)
        }
    }

    private func applyStatusMenu(entries: [StatusMenuEntry]) {
        DispatchQueue.main.async { [weak self] in
            guard let self else {
                return
            }
            let enabled = self.statusMenu.items.last.map { self.validateMenuItem($0) } ?? (NSApp.modalWindow == nil)
            let newItems: [NSMenuItem] = entries.compactMap { entry in
                let menuItem = NSMenuItem(
                    title: entry.title,
                    action: #selector(self.updateActiveTabFromMenuItem(_:)),
                    keyEquivalent: ""
                )
                menuItem.target = self
                menuItem.isEnabled = enabled
                menuItem.representedObject = entry.tab
                return menuItem
            }
            self.resetStatusMenu(menuItemCount: newItems.count)
            if !newItems.isEmpty {
                for item in newItems.reversed() {
                    self.statusMenu.insertItem(item, at: 0)
                }
            }
        }
    }

    /// Must be invoked on the working queue.
    private func autoSelectTabWithForceFocused(_ forceFocused: Bool) {
        // Native player state changes without Beardie commands; refresh the
        // MediaRemote client list before rebuilding the player cache.
        NowPlayingCoordinator.refreshForSelection()

        // Bridge playback can change without a media-element event (for example
        // SoundCloud uses only Media Session). Refresh every connected bridge
        // before rebuilding the player list, otherwise `playingTabs` and the
        // frontmost tab can both be stale.
        if BrowserBridgeService.hasActiveInstances() {
            DDLogInfo("Refreshing bridge state before player selection")
            BrowserBridgeService.refreshState()
        }

        refreshTabs(self)

        switch playingTabs.count {
        case 1:
            activeApp?.updateActiveTab(playingTabs[0])
        default:
            // try to set active tab to focus
            if (forceFocused || activeApp?.activeTab == nil) && setActiveTabShortcut() {
                return
            }

            if activeApp?.activeTab == nil, let tab = orderedPlayerTabs.first {
                // try to set active tab to first item of menu
                activeApp?.updateActiveTab(tab)
            }
        }
    }

    private func checkAccessibilityTrusted() {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        accessibilityApiEnabled = AXIsProcessTrustedWithOptions(options)
        DDLogInfo("AccessibilityApiEnabled \(accessibilityApiEnabled ? "YES" : "NO")")

        if !accessibilityApiEnabled {
            DispatchQueue.main.asyncAfter(deadline: .now() + COMMAND_EXEC_TIMEOUT) { [weak self] in
                self?.checkAXAPIEnabled()
            }
        }
    }

    private func checkAXAPIEnabled() {
        AXAPIEnabled = AXIsProcessTrusted()
        DDLogInfo("AXAPIEnabled \(AXAPIEnabled ? "YES" : "NO")")
        if AXAPIEnabled {
            let alert = NSAlert()
            alert.alertStyle = .critical
            alert.informativeText = BSLocalizedString("universal-access-granted-dialog-text", "Explanation that we need to restart app")
            alert.messageText = BSLocalizedString("universal-access-granted-dialog-title", "Title that we need to restart app")
            alert.addButton(withTitle: BSLocalizedString("universal-access-granted-dialog-restart-button-title", "Restart button"))
            alert.addButton(withTitle: BSLocalizedString("cancel-button-title", ""))

            UIController.windowWillBeVisible(alert, completion: { [weak self] in
                if alert.runModal() == .alertFirstButtonReturn {
                    self?.restartApp()
                }
                UIController.removeWindow(alert)
            })
        } else {
            DispatchQueue.main.asyncAfter(deadline: .now() + COMMAND_EXEC_TIMEOUT) { [weak self] in
                self?.checkAXAPIEnabled()
            }
        }
    }

    private func restartApp() {
        let pluginsPath = Bundle.main.builtInPlugInsPath ?? ""
        let restarterURL = URL(fileURLWithPath: pluginsPath).appendingPathComponent(BS_RESTARTER_NAME)
        let task = Process()
        task.executableURL = restarterURL
        task.arguments = [Bundle.main.bundlePath, String(getpid())]
        do {
            try task.run()
            watchdog = task
            DDLogInfo("(AAMaintenanceProcedures) Watchdog started.")
        } catch {
            DDLogError("(AAMaintenanceProcedures) Watchdog failed: \(error.localizedDescription)")
        }
        DispatchQueue.main.async {
            NSApplication.shared.terminate(self)
        }
    }

    private func setupSystemEventsCallback() {
        let workspaceCenter = NSWorkspace.shared.notificationCenter
        workspaceCenter.addObserver(
            self,
            selector: #selector(receiveSleepNote(_:)),
            name: NSWorkspace.willSleepNotification,
            object: nil
        )
        workspaceCenter.addObserver(
            self,
            selector: #selector(receiveWakeNote(_:)),
            name: NSWorkspace.didWakeNotification,
            object: nil
        )
        workspaceCenter.addObserver(
            self,
            selector: #selector(switchUserHandler(_:)),
            name: NSWorkspace.sessionDidResignActiveNotification,
            object: nil
        )
        workspaceCenter.addObserver(
            self,
            selector: #selector(activeUserHandler(_:)),
            name: NSWorkspace.sessionDidBecomeActiveNotification,
            object: nil
        )
    }

    private func removeSystemEventsCallback() {
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        DistributedNotificationCenter.default().removeObserver(self)
        NotificationCenter.default.removeObserver(self)
    }

    @objc var preferencesWindowController: NSWindowController {
        if preferencesWindowControllerStorage == nil {
            let generalViewController = GeneralPreferencesViewController()
            let shortcutsViewController = ShortcutsPreferencesViewController()
            let controllersViewController = ControllersPreferencesViewController()
            let controllers: [NSViewController] = [
                generalViewController,
                shortcutsViewController,
                controllersViewController
            ]

            let title = BSLocalizedString("Preferences", "Common title for Preferences window")
            let controller = BSPreferencesWindowController(viewControllers: controllers, title: title)
            controller.window?.toolbarStyle = .preference
            preferencesWindowControllerStorage = controller
        }
        return preferencesWindowControllerStorage!
    }

    private func switchPlayerWithDirection(_ direction: SwitchPlayerDirection) {
        workingQueue.async { [weak self] in
            guard let self else {
                return
            }
            autoreleasepool {
                self.autoSelectTabWithForceFocused(true)

                let size = self.orderedPlayerTabs.count
                if size < 2 {
                    return
                }

                var tab = self.orderedPlayerTabs[0]
                var prevTab = self.orderedPlayerTabs[size - 1]
                var nextTab = self.orderedPlayerTabs[1]

                for i in 0..<size {
                    if self.activeApp?.hasEqualTabAdapter(tab) == true {
                        if direction == .next {
                            self.activeApp?.updateActiveTab(nextTab)
                        } else {
                            self.activeApp?.updateActiveTab(prevTab)
                        }

                        UserNotifications.singleton.notify(
                            category: .playerRotation,
                            title: self.activeApp?.displayName() ?? "",
                            subtitle: nil,
                            body: self.activeApp?.title(),
                            imageUrl: nil
                        )
                        return
                    }
                    prevTab = tab
                    tab = nextTab
                    nextTab = (i < size - 2)
                        ? self.orderedPlayerTabs[i + 2]
                        : self.orderedPlayerTabs[0]
                }
            }
        }
    }

    /// Main-thread only.
    private func resetStatusMenu(menuItemCount: Int) {
        let count = statusMenu.items.count
        for _ in 0..<max(0, count - statusMenuCount) {
            statusMenu.removeItem(at: 0)
        }

        if menuItemCount == 0 {
            let title: String
            if accessibilityApiEnabled {
                title = BSLocalizedString("No applicable tabs open", "Title on empty menu")
            } else if AXAPIEnabled {
                title = BSLocalizedString("menu-need-restart-title", "Title on empty menu")
            } else {
                title = BSLocalizedString("menu-no-access-title", "Title on empty menu")
            }
            let item = statusMenu.insertItem(
                withTitle: title,
                action: nil,
                keyEquivalent: "",
                at: 0
            )
            item.isEnabled = false
        }
    }

    private func convertVolumeResult(_ volumeResult: BSVolumeControlResult) -> BSVWType {
        switch volumeResult {
        case .up:
            return .up
        case .down:
            return .down
        case .mute:
            return .mute
        case .unmute:
            return .unmute
        default:
            return .unavailable
        }
    }

    private func autoSelectTabForVolumeButtons() {
        if Date().timeIntervalSince(volumeButtonLastPressed) >= volumeRelaxingTimeout {
            autoSelectTabWithForceFocused(false)
        }
        volumeButtonLastPressed = Date()
    }

    private func repairLaunchAtLogin() {
        // We launch Controller of the "Launch at Login" in concurrent queue,
        // because probability exists of hanging app on obtaining list of the login items.
        DispatchQueue.global(qos: .userInitiated).async {
            if let loginItem = BSLaunchAtLogin(identifier: BS_LAUNCHER_BUNDLE_ID) {
                let shouldStart = UserDefaults.standard.bool(forKey: BeardedSpiceLaunchAtLogin)
                loginItem.startAtLogin = shouldStart
            }
        }
    }

    private func setNetworkTabsServicesEnabled(_ enabled: Bool) {
        if enabled {
            sonosRoomsController?.resume()
            sonosRoomsController?.refresh()
            DDLogInfo("Sonos services resumed")
        } else {
            sonosRoomsController?.pause()
            DDLogInfo("Sonos services paused")
        }
    }

    /////////////////////////////////////////////////////////////////////////
    // MARK: Notifications methods
    /////////////////////////////////////////////////////////////////////////

    // System notifications arrive on the main queue. Sleep/wake and session
    // handlers enqueue work on the serial working queue asynchronously: the
    // main queue must never wait for the working queue, because the working
    // queue synchronously calls AppKit/activation helpers that need the main
    // queue. A dispatch_sync from main here deadlocks as soon as a tab refresh
    // is in flight.
    @objc func receiveSleepNote(_ note: Notification) {
        workingQueue.async { [weak self] in
            guard let self else {
                return
            }
            self.activeApp?.performUserLeave()
            self.setNetworkTabsServicesEnabled(false)
        }
    }

    @objc func receiveWakeNote(_ note: Notification) {
        workingQueue.async { [weak self] in
            self?.setNetworkTabsServicesEnabled(true)
        }
    }

    @objc func switchUserHandler(_ note: Notification) {
        workingQueue.async { [weak self] in
            guard let self else {
                return
            }
            self.activeApp?.performUserLeave()
            self.setNetworkTabsServicesEnabled(false)
        }
    }

    @objc func activeUserHandler(_ note: Notification) {
        workingQueue.async { [weak self] in
            self?.setNetworkTabsServicesEnabled(true)
        }
    }

    @objc func prefChanged(_ notification: Notification) {
        if notification.name.rawValue == GeneralPreferencesAutoPauseChangedNoticiation {
            setHeadphonesListener()
        }
    }

    /////////////////////////////////////////////////////////////////////////
    // MARK: Shortcuts
    /////////////////////////////////////////////////////////////////////////

    @objc func shortcutsDidChange(_ notification: Notification) {
        resetShortcutsToControlService()
    }

    @objc func shortcutRecordingDidChange(_ notification: Notification) {
        let active = (notification.userInfo?[BSShortcutRecordingActiveKey] as? NSNumber)?.boolValue ?? false
        if let connection = connectionToService {
            let proxy = connection.remoteObjectProxy as? BeardedSpiceControllersProtocol
            proxy?.setShortcutsRegistrationEnabled(!active)
        }
    }

    /////////////////////////////////////////////////////////////////////////
    // MARK: Controller Service methods
    /////////////////////////////////////////////////////////////////////////

    @discardableResult
    private func newConnectionToControlService() -> Bool {
        invalidateControlServiceConnection()

        connectionGeneration &+= 1
        let generation = connectionGeneration

        let connection = NSXPCConnection(serviceName: BS_CONTROLLER_BUNDLE_ID)
        connection.remoteObjectInterface = NSXPCInterface(with: BeardedSpiceControllersProtocol.self)
        connection.exportedInterface = NSXPCInterface(with: BeardedSpiceHostAppProtocol.self)
        connection.exportedObject = self

        connection.interruptionHandler = { [weak self] in
            DispatchQueue.main.async {
                self?.controlServiceConnectionLost(generation: generation)
            }
        }
        connection.invalidationHandler = { [weak self] in
            DispatchQueue.main.async {
                self?.controlServiceConnectionLost(generation: generation)
            }
        }
        connectionToService = connection

        connection.resume()
        resetConnectionToControlService()
        NowPlayingCoordinator.start(connection: connection)
        return true
    }

    private func invalidateControlServiceConnection() {
        if let connection = connectionToService {
            connection.interruptionHandler = nil
            connection.invalidationHandler = nil
            connection.invalidate()
            if connectionToService === connection {
                connectionToService = nil
            }
        }
    }

    /// The controllers service died or its connection became invalid. Recreate
    /// the connection and rebind the Now Playing client so a restarted service
    /// gets its settings and runs the startup reset.
    private func controlServiceConnectionLost(generation: UInt) {
        if terminating || generation != connectionGeneration {
            return
        }

        DDLogError("Connection to the controllers service was lost; reconnecting")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            guard let self, !self.terminating, generation == self.connectionGeneration else {
                return
            }
            _ = self.newConnectionToControlService()
        }
    }

    private func resetConnectionToControlService() {
        resetShortcutsToControlService()
        refreshKeyTapBlackList()
        setHeadphonesListener()
    }

    private func resetShortcutsToControlService() {
        if Thread.isMainThread {
            sendShortcutsToControlService()
        } else {
            DispatchQueue.main.async { [weak self] in
                self?.sendShortcutsToControlService()
            }
        }
    }

    private func sendShortcutsToControlService() {
        let shortcuts = MainActor.assumeIsolated {
            BSShortcuts.shortcutDictionary()
        }

        if let connection = connectionToService {
            let proxy = connection.remoteObjectProxy as? BeardedSpiceControllersProtocol
            proxy?.setShortcuts(shortcuts)
        }
    }

    private func refreshKeyTapBlackList() {
        let keyTapBlackList = [Bundle.main.bundleIdentifier ?? ""]
        if let connection = connectionToService {
            let proxy = connection.remoteObjectProxy as? BeardedSpiceControllersProtocol
            proxy?.setMediaKeysSupportedApps(keyTapBlackList)
        }
        DDLogInfo("Refresh Key Tab Black List.")
    }

    private func setHeadphonesListener() {
        if let connection = connectionToService {
            let proxy = connection.remoteObjectProxy as? BeardedSpiceControllersProtocol
            proxy?.setPhoneUnplugActionEnabled(
                UserDefaults.standard.bool(forKey: BeardedSpiceRemoveHeadphonesAutopause)
            )
        }
    }

    /////////////////////////////////////////////////////////////////////////
    // MARK: AppleScript support
    /////////////////////////////////////////////////////////////////////////

    @objc func application(_ sender: NSApplication, delegateHandlesKey key: String) -> Bool {
        return key == "fullTitle"
    }

    @objc var fullTitle: String? {
        //Ok this is cheap, but we wanna force an update. This doesn't -quite- work either,
        //because the update is async, and we won't get the results back in time.
        //But at least they'll update -eventually-, so your next call will get something useful
        menuNeedsUpdate(statusMenu)
        return activeApp?.title()
    }
}
