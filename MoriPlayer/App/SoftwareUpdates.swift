import Sparkle
import SwiftUI

@MainActor
final class SoftwareUpdates: ObservableObject {
    static let shared = SoftwareUpdates()

    private let controller: SPUStandardUpdaterController?
    @Published private(set) var canCheck = false
    @Published private(set) var checksAutomatically = false

    var isConfigured: Bool { controller != nil }

    private init() {
        guard let feed = Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") as? String,
              let url = URL(string: feed), url.host != nil,
              let key = Bundle.main.object(forInfoDictionaryKey: "SUPublicEDKey") as? String,
              Data(base64Encoded: key)?.count == 32 else {
            controller = nil
            return
        }
        #if DEBUG
        guard url.scheme == "https" || (url.scheme == "http" && url.host == "localhost") else {
            controller = nil
            return
        }
        #else
        guard url.scheme == "https" else {
            controller = nil
            return
        }
        #endif

        let controller = SPUStandardUpdaterController(
            startingUpdater: true, updaterDelegate: nil, userDriverDelegate: nil
        )
        self.controller = controller
        controller.updater.publisher(for: \.canCheckForUpdates).assign(to: &$canCheck)
        controller.updater.publisher(for: \.automaticallyChecksForUpdates).assign(to: &$checksAutomatically)
    }

    func check() {
        controller?.checkForUpdates(nil)
    }

    func setAutomaticChecks(_ enabled: Bool) {
        controller?.updater.automaticallyChecksForUpdates = enabled
    }
}
