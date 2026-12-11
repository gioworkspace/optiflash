import Foundation

/// App-level optical session state machine (one active optical role at a time).
public enum SessionPhase: String, Codable, Sendable {
    case idle, permission, preparing, armed, running, stopping, completed, interrupted, failed

    public var isActive: Bool {
        switch self {
        case .preparing, .armed, .running, .stopping: return true
        default: return false
        }
    }

    public var isTerminal: Bool { self == .completed || self == .interrupted || self == .failed }
}

public struct SessionStateMachine: Sendable {
    public private(set) var phase: SessionPhase = .idle
    public private(set) var history: [SessionPhase] = [.idle]

    public init() {}

    public static func isAllowed(from: SessionPhase, to: SessionPhase) -> Bool {
        switch (from, to) {
        case (.idle, .permission), (.idle, .preparing): return true
        case (.permission, .preparing), (.permission, .idle), (.permission, .failed): return true
        case (.preparing, .armed), (.preparing, .running), (.preparing, .failed), (.preparing, .idle): return true
        case (.armed, .running), (.armed, .idle), (.armed, .failed): return true
        case (.running, .stopping), (.running, .completed), (.running, .interrupted), (.running, .failed): return true
        case (.stopping, .completed), (.stopping, .interrupted), (.stopping, .failed): return true
        case (.completed, .idle), (.interrupted, .idle), (.failed, .idle): return true
        default: return false
        }
    }

    @discardableResult
    public mutating func transition(to next: SessionPhase) -> Bool {
        guard Self.isAllowed(from: phase, to: next) else { return false }
        phase = next
        history.append(next)
        return true
    }
}

public struct SafetyInputs: Sendable {
    public var thermal: ThermalLevel
    public var appActive: Bool
    public var torchAvailable: Bool
    public var hasTorch: Bool
    public var confirmationGiven: Bool
    public var configurationIssues: [ConfigurationIssue]
    public var otherSessionActive: Bool

    public init(thermal: ThermalLevel, appActive: Bool, torchAvailable: Bool, hasTorch: Bool,
                confirmationGiven: Bool, configurationIssues: [ConfigurationIssue], otherSessionActive: Bool) {
        self.thermal = thermal
        self.appActive = appActive
        self.torchAvailable = torchAvailable
        self.hasTorch = hasTorch
        self.confirmationGiven = confirmationGiven
        self.configurationIssues = configurationIssues
        self.otherSessionActive = otherSessionActive
    }
}

/// Safety rules for starting and continuing optical transmission. There is no
/// option to disable them.
public enum SafetyPolicy {
    public static func transmitBlockers(_ inputs: SafetyInputs) -> [String] {
        var blockers: [String] = []
        if !inputs.hasTorch { blockers.append("This device has no rear torch.") }
        else if !inputs.torchAvailable { blockers.append("Torch is currently unavailable (in use, overheated or restricted).") }
        if inputs.thermal.requiresStop { blockers.append("Device thermal state is \(inputs.thermal.rawValue); let it cool down.") }
        if !inputs.appActive { blockers.append("App is not active.") }
        if inputs.otherSessionActive { blockers.append("Another optical session is active.") }
        blockers += inputs.configurationIssues.map(\.message)
        if !inputs.confirmationGiven { blockers.append("Shielded low-brightness safety confirmation is required for every transmit session.") }
        return blockers
    }

    /// Reason to stop a running transmit session immediately, if any.
    public static func transmitStopReason(thermal: ThermalLevel, appActive: Bool, torchAvailable: Bool,
                                          interrupted: Bool) -> StopReason? {
        if !appActive { return .appInactive }
        if thermal.requiresStop { return .thermal }
        if !torchAvailable { return .torchUnavailable }
        if interrupted { return .interruption }
        return nil
    }

    /// Reason to stop a running receive session immediately, if any.
    public static func receiveStopReason(thermal: ThermalLevel, appActive: Bool, interrupted: Bool) -> StopReason? {
        if !appActive { return .appInactive }
        if thermal.requiresStop { return .thermal }
        if interrupted { return .interruption }
        return nil
    }
}
