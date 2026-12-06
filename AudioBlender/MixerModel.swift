import AppKit
import Combine
import CoreAudio
import ServiceManagement

// One row in the mixer. An app can own several audio processes (browsers, Discord...).
struct AudioApp: Identifiable, Equatable {
    let id: String
    let name: String
    let icon: NSImage?
    let processObjectIDs: [AudioObjectID]
    let isPlaying: Bool

    static func == (lhs: AudioApp, rhs: AudioApp) -> Bool {
        let sameIdentity = lhs.id == rhs.id && lhs.name == rhs.name
        let sameState = lhs.processObjectIDs == rhs.processObjectIDs && lhs.isPlaying == rhs.isPlaying
        return sameIdentity && sameState
    }
}

// Tracks which apps play audio, stores their volumes and keeps one tap per quieted app.
// Everything runs on the main thread (timer and Core Audio listeners use the main queue).
final class MixerModel: ObservableObject {
    @Published private(set) var visibleApps: [AudioApp] = []
    @Published private(set) var sliderValues: [String: Float] = [:]
    @Published private(set) var mutedAppIDs: Set<String> = []
    @Published private(set) var lastError: String?
    @Published private(set) var isCaptureDenied = false
    @Published var launchAtLogin: Bool = SMAppService.mainApp.status == .enabled {
        didSet {
            // Keep the menu checkmark truthful when macOS refuses the change.
            if !applyLaunchAtLogin() {
                launchAtLogin = oldValue
            }
        }
    }

    private let stoppedAppVisibleSeconds: TimeInterval = 4
    private let fullVolumeThreshold: Float = 0.999
    private let ownProcessID = ProcessInfo.processInfo.processIdentifier
    private let appResolver = AudioAppResolver()
    private let settings = MixerSettings()

    private var allApps: [String: AudioApp] = [:]
    private var lastPlayedAt: [String: Date] = [:]
    private var activeTaps: [String: ProcessTap] = [:]
    private var refreshTimer: Timer?

    init() {
        sliderValues = settings.loadSliderValues()
        mutedAppIDs = settings.loadMutedAppIDs()

        startRefreshTimer()
        listenForAudioProcessChanges()
        listenForOutputDeviceChanges()
        listenForAppTermination()

        refresh()
    }

    deinit {
        refreshTimer?.invalidate()
        stopAllTaps()
    }

    // MARK: - Actions from the UI

    func sliderValue(for appID: String) -> Float {
        sliderValues[appID] ?? 1
    }

    func isMuted(_ appID: String) -> Bool {
        mutedAppIDs.contains(appID)
    }

    func setSliderValue(_ value: Float, for appID: String) {
        sliderValues[appID] = max(0, min(value, 1))
        saveSettings()
        updateTaps()
    }

    func toggleMute(_ appID: String) {
        if mutedAppIDs.contains(appID) {
            mutedAppIDs.remove(appID)
        } else {
            mutedAppIDs.insert(appID)
        }

        saveSettings()
        updateTaps()
    }

    func resetVolume(for appID: String) {
        sliderValues[appID] = nil
        mutedAppIDs.remove(appID)
        saveSettings()
        updateTaps()
    }

    func resetAllVolumes() {
        sliderValues = [:]
        mutedAppIDs = []
        saveSettings()
        updateTaps()
    }

    func openPrivacySettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security") else { return }

        NSWorkspace.shared.open(url)
    }

    func checkCapturePermission() {
        let isDenied = AudioCapturePermission.isDenied
        if isCaptureDenied != isDenied {
            isCaptureDenied = isDenied
        }
    }

    // Apps with a saved volume below 100 % or muted, including apps that are not running.
    var overriddenAppIDs: Set<String> {
        let loweredAppIDs = sliderValues.filter { $0.value < fullVolumeThreshold }.keys
        return mutedAppIDs.union(loweredAppIDs)
    }

    func apps(withIDs appIDs: Set<String>) -> [AudioApp] {
        appIDs.map(makeApp).sorted(by: isOrderedByName)
    }

    // Running apps come from the live list, others are looked up by bundle ID.
    private func makeApp(_ appID: String) -> AudioApp {
        if let runningApp = allApps[appID] {
            return runningApp
        }

        let installedApp = appResolver.installedApp(bundleID: appID)
        return AudioApp(
            id: appID,
            name: installedApp?.name ?? appID,
            icon: installedApp?.icon,
            processObjectIDs: [],
            isPlaying: false
        )
    }

    // MARK: - Observing

    private func startRefreshTimer() {
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            self?.refresh()
        }

        RunLoop.main.add(timer, forMode: .common)
        refreshTimer = timer
    }

    private func listenForAudioProcessChanges() {
        var address = AudioObjectID.propertyAddress(kAudioHardwarePropertyProcessObjectList)
        AudioObjectAddPropertyListenerBlock(.system, &address, .main) { [weak self] _, _ in
            self?.refresh()
        }
    }

    // Taps are bound to the output device, so rebuild them when the user switches output.
    private func listenForOutputDeviceChanges() {
        var address = AudioObjectID.propertyAddress(kAudioHardwarePropertyDefaultOutputDevice)
        AudioObjectAddPropertyListenerBlock(.system, &address, .main) { [weak self] _, _ in
            self?.stopAllTaps()
            self?.updateTaps()
        }
    }

    private func listenForAppTermination() {
        NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.stopAllTaps()
        }
    }

    // MARK: - Refresh

    private func refresh() {
        guard let processObjects = try? AudioObjectID.audioProcessObjects() else { return }

        allApps = groupProcessesByApp(processObjects)
        rememberPlayingApps()

        let newVisibleApps = findVisibleApps()
        if newVisibleApps != visibleApps {
            visibleApps = newVisibleApps
        }

        updateTaps()
    }

    private func groupProcessesByApp(_ processObjects: [AudioObjectID]) -> [String: AudioApp] {
        var processesByApp: [String: [AudioObjectID]] = [:]
        var resolvedApps: [String: ResolvedApp] = [:]
        var playingAppIDs: Set<String> = []
        var liveProcessIDs: Set<pid_t> = []

        for processObject in processObjects {
            guard let processID = try? processObject.processID(),
                  processID > 0,
                  processID != ownProcessID
            else { continue }

            let app = appResolver.resolve(processID: processID, bundleID: processObject.processBundleID())
            liveProcessIDs.insert(processID)

            if app.isBackgroundProcess {
                continue
            }
            resolvedApps[app.id] = app
            processesByApp[app.id, default: []].append(processObject)

            if processObject.isProcessPlayingAudio() {
                playingAppIDs.insert(app.id)
            }
        }

        appResolver.forgetProcesses(except: liveProcessIDs)

        var apps: [String: AudioApp] = [:]
        for (appID, objectIDs) in processesByApp {
            let resolvedApp = resolvedApps[appID]
            apps[appID] = AudioApp(
                id: appID,
                name: resolvedApp?.name ?? appID,
                icon: resolvedApp?.icon,
                processObjectIDs: objectIDs.sorted(),
                isPlaying: playingAppIDs.contains(appID)
            )
        }
        return apps
    }

    private func rememberPlayingApps() {
        let now = Date()
        for app in allApps.values where app.isPlaying {
            lastPlayedAt[app.id] = now
        }
    }

    // Playing apps plus apps that stopped a moment ago (so rows don't flicker).
    private func findVisibleApps() -> [AudioApp] {
        let visible = allApps.values.filter { isRecentlyPlaying($0) }
        return visible.sorted(by: isOrderedByName)
    }

    private func isOrderedByName(_ first: AudioApp, _ second: AudioApp) -> Bool {
        first.name.localizedCaseInsensitiveCompare(second.name) == .orderedAscending
    }

    private func isRecentlyPlaying(_ app: AudioApp) -> Bool {
        if app.isPlaying {
            return true
        }

        guard let lastPlayed = lastPlayedAt[app.id] else { return false }

        let secondsSinceStop = Date().timeIntervalSince(lastPlayed)
        return secondsSinceStop < stoppedAppVisibleSeconds
    }

    // MARK: - Taps

    // Apps at 100 % get no tap and play directly, as if AudioBlender wasn't running.
    private func updateTaps() {
        let wantedGains = findAppsNeedingTap()

        removeUnneededTaps(wantedGains: wantedGains)
        updateProcessesOfActiveTaps()
        updateGainOfActiveTaps(wantedGains: wantedGains)

        // Slider drags call this many times a second, so only query Core Audio when a tap is missing.
        let appsWithoutTap = wantedGains.filter { activeTaps[$0.key] == nil }
        guard !appsWithoutTap.isEmpty else {
            lastError = nil
            return
        }

        // A denied tap only delivers silence and would mute the app completely.
        checkCapturePermission()
        guard !isCaptureDenied else { return }

        guard let outputDevice = findOutputDevice() else { return }

        let liveProcessObjects = Set((try? AudioObjectID.audioProcessObjects()) ?? [])
        var allTapsRunning = true

        for (appID, gain) in appsWithoutTap {
            let isRunning = startTap(
                appID: appID,
                gain: gain,
                outputDevice: outputDevice,
                liveProcessObjects: liveProcessObjects
            )
            allTapsRunning = allTapsRunning && isRunning
        }

        if allTapsRunning {
            lastError = nil
        }
    }

    private func findAppsNeedingTap() -> [String: Float] {
        var wantedGains: [String: Float] = [:]

        for appID in allApps.keys {
            let slider = isMuted(appID) ? 0 : sliderValue(for: appID)
            if slider < fullVolumeThreshold {
                wantedGains[appID] = VolumeCurve.gain(forSlider: slider)
            }
        }
        return wantedGains
    }

    private func removeUnneededTaps(wantedGains: [String: Float]) {
        for (appID, tap) in activeTaps where wantedGains[appID] == nil {
            tap.stop()
            activeTaps[appID] = nil
        }
    }

    // A new helper process (e.g. a browser tab) joins the running tap instead of rebuilding it,
    // which would let the app play at full volume for a moment.
    private func updateProcessesOfActiveTaps() {
        for (appID, tap) in activeTaps {
            guard let processObjectIDs = allApps[appID]?.processObjectIDs,
                  processObjectIDs != tap.processObjectIDs
            else { continue }

            do {
                try tap.updateProcesses(processObjectIDs)
            } catch let error as CoreAudioError where error.isStaleObject {
                // A process quit meanwhile; keep the current tap and try again on the next refresh.
                continue
            } catch {
                NSLog("AudioBlender: rebuilding tap of %@ (%@)", appID, error.localizedDescription)
                tap.stop()
                activeTaps[appID] = nil
            }
        }
    }

    private func updateGainOfActiveTaps(wantedGains: [String: Float]) {
        for (appID, tap) in activeTaps {
            if let gain = wantedGains[appID] {
                tap.gain = gain
            }
        }
    }

    // Returns false when the tap could not be started (it is retried on the next refresh).
    private func startTap(
        appID: String,
        gain: Float,
        outputDevice: AudioDeviceID,
        liveProcessObjects: Set<AudioObjectID>
    ) -> Bool {
        guard let app = allApps[appID] else { return true }

        // Processes can quit between refreshes; tapping a dead one fails the whole tap.
        let liveObjectIDs = app.processObjectIDs.filter { liveProcessObjects.contains($0) }
        guard !liveObjectIDs.isEmpty else { return true }

        let tap = ProcessTap(processObjectIDs: liveObjectIDs, gain: gain)
        do {
            try tap.start(outputDeviceID: outputDevice)
            activeTaps[appID] = tap
            return true
        } catch let error as CoreAudioError where error.isStaleObject {
            NSLog("AudioBlender: process of %@ went away, retrying on next refresh", appID)
            return true
        } catch {
            report(error)
            return false
        }
    }

    private func findOutputDevice() -> AudioDeviceID? {
        do {
            return try AudioObjectID.defaultOutputDevice()
        } catch {
            report(error)
            return nil
        }
    }

    private func stopAllTaps() {
        for tap in activeTaps.values {
            tap.stop()
        }
        activeTaps.removeAll()
    }

    // MARK: - Settings and errors

    private func saveSettings() {
        settings.save(sliderValues: sliderValues, mutedAppIDs: mutedAppIDs)
    }

    private func applyLaunchAtLogin() -> Bool {
        do {
            if launchAtLogin {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            return true
        } catch {
            report(error)
            return false
        }
    }

    private func report(_ error: Error) {
        let message = error.localizedDescription
        guard lastError != message else { return }

        // Failed taps are retried every second, so log each message only once.
        lastError = message
        NSLog("AudioBlender: %@", message)
    }
}
