import AppKit
import ServiceManagement

@MainActor
final class AppSettings: ObservableObject {
    private let defaults = UserDefaults.standard

    @Published var triggerKey: TriggerKey {
        didSet { defaults.set(triggerKey.rawValue, forKey: "triggerKey") }
    }

    @Published var doubleTapLock: Bool {
        didSet { defaults.set(doubleTapLock, forKey: "doubleTapLock") }
    }

    @Published private(set) var microphoneUID: String? {
        didSet { defaults.set(microphoneUID, forKey: "microphoneUID") }
    }

    @Published private(set) var microphoneName: String? {
        didSet { defaults.set(microphoneName, forKey: "microphoneName") }
    }

    @Published var style: StyleChoice {
        didSet { defaults.set(style.rawValue, forKey: "outputStyle") }
    }

    @Published var rewriteProvider: RewriteProvider {
        didSet { defaults.set(rewriteProvider.rawValue, forKey: "rewriteProvider") }
    }

    @Published var rewriteModel: RewriteModelItem {
        didSet { defaults.set(rewriteModel.rawValue, forKey: "rewriteModel") }
    }

    @Published var remoteBaseURL: String {
        didSet { defaults.set(remoteBaseURL, forKey: "remoteBaseURL") }
    }

    @Published var remoteModel: String {
        didSet { defaults.set(remoteModel, forKey: "remoteModel") }
    }

    @Published var insertMode: InsertMode {
        didSet { defaults.set(insertMode.rawValue, forKey: "insertMode") }
    }

    @Published var spaceBetweenScripts: Bool {
        didSet { defaults.set(spaceBetweenScripts, forKey: "spaceBetweenScripts") }
    }

    @Published var livePreview: Bool {
        didSet { defaults.set(livePreview, forKey: "livePreview") }
    }

    @Published var restoreClipboard: Bool {
        didSet { defaults.set(restoreClipboard, forKey: "restoreClipboard") }
    }

    @Published var modelTier: ModelTier {
        didSet { defaults.set(modelTier.rawValue, forKey: "modelTier") }
    }

    @Published var idleMinutes: Int {
        didSet {
            defaults.set(idleMinutes, forKey: "idleMinutes")
            exportWorkerIdleTimeout()
        }
    }

    @Published var showDockIcon: Bool {
        didSet {
            defaults.set(showDockIcon, forKey: "showDockIcon")
            applyActivationPolicy()
        }
    }

    @Published var playSounds: Bool {
        didSet { defaults.set(playSounds, forKey: "playSounds") }
    }

    @Published var saveHistory: Bool {
        didSet { defaults.set(saveHistory, forKey: "saveHistory") }
    }

    @Published var retentionDays: Int {
        didSet { defaults.set(retentionDays, forKey: "retentionDays") }
    }

    @Published var onboardingDone: Bool {
        didSet { defaults.set(onboardingDone, forKey: "onboardingDone") }
    }

    @Published var apiEnabled: Bool {
        didSet { defaults.set(apiEnabled, forKey: "apiEnabled") }
    }

    @Published var apiPort: Int {
        didSet { defaults.set(apiPort, forKey: "apiPort") }
    }

    @Published private(set) var launchAtLogin: Bool

    static let idleMinuteChoices = [1, 2, 5, 15, 30]
    static let retentionChoices = [7, 30, 90, 0]
    static let defaultAPIPort = 8686
    static let apiPortRange = 1024...65535

    init() {
        defaults.register(defaults: [
            "doubleTapLock": true,
            "spaceBetweenScripts": true,
            "livePreview": true,
            "restoreClipboard": true,
            "idleMinutes": 2,
            "playSounds": true,
            "saveHistory": true,
            "retentionDays": 30,
            "apiPort": Self.defaultAPIPort
        ])
        triggerKey = TriggerKey(rawValue: defaults.string(forKey: "triggerKey") ?? "") ?? .rightOption
        doubleTapLock = defaults.bool(forKey: "doubleTapLock")
        let pinnedUID = defaults.string(forKey: "microphoneUID")
        microphoneUID = pinnedUID
        if let pinnedName = defaults.string(forKey: "microphoneName") {
            microphoneName = pinnedName
        } else {
            let pinnedName = AudioDevices.inputDevices().first { $0.uid == pinnedUID }?.name
            microphoneName = pinnedName
            defaults.set(pinnedName, forKey: "microphoneName")
        }
        style = StyleChoice(rawValue: defaults.string(forKey: "outputStyle") ?? "") ?? .builtIn(.lightClean)
        rewriteProvider = RewriteProvider(rawValue: defaults.string(forKey: "rewriteProvider") ?? "") ?? .local
        rewriteModel = RewriteModelItem(rawValue: defaults.string(forKey: "rewriteModel") ?? "") ?? .large
        remoteBaseURL = defaults.string(forKey: "remoteBaseURL") ?? ""
        remoteModel = defaults.string(forKey: "remoteModel") ?? ""
        insertMode = InsertMode(rawValue: defaults.string(forKey: "insertMode") ?? "") ?? .paste
        spaceBetweenScripts = defaults.bool(forKey: "spaceBetweenScripts")
        livePreview = defaults.bool(forKey: "livePreview")
        restoreClipboard = defaults.bool(forKey: "restoreClipboard")
        modelTier = ModelTier(rawValue: defaults.string(forKey: "modelTier") ?? "") ?? .standard
        idleMinutes = defaults.integer(forKey: "idleMinutes")
        showDockIcon = defaults.bool(forKey: "showDockIcon")
        playSounds = defaults.bool(forKey: "playSounds")
        saveHistory = defaults.bool(forKey: "saveHistory")
        retentionDays = defaults.integer(forKey: "retentionDays")
        onboardingDone = defaults.bool(forKey: "onboardingDone")
        apiEnabled = defaults.bool(forKey: "apiEnabled")
        apiPort = defaults.integer(forKey: "apiPort")
        launchAtLogin = SMAppService.mainApp.status == .enabled
        exportWorkerIdleTimeout()
    }

    func selectMicrophone(_ device: AudioInputDevice?) {
        microphoneName = device?.name
        microphoneUID = device?.uid
    }

    func disconnectedMicrophoneTitle(among devices: [AudioInputDevice]) -> String? {
        guard let uid = microphoneUID, !devices.contains(where: { $0.uid == uid }) else { return nil }
        return "\(microphoneName ?? "已选的麦克风")（未连接，暂用系统默认）"
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            NSLog("Lento: launch at login update failed: \(error.localizedDescription)")
        }
        launchAtLogin = SMAppService.mainApp.status == .enabled
    }

    func applyActivationPolicy() {
        NSApp.setActivationPolicy(showDockIcon ? .regular : .accessory)
    }

    private func exportWorkerIdleTimeout() {
        setenv("LENTO_WORKER_IDLE_SECS", String(max(1, idleMinutes) * 60), 1)
    }
}
