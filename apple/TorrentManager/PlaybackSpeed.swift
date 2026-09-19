import Foundation

/// The supported playback-speed domain, represented as integer tenths so
/// repeated adjustments cannot accumulate floating-point drift.
enum PlaybackSpeed {
    static let minimum: Float = 0.5
    static let maximum: Float = 4.0
    static let normal: Float = 1.0

    private static let minimumStep = 5
    private static let maximumStep = 40
    private static let normalStep = 10

    /// Clamps a requested speed to the supported range and snaps it to 0.1x.
    /// Non-finite values are treated as corrupt input and reset to normal speed.
    static func normalized(_ requestedSpeed: Float) -> Float {
        speed(for: step(for: requestedSpeed))
    }

    /// Returns a persisted speed in a form that is safe to use with the player.
    /// Missing and non-positive preferences represent no usable saved value.
    static func restored(from storedSpeed: Float?) -> Float {
        guard let storedSpeed, storedSpeed.isFinite, storedSpeed > 0 else {
            return normal
        }
        return normalized(storedSpeed)
    }

    /// Moves a speed by a number of 0.1x steps and clamps at both boundaries.
    static func adjusted(_ speed: Float, by stepCount: Int) -> Float {
        let currentStep = step(for: speed)
        let adjustedStep: Int

        if stepCount > 0 {
            adjustedStep = min(maximumStep, currentStep + min(stepCount, maximumStep))
        } else {
            adjustedStep = max(minimumStep, currentStep + max(stepCount, -maximumStep))
        }

        return self.speed(for: adjustedStep)
    }

    private static func step(for speed: Float) -> Int {
        guard speed.isFinite else { return normalStep }
        let clampedSpeed = min(maximum, max(minimum, speed))
        return Int((clampedSpeed * 10).rounded())
    }

    private static func speed(for step: Int) -> Float {
        Float(min(maximumStep, max(minimumStep, step))) / 10
    }
}
