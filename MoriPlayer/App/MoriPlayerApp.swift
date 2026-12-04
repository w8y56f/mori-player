import SwiftUI

@main
struct MoriPlayerApp: App {
    @NSApplicationDelegateAdaptor(PlayerAppDelegate.self) private var appDelegate

    var body: some Scene {
        Settings {
            SettingsView(appearanceController: appDelegate.coordinator.appearanceController)
                .background(SettingsWindowLevelBridge().frame(width: 0, height: 0))
        }
        .commands { PlayerCommands(coordinator: appDelegate.coordinator) }
    }
}

private struct SettingsWindowLevelBridge: NSViewRepresentable {
    func makeNSView(context: Context) -> SettingsWindowLevelView {
        let view = SettingsWindowLevelView()
        for name in [NSApplication.didBecomeActiveNotification, NSApplication.didResignActiveNotification] {
            NotificationCenter.default.addObserver(view, selector: #selector(SettingsWindowLevelView.updateLevel),
                                                   name: name, object: NSApp)
        }
        return view
    }

    func updateNSView(_ view: SettingsWindowLevelView, context: Context) {}
}

private final class SettingsWindowLevelView: NSView {
    deinit { NotificationCenter.default.removeObserver(self) }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if let window {
            NotificationCenter.default.removeObserver(self, name: NSWindow.didBecomeKeyNotification, object: window)
            NotificationCenter.default.removeObserver(self, name: NSWindow.willCloseNotification, object: window)
            if NSApp.modalWindow === window { NSApp.stopModal() }
        }
        super.viewWillMove(toWindow: newWindow)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let window else { return }
        window.collectionBehavior.insert(.managed)
        window.collectionBehavior.insert(.fullScreenAuxiliary)
        window.standardWindowButton(.miniaturizeButton)?.isEnabled = false
        NotificationCenter.default.addObserver(self, selector: #selector(beginModalWhenVisible),
                                               name: NSWindow.didBecomeKeyNotification, object: window)
        NotificationCenter.default.addObserver(self, selector: #selector(endModal),
                                               name: NSWindow.willCloseNotification, object: window)
        beginModalWhenVisible()
        updateLevel()
    }

    @objc private func beginModalWhenVisible() {
        DispatchQueue.main.async { [weak self] in
            guard let window = self?.window, window.isVisible, window.isKeyWindow,
                  NSApp.modalWindow == nil else { return }
            NSApp.runModal(for: window)
        }
    }

    @objc private func endModal() {
        if let window, NSApp.modalWindow === window { NSApp.stopModal() }
    }

    @objc func updateLevel() {
        // Keep Settings above pinned players while Mori Player is active.
        window?.level = NSApp.isActive ? .modalPanel : .normal
    }
}

private struct PlayerCommands: Commands {
    @Environment(\.openSettings) private var openSettings
    @AppStorage("appLanguage") private var appLanguage = "system"
    @ObservedObject var coordinator: PlayerWindowCoordinator
    @AppStorage("allowMultipleWindows") private var allowMultipleWindows = false

    var body: some Commands {
        CommandGroup(replacing: .appInfo) {
            Button(L("关于") + " " + AppBuildInfo.read().name) {
                SettingsNavigation.shared.showAbout()
                openSettings()
            }
        }
        CommandGroup(replacing: .newItem) {
            Button(L("新建播放窗口"), action: coordinator.newWindow)
                .keyboardShortcut("n", modifiers: .command)
                .disabled(!allowMultipleWindows)
            Button(L("打开文件…")) { coordinator.openFile() }
                .keyboardShortcut("o", modifiers: .command)
        }
        CommandMenu(L("播放")) {
            Button(coordinator.activePlayer?.isPlaying == true ? L("暂停") : L("播放")) {
                coordinator.activePlayer?.togglePlayback()
            }.disabled(coordinator.activePlayer?.canPlay != true)
            Button(L("停止")) { coordinator.activePlayer?.stop() }
                .disabled(coordinator.activePlayer?.canPlay != true)
            Divider()
            Button(L("切换全屏")) { coordinator.activePlayer?.toggleFullScreen() }
                .keyboardShortcut("f", modifiers: [.control, .command])
                .disabled(coordinator.activePlayer == nil)
        }
        CommandGroup(after: .windowArrangement) {
            Button(L("显示播放器")) { coordinator.ensureWindow() }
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
