import Foundation

// Logarithmic (decibel) slider: 100 % = 0 dB, 50 % = -25 dB, 1 % = about -50 dB, 0 % = silence.
enum VolumeCurve
{
    static let dynamicRangeDecibels: Float = 50

    static func gain(forSlider slider: Float) -> Float
    {
        if slider <= 0
        {
            return 0
        }

        let clampedSlider = min(slider, 1)
        let decibels = (clampedSlider - 1) * dynamicRangeDecibels
        let gain = powf(10, decibels / 20)
        return gain
    }
}
