import AppKit
import Combine
import CoreAudio
import ServiceManagement

/// Jedna aplikace v mixeru. Aplikace může mít víc audio procesů
/// (Chrome, Safari, Discord... přehrávají zvuk přes pomocné procesy).
struct AudioApp: Identifiable, Equatable {
    let id: String              // bundle ID aplikace, např. "com.spotify.client"
    let name: String
    let icon: NSImage?
    let processObjectIDs: [AudioObjectID]
    let isPlaying: Bool

    static func == (lhs: AudioApp, rhs: AudioApp) -> Bool {
        lhs.id == rhs.id && lhs.name == rhs.name && lhs.processObjectIDs == rhs.processObjectIDs && lhs.isPlaying == rhs.isPlaying
    }
}

/// "Mozek" aplikace: sleduje, kdo hraje, drží hlasitosti a spravuje tapy.
/// Vše běží na hlavním vlákně (Timer i Core Audio listenery jsou na main queue).
final class MixerModel: ObservableObject {
    /// Aplikace zobrazené v menu (jen ty, které hrají, nebo hrály před chvílí).
    @Published private(set) var apps: [AudioApp] = []
    @Published private(set) var volumes: [String: Float] = [:]
    @Published private(set) var muted: Set<String> = []
    @Published private(set) var lastError: String?
    @Published var launchAtLogin: Bool = SMAppService.mainApp.status == .enabled {
        didSet { updateLaunchAtLogin() }
    }

    /// Jak dlouho ještě ukazovat aplikaci po tom, co přestala hrát (aby řádky neblikaly).
    private let gracePeriod: TimeInterval = 4
    private var lastPlayed: [String: Date] = [:]
    private var allGroups: [String: AudioApp] = [:]
    private var taps: [String: ProcessTap] = [:]
    private var appCache: [pid_t: (id: String, name: String, icon: NSImage?)] = [:]
    private var timer: Timer?
    private let ownPID = ProcessInfo.processInfo.processIdentifier

    private let volumesKey = "volumes"
    private let mutedKey = "muted"

    init() {
        loadSettings()
        startObserving()
        refresh()
    }

    deinit {
        timer?.invalidate()
        stopAllTaps()
    }

    // MARK: - Veřejné API pro UI

    func volume(for appID: String) -> Float {
        volumes[appID] ?? 1
    }

    func isMuted(_ appID: String) -> Bool {
        muted.contains(appID)
    }

    func setVolume(_ value: Float, for appID: String) {
        volumes[appID] = max(0, min(value, 1))
        saveSettings()
        reconcileTaps()
    }

    func toggleMute(_ appID: String) {
        if muted.contains(appID) { muted.remove(appID) } else { muted.insert(appID) }
        saveSettings()
        reconcileTaps()
    }

    func resetAll() {
        volumes = [:]
        muted = []
        saveSettings()
        reconcileTaps()
    }

    func openPrivacySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security") {
            NSWorkspace.shared.open(url)
        }
    }

    // MARK: - Sledování

    private func startObserving() {
        // 1) Pravidelná kontrola, kdo hraje (levné, jednou za sekundu).
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in self?.refresh() }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer

        // 2) Okamžitá reakce, když se objeví/zmizí audio proces.
        var processListAddress = AudioObjectID.address(kAudioHardwarePropertyProcessObjectList)
        AudioObjectAddPropertyListenerBlock(.system, &processListAddress, .main) { [weak self] _, _ in
            self?.refresh()
        }

        // 3) Když uživatel přepne výstup (např. připojí AirPods), musíme tapy postavit znovu
        //    nad novým zařízením.
        var defaultOutputAddress = AudioObjectID.address(kAudioHardwarePropertyDefaultOutputDevice)
        AudioObjectAddPropertyListenerBlock(.system, &defaultOutputAddress, .main) { [weak self] _, _ in
            self?.stopAllTaps()
            self?.reconcileTaps()
        }

        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification,
                                               object: nil, queue: .main) { [weak self] _ in
            self?.stopAllTaps()
        }
    }

    private func refresh() {
        guard let objects = try? AudioObjectID.audioProcessObjects() else { return }

        var processes: [String: [AudioObjectID]] = [:]
        var playing: Set<String> = []
        var info: [String: (name: String, icon: NSImage?)] = [:]
        var livePIDs: Set<pid_t> = []

        for object in objects {
            guard let pid = try? object.processPID(), pid > 0, pid != ownPID else { continue }
            livePIDs.insert(pid)
            let app = resolveApp(pid: pid, bundleID: object.processBundleID())
            processes[app.id, default: []].append(object)
            info[app.id] = (app.name, app.icon)
            if object.processIsRunningOutput() { playing.insert(app.id) }
        }
        appCache = appCache.filter { livePIDs.contains($0.key) }

        let now = Date()
        for id in playing { lastPlayed[id] = now }

        allGroups = processes.reduce(into: [:]) { result, entry in
            let (id, objectIDs) = entry
            result[id] = AudioApp(id: id,
                                  name: info[id]?.name ?? id,
                                  icon: info[id]?.icon,
                                  processObjectIDs: objectIDs.sorted(),
                                  isPlaying: playing.contains(id))
        }

        let visible = allGroups.values
            .filter { app in
                app.isPlaying || (lastPlayed[app.id].map { now.timeIntervalSince($0) < gracePeriod } ?? false)
            }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }

        if visible != apps { apps = visible }
        reconcileTaps()
    }

    /// Zjistí, ke které "opravdové" aplikaci proces patří.
    private func resolveApp(pid: pid_t, bundleID: String?) -> (id: String, name: String, icon: NSImage?) {
        if let cached = appCache[pid] { return cached }

        var app = NSRunningApplication(processIdentifier: pid)

        // Pomocné procesy (WebKit, "Chrome Helper"...) mají "zodpovědný" proces = hlavní aplikaci.
        if let responsible = responsiblePID(for: pid), responsible != pid,
           let parent = NSRunningApplication(processIdentifier: responsible) {
            app = parent
        }

        // Záloha: helper "com.google.Chrome.helper" -> hlavní aplikace "com.google.Chrome".
        if app?.activationPolicy != .regular, let helperID = app?.bundleIdentifier ?? bundleID {
            if let parent = NSWorkspace.shared.runningApplications.first(where: { candidate in
                guard candidate.activationPolicy == .regular, let id = candidate.bundleIdentifier else { return false }
                return helperID.hasPrefix(id + ".")
            }) {
                app = parent
            }
        }

        let id = app?.bundleIdentifier ?? bundleID ?? "pid-\(pid)"
        let name = app?.localizedName ?? bundleID ?? "PID \(pid)"
        let result = (id: id, name: name, icon: app?.icon)
        appCache[pid] = result
        return result
    }

    // MARK: - Tapy

    /// Tap vytváříme jen pro aplikace, které nemají 100 % (nebo jsou ztlumené).
    /// Aplikace na 100 % jdou přímo do reproduktorů, jako by AudioBlender neexistoval.
    private func reconcileTaps() {
        var wanted: [String: (objects: [AudioObjectID], gain: Float)] = [:]
        for (id, app) in allGroups {
            let slider = muted.contains(id) ? 0 : volume(for: id)
            if slider < 0.999 { wanted[id] = (app.processObjectIDs, MixerModel.gain(forSlider: slider)) }
        }

        // Zrušit tapy, které už nejsou potřeba.
        for (id, tap) in taps where wanted[id] == nil || wanted[id]?.objects != tap.processObjectIDs {
            tap.stop()
            taps[id] = nil
        }

        guard !wanted.isEmpty else { return }

        let outputDevice: AudioDeviceID
        do {
            outputDevice = try AudioObjectID.defaultOutputDevice()
        } catch {
            report(error)
            return
        }

        for (id, target) in wanted {
            if let tap = taps[id] {
                tap.volume = target.gain
                continue
            }
            let tap = ProcessTap(processObjectIDs: target.objects, volume: target.gain)
            do {
                try tap.start(outputDeviceID: outputDevice)
                taps[id] = tap
                lastError = nil
            } catch {
                report(error)
            }
        }
    }

    /// Rozsah slideru v decibelech: 100 % = 0 dB, 1 % ≈ -50 dB, 0 % = úplné ticho.
    static let dynamicRangeDB: Float = 50

    /// Logaritmický (decibelový) převod polohy slideru na zesílení.
    /// Ucho vnímá hlasitost logaritmicky, takže lineární slider by byl
    /// "hluchý" v horní polovině a všechno by se dělo až u nuly.
    /// Příklad: 75 % ≈ -12,5 dB (0,24×), 50 % = -25 dB (0,056×), 25 % ≈ -37,5 dB (0,013×).
    static func gain(forSlider slider: Float) -> Float {
        guard slider > 0 else { return 0 }
        let decibels = (min(slider, 1) - 1) * dynamicRangeDB
        return powf(10, decibels / 20)
    }

    private func stopAllTaps() {
        taps.values.forEach { $0.stop() }
        taps.removeAll()
    }

    private func report(_ error: Error) {
        let message = error.localizedDescription
        if lastError != message { lastError = message }
        NSLog("AudioBlender: %@", message)
    }

    // MARK: - Nastavení

    private func loadSettings() {
        let defaults = UserDefaults.standard
        if let stored = defaults.dictionary(forKey: volumesKey) as? [String: Double] {
            volumes = stored.mapValues { Float($0) }
        }
        muted = Set(defaults.stringArray(forKey: mutedKey) ?? [])
    }

    private func saveSettings() {
        let defaults = UserDefaults.standard
        defaults.set(volumes.mapValues { Double($0) }, forKey: volumesKey)
        defaults.set(Array(muted), forKey: mutedKey)
    }

    private func updateLaunchAtLogin() {
        do {
            if launchAtLogin {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            report(error)
        }
    }
}

// MARK: - Zodpovědný proces

/// `responsibility_get_pid_responsible_for_pid` je systémová funkce (není v hlavičkách),
/// kterou používá i Monitor aktivity. Načítáme ji dynamicky; když chybí, použije se záloha.
private typealias ResponsibilityFunction = @convention(c) (pid_t) -> pid_t

private let responsibilityFunction: ResponsibilityFunction? = {
    let rtldDefault = UnsafeMutableRawPointer(bitPattern: -2) // RTLD_DEFAULT
    guard let symbol = dlsym(rtldDefault, "responsibility_get_pid_responsible_for_pid") else { return nil }
    return unsafeBitCast(symbol, to: ResponsibilityFunction.self)
}()

private func responsiblePID(for pid: pid_t) -> pid_t? {
    guard let function = responsibilityFunction else { return nil }
    let result = function(pid)
    return result > 0 ? result : nil
}
