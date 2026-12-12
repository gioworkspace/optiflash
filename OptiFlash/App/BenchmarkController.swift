import Foundation
import OptiFlashCore
import UIKit

/// Owns the single active optical session (TX test or RX test). UI state lives
/// here on the main actor; the torch runs on its own thread and the camera on
/// its own queues. Stop always acts on hardware first, never after animation.
@MainActor
final class BenchmarkController: ObservableObject {
    struct LatestResult {
        let sessionID: UUID
        let role: TestRole
        let configuration: TestConfiguration
        let outcome: String
        let lines: [ResultLine]
        let finishedAt: Date
        var summary: SessionSummary?
    }

    @Published var configuration: TestConfiguration {
        didSet { settings.store(configuration, key: "testConfiguration") }
    }
    @Published var role: TestRole = .receiver
    @Published private(set) var machine = SessionStateMachine()
    @Published private(set) var txProgress = TransmitProgress()
    @Published private(set) var latest: LatestResult?
    @Published private(set) var statusMessage: String?
    @Published private(set) var activeRole: TestRole?
    @Published var distanceNote = ""
    @Published var ambientNote = ""

    // MARK: Light messages (text / tiny image)
    enum SessionKind { case benchmark, message }
    @Published private(set) var sessionKind: SessionKind = .benchmark
    @Published var messageRate: Int {
        didSet { UserDefaults.standard.set(messageRate, forKey: "messageRateV2") }
    }
    @Published var messageLineCode: LineCode = .nrz
    /// Live, then final, reassembly on the receiving phone.
    @Published private(set) var rxMessage: MessageAssembler?
    @Published private(set) var rxMessageOutcome: String?
    @Published private(set) var txMessageSymbols = 0
    @Published private(set) var txMessageOutcome: String?
    /// 40/s was dropped: with real torch switching lag it cannot be decoded reliably.
    static let messageRates = [10, 20]

    let camera: CameraController
    let settings: SettingsStore
    let events: EventLog
    let sessions: SessionStore

    private var engine: TransmitEngine?
    private var pollTimer: Timer?
    private var startedAt = Date()
    private var thermalAtStart = ThermalLevel.nominal
    private var sessionID = UUID()
    private var stopReason: StopReason?
    private var interruptionNote: String?
    private var activeConfiguration: TestConfiguration?
    private var thermalObserver: NSObjectProtocol?

    init(camera: CameraController, settings: SettingsStore, events: EventLog, sessions: SessionStore) {
        self.camera = camera
        self.settings = settings
        self.events = events
        self.sessions = sessions
        var initial = settings.load(TestConfiguration.self, key: "testConfiguration") ?? TestConfiguration()
        initial.torchLevel = settings.defaultTorchLevel
        configuration = initial
        let storedRate = UserDefaults.standard.integer(forKey: "messageRateV2")
        messageRate = Self.messageRates.contains(storedRate) ? storedRate : 10
        thermalObserver = NotificationCenter.default.addObserver(forName: ProcessInfo.thermalStateDidChangeNotification,
                                                                 object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.thermalChanged() }
        }
        camera.onAutoComplete = { [weak self] reason in
            MainActor.assumeIsolated { self?.finishReceive(autoReason: reason) }
        }
        camera.onInterruption = { [weak self] reason in
            MainActor.assumeIsolated { self?.handleInterruption(reason) }
        }
        camera.onWarning = { [weak self] warning in
            MainActor.assumeIsolated { self?.events.add(.rx, .warning, warning) }
        }
    }

    var phase: SessionPhase { machine.phase }
    var isActive: Bool { machine.phase.isActive }

    // MARK: Validation

    var configurationIssues: [ConfigurationIssue] { configuration.validate(role: role) }

    func transmitBlockers(confirmed: Bool) -> [String] {
        let device = AVTorchDriver.rearTorchDevice()
        let inputs = SafetyInputs(thermal: DeviceInfo.thermal,
                                  appActive: UIApplication.shared.applicationState == .active,
                                  torchAvailable: device?.isTorchAvailable ?? false,
                                  hasTorch: device != nil,
                                  confirmationGiven: confirmed,
                                  configurationIssues: configuration.validate(role: .transmitter),
                                  otherSessionActive: isActive)
        var blockers = SafetyPolicy.transmitBlockers(inputs)
        if DeviceInfo.isSimulator { blockers.insert("Torch hardware is unavailable in Simulator.", at: 0) }
        return blockers
    }

    func receiveBlockers() -> [String] {
        var blockers = configuration.validate(role: .receiver).map(\.message)
        if DeviceInfo.isSimulator { blockers.insert("Camera hardware is unavailable in Simulator.", at: 0) }
        if camera.authorization != .authorized { blockers.append("Camera permission is required.") }
        if camera.activeOption == nil || !camera.isRunning { blockers.append("Camera preview is not running yet.") }
        if camera.roiCenter == nil { blockers.append("Place the ROI on the transmitter's flash.") }
        if DeviceInfo.thermal.requiresStop { blockers.append("Device thermal state is \(DeviceInfo.thermal.rawValue).") }
        if isActive { blockers.append("Another optical session is active.") }
        return blockers
    }

    // MARK: Light messages

    func messagePlan(_ content: OpticalContent) -> Result<ReferencePlan, Error> {
        Result {
            try ReferencePlan(content: content, messageID: Self.messageID(for: content), symbolRate: messageRate,
                              lineCode: messageLineCode, torchLevel: configuration.torchLevel)
        }
    }

    /// Same content, same ID: sending again lets the receiver fill in parts it
    /// missed the first time instead of starting over.
    static func messageID(for content: OpticalContent) -> UInt16 {
        max(1, CRC16.ccittFalse(content.serialized()))
    }

    func messageTransmitBlockers(_ content: OpticalContent?) -> [String] {
        var issues: [ConfigurationIssue] = []
        if let content {
            if case .failure(let error) = messagePlan(content) { issues.append(ConfigurationIssue("\(error)")) }
        } else {
            issues.append(ConfigurationIssue("Nothing to send yet."))
        }
        let device = AVTorchDriver.rearTorchDevice()
        let inputs = SafetyInputs(thermal: DeviceInfo.thermal,
                                  appActive: UIApplication.shared.applicationState == .active,
                                  torchAvailable: device?.isTorchAvailable ?? false,
                                  hasTorch: device != nil, confirmationGiven: true,
                                  configurationIssues: issues, otherSessionActive: isActive)
        var blockers = SafetyPolicy.transmitBlockers(inputs)
        if DeviceInfo.isSimulator { blockers.insert("Torch hardware is unavailable in Simulator.", at: 0) }
        return blockers
    }

    func startMessageTransmit(_ content: OpticalContent) {
        let blockers = messageTransmitBlockers(content)
        guard blockers.isEmpty, case .success(let plan) = messagePlan(content), let driver = AVTorchDriver() else {
            statusMessage = blockers.first ?? "Cannot transmit."
            events.add(.tx, .warning, "Message not sent: \(statusMessage ?? "")")
            return
        }
        machine = SessionStateMachine()
        machine.transition(to: .preparing)
        beginSession(role: .transmitter)
        sessionKind = .message
        txMessageOutcome = nil
        txMessageSymbols = plan.symbols.count
        camera.stopPreview()
        let engine = TransmitEngine(plan: plan, driver: driver, thermalProvider: { DeviceInfo.thermal })
        self.engine = engine
        let kind: String
        switch content {
        case .text(let text): kind = "text, \(text.count) chars"
        case .image(let image): kind = "image \(image.width)×\(image.height), \(image.levelCount) grays"
        }
        events.add(.tx, .info, String(format: "Sending light message (%@) at %d/s, %d packets, %.0f s",
                                      kind, messageRate, plan.frames.count, plan.scheduledDuration),
                   session: sessionID, details: ["message_id": plan.configuration.testID, "rate": String(messageRate),
                                                 "line_code": messageLineCode.rawValue])
        machine.transition(to: .running)
        txProgress = TransmitProgress()
        let thread = Thread { [weak self] in
            let record = engine.run()
            Task { @MainActor in self?.transmitFinished(record) }
        }
        thread.name = "OptiFlash.torch"
        thread.qualityOfService = .userInteractive
        thread.start()
        startPolling()
        Haptics.commit(enabled: settings.hapticsEnabled)
    }

    func startMessageReceive() {
        let blockers = messageReceiveBlockers()
        guard blockers.isEmpty else { statusMessage = blockers.first; return }
        machine = SessionStateMachine()
        machine.transition(to: .preparing)
        beginSession(role: .receiver)
        sessionKind = .message
        rxMessage = MessageAssembler()
        rxMessageOutcome = nil
        let listen = TestConfiguration(testID: "RXMSG", seed: 1, symbolRate: messageRate, lineCode: messageLineCode,
                                       pattern: .framed, durationSeconds: 120, payloadLength: 32)
        camera.startRecording(configuration: listen, thresholdMode: settings.thresholdMode, messageMode: true)
        machine.transition(to: .running)
        events.add(.rx, .info, "Listening for a light message at \(messageRate)/s (\(messageLineCode.rawValue))", session: sessionID)
        startPolling()
        Haptics.commit(enabled: settings.hapticsEnabled)
    }

    func messageReceiveBlockers() -> [String] {
        var blockers: [String] = []
        if DeviceInfo.isSimulator { blockers.append("Camera hardware is unavailable in Simulator.") }
        if camera.authorization != .authorized { blockers.append("Camera permission is required.") }
        if camera.activeOption == nil || !camera.isRunning { blockers.append("Camera preview is not running yet.") }
        if camera.roiCenter == nil { blockers.append("Tap the preview to place the target on the sender's flash.") }
        if DeviceInfo.thermal.requiresStop { blockers.append("Device thermal state is \(DeviceInfo.thermal.rawValue).") }
        if isActive { blockers.append("Another optical session is active.") }
        return blockers
    }

    func clearReceivedMessage() {
        guard !isActive else { return }
        rxMessage = nil
        rxMessageOutcome = nil
    }

    private func finishMessageReceive(autoReason: String?) {
        if let live = camera.snapshot.message { rxMessage = live }
        let id = sessionID
        let context = exportContext(camera: camera.cameraContext())
        let distance = distanceNote
        let ambient = ambientNote
        camera.finishRecording(thresholdMode: settings.thresholdMode) { [weak self] record in
            MainActor.assumeIsolated {
                guard let self else { return }
                let received = self.rxMessage
                let outcome: String
                if received?.isComplete == true {
                    outcome = "Message received and verified"
                    self.machine.transition(to: .completed)
                } else if let autoReason {
                    outcome = autoReason.hasPrefix("timeout: no signal") ? "No signal found" : "Ended: \(autoReason)"
                    self.machine.transition(to: .interrupted)
                } else {
                    outcome = "Stopped"
                    self.machine.transition(to: .interrupted)
                }
                self.rxMessageOutcome = outcome
                self.activeRole = nil
                var details = ["packets": "\(received?.receivedPackets ?? 0)/\(received?.totalPackets ?? 0)",
                               "crc_failures": "\(received?.crcFailures ?? 0)"]
                switch received?.content {
                case .text(let text): details["text"] = text
                case .image(let image): details["image"] = "\(image.width)x\(image.height), \(image.levelCount) grays"
                case nil: break
                }
                self.events.add(.rx, received?.isComplete == true ? .success : .warning, "Light message: \(outcome)",
                                session: self.sessionID, details: details)
                if self.machine.phase.isTerminal { self.machine.transition(to: .idle) }
                self.sessionKind = .benchmark
                // Save the receive log (raw signal + decoder events) to the Archive.
                guard let record, let configuration = record.configuration else { return }
                Task {
                    let bundle = await Task.detached(priority: .userInitiated) {
                        BenchmarkExport.messageReceiver(record: record, message: received, context: context, outcome: outcome)
                    }.value
                    await self.persist(bundle: bundle, id: id, role: .receiver, configuration: configuration,
                                       context: context, distance: distance, ambient: ambient)
                }
            }
        }
    }

    // MARK: Transmit

    func startTransmit() {
        let blockers = transmitBlockers(confirmed: true)
        guard blockers.isEmpty else {
            statusMessage = blockers.first
            events.add(.tx, .warning, "TX test not started: \(blockers.first ?? "")")
            return
        }
        guard let driver = AVTorchDriver() else { statusMessage = "No rear torch."; return }
        let plan: ReferencePlan
        do { plan = try ReferencePlan(configuration: configuration) } catch {
            statusMessage = "\(error)"
            return
        }
        machine = SessionStateMachine()
        machine.transition(to: .preparing)
        beginSession(role: .transmitter)
        camera.stopPreview()
        let engine = TransmitEngine(plan: plan, driver: driver, thermalProvider: { DeviceInfo.thermal })
        self.engine = engine
        events.add(.tx, .info, "TX test armed and started (\(describe(configuration)))", session: sessionID,
                   details: details(configuration, role: .transmitter))
        machine.transition(to: .running)
        txProgress = TransmitProgress()
        let thread = Thread { [weak self] in
            let record = engine.run()
            Task { @MainActor in self?.transmitFinished(record) }
        }
        thread.name = "OptiFlash.torch"
        thread.qualityOfService = .userInteractive
        thread.start()
        startPolling()
        Haptics.commit(enabled: settings.hapticsEnabled)
    }

    private func transmitFinished(_ record: TransmitterRecord) {
        stopPolling()
        if let engine { txProgress = engine.progress }
        engine = nil
        let outcomeLabel = record.outcome == .completed ? "Emission complete — delivery unknown" : record.outcome.label
        switch record.outcome {
        case .completed:
            machine.transition(to: .completed)
            events.add(.tx, .success, outcomeLabel, session: sessionID)
        case .stopped(let reason):
            if machine.phase == .running { machine.transition(to: .stopping) }
            machine.transition(to: .interrupted)
            events.add(.tx, .warning, "TX test stopped: \(reason.rawValue)", session: sessionID)
        case .failed(let reason):
            if machine.phase == .running { machine.transition(to: .stopping) }
            machine.transition(to: .failed)
            events.add(.tx, .error, "TX test failed: \(reason.rawValue)", session: sessionID,
                       details: ["final_off": record.finalOffError ?? "ok"])
        }
        if let error = record.finalOffError {
            events.add(.tx, .error, "Final torch OFF reported an error: \(error)", session: sessionID)
        }
        if sessionKind == .message {
            switch record.outcome {
            case .completed: txMessageOutcome = "Sent. Check the receiving phone — this phone cannot know if it arrived."
            case .stopped(let reason): txMessageOutcome = "Stopped (\(reason.rawValue))."
            case .failed(let reason): txMessageOutcome = "Failed (\(reason.rawValue))."
            }
            activeRole = nil
            sessionKind = .benchmark
            if machine.phase.isTerminal { machine.transition(to: .idle) }
            return
        }
        let context = exportContext(camera: nil)
        let id = sessionID
        let configuration = record.plan.configuration
        let distance = distanceNote
        let ambient = ambientNote
        activeRole = nil
        Task {
            let bundle = await Task.detached(priority: .userInitiated) {
                BenchmarkExport.transmitter(record: record, context: context)
            }.value
            await self.persist(bundle: bundle, id: id, role: .transmitter, configuration: configuration,
                               context: context, distance: distance, ambient: ambient)
        }
    }

    // MARK: Receive

    func startReceive() {
        let blockers = receiveBlockers()
        guard blockers.isEmpty else {
            statusMessage = blockers.first
            return
        }
        machine = SessionStateMachine()
        machine.transition(to: .preparing)
        beginSession(role: .receiver)
        camera.startRecording(configuration: configuration, thresholdMode: settings.thresholdMode)
        machine.transition(to: .running)
        events.add(.rx, .info, "RX test started, waiting for acquisition (\(describe(configuration)))", session: sessionID,
                   details: details(configuration, role: .receiver))
        startPolling()
        Haptics.commit(enabled: settings.hapticsEnabled)
    }

    private func finishReceive(autoReason: String?) {
        guard activeRole == .receiver, machine.phase == .running || machine.phase == .stopping else { return }
        if machine.phase == .running { machine.transition(to: .stopping) }
        stopPolling()
        if sessionKind == .message {
            finishMessageReceive(autoReason: autoReason)
            return
        }
        let plannedConfiguration = activeConfiguration ?? configuration
        let id = sessionID
        let context = exportContext(camera: camera.cameraContext())
        let distance = distanceNote
        let ambient = ambientNote
        let reason = stopReason
        camera.finishRecording(thresholdMode: settings.thresholdMode) { [weak self] record in
            MainActor.assumeIsolated {
                guard let self else { return }
                let outcome: String
                if let autoReason {
                    outcome = autoReason.hasPrefix("timeout") ? "ended: \(autoReason)" : "completed: \(autoReason)"
                    if autoReason.hasPrefix("timeout") { self.machine.transition(to: .interrupted) } else { self.machine.transition(to: .completed) }
                } else {
                    outcome = "stopped: \(reason?.rawValue ?? StopReason.userStop.rawValue)"
                    self.machine.transition(to: .interrupted)
                }
                self.activeRole = nil
                let windowElapsed = autoReason.map { !$0.hasPrefix("timeout") } ?? false
                self.events.add(.rx, windowElapsed ? .info : .warning, "RX test \(outcome)", session: id)
                guard let record, let plan = try? ReferencePlan(configuration: plannedConfiguration) else {
                    self.events.add(.rx, .error, "RX test produced no record", session: id)
                    return
                }
                Task {
                    let bundle = await Task.detached(priority: .userInitiated) {
                        BenchmarkExport.receiver(record: record, plan: plan, context: context, outcome: outcome)
                    }.value
                    await self.persist(bundle: bundle, id: id, role: .receiver, configuration: plannedConfiguration,
                                       context: context, distance: distance, ambient: ambient)
                }
            }
        }
    }

    // MARK: Stop and safety

    /// Immediate stop. For TX the torch is forced OFF synchronously inside cancel().
    func stop(_ reason: StopReason) {
        guard isActive else { return }
        stopReason = reason
        switch activeRole {
        case .transmitter:
            engine?.cancel(reason)
            if machine.phase == .running { machine.transition(to: .stopping) }
            events.add(.tx, reason == .userStop ? .info : .warning, "TX stop requested: \(reason.rawValue)", session: sessionID)
        case .receiver:
            finishReceive(autoReason: nil)
        case nil:
            break
        }
        Haptics.commit(enabled: settings.hapticsEnabled && reason == .userStop)
    }

    func handleAppInactive() {
        if isActive { stop(.appInactive) }
    }

    private func thermalChanged() {
        let level = DeviceInfo.thermal
        events.add(.system, level.requiresStop ? .warning : .info, "Thermal state \(level.rawValue)")
        if level.requiresStop && isActive { stop(.thermal) }
    }

    private func handleInterruption(_ reason: String) {
        events.add(.rx, .warning, reason)
        if activeRole == .receiver && isActive {
            interruptionNote = reason
            stop(.interruption)
        }
    }

    // MARK: Helpers

    private func beginSession(role: TestRole) {
        sessionID = UUID()
        startedAt = Date()
        thermalAtStart = DeviceInfo.thermal
        stopReason = nil
        interruptionNote = nil
        activeRole = role
        activeConfiguration = configuration
        statusMessage = nil
    }

    private func startPolling() {
        pollTimer?.invalidate()
        pollTimer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.poll() }
        }
    }

    private func stopPolling() {
        pollTimer?.invalidate()
        pollTimer = nil
    }

    private func poll() {
        if let engine { txProgress = engine.progress }
        if sessionKind == .message, activeRole == .receiver, let live = camera.snapshot.message, live != rxMessage {
            rxMessage = live
        }
    }

    private func exportContext(camera: CameraContext?) -> ExportContext {
        ExportContext(sessionID: sessionID, appVersion: DeviceInfo.appVersion, appBuild: DeviceInfo.appBuild,
                      deviceModel: DeviceInfo.modelIdentifier, systemName: UIDevice.current.systemName,
                      systemVersion: UIDevice.current.systemVersion, startedAt: startedAt, endedAt: Date(),
                      distanceNote: distanceNote, ambientNote: ambientNote,
                      thermalAtStart: thermalAtStart.rawValue, thermalAtEnd: DeviceInfo.thermal.rawValue,
                      interruption: interruptionNote, stopReason: stopReason?.rawValue, camera: camera)
    }

    private func persist(bundle: ExportBundle, id: UUID, role: TestRole, configuration: TestConfiguration,
                         context: ExportContext, distance: String, ambient: String) async {
        let summary = SessionSummary(id: id, role: role.rawValue, configuration: configuration, startedAt: context.startedAt,
                                     endedAt: context.endedAt, outcome: bundle.outcome,
                                     lines: bundle.resultLines.map { SessionSummary.Line(label: $0.label, value: $0.value) },
                                     folderName: bundle.folderName, files: bundle.files.map(\.name), starred: false,
                                     distanceNote: distance, ambientNote: ambient)
        latest = LatestResult(sessionID: id, role: role, configuration: configuration, outcome: bundle.outcome,
                              lines: bundle.resultLines, finishedAt: context.endedAt, summary: summary)
        do {
            try await sessions.save(bundle: bundle, summary: summary)
            events.add(role == .transmitter ? .tx : .rx, .info, "Session files saved (\(bundle.files.count) files)", session: id,
                       details: ["folder": bundle.folderName])
        } catch {
            latest?.summary = nil
            events.add(role == .transmitter ? .tx : .rx, .error, "Saving session files failed: \(error.localizedDescription)", session: id)
        }
        if machine.phase.isTerminal { machine.transition(to: .idle) }
    }

    func describe(_ c: TestConfiguration) -> String {
        var parts = [c.pattern.displayName, "\(c.symbolRate) symbols/s", "\(c.durationSeconds) s"]
        if c.pattern.usesLineCode { parts.insert(c.lineCode.rawValue, at: 1) }
        return parts.joined(separator: " • ")
    }

    private func details(_ c: TestConfiguration, role: TestRole) -> [String: String] {
        var d = ["test_id": c.testID, "seed": String(c.seed), "rate": String(c.symbolRate), "pattern": c.pattern.rawValue,
                 "duration_s": String(c.durationSeconds), "session_tag": String(format: "%04X", c.sessionTag)]
        if c.pattern.usesLineCode { d["line_code"] = c.lineCode.rawValue }
        if c.pattern == .framed { d["payload_bytes"] = String(c.payloadLength) }
        if role == .transmitter { d["torch_level_requested"] = String(format: "%.2f", c.torchLevel) }
        return d
    }
}
