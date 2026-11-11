import Foundation

/// PI controller that nudges the resampling ratio to keep a ring buffer's fill
/// at `targetFrames`. Operates on an exponential moving average of the fill.
///
/// `update` returns a multiplicative factor in `[1 - maxCorrection, 1 + maxCorrection]`;
/// above 1 when the buffer is too full (consume faster).
public struct DriftController {
    public var targetFrames: Int
    public let maxCorrection: Double

    public var kp: Double = 2e-6
    public var ki: Double = 1e-9
    public var emaAlpha: Double = 0.01

    private var ema: Double = 0
    private var emaInitialized = false
    private var integral: Double = 0

    public init(targetFrames: Int, maxCorrection: Double = 0.005) {
        self.targetFrames = targetFrames
        self.maxCorrection = maxCorrection
    }

    public mutating func update(fillFrames: Int) -> Double {
        let fill = Double(fillFrames)
        if emaInitialized {
            ema += emaAlpha * (fill - ema)
        } else {
            ema = fill
            emaInitialized = true
        }
        let error = ema - Double(targetFrames)

        // Anti-windup: keep ki * integral within +/- maxCorrection.
        integral += error
        let integralLimit = ki > 0 ? maxCorrection / ki : 0
        integral = min(max(integral, -integralLimit), integralLimit)

        let raw = kp * error + ki * integral
        return 1 + min(max(raw, -maxCorrection), maxCorrection)
    }

    public mutating func reset() {
        emaInitialized = false
        ema = 0
        integral = 0
    }
}
