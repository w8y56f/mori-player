import SwiftUI

/// A direct-position seek bar: both a click and a drag map to absolute time.
/// Playback is changed on release; the time readouts preview the target meanwhile.
struct SeekBar: View {
    @AppStorage("seekStepSeconds") private var seekStepSeconds = 5
    @AppStorage("appLanguage") private var appLanguage = "system"
    @Environment(\.controlActiveState) private var controlActiveState
    let value: Double
    let duration: Double
    let isEnabled: Bool
    let isPlaying: Bool
    let onPreview: (Double?) -> Void
    let onSeek: (Double) -> Void
    let onEditingChanged: (Bool) -> Void
    @State private var preview: Double?
    @State private var showsSeekFeedback = false
    @State private var feedbackTask: Task<Void, Never>?
    @State private var hoverX: CGFloat?

    private var playbackStatus: String { L(isPlaying ? "播放中" : "已暂停") }

    var body: some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            let x = SeekBarGeometry.position(for: preview ?? value, duration: duration, width: width)
            ZStack(alignment: .leading) {
                Capsule().fill(Color.primary.opacity(0.18))
                    .frame(height: 4).padding(.horizontal, SeekBarGeometry.inset)
                Capsule().fill(controlActiveState == .key ? Color.accentColor : Color(nsColor: .secondaryLabelColor))
                    .frame(width: max(0, x - SeekBarGeometry.inset), height: 4)
                    .offset(x: SeekBarGeometry.inset)
                Image(systemName: isPlaying ? "play.fill" : "pause.fill")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.primary)
                    .frame(width: 16, height: 16)
                    .background(Color(nsColor: .controlColor), in: RoundedRectangle(cornerRadius: 4))
                    .shadow(color: .black.opacity(0.2), radius: 2, y: 1)
                    .offset(x: x - SeekBarGeometry.inset)
            }
            .frame(width: width, height: 28)
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                switch phase {
                case .active(let location):
                    hoverX = isEnabled ? location.x : nil
                case .ended:
                    hoverX = nil
                }
            }
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { event in
                    guard isEnabled else { return }
                    feedbackTask?.cancel()
                    if preview == nil { onEditingChanged(true) }
                    let target = SeekBarGeometry.time(at: event.location.x, duration: duration, width: width)
                    preview = target
                    onPreview(target)
                }
                .onEnded { event in
                    guard isEnabled else { return }
                    hoverX = CGRect(x: 0, y: 0, width: width, height: 28).contains(event.location)
                        ? event.location.x : nil
                    let target = SeekBarGeometry.time(at: event.location.x, duration: duration, width: width)
                    onSeek(target)
                    preview = nil
                    onPreview(nil)
                    onEditingChanged(false)
                    showsSeekFeedback = true
                    feedbackTask?.cancel()
                    feedbackTask = Task { @MainActor in
                        do { try await Task.sleep(for: .milliseconds(700)) } catch { return }
                        showsSeekFeedback = false
                    }
                })
            .overlay(alignment: .topLeading) {
                let showsStatus = preview != nil || showsSeekFeedback
                if isEnabled, duration.isFinite, duration > 0, let anchor = showsStatus ? x : hoverX {
                    let time = showsStatus ? (preview ?? value)
                        : SeekBarGeometry.time(at: anchor, duration: duration, width: width)
                    let timestamp = PlayerModel.time(time)
                    SeekBubbleLayout(anchor: anchor) {
                        Text(showsStatus ? "\(timestamp) · \(playbackStatus)" : timestamp)
                            .font(.system(size: 11, weight: .medium, design: .monospaced))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 8)
                            .frame(height: 24)
                            .background(.black.opacity(0.88), in: RoundedRectangle(cornerRadius: 6))
                    }
                    .frame(width: width)
                    .offset(y: -26)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                }
            }
        }
        .frame(minWidth: 62, minHeight: 28, maxHeight: 28)
        .opacity(isEnabled ? 1 : 0.4)
        .animation(.easeOut(duration: 0.15), value: controlActiveState)
        .allowsHitTesting(isEnabled)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(L("播放进度"))
        .accessibilityValue("\(PlayerModel.time(preview ?? value)) / \(PlayerModel.time(duration)), \(playbackStatus)")
        .accessibilityAdjustableAction { direction in
            guard isEnabled else { return }
            switch direction {
            case .increment: onSeek(min(value + Double((1...60).contains(seekStepSeconds) ? seekStepSeconds : 5), duration))
            case .decrement: onSeek(max(value - Double((1...60).contains(seekStepSeconds) ? seekStepSeconds : 5), 0))
            @unknown default: break
            }
        }
        .onChange(of: isEnabled) { _, enabled in if !enabled { reset() } }
        // The owner resets interaction state when closing/changing fullscreen.
        // Destruction must not write bindings back into the disappearing graph.
        .onDisappear {
            feedbackTask?.cancel()
            showsSeekFeedback = false
            hoverX = nil
        }
    }

    private func reset() {
        feedbackTask?.cancel()
        feedbackTask = nil
        showsSeekFeedback = false
        hoverX = nil
        if preview != nil {
            preview = nil
            onPreview(nil)
            onEditingChanged(false)
        }
    }
}

private struct SeekBubbleLayout: Layout {
    let anchor: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let bubble = subviews[0].sizeThatFits(.unspecified)
        return CGSize(width: proposal.width ?? bubble.width, height: bubble.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let bubble = subviews[0]
        let halfWidth = bubble.sizeThatFits(.unspecified).width / 2
        let center = bounds.width < 2 * halfWidth ? bounds.midX
            : bounds.minX + min(max(anchor, halfWidth), bounds.width - halfWidth)
        bubble.place(at: CGPoint(x: center, y: bounds.minY), anchor: .top, proposal: .unspecified)
    }
}

/// Shared mapping keeps clicks and thumb dragging aligned, including at the ends.
enum SeekBarGeometry {
    static let inset: CGFloat = 8

    static func time(at x: CGFloat, duration: Double, width: CGFloat) -> Double {
        guard duration.isFinite, duration > 0, width > inset * 2, x.isFinite else { return 0 }
        return Double(min(max((x - inset) / (width - inset * 2), 0), 1)) * duration
    }

    static func position(for time: Double, duration: Double, width: CGFloat) -> CGFloat {
        guard duration.isFinite, duration > 0, time.isFinite else { return inset }
        return inset + CGFloat(min(max(time / duration, 0), 1)) * max(0, width - inset * 2)
    }
}
