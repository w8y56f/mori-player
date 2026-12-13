import SwiftUI

struct AboutView: View {
    @ObservedObject private var updates = SoftwareUpdates.shared
    @AppStorage("appLanguage") private var appLanguage = "system"
    private let build = AppBuildInfo.read()

    var body: some View {
        VStack(spacing: 16) {
            Image("AppMark")
                .resizable().frame(width: 96, height: 96)
                .accessibilityHidden(true)
            Text(build.name)
                .font(.system(size: 26, weight: .semibold, design: .rounded))
            Text(build.versionDescription)
                .font(.callout.monospacedDigit())
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
            if updates.isConfigured {
                Toggle(L("自动检查更新"), isOn: Binding(
                    get: { updates.checksAutomatically }, set: { updates.setAutomaticChecks($0) }
                ))
                Button(L("立即检查"), action: { updates.check() })
                    .disabled(!updates.canCheck)
            }
            Text("Powered by Stone Wang")
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.top, 12)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(32)
    }
}
