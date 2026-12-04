import Foundation

// Saves slider positions and muted apps between launches (keyed by bundle ID).
final class MixerSettings
{
    private let defaults = UserDefaults.standard
    private let sliderValuesKey = "volumes"
    private let mutedAppIDsKey = "muted"

    func loadSliderValues() -> [String: Float]
    {
        guard let stored = defaults.dictionary(forKey: sliderValuesKey) as? [String: Double] else
        {
            return [:]
        }

        let sliderValues = stored.mapValues { Float($0) }
        return sliderValues
    }

    func loadMutedAppIDs() -> Set<String>
    {
        let stored = defaults.stringArray(forKey: mutedAppIDsKey) ?? []
        return Set(stored)
    }

    func save(sliderValues: [String: Float], mutedAppIDs: Set<String>)
    {
        let storedSliderValues = sliderValues.mapValues { Double($0) }
        let storedMutedAppIDs = Array(mutedAppIDs)

        defaults.set(storedSliderValues, forKey: sliderValuesKey)
        defaults.set(storedMutedAppIDs, forKey: mutedAppIDsKey)
    }
}
