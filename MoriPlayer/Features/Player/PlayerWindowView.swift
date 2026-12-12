import SwiftUI

struct PlayerWindowView: View {
    @AppStorage("seekStepSeconds") private var seekStepSeconds = 5
    @Environment(\.locale) private var locale
    @Environment(\.colorScheme) private var colorScheme
    @ObservedObject var model: PlayerModel
    let onOpenFile: () -> Void
    let onOpenSettings: () -> Void
    @State private var scrubbing = false
    @State private var scrubTime = 0.0

    @AppStorage(PlayerModel.recordHistoryKey) private var recordsHistory = true
    @State private var showsHistory = false
    @State private var showsWaveform = false
    @State private var requestedMedia: UUID?
    @State private var waveformMedia: UUID?
    @State private var waveform: WaveformFrame?
    @State private var waveformError: WaveformError?

    private var waveformRequest: UUID? {
        guard model.currentURL != nil, showsWaveform || requestedMedia == model.currentMediaID else { return nil }
        return model.currentMediaID
    }

    private var focusAwareControlColor: Color {
        model.isWindowFocused ? .primary : .secondary
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                videoArea
                if recordsHistory && showsHistory {
                    Divider()
                    PlaybackHistorySidebar(model: model, isPresented: $showsHistory)
                        .frame(width: 280)
                }
            }
                .overlay(alignment: .bottom) {
                    if model.isFullScreen {
                        controls
                            .opacity(model.areControlsVisible ? 1 : 0)
                            .allowsHitTesting(model.areControlsVisible)
                            .accessibilityHidden(!model.areControlsVisible)
                            .animation(.easeOut(duration: 0.15), value: model.areControlsVisible)
                    }
                }
            if !model.isFullScreen { controls }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: waveformRequest) {
            guard let id = waveformRequest, let url = model.currentURL else { return }
            requestedMedia = id
            waveformMedia = id
            waveform = nil
            waveformError = nil
            do {
                let result = try await AudioWaveform.read(url) { partial in
                    if !Task.isCancelled && model.currentMediaID == id { waveform = partial }
                }
                if !Task.isCancelled && model.currentMediaID == id { waveform = result }
            } catch {
                if !Task.isCancelled && model.currentMediaID == id {
                    waveformError = error as? WaveformError ?? .unreadable
                }
            }
        }
        .onChange(of: recordsHistory) { _, enabled in
            if !enabled { showsHistory = false }
        }
        .onChange(of: model.isFullScreen) { _, _ in scrubbing = false }
        .onChange(of: model.isLoading) { _, loading in if loading { scrubbing = false } }
        .alert(L("无法播放"), isPresented: Binding(get: { model.errorMessage != nil }, set: { if !$0 { model.errorMessage = nil } })) {
            Button(L("好")) { model.errorMessage = nil }
        } message: { Text(model.errorMessage ?? "") }
    }

    private var videoArea: some View {
        ZStack {
            Color(nsColor: .textBackgroundColor)
            PlayerSurface(model: model, onOpenSettings: onOpenSettings)
            if !model.canPlay && !model.isLoading {
                VStack(spacing: 18) {
                    Image("AppMark")
                        .resizable().frame(width: 96, height: 96)
                    Text(AppBuildInfo.read().name)
                        .font(.system(size: 26, weight: .medium, design: .rounded))
                    Text(L("打开一段影像，让时间慢下来。"))
                        .foregroundStyle(.secondary)
                    Button(L("打开文件…"), action: onOpenFile)
                        .buttonStyle(.borderedProminent)
                    Text(L("拖入视频或音频，或按 ⌘O 打开"))
                        .font(.caption).foregroundStyle(.secondary)
                }
                .padding(32)
            }
            if model.isLoading { ProgressView(L("正在载入…")).padding(24).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12)) }
            if model.canPlay {
                SubtitleFeedbackOverlay(subtitles: model.subtitles, playbackHint: model.playbackHint,
                    seekText: model.seekHint, volumePercent: model.volumeHint)
                    .onReceive(model.subtitles.$feedback) { if $0 != nil { model.clearCentralHints() } }
            }
            if model.canPlay && model.isSpeedVisible {
                VStack {
                    HStack {
                        Text(speedText(model.speed))
                            .font(.system(size: 24, weight: .semibold, design: .rounded).monospacedDigit())
                            .foregroundStyle(.white)
                            .padding(.horizontal, 14).padding(.vertical, 8)
                            .background(.black.opacity(0.7), in: RoundedRectangle(cornerRadius: 10))
                        Spacer()
                    }
                    Spacer()
                }.padding(16).allowsHitTesting(false)
            }
        }
        .overlay(alignment: .topTrailing) {
            if model.canPlay && model.videoPresentation != nil {
                SubtitleFolderAccessPrompt(subtitles: model.subtitles)
                    .id(model.currentMediaID)
                    .padding(12)
            }
        }
    }

    private var controls: some View {
        let waveformTint: Color? = showsWaveform
            ? (model.isWindowFocused ? PlaybackControlButtonStyle.selectedGreen : Color.secondary.opacity(0.18))
            : nil

        return HStack(spacing: model.duration >= 3600 ? 6 : 8) {
            HStack(spacing: 4) {
                skipButton(forward: false)
                control(model.isPlaying ? "pause.fill" : "play.fill", L(model.hasReachedEnd ? "重新播放（空格）" : "播放 / 暂停（空格）"), prominent: true) { model.togglePlayback() }
                skipButton(forward: true)
                control("stop.fill", L("停止并回到开头")) { model.stop() }
            }
            .buttonStyle(PlaybackControlButtonStyle())
            .disabled(!model.canPlay)
            Toggle(isOn: $model.isPinned) {
                Image(systemName: model.isPinned ? "pin.fill" : "pin.slash")
                    .font(.system(size: 14, weight: .medium))
                    .frame(width: 29, height: 28)
            }
            .toggleStyle(PinToggleStyle(isWindowFocused: model.isWindowFocused))
            .help(model.isPinned ? L("取消窗口置顶") : L("窗口置顶"))
            .accessibilityLabel(L("窗口置顶"))
            HStack(spacing: 6) {
                Text("\(PlayerModel.time(scrubbing ? scrubTime : model.elapsed)) / \(PlayerModel.time(model.duration))")
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(model.canPlay ? focusAwareControlColor : Color(nsColor: .disabledControlTextColor)).fixedSize()
                SeekBar(value: model.elapsed, duration: model.duration, isEnabled: model.canPlay, isPlaying: model.isPlaying,
                    isWindowFocused: model.isWindowFocused, onPreview: { target in
                        scrubbing = target != nil
                        if let target { scrubTime = target }
                    }, onSeek: model.seek(to:), onEditingChanged: model.setControlsInteracting)
                .anchorPreference(key: SeekBounds.self, value: .bounds) { $0 }
                Text("−\(PlayerModel.time(max(0, model.duration - (scrubbing ? scrubTime : model.elapsed))))")
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(model.canPlay ? focusAwareControlColor : Color(nsColor: .disabledControlTextColor)).fixedSize()
            }
            HStack(spacing: 5) {
                HStack(spacing: 2) {
                    speedMenu
                    Button {
                        if !showsWaveform { requestedMedia = model.currentMediaID }
                        showsWaveform.toggle()
                    } label: {
                        Image(systemName: "waveform")
                            .foregroundStyle(showsWaveform && model.isWindowFocused ? Color.white : focusAwareControlColor)
                            .frame(width: 29, height: 28)
                    }
                    .buttonStyle(PlaybackControlButtonStyle(selectedTint: waveformTint, showsRestingBackground: false))
                    .disabled(!model.canPlay)
                    .help(L("音频波形")).accessibilityLabel(L("音频波形"))
                    .accessibilityAddTraits(showsWaveform ? [.isSelected] : [])
                    SubtitleButton(subtitles: model.subtitles, enabled: model.canPlay, interaction: model.setSubtitleMenuVisible)
                        .foregroundStyle(focusAwareControlColor)
                }
                HStack(spacing: 2) {
                    Button(action: model.toggleMute) {
                        Image(systemName: model.volume == 0 ? "speaker.slash.fill" : "speaker.wave.2.fill")
                            .font(.system(size: 12)).foregroundStyle(focusAwareControlColor)
                            .frame(width: 24, height: 28)
                    }
                    .buttonStyle(PlaybackControlButtonStyle(showsRestingBackground: false))
                    .help(model.muteActionTitle)
                    .accessibilityLabel(model.muteActionTitle)
                    Slider(value: $model.volume, in: 0...1, onEditingChanged: model.setControlsInteracting)
                        .tint(model.isWindowFocused ? Color.accentColor : Color(nsColor: .secondaryLabelColor))
                        .frame(width: 85).accessibilityLabel(L("音量"))
                        .help(L("音量") + " \(model.volumePercent)%" + L("（↑ / ↓）"))
                    Text("\(model.volumePercent)%")
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(focusAwareControlColor)
                        .frame(width: 32, alignment: .trailing)
                        .accessibilityHidden(true)
                }
                HStack(spacing: 2) {
                    control("arrow.up.left.and.arrow.down.right", L("切换全屏（⌃⌘F）")) { model.toggleFullScreen() }
                        .buttonStyle(.plain)
                    if recordsHistory {
                        Button { showsHistory.toggle() } label: {
                            ZStack(alignment: .bottomTrailing) {
                                VStack(alignment: .leading, spacing: 2) {
                                    ForEach([13.0, 9.0, 5.0], id: \.self) { width in
                                        Capsule().frame(width: width, height: 1.5)
                                    }
                                }
                                .frame(width: 17, height: 16, alignment: .topLeading)
                                Image(systemName: "clock")
                                    .font(.system(size: 9, weight: .semibold))
                            }
                            .offset(y: 1.5)
                            .foregroundStyle(showsHistory && model.isWindowFocused ? Color.white : focusAwareControlColor)
                            .frame(width: 29, height: 28)
                        }
                        .buttonStyle(PlaybackControlButtonStyle(
                            selectedTint: showsHistory && model.isWindowFocused ? PlaybackControlButtonStyle.selectedGreen : nil,
                            showsRestingBackground: showsHistory))
                        .help(L("播放历史"))
                        .accessibilityLabel(L("播放历史"))
                        .accessibilityAddTraits(showsHistory ? [.isSelected] : [])
                    }
                }
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 12)
        .padding(.bottom, showsWaveform ? 40 : 0)
        .overlayPreferenceValue(SeekBounds.self) { anchor in
            if showsWaveform, let anchor {
                GeometryReader { proxy in
                    let bounds = proxy[anchor]
                    WaveformStrip(frame: waveformMedia == model.currentMediaID ? waveform : nil,
                                  error: waveformMedia == model.currentMediaID ? waveformError : nil,
                                  duration: model.duration, position: scrubbing ? scrubTime : model.elapsed,
                                  focused: model.isWindowFocused, seek: model.seek(to:))
                        .frame(width: bounds.width, height: 34)
                        .offset(x: bounds.minX, y: bounds.maxY + 6)
                }
            }
        }
        .background {
            Color(nsColor: .controlBackgroundColor)
                .overlay {
                    Color.black.opacity(model.isWindowFocused ? 0 : (colorScheme == .dark ? 0.30 : 0.10))
                }
        }
        .overlay(alignment: .top) { (colorScheme == .dark ? Color.white : Color.black).opacity(0.08).frame(height: 1) }
        .animation(.easeOut(duration: 0.15), value: model.isWindowFocused)
        .contentShape(Rectangle())
        .onHover(perform: model.setControlsHovered)
        .simultaneousGesture(DragGesture(minimumDistance: 0)
            .onChanged { _ in model.setControlsInteracting(true) }
            .onEnded { _ in model.setControlsInteracting(false) })
    }

    private var speedMenu: some View {
        Menu {
            Picker(L("播放速度"), selection: Binding(get: { model.speed }, set: { model.setSpeed($0) })) {
                ForEach(PlayerModel.playbackSpeeds, id: \.self) { speed in
                    Text(speedText(speed)).tag(speed)
                }
            }
            .pickerStyle(.inline)
        } label: {
            Text(speedText(model.speed))
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(focusAwareControlColor)
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .disabled(!model.canPlay)
        .help(L("播放速度") + " (A / S)")
        .accessibilityLabel(L("播放速度"))
        .accessibilityValue(speedText(model.speed))
    }

    private func speedText(_ speed: Float) -> String { String(format: "%.2f×", locale: locale, speed) }

    private func skipButton(forward: Bool) -> some View {
        Button { model.skip(forward: forward) } label: {
            ZStack {
                Image(systemName: forward ? "goforward" : "gobackward").font(.system(size: 18))
                Text("\(model.seekStep)").font(.system(size: 8, weight: .semibold).monospacedDigit()).offset(y: 1)
            }
            .foregroundStyle(focusAwareControlColor)
            .frame(width: 29, height: 28)
            .contentShape(Rectangle())
        }
        .help(L(forward ? "快进" : "快退") + " \(model.seekStep) " + L("秒") + (forward ? " (→)" : " (←)"))
    }

    private func control(_ symbol: String, _ label: String, prominent: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: prominent ? 18 : 14, weight: .medium))
                .foregroundStyle(focusAwareControlColor)
                .frame(width: 29, height: 28)
                .contentShape(Rectangle())
        }
        .help(label).accessibilityLabel(label)
    }
}

private struct PlaybackControlButtonStyle: ButtonStyle {
    static let selectedGreen = Color(red: 0.29, green: 0.49, blue: 0.38)

    var selectedTint: Color? = nil
    var showsRestingBackground = true
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        let dark = colorScheme == .dark
        let tint = dark ? Color.white : Color.black
        let restingOpacity = dark ? 0.12 : 0.07
        let pressedOpacity = dark ? 0.22 : 0.14

        configuration.label
            .background(selectedTint?.opacity(configuration.isPressed ? 0.82 : 1)
                            ?? tint.opacity(configuration.isPressed ? pressedOpacity : (showsRestingBackground ? restingOpacity : 0)),
                        in: RoundedRectangle(cornerRadius: 5))
            .contentShape(Rectangle())
            .opacity(isEnabled ? 1 : 0.45)
    }
}

private struct PinToggleStyle: ToggleStyle {
    let isWindowFocused: Bool

    func makeBody(configuration: Configuration) -> some View {
        let selectedTint = isWindowFocused && configuration.isOn ? PlaybackControlButtonStyle.selectedGreen : nil

        Button { configuration.isOn.toggle() } label: {
            configuration.label
                .foregroundStyle(isWindowFocused ? (configuration.isOn ? Color.white : Color.primary) : Color.secondary)
        }
        .buttonStyle(PlaybackControlButtonStyle(selectedTint: selectedTint))
        .accessibilityValue(configuration.isOn ? L("已置顶") : L("未置顶"))
        .accessibilityAddTraits(configuration.isOn ? [.isSelected] : [])
    }
}

private struct SeekBounds: PreferenceKey {
    static var defaultValue: Anchor<CGRect>? { nil }
    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
        value = nextValue() ?? value
    }
}

private struct PlaybackHistorySidebar: View {
    @ObservedObject var model: PlayerModel
    @Binding var isPresented: Bool
    @AppStorage(PlayerModel.historyKey) private var historyData: Data?
    @AppStorage(PlayerModel.recordHistoryKey) private var recordsHistory = true
    @State private var confirmsClear = false
    @State private var confirmsDisable = false

    var body: some View {
        let entries = PlayerModel.readHistory(historyData).sorted { $0.value.savedAt > $1.value.savedAt }
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(L("播放历史")).font(.headline)
                Spacer()
                Menu {
                    Button(L("清空播放历史…"), role: .destructive) { confirmsClear = true }
                        .disabled(entries.isEmpty)
                    Button(L("关闭播放历史记录"), role: .destructive) { confirmsDisable = true }
                        .disabled(!recordsHistory)
                } label: {
                    Image(systemName: "ellipsis")
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .accessibilityLabel(L("播放历史选项"))
                Button { isPresented = false } label: {
                    Image(systemName: "xmark")
                }
                .buttonStyle(.borderless)
                .accessibilityLabel(L("关闭播放历史"))
            }
            if !recordsHistory || entries.isEmpty {
                Text(L(recordsHistory ? "暂无播放历史" : "播放历史记录已关闭"))
                    .foregroundStyle(.secondary)
                Spacer()
            } else {
                ScrollView {
                    LazyVStack(spacing: 4) {
                        ForEach(entries, id: \.key) { path, entry in
                            historyRow(path, entry: entry)
                        }
                    }
                    .padding(1)
                }
            }
        }
        .padding(12)
        .frame(maxHeight: .infinity, alignment: .topLeading)
        .background(Color(nsColor: .controlBackgroundColor))
        .alert(L("清空播放历史…"), isPresented: $confirmsClear) {
            Button(L("取消"), role: .cancel) {}
            Button(L("清空"), role: .destructive) { PlayerModel.clearHistory() }
        } message: {
            Text(L("这将删除所有播放历史和已保存的播放位置。"))
        }
        .alert(L("记录播放历史"), isPresented: $confirmsDisable) {
            Button(L("取消"), role: .cancel) {}
            Button(L("关闭记录"), role: .destructive) { PlayerModel.disableHistory() }
        } message: {
            Text(L("关闭后将清空所有播放历史和已保存的播放位置。确定继续吗？") + "\n\n"
                 + L("你可以随时在设置中重新开启记录。"))
        }
    }

    private func historyRow(_ path: String, entry: PlayerModel.PlaybackPosition) -> some View {
        let current = model.currentURL?.standardizedFileURL.path == path
        let status = current ? L("当前文件") : entry.seconds > 0
            ? L("续播位置") + " " + PlayerModel.time(entry.seconds) : L("从头播放")
        let name = URL(fileURLWithPath: path).lastPathComponent
        return HStack(spacing: 8) {
            Button { model.openHistoryEntry(path) } label: {
                VStack(alignment: .leading, spacing: 3) {
                    Text(name).fontWeight(.semibold).lineLimit(1)
                    Text(entry.savedAt.formatted(date: .numeric, time: .shortened) + " · " + status)
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(path)
            Button { model.removeHistoryEntry(path) } label: {
                Image(systemName: "xmark").font(.caption)
            }
            .buttonStyle(.borderless)
            .help(L("移除此记录"))
            .accessibilityLabel(L("移除此记录"))
        }
        .padding(8)
        .background(current ? Color.accentColor.opacity(0.13) : .clear, in: RoundedRectangle(cornerRadius: 6))
    }
}
