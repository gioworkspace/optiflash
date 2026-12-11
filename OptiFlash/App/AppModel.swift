import Foundation
import OptiFlashCore
import SwiftUI

enum ContentKind: String, CaseIterable, Identifiable {
    case text, image
    var id: String { rawValue }
}

struct ShareItem: Identifiable {
    let id = UUID()
    let urls: [URL]
}

/// Root state: navigation, dial mode, drafts and camera lifecycle. Mode or tab
/// changes while an optical session runs require explicit confirmation, which
/// stops the session first; nothing ever resumes automatically.
@MainActor
final class AppModel: ObservableObject {
    @Published private(set) var tab: AppTab = .operate
    @Published private(set) var mode: DialMode {
        didSet { UserDefaults.standard.set(mode.rawValue, forKey: "lastDialMode") }
    }
    @Published var txContent: ContentKind = .text
    @Published var rxContent: ContentKind = .text
    @Published var textDraft: String {
        didSet { UserDefaults.standard.set(textDraft, forKey: "textDraft") }
    }
    @Published var pendingMode: DialMode?
    @Published var pendingTab: AppTab?
    @Published var shareItem: ShareItem?

    let settings: SettingsStore
    let events: EventLog
    let sessions: SessionStore
    let camera: CameraController
    let benchmark: BenchmarkController
    private var sceneActive = true

    init() {
        let settings = SettingsStore()
        let events = EventLog()
        let sessions = SessionStore()
        let camera = CameraController()
        self.settings = settings
        self.events = events
        self.sessions = sessions
        self.camera = camera
        self.benchmark = BenchmarkController(camera: camera, settings: settings, events: events, sessions: sessions)
        let defaults = UserDefaults.standard
        let storedMode: Int? = defaults.object(forKey: "lastDialMode") == nil ? nil : defaults.integer(forKey: "lastDialMode")
        mode = storedMode.flatMap(DialMode.init(rawValue:)) ?? .test
        textDraft = UserDefaults.standard.string(forKey: "textDraft") ?? ""
        camera.setExposureChoice(settings.exposureChoice)
        #if DEBUG
        // Simulator screenshot runs only (CI): `-OFScreenshotTab archive`.
        if let name = UserDefaults.standard.string(forKey: "OFScreenshotTab"), let start = AppTab(rawValue: name) {
            tab = start
        }
        #endif
    }

    var cameraNeeded: Bool {
        guard sceneActive, tab == .operate else { return false }
        switch mode {
        case .rx: return true
        case .test: return benchmark.role == .receiver
        case .tx: return false
        }
    }

    func refreshCamera() {
        if cameraNeeded {
            camera.startPreview(preferredFPS: settings.preferredFPS > 0 ? settings.preferredFPS : nil,
                                thresholdMode: settings.thresholdMode)
        } else if !camera.isRecording {
            camera.stopPreview()
        }
    }

    func requestMode(_ newMode: DialMode) {
        guard newMode != mode else { return }
        if benchmark.isActive {
            pendingMode = newMode
            return
        }
        mode = newMode
        Haptics.selection(enabled: settings.hapticsEnabled)
        refreshCamera()
    }

    func requestTab(_ newTab: AppTab) {
        guard newTab != tab else { return }
        if benchmark.isActive && newTab != .operate {
            pendingTab = newTab
            return
        }
        tab = newTab
        refreshCamera()
    }

    func confirmPendingNavigation() {
        benchmark.stop(.modeChange)
        if let pendingMode { mode = pendingMode }
        if let pendingTab { tab = pendingTab }
        pendingMode = nil
        pendingTab = nil
        refreshCamera()
    }

    func cancelPendingNavigation() {
        pendingMode = nil
        pendingTab = nil
    }

    func scenePhaseChanged(_ phase: ScenePhase) {
        sceneActive = phase == .active
        if !sceneActive {
            // Safety first: stop optical activity immediately on leaving active state.
            benchmark.handleAppInactive()
            camera.stopPreview()
        } else {
            camera.refreshAuthorization()
            refreshCamera()
        }
    }

    func setRole(_ role: TestRole) {
        guard !benchmark.isActive else { return }
        benchmark.role = role
        refreshCamera()
    }

    /// Loads an archived configuration into TEST. Never starts anything.
    func replay(_ summary: SessionSummary) {
        guard !benchmark.isActive else { return }
        var configuration = summary.configuration
        configuration.torchLevel = settings.defaultTorchLevel
        benchmark.configuration = configuration
        benchmark.role = summary.isTransmitter ? .transmitter : .receiver
        mode = .test
        tab = .operate
        events.add(.test, .info, "Configuration \(summary.configuration.testID) loaded from archive (not started)")
        refreshCamera()
    }

    func share(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        shareItem = ShareItem(urls: urls)
    }
}
