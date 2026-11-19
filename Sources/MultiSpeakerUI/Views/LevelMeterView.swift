import SwiftUI

/// Horizontal level bar for a 0…1 level (dBFS -60…0): green below -12 dBFS,
/// yellow from -12 to -3 dBFS, red above -3 dBFS.
public struct LevelMeterView: View {
    /// -12 dBFS and -3 dBFS on the -60…0 dB scale.
    static let yellowThreshold: CGFloat = 0.8
    static let redThreshold: CGFloat = 0.95

    let level: Float

    public init(level: Float) {
        self.level = level
    }

    public var body: some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            let filled = width * CGFloat(min(max(level.isFinite ? level : 0, 0), 1))
            ZStack(alignment: .leading) {
                Rectangle().fill(.quaternary)
                HStack(spacing: 0) {
                    Rectangle().fill(.green).frame(width: width * Self.yellowThreshold)
                    Rectangle().fill(.yellow).frame(width: width * (Self.redThreshold - Self.yellowThreshold))
                    Rectangle().fill(.red)
                }
                .frame(width: width, alignment: .leading)
                .mask(alignment: .leading) {
                    Rectangle().frame(width: filled)
                }
            }
        }
        .frame(height: 6)
        .clipShape(RoundedRectangle(cornerRadius: 3))
        .accessibilityElement()
        .accessibilityLabel("Livello")
        .accessibilityValue("\(Int((min(max(level, 0), 1) * 100).rounded())) %")
    }
}

/// Meter of one speaker. Reads `LevelMeters` in its own body so the 20 Hz updates
/// redraw only this bar, not the speaker row or the list.
struct OutputMeterView: View {
    let meters: LevelMeters
    let uid: String

    var body: some View {
        LevelMeterView(level: meters.level(for: uid))
    }
}

/// Meter of the captured audio, same isolation as `OutputMeterView`.
struct InputMeterView: View {
    let meters: LevelMeters

    var body: some View {
        SegmentedLevelMeterView(level: meters.inputLevel)
    }
}

/// Compact VU-style meter for the toolbar: equal bars that light up left to right,
/// with the same colour thresholds as `LevelMeterView` (-12 and -3 dBFS).
struct SegmentedLevelMeterView: View {
    static let segments = 16
    let level: Float

    var body: some View {
        let lit = Int((CGFloat(min(max(level.isFinite ? level : 0, 0), 1)) * CGFloat(Self.segments)).rounded())
        HStack(spacing: 2) {
            ForEach(0..<Self.segments, id: \.self) { index in
                RoundedRectangle(cornerRadius: 1)
                    .fill(index < lit ? Self.color(for: index) : Color.primary.opacity(0.12))
                    .frame(width: 3, height: 12)
            }
        }
        .accessibilityElement()
        .accessibilityLabel("Livello dell'audio ricevuto")
        .accessibilityValue("\(Int((min(max(level, 0), 1) * 100).rounded())) %")
    }

    static func color(for index: Int) -> Color {
        let position = CGFloat(index + 1) / CGFloat(segments)
        if position > LevelMeterView.redThreshold { return .red }
        if position > LevelMeterView.yellowThreshold { return .yellow }
        return .green
    }
}
