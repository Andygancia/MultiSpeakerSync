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
