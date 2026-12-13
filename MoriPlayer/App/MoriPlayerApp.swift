import SwiftUI

@main
struct MoriPlayerApp: App {
    @NSApplicationDelegateAdaptor(PlayerAppDelegate.self) private var appDelegate

    var body: some Scene {
        Settings { EmptyView() }
            .commands { PlayerCommands(coordinator: appDelegate.coordinator) }
    }
}

@MainActor
final class SettingsWindowController {
    private weak var coordinator: PlayerWindowCoordinator?
    private var window: NSWindow?

    init(coordinator: PlayerWindowCoordinator) {
        self.coordinator = coordinator
    }

    func show(relativeTo playerWindow: NSWindow?) {
        guard let coordinator else { return }
        let settings: NSWindow
        if let window {
            settings = window
        } else {
            settings = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 580, height: 620),
                                styleMask: [.titled, .closable], backing: .buffered, defer: false)
            // Configure Space placement before AppKit orders the window on screen.
            settings.collectionBehavior = [.managed, .fullScreenAuxiliary, .moveToActiveSpace]
            settings.isReleasedWhenClosed = false
            settings.contentViewController = NSHostingController(rootView:
                SettingsView(appearanceController: coordinator.appearanceController)
                    .background(SettingsWindowLevelBridge(coordinator: coordinator).frame(width: 0, height: 0)))
            settings.setContentSize(NSSize(width: 580, height: 620))
            settings.center()
            window = settings
        }

        if !settings.isVisible, let playerWindow, playerWindow.styleMask.contains(.fullScreen),
           let screen = playerWindow.screen {
            let frame = screen.visibleFrame
            settings.setFrameOrigin(NSPoint(x: frame.midX - settings.frame.width / 2,
                                            y: frame.midY - settings.frame.height / 2))
        }
        settings.title = L("设置…")
        settings.makeKeyAndOrderFront(nil)
    }
}

private struct SettingsWindowLevelBridge: NSViewRepresentable {
    weak var coordinator: PlayerWindowCoordinator?

    func makeNSView(context: Context) -> SettingsWindowLevelView {
        let view = SettingsWindowLevelView()
        view.coordinator = coordinator
        for name in [NSApplication.didBecomeActiveNotification, NSApplication.didResignActiveNotification] {
            NotificationCenter.default.addObserver(view, selector: #selector(SettingsWindowLevelView.updateLevel),
                                                   name: name, object: NSApp)
        }
        return view
    }

    func updateNSView(_ view: SettingsWindowLevelView, context: Context) {}
}

private final class SettingsWindowLevelView: NSView {
    weak var coordinator: PlayerWindowCoordinator?
    private var attentionTimer: Timer?
    private var shakeTimer: Timer?
    private var shakeOrigin: NSPoint?

    deinit { NotificationCenter.default.removeObserver(self) }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if let window {
            NotificationCenter.default.removeObserver(self, name: NSWindow.didBecomeKeyNotification, object: window)
            NotificationCenter.default.removeObserver(self, name: NSWindow.willCloseNotification, object: window)
            endSettings()
        }
        super.viewWillMove(toWindow: newWindow)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let window else { return }
        NotificationCenter.default.addObserver(self, selector: #selector(beginSettings),
                                               name: NSWindow.didBecomeKeyNotification, object: window)
        NotificationCenter.default.addObserver(self, selector: #selector(endSettings),
                                               name: NSWindow.willCloseNotification, object: window)
        beginSettings()
        updateLevel()
    }

    @objc private func beginSettings() {
        guard let window, window.isVisible, window.isKeyWindow else { return }
        coordinator?.beginSettings { [weak self] in self?.drawAttentionToSettings() }
    }

    private func drawAttentionToSettings() {
        guard let window, window.isVisible, coordinator?.settingsOpen == true else { return }
        NSApp.activate()
        if let sheet = window.attachedSheet {
            sheet.makeKeyAndOrderFront(nil)
            return
        }
        attentionTimer?.invalidate()
        window.level = .statusBar
        window.makeKeyAndOrderFront(nil)

        let timer = Timer(timeInterval: 0.65, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.endAttention() }
        }
        attentionTimer = timer
        RunLoop.main.add(timer, forMode: .common)
        shakeSettings()
    }

    private func endAttention() {
        attentionTimer?.invalidate()
        attentionTimer = nil
        updateLevel()
    }

    private func shakeSettings() {
        guard let window, shakeTimer == nil,
              !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        let origin = window.frame.origin
        shakeOrigin = origin
        let offsets: [CGFloat] = [-5, 5, -4, 3, -2, 0]
        let start = ProcessInfo.processInfo.systemUptime
        let timer = Timer(timeInterval: 0.03, repeats: true) { [weak self, weak window] _ in
            MainActor.assumeIsolated {
                guard let self, let window else { return }
                let step = Int((ProcessInfo.processInfo.systemUptime - start) / 0.03)
                if step >= offsets.count - 1 {
                    self.stopShake()
                } else {
                    window.setFrameOrigin(NSPoint(x: origin.x + offsets[step], y: origin.y))
                }
            }
        }
        shakeTimer = timer
        window.setFrameOrigin(NSPoint(x: origin.x + offsets[0], y: origin.y))
        RunLoop.main.add(timer, forMode: .common)
    }

    private func stopShake() {
        shakeTimer?.invalidate()
        shakeTimer = nil
        if let shakeOrigin { window?.setFrameOrigin(shakeOrigin) }
        shakeOrigin = nil
    }

    @objc private func endSettings() {
        endAttention()
        stopShake()
        coordinator?.endSettings()
    }

    @objc func updateLevel() {
        // Keep Settings above pinned players while Mori Player is active.
        if !NSApp.isActive {
            attentionTimer?.invalidate()
            attentionTimer = nil
            window?.level = .normal
        } else if attentionTimer == nil {
            window?.level = .modalPanel
        }
    }
}

private struct PlayerCommands: Commands {
    @ObservedObject private var updates = SoftwareUpdates.shared
    @AppStorage("appLanguage") private var appLanguage = "system"
    @ObservedObject var coordinator: PlayerWindowCoordinator
    @AppStorage("allowMultipleWindows") private var allowMultipleWindows = false

    var body: some Commands {
        CommandGroup(replacing: .appInfo) {
            Button(L("关于") + " " + AppBuildInfo.read().name) {
                SettingsNavigation.shared.showAbout()
                coordinator.openSettings()
            }
        }
        CommandGroup(after: .appInfo) {
            if updates.isConfigured {
                Button(L("检查更新…"), action: updates.check)
                    .disabled(!updates.canCheck)
            } else {
                Link(L("查看发布版本…"), destination: URL(string: "https://github.com/w8y56f/mori-player/releases/latest")!)
            }
        }
        CommandGroup(replacing: .appSettings) {
            Button(L("设置…")) { coordinator.openSettings() }
                .keyboardShortcut(",", modifiers: .command)
        }
        CommandGroup(replacing: .newItem) {
            Button(L("新建播放窗口"), action: coordinator.newWindow)
                .keyboardShortcut("n", modifiers: .command)
                .disabled(!allowMultipleWindows || coordinator.settingsOpen)
            Button(L("打开文件…")) { coordinator.openFile() }
                .keyboardShortcut("o", modifiers: .command)
                .disabled(coordinator.settingsOpen)
        }
        CommandMenu(L("播放")) {
            Button(coordinator.activePlayer?.playbackActionTitle ?? L("播放")) {
                coordinator.activePlayer?.togglePlayback()
            }.disabled(coordinator.settingsOpen || coordinator.activePlayer?.canPlay != true)
            Button(L("停止")) { coordinator.activePlayer?.stop() }
                .disabled(coordinator.settingsOpen || coordinator.activePlayer?.canPlay != true)
            Divider()
            Button(L("切换全屏")) { coordinator.activePlayer?.toggleFullScreen() }
                .keyboardShortcut("f", modifiers: [.control, .command])
                .disabled(coordinator.settingsOpen || coordinator.activePlayer == nil)
        }
        CommandGroup(after: .windowArrangement) {
            Button(L("显示播放器")) { coordinator.ensureWindow() }
                .disabled(coordinator.settingsOpen)
        }
    }
}

@MainActor
final class PlayerAppDelegate: NSObject, NSApplicationDelegate {
    private let languageMenus = LanguageMenuController()
    let coordinator = PlayerWindowCoordinator()

    func applicationDidFinishLaunching(_ notification: Notification) {
        coordinator.ensureWindow()
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        coordinator.openURLs(urls)
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        coordinator.ensureWindow()
        return false
    }

    func applicationWillTerminate(_ notification: Notification) {
        coordinator.saveAllPositions()
    }
}
