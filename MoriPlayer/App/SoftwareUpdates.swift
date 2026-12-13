import Sparkle
import SwiftUI

@MainActor
final class SoftwareUpdates: ObservableObject {
    static let shared = SoftwareUpdates()

    private let updater: SPUUpdater?
    @Published private(set) var canCheck = false
    @Published private(set) var checksAutomatically = false

    var isConfigured: Bool { updater != nil }

    private init() {
        guard let feed = Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") as? String,
              let url = URL(string: feed), url.host != nil,
              let key = Bundle.main.object(forInfoDictionaryKey: "SUPublicEDKey") as? String,
              Data(base64Encoded: key)?.count == 32 else {
            updater = nil
            return
        }
        #if DEBUG
        guard url.scheme == "https" || (url.scheme == "http" && url.host == "localhost") else {
            updater = nil
            return
        }
        #else
        guard url.scheme == "https" else {
            updater = nil
            return
        }
        #endif

        let driver = UpdateUserDriver(hostBundle: .main, delegate: nil)
        let updater = SPUUpdater(hostBundle: .main, applicationBundle: .main, userDriver: driver, delegate: nil)
        driver.updater = updater
        do {
            try updater.start()
        } catch {
            NSLog("Failed to start Sparkle: %@", error.localizedDescription)
            self.updater = nil
            return
        }

        self.updater = updater
        updater.publisher(for: \.canCheckForUpdates).assign(to: &$canCheck)
        updater.publisher(for: \.automaticallyChecksForUpdates).assign(to: &$checksAutomatically)
    }

    func check() {
        updater?.checkForUpdates()
    }

    func setAutomaticChecks(_ enabled: Bool) {
        updater?.automaticallyChecksForUpdates = enabled
    }
}

@MainActor
private final class UpdateUserDriver: SPUStandardUserDriver {
    weak var updater: SPUUpdater?

    override func showUpdateFound(
        with appcastItem: SUAppcastItem, state: SPUUserUpdateState,
        reply: @escaping (SPUUserUpdateChoice) -> Void
    ) {
        guard state.stage != .installing, !appcastItem.isInformationOnlyUpdate,
              !appcastItem.isMajorUpgrade, !appcastItem.isCriticalUpdate else {
            super.showUpdateFound(with: appcastItem, state: state, reply: reply)
            return
        }

        // Close Sparkle's check-progress window before presenting the update choice.
        super.dismissUpdateInstallation()
        let alert = NSAlert()
        alert.messageText = String(format: L("版本 %@ 可用"), appcastItem.displayVersionString)
        alert.informativeText = L("你可以在「关于」中重新开启自动检查更新。")
        alert.addButton(withTitle: L("安装更新"))
        alert.addButton(withTitle: L("稍后")).keyEquivalent = "\u{1b}"
        alert.addButton(withTitle: L("跳过此版本"))
        alert.showsSuppressionButton = true
        alert.suppressionButton?.title = L("不再自动检查更新")
        alert.suppressionButton?.state = updater?.automaticallyChecksForUpdates == false ? .on : .off
        alert.suppressionButton?.isEnabled = updater?.automaticallyChecksForUpdates == true

        if let notes = appcastItem.itemDescription, appcastItem.itemDescriptionFormat == "plain-text" {
            let text = NSTextView(frame: NSRect(x: 0, y: 0, width: 380, height: 150))
            text.string = notes
            text.font = .systemFont(ofSize: NSFont.systemFontSize)
            text.isEditable = false
            text.textContainerInset = NSSize(width: 8, height: 8)
            text.autoresizingMask = [.width]
            let scroll = NSScrollView(frame: text.frame)
            scroll.documentView = text
            scroll.hasVerticalScroller = true
            scroll.borderType = .bezelBorder
            alert.accessoryView = scroll
        }

        let response = alert.runModal()
        if alert.suppressionButton?.state == .on {
            updater?.automaticallyChecksForUpdates = false
        }
        switch response {
        case .alertFirstButtonReturn: reply(.install)
        case .alertThirdButtonReturn: reply(.skip)
        default: reply(.dismiss)
        }
    }
}
