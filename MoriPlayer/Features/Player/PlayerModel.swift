import AppKit
import VLCKit
import Combine
import UniformTypeIdentifiers

@MainActor
final class PlayerModel: ObservableObject {
    @Published private(set) var seekHint: String?
    private var seekHintTask: Task<Void, Never>?
    @Published private(set) var volumeHint: Int?
    private var volumeHintTask: Task<Void, Never>?
    var seekStep: Int { let n = preferences.integer(forKey: "seekStepSeconds"); return (1...60).contains(n) ? n : 5 }
    func clearCentralHints() {
        hidePlaybackHint()
        seekHintTask?.cancel(); seekHint = nil
        volumeHintTask?.cancel(); volumeHint = nil
    }
    func skip(forward: Bool) {
        guard canPlay, player.isSeekable || needsPlaybackRestart else { return }
        let delta = Double(seekStep) * (forward ? 1 : -1)
        let target = min(max(elapsed + delta, 0), duration)
        guard abs(target - elapsed) > 0.01 else { return }
        clearCentralHints(); subtitles.dismissFeedback()
        seek(to: target)
        seekHint = L(forward ? "快进" : "快退") + " \(seekStep) " + L("秒")
        seekHintTask = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(1)) } catch { return }
            self?.seekHint = nil
        }
    }
    let player = VLCMediaPlayer()
    let subtitles: SubtitleController
    struct VideoPresentation {
        let mediaID: UUID
        let pixels: CGSize
    }
    @Published private(set) var videoPresentation: VideoPresentation?
    @Published var initialVideoPixelLimit: CGSize?
    weak var videoViewport: NSView?
    var currentMediaID: UUID { loadID }
    private var pendingResume = true
    @Published var fileName: String?
    @Published var elapsed = 0.0
    @Published var duration = 0.0
    @Published var isPlaying = false
    @Published private(set) var hasReachedEnd = false
    var playbackActionTitle: String { L(hasReachedEnd ? "重新播放" : isPlaying ? "暂停" : "播放") }
    private var needsPlaybackRestart = false
    private var restartPosition: Double?
    @Published var isLoading = false
    static let playbackSpeeds = (1...16).map { Float($0) / 4 }
    @Published private(set) var speed: Float = 1
    @Published private(set) var isSpeedVisible = false
    enum PlaybackHint: String {
        case play = "开始播放"
        case pause = "已暂停"
    }
    @Published private(set) var playbackHint: PlaybackHint?
    private var playbackHintTask: Task<Void, Never>?
    @Published private(set) var isFullScreen = false
    @Published private(set) var areControlsVisible = true
    private var speedHintTask: Task<Void, Never>?
    private var controlsHideTask: Task<Void, Never>?
    private var isHoveringControls = false
    private var subtitleMenuVisible = false
    func setSubtitleMenuVisible(_ visible: Bool) {
        subtitleMenuVisible = visible
        if visible { areControlsVisible = true }
        scheduleControlsHide()
    }
    private var isInteractingWithControls = false
    private var lastAudibleVolume = VolumePreferences.defaultVolume
    var volumePercent: Int { Int((volume * 100).rounded()) }
    var muteActionTitle: String { L(volume == 0 ? "取消静音" : "静音") }

    @Published var volume: Double = 0.7 {
        didSet {
            let bounded = volume.isFinite ? min(max(volume, 0), 1) : VolumePreferences.defaultVolume
            if volume != bounded { volume = bounded }
            if bounded > 0 { lastAudibleVolume = bounded }
            player.audio?.volume = Int32((bounded * 100).rounded())
            if bounded != oldValue { showVolumeHint(bounded) }
            if bounded != oldValue, InitialVolumeMode.read(from: preferences) == .remember {
                preferences.set(bounded, forKey: VolumePreferences.lastVolumeKey)
            }
        }
    }
    @Published var errorMessage: String?
    @Published var isPinned = false {
        didSet { updateWindowLevel() }
    }
    @Published private(set) var isWindowFocused = false
    weak var window: NSWindow? {
        didSet { updateWindowLevel() }
    }

    func setWindowFocused(_ focused: Bool) {
        guard isWindowFocused != focused else { return }
        isWindowFocused = focused
    }
    private var polling: Task<Void, Never>?
    private var loading: Task<Void, Never>?
    private var scopedURL: URL?
    private var loadID = UUID()
    private var seekID = UUID()
    private var isSeeking = false
    private var seekRequestedAt = Date.distantPast
    private let preferences: UserDefaults
    private(set) var currentURL: URL?
    private var currentFileMetadata: URLResourceValues?
    private var lastPositionSave = Date.distantPast
    private var didRecordCurrentMedia = false

    static let historyKey = "playbackPositions.v1"
    static let recordHistoryKey = "rememberPlaybackPosition"

    struct PlaybackPosition: Codable {
        let seconds: Double
        let duration: Double
        let fileSize: Int?
        let modifiedAt: Date?
        let savedAt: Date
        let bookmark: Data?
    }

    static func readHistory(_ data: Data?) -> [String: PlaybackPosition] {
        guard let data else { return [:] }
        return (try? JSONDecoder().decode([String: PlaybackPosition].self, from: data)) ?? [:]
    }

    static func clearHistory(in preferences: UserDefaults = .standard) {
        preferences.removeObject(forKey: historyKey)
    }

    static func disableHistory(in preferences: UserDefaults = .standard) {
        preferences.set(false, forKey: recordHistoryKey)
        clearHistory(in: preferences)
    }

    private var recordsHistory: Bool {
        preferences.object(forKey: Self.recordHistoryKey) as? Bool ?? true
    }

    init(preferences: UserDefaults = .standard) {
        self.preferences = preferences
        subtitles = SubtitleController(player: player, preferences: preferences)
        volume = VolumePreferences.initialVolume(in: preferences)
        if volume > 0 { lastAudibleVolume = volume }
        player.audio?.volume = Int32((volume * 100).rounded())
        polling = Task { [weak self] in
            while !Task.isCancelled {
                self?.refresh()
                try? await Task.sleep(for: .milliseconds(200))
            }
        }
    }

    deinit {
        polling?.cancel()
        loading?.cancel()
        speedHintTask?.cancel()
        controlsHideTask?.cancel()
        playbackHintTask?.cancel()
        volumeHintTask?.cancel()
        scopedURL?.stopAccessingSecurityScopedResource()
    }

    var canPlay: Bool { player.media != nil && !isLoading }

    func open(_ url: URL) {
        clearCentralHints()
        savePlaybackPosition()
        currentURL = nil
        currentFileMetadata = nil
        hideSpeedHint()
        hidePlaybackHint()
        loading?.cancel()
        pendingResume = true
        didRecordCurrentMedia = !recordsHistory
        lastPositionSave = .distantPast
        videoPresentation = nil
        initialVideoPixelLimit = nil
        player.pause()
        player.stop()
        player.media = nil
        subtitles.reset()
        scopedURL?.stopAccessingSecurityScopedResource()
        scopedURL = url.startAccessingSecurityScopedResource() ? url : nil
        let id = UUID()
        loadID = id
        seekID = UUID()
        isSeeking = false
        elapsed = 0
        duration = 0
        isPlaying = false
        hasReachedEnd = false
        needsPlaybackRestart = false
        restartPosition = nil
        isLoading = true
        fileName = url.lastPathComponent
        errorMessage = nil
        currentURL = url
        var metadataURL = url
        metadataURL.removeAllCachedResourceValues()
        currentFileMetadata = try? metadataURL.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
        subtitles.reset(video: url)
        player.media = makeMedia(for: url)
        player.play()
        player.rate = speed
    }

    private func makeMedia(for url: URL) -> VLCMedia {
        let media = VLCMedia(url: url)
        if url.isFileURL {
            // A shorter input buffer reduces audio resync gaps when changing rate.
            media.addOption(":file-caching=80")
        }
        media.addOption(":sub-autodetect-file=0")
        media.addOption(":subsdec-encoding=UTF-8")
        return media
    }

    func togglePlayback() {
        guard canPlay else { return }
        updatePlaybackEnd(state: player.state, current: Double(player.time.intValue) / 1000)
        if isPlaying {
            player.pause()
            isPlaying = false
            savePlaybackPosition()
            showPlaybackHint(.pause)
            return
        }

        let replaying = hasReachedEnd
        let target = replaying ? 0 : elapsed
        hasReachedEnd = false
        if needsPlaybackRestart, let url = currentURL {
            needsPlaybackRestart = false
            restartPosition = target
            elapsed = target
            isLoading = true
            player.stop()
            player.media = makeMedia(for: url)
            player.play()
            return
        }

        if replaying { seek(to: 0) }
        player.play()
        player.rate = speed
        isPlaying = true
        showPlaybackHint(.play)
    }

    func stop() {
        clearCentralHints()
        guard canPlay else { return }
        updatePlaybackEnd(state: player.state, current: Double(player.time.intValue) / 1000)
        hidePlaybackHint()
        if !needsPlaybackRestart { player.pause() }
        isPlaying = false
        seek(to: 0)
        savePlaybackPosition()
    }

    func seek(by seconds: Double) { seek(to: elapsed + seconds) }

    func seek(to seconds: Double) {
        guard canPlay else { return }
        if hasReachedEnd {
            updatePlaybackEnd(state: player.state, current: Double(player.time.intValue) / 1000)
        }
        let target = min(max(seconds, 0), duration)
        if target < duration { hasReachedEnd = false }
        if needsPlaybackRestart {
            elapsed = target
            savePlaybackPosition()
            return
        }
        let id = UUID()
        seekID = id
        isSeeking = true
        elapsed = target
        player.time = VLCTime(int: Int32(min(target * 1000, Double(Int32.max))))
        seekRequestedAt = Date()
        savePlaybackPosition()
    }

    private func savedPosition(for url: URL, duration: Double) -> Double {
        guard recordsHistory,
              let record = readPositions()[url.standardizedFileURL.path],
              record.seconds.isFinite, record.seconds > 0,
              record.seconds < duration - 0.5,
              abs(record.duration - duration) < 1 else { return 0 }
        guard record.fileSize == currentFileMetadata?.fileSize,
              record.modifiedAt == currentFileMetadata?.contentModificationDate else { return 0 }
        return record.seconds
    }

    /// UserDefaults is persisted in the app's Preferences directory, not a cache.
    /// Save on transitions and every five seconds, bounding the history to 200 files.
    func savePlaybackPosition() {
        guard recordsHistory, canPlay, let url = currentURL else { return }
        guard elapsed.isFinite, duration.isFinite, duration > 0, !pendingResume else { return }
        lastPositionSave = Date()
        var positions = readPositions()
        let key = url.standardizedFileURL.path
        let existing = positions[key]
        // A deleted entry stays deleted until the file is opened again.
        guard !didRecordCurrentMedia || existing != nil else { return }
        let seconds = elapsed <= 0.1 || elapsed >= duration - 0.5 ? 0 : elapsed
        let bookmark = existing?.bookmark ?? (didRecordCurrentMedia ? nil : try? url.bookmarkData(
            options: [.withSecurityScope, .securityScopeAllowOnlyReadAccess],
            includingResourceValuesForKeys: nil, relativeTo: nil))
        positions[key] = PlaybackPosition(seconds: seconds, duration: duration,
            fileSize: currentFileMetadata?.fileSize, modifiedAt: currentFileMetadata?.contentModificationDate,
            savedAt: didRecordCurrentMedia ? existing?.savedAt ?? Date() : Date(), bookmark: bookmark)
        didRecordCurrentMedia = true
        if positions.count > 200 {
            positions = Dictionary(uniqueKeysWithValues: positions.sorted { $0.value.savedAt > $1.value.savedAt }.prefix(200).map { ($0.key, $0.value) })
        }
        writePositions(positions)
    }

    func removeHistoryEntry(_ path: String) {
        var positions = readPositions()
        positions.removeValue(forKey: path)
        writePositions(positions)
    }

    func openHistoryEntry(_ path: String) {
        guard recordsHistory, let entry = readPositions()[path] else { return }
        let fileURL = URL(fileURLWithPath: path)
        var stale = false
        let bookmarkedURL = entry.bookmark.flatMap {
            try? URL(resolvingBookmarkData: $0, options: [.withSecurityScope, .withoutUI],
                     relativeTo: nil, bookmarkDataIsStale: &stale)
        }
        let url = bookmarkedURL ?? fileURL
        guard currentURL?.standardizedFileURL.path != url.standardizedFileURL.path else { return }
        let hasAccess = url.startAccessingSecurityScopedResource()
        defer { if hasAccess { url.stopAccessingSecurityScopedResource() } }
        guard FileManager.default.isReadableFile(atPath: url.path) else {
            errorMessage = L("无法打开此历史文件，请确认文件仍可访问。")
            return
        }
        open(url)
    }

    private func readPositions() -> [String: PlaybackPosition] {
        Self.readHistory(preferences.data(forKey: Self.historyKey))
    }

    private func writePositions(_ positions: [String: PlaybackPosition]) {
        if let data = try? JSONEncoder().encode(positions) {
            preferences.set(data, forKey: Self.historyKey)
        }
    }

    private func showPlaybackHint(_ hint: PlaybackHint) {
        seekHintTask?.cancel(); seekHint = nil; subtitles.dismissFeedback()
        playbackHintTask?.cancel()
        playbackHint = hint
        playbackHintTask = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(1)) } catch { return }
            self?.playbackHint = nil
        }
    }

    private func hidePlaybackHint() {
        playbackHintTask?.cancel()
        playbackHintTask = nil
        playbackHint = nil
    }

    /// Used when a player window closes. Unlike Stop, this keeps its resume point.
    func closePlayback() {
        savePlaybackPosition()
        loadID = UUID()
        seekID = UUID()
        loading?.cancel()
        pendingResume = true
        polling?.cancel()
        cancelPresentationTasks()
        player.pause()
        player.stop()
        player.media = nil
        subtitles.reset()
        isPlaying = false
        hasReachedEnd = false
        needsPlaybackRestart = false
        restartPosition = nil
        isLoading = false
        currentURL = nil
        scopedURL?.stopAccessingSecurityScopedResource()
        scopedURL = nil
    }

    func toggleMute() {
        volume = volume == 0 ? lastAudibleVolume : 0
    }

    func changeVolume(by delta: Double) { volume = min(max(volume + delta, 0), 1) }

    private func showVolumeHint(_ value: Double) {
        hidePlaybackHint()
        seekHintTask?.cancel(); seekHint = nil
        subtitles.dismissFeedback()
        volumeHintTask?.cancel()
        volumeHint = Int((value * 100).rounded())
        volumeHintTask = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(1)) } catch { return }
            self?.volumeHint = nil
        }
    }

    func changeSpeed(by delta: Float) {
        setSpeed(speed + delta)
    }

    func setSpeed(_ requestedSpeed: Float) {
        let newSpeed = min(max(requestedSpeed, 0.25), 4)
        if newSpeed != speed {
            speed = newSpeed
            if isPlaying { player.rate = newSpeed }
        }
        speedHintTask?.cancel()
        isSpeedVisible = true
        speedHintTask = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(1)) } catch { return }
            self?.isSpeedVisible = false
        }
    }

    func hideSpeedHint() {
        speedHintTask?.cancel()
        speedHintTask = nil
        isSpeedVisible = false
    }

    func setFullScreen(_ fullScreen: Bool) {
        guard isFullScreen != fullScreen else { return }
        isFullScreen = fullScreen
        controlsHideTask?.cancel()
        areControlsVisible = !fullScreen
        isHoveringControls = false
        isInteractingWithControls = false
        updateWindowLevel()
    }

    func pointerMoved() {
        guard isFullScreen else { return }
        areControlsVisible = true
        scheduleControlsHide()
    }

    func setControlsHovered(_ hovered: Bool) {
        isHoveringControls = hovered
        if hovered { areControlsVisible = true }
        scheduleControlsHide()
    }

    func setControlsInteracting(_ interacting: Bool) {
        isInteractingWithControls = interacting
        if interacting { areControlsVisible = true }
        scheduleControlsHide()
    }

    private func scheduleControlsHide() {
        controlsHideTask?.cancel()
        controlsHideTask = nil
        guard isFullScreen, !isHoveringControls, !isInteractingWithControls, !subtitleMenuVisible else { return }
        controlsHideTask = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(1)) } catch { return }
            guard let self, self.isFullScreen,
                  !self.isHoveringControls, !self.isInteractingWithControls, !self.subtitleMenuVisible else { return }
            self.areControlsVisible = false
        }
    }

    func cancelPresentationTasks() {
        clearCentralHints()
        hideSpeedHint()
        hidePlaybackHint()
        controlsHideTask?.cancel()
        controlsHideTask = nil
    }

    func toggleFullScreen() {
        // Native fullscreen uses a normal-level window in its own Space.
        window?.level = .normal
        window?.toggleFullScreen(nil)
    }

    func updateWindowLevel() {
        guard let window else { return }
        window.level = isPinned && !window.styleMask.contains(.fullScreen) ? .floating : .normal
    }

    private func updatePlaybackEnd(state: VLCMediaPlayerState, current: Double) {
        guard !isLoading, !needsPlaybackRestart else { return }
        let stopped = state == .ended || state == .stopped
        if hasReachedEnd {
            if stopped {
                needsPlaybackRestart = true
                subtitles.prepareForPlaybackRestart()
            }
            return
        }
        let atEnd = duration > 0 && !isSeeking && current >= duration
        // A paused or stopped input can retain the timestamp of the final frame.
        let stoppedNearEnd = duration > 0 && !isSeeking && !player.isPlaying
            && (state == .paused || state == .stopped)
            && max(current, elapsed) >= max(0, duration - 0.5)
        guard state == .ended || (isPlaying && (atEnd || stoppedNearEnd)) else { return }

        needsPlaybackRestart = stopped || !player.isSeekable
        if needsPlaybackRestart { subtitles.prepareForPlaybackRestart() }
        if player.isPlaying { player.pause() }
        hasReachedEnd = true
        isPlaying = false
        isSeeking = false
        if duration > 0 { elapsed = duration }
        hidePlaybackHint()
        savePlaybackPosition()
    }

    private func refresh() {
        guard player.media != nil else { return }
        let state = player.state
        if state == .error {
            restartPosition = nil
            isLoading = false
            isPlaying = false
            errorMessage = L("无法打开或解码此媒体文件，请确认文件完整且可读取。")
            return
        }
        let length = Double(player.media?.length.intValue ?? 0) / 1000
        if length > 0 { duration = length }
        if isLoading && (player.isPlaying || (restartPosition == nil && state == .paused)) {
            isLoading = false
            isPlaying = player.isPlaying
            player.audio?.volume = Int32((volume * 100).rounded())
            player.rate = speed
            if let target = restartPosition {
                restartPosition = nil
                if target > 0 { seek(to: target) }
            }
            showPlaybackHint(.play)
        }
        if pendingResume && !isLoading && duration > 0, let url = currentURL {
            pendingResume = false
            let position = savedPosition(for: url, duration: duration)
            if player.isSeekable && position > 0 { seek(to: position) }
        }
        let size = player.videoSize
        if videoPresentation == nil && size.width > 0 && size.height > 0 {
            videoPresentation = VideoPresentation(mediaID: loadID, pixels: size)
        }
        let current = Double(player.time.intValue) / 1000
        if isSeeking && (abs(current - elapsed) < 0.5 || (isPlaying && Date().timeIntervalSince(seekRequestedAt) > 3)) {
            isSeeking = false
        }
        updatePlaybackEnd(state: state, current: current)
        guard !needsPlaybackRestart, restartPosition == nil else { return }
        subtitles.refresh()
        guard !hasReachedEnd else { return }
        if current.isFinite && !isSeeking {
            elapsed = min(max(current, 0), max(duration, current))
        }
        if !isLoading && isPlaying && !player.isPlaying && (state == .paused || state == .stopped) && !isSeeking {
            isPlaying = false
            hidePlaybackHint()
        }
        if Date().timeIntervalSince(lastPositionSave) >= 5 { savePlaybackPosition() }
    }

    static func time(_ seconds: Double) -> String {
        let value = seconds.isFinite ? Int(max(0, seconds.rounded(.down))) : 0
        if value >= 3600 { return String(format: "%d:%02d:%02d", value / 3600, value / 60 % 60, value % 60) }
        return String(format: "%02d:%02d", value / 60, value % 60)
    }
}

private enum PlaybackError: LocalizedError {
    case unsupported
    var errorDescription: String? { L("当前播放引擎不支持此媒体文件。") }
}

/// Kept with the model so all volume entry points share one persistence policy.
enum InitialVolumeMode: String, CaseIterable, Identifiable {
    case remember, fixed
    var id: String { rawValue }
    var title: String {
        switch self {
        case .remember: L("记住上次音量（默认）")
        case .fixed: L("使用固定初始音量")
        }
    }

    static func read(from preferences: UserDefaults) -> Self {
        Self(rawValue: preferences.string(forKey: "initialVolumeMode") ?? "remember") ?? .remember
    }
}

enum VolumePreferences {
    static let defaultVolume = 0.7
    static let lastVolumeKey = "lastPlaybackVolume"
    static let fixedVolumeKey = "fixedInitialVolume"

    static func validated(_ value: Double) -> Double {
        value.isFinite && (0...1).contains(value) ? value : defaultVolume
    }

    static func initialVolume(in preferences: UserDefaults) -> Double {
        let key = InitialVolumeMode.read(from: preferences) == .remember ? lastVolumeKey : fixedVolumeKey
        guard let number = preferences.object(forKey: key) as? NSNumber,
              CFGetTypeID(number) != CFBooleanGetTypeID() else { return defaultVolume }
        return validated(number.doubleValue)
    }
}
