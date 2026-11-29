import SwiftUI

struct WaveformStrip: View {
    let frame: WaveformFrame?
    let error: WaveformError?
    let duration: Double
    let position: Double
    let focused: Bool
    let seek: (Double) -> Void
    @State private var hoverX: CGFloat?

    private var status: String? {
        if let error { return L(error == .noAudio ? "没有音轨" : "无法读取音轨") }
        if frame == nil || frame?.levels.count != frame?.total { return L("正在分析音轨…") }
        return nil
    }

    var body: some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            Canvas { context, size in
                let inset = SeekBarGeometry.inset
                let span = max(0, size.width - 2 * inset)
                guard span > 0, error == nil else { return }
                let levels = frame?.levels ?? []
                let total = frame?.total ?? 1
                let drawn = span * CGFloat(levels.count) / CGFloat(total)
                if drawn < span {
                    let pending = CGRect(x: inset + drawn, y: 0, width: span - drawn, height: size.height)
                    context.fill(Path(roundedRect: pending, cornerRadius: 2), with: .color(.secondary.opacity(0.12)))
                }
                let center = size.height / 2
                let columns = Int(ceil(drawn))
                var strokes = Path()
                for column in 0..<columns {
                    let start = min(levels.count - 1, Int(CGFloat(column) / span * CGFloat(total)))
                    let end = min(levels.count, max(start + 1, Int(CGFloat(column + 1) / span * CGFloat(total))))
                    let height = max(0.6, CGFloat(levels[start..<end].max() ?? 0) * (center - 2))
                    let x = inset + CGFloat(column) + 0.5
                    strokes.move(to: CGPoint(x: x, y: center - height))
                    strokes.addLine(to: CGPoint(x: x, y: center + height))
                }
                context.stroke(strokes, with: .color(focused ? .accentColor : .secondary), lineWidth: 1)
                let marker = SeekBarGeometry.position(for: position, duration: duration, width: width)
                context.fill(Path(CGRect(x: marker - 0.75, y: 0, width: 1.5, height: size.height)), with: .color(.primary))
            }
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                if case .active(let location) = phase { hoverX = location.x } else { hoverX = nil }
            }
            .onTapGesture { location in
                guard let frame, duration > 0, error == nil else { return }
                let target = SeekBarGeometry.time(at: location.x, duration: duration, width: width)
                if target <= duration * Double(frame.levels.count) / Double(frame.total) { seek(target) }
            }
            .overlay(alignment: .topLeading) {
                if let hoverX, duration > 0, error == nil {
                    SeekBubbleLayout(anchor: hoverX) {
                        Text(PlayerModel.time(SeekBarGeometry.time(at: hoverX, duration: duration, width: width)))
                            .font(.caption.monospacedDigit()).foregroundStyle(.white)
                            .padding(.horizontal, 6).padding(.vertical, 2)
                            .background(.black.opacity(0.88), in: RoundedRectangle(cornerRadius: 4))
                    }.frame(width: width).offset(y: -18).allowsHitTesting(false)
                }
            }
            .overlay {
                if let status {
                    Text(status).font(.caption).lineLimit(1).padding(.horizontal, 4)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 3))
                        .allowsHitTesting(false)
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(L("音频波形"))
        .accessibilityValue(status ?? PlayerModel.time(position))
    }
}
