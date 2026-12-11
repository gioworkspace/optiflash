import Foundation
import Dispatch

/// Hardware abstraction for the torch so the engine and its safety rules can be
/// tested with mocks. Implementations must be callable from the engine thread.
public protocol TorchDriving: AnyObject {
    /// Locks the device for configuration and verifies availability. Must leave the torch OFF.
    func prepare() throws
    func setTorch(on: Bool, level: Double) throws
    /// Torch state as reported by the API (not a physical measurement); nil if unknown.
    func reportedTorchIsOn() -> Bool?
    func isTorchAvailable() -> Bool
    /// Best-effort OFF used on cancel and at the end; returns an error description on failure.
    func forceOff() -> String?
    /// Unlocks configuration.
    func finish()
}

/// Monotonic clock abstraction (uptime nanoseconds; does not advance in deep sleep on Darwin).
public protocol EngineClock: AnyObject {
    func nowNanoseconds() -> UInt64
    /// Sleeps until `deadline` or until `wake` is signalled, without busy waiting.
    func wait(until deadline: UInt64, wake: DispatchSemaphore)
}

public final class SystemMonotonicClock: EngineClock {
    public init() {}
    public func nowNanoseconds() -> UInt64 { DispatchTime.now().uptimeNanoseconds }
    public func wait(until deadline: UInt64, wake: DispatchSemaphore) {
        guard deadline > nowNanoseconds() else { return }
        _ = wake.wait(timeout: DispatchTime(uptimeNanoseconds: deadline))
    }
}

public enum ThermalLevel: String, Codable, Sendable {
    case nominal, fair, serious, critical, unknown
    public var requiresStop: Bool { self == .serious || self == .critical }
}

public enum StopReason: String, Codable, Sendable {
    case userStop = "user_stop"
    case appInactive = "app_inactive"
    case thermal = "thermal"
    case torchUnavailable = "torch_unavailable"
    case torchErrors = "torch_errors"
    case deadlineOverrun = "deadline_overrun"
    case timeout = "timeout"
    case interruption = "interruption"
    case cameraError = "camera_error"
    case modeChange = "mode_change"
    case prepareFailed = "prepare_failed"
}

public struct TransmitterSymbolLog: Sendable {
    public let index: Int
    public let expectedOn: Bool
    public let segment: ScheduleSegment
    public let scheduledNanoseconds: UInt64
    public var commandNeeded: Bool
    public var invocationNanoseconds: UInt64?
    public var completionNanoseconds: UInt64?
    public var reportedOn: Bool?
    public var status: String
    public var error: String?
    public var thermal: ThermalLevel?

    public var deadlineDeviationNanoseconds: Int64? {
        guard let invocationNanoseconds else { return nil }
        return Int64(bitPattern: invocationNanoseconds &- scheduledNanoseconds)
    }
}

public struct TransmitterSafetyEvent: Sendable {
    public let nanoseconds: UInt64
    public let kind: String
    public let message: String
    public let thermal: ThermalLevel?
}

public enum TransmitOutcome: Equatable, Sendable {
    case completed
    case stopped(StopReason)
    case failed(StopReason)

    public var label: String {
        switch self {
        case .completed: return "completed"
        case .stopped(let reason): return "stopped: \(reason.rawValue)"
        case .failed(let reason): return "failed: \(reason.rawValue)"
        }
    }
}

public struct TransmitterRecord: Sendable {
    public let plan: ReferencePlan
    public let originNanoseconds: UInt64
    public let symbolLogs: [TransmitterSymbolLog]
    public let safetyEvents: [TransmitterSafetyEvent]
    public let outcome: TransmitOutcome
    public let firstCommandNanoseconds: UInt64?
    public let finalOffNanoseconds: UInt64?
    public let finalOffError: String?
    public let deadlineMisses: Int
    public let torchErrors: Int
    public let symbolsReached: Int
}

public struct TransmitProgress: Sendable {
    public var running = false
    public var symbolIndex = 0
    public var totalSymbols = 0
    public var commandedOn = false
    public var originNanoseconds: UInt64 = 0
    public var plannedEndNanoseconds: UInt64 = 0
    public var deadlineMisses = 0
    public var torchErrors = 0
    public init() {}
}

/// Executes a planned ON/OFF schedule against monotonic absolute deadlines on
/// the calling (dedicated, non-main) thread.
///
/// Safety properties (unit tested):
/// - `cancel` takes the command lock, bumps the generation and forces OFF, so
///   no ON command can be issued after `cancel` returns.
/// - Overdue transitions are never replayed: a command more than one symbol
///   late aborts the run; repeated half-symbol misses abort it too.
/// - The torch is explicitly commanded OFF at the end (or immediately on
///   cancel/failure) and the result of that OFF is recorded.
public final class TransmitEngine: @unchecked Sendable {
    public let plan: ReferencePlan
    public let leadInNanoseconds: UInt64
    public var maxConsecutiveMisses = 3
    public var maxTotalMisses = 10
    public var maxTorchErrors = 3
    public var timeoutGraceNanoseconds: UInt64 = 1_000_000_000

    private let driver: TorchDriving
    private let clock: EngineClock
    private let thermalProvider: () -> ThermalLevel
    private let commandLock = NSLock()
    private let stateLock = NSLock()
    private let wake = DispatchSemaphore(value: 0)
    private var generation = 0
    private var cancelReason: StopReason?
    private var progressState = TransmitProgress()
    private var forcedOffError: String?
    private var forcedOffAt: UInt64?

    public init(plan: ReferencePlan, driver: TorchDriving, clock: EngineClock = SystemMonotonicClock(),
                leadInNanoseconds: UInt64 = 1_000_000_000, thermalProvider: @escaping () -> ThermalLevel) {
        self.plan = plan
        self.driver = driver
        self.clock = clock
        self.leadInNanoseconds = leadInNanoseconds
        self.thermalProvider = thermalProvider
    }

    public var progress: TransmitProgress {
        stateLock.lock(); defer { stateLock.unlock() }
        return progressState
    }

    /// Idempotent. Safe from any thread. Forces the torch OFF before returning.
    public func cancel(_ reason: StopReason) {
        commandLock.lock()
        generation += 1
        let error = driver.forceOff()
        stateLock.lock()
        if cancelReason == nil { cancelReason = reason }
        if forcedOffAt == nil {
            forcedOffAt = clock.nowNanoseconds()
            forcedOffError = error
        }
        progressState.commandedOn = false
        stateLock.unlock()
        commandLock.unlock()
        wake.signal()
    }

    private var currentCancelReason: StopReason? {
        stateLock.lock(); defer { stateLock.unlock() }
        return cancelReason
    }

    private func updateProgress(_ body: (inout TransmitProgress) -> Void) {
        stateLock.lock(); body(&progressState); stateLock.unlock()
    }

    /// Runs the whole schedule synchronously. Call from a dedicated thread.
    public func run() -> TransmitterRecord {
        let symbols = plan.symbols
        let rate = Double(plan.configuration.symbolRate)
        let periodNanoseconds = 1_000_000_000.0 / rate
        let level = plan.configuration.torchLevel
        var safety: [TransmitterSafetyEvent] = []
        var logs: [TransmitterSymbolLog] = []
        logs.reserveCapacity(symbols.count)

        commandLock.lock()
        let myGeneration = generation
        commandLock.unlock()

        let prepareStart = clock.nowNanoseconds()
        do {
            try driver.prepare()
        } catch {
            let offError = driver.forceOff()
            driver.finish()
            safety.append(TransmitterSafetyEvent(nanoseconds: prepareStart, kind: "prepare_failed",
                                                 message: "\(error)", thermal: thermalProvider()))
            return TransmitterRecord(plan: plan, originNanoseconds: prepareStart, symbolLogs: [], safetyEvents: safety,
                                     outcome: .failed(.prepareFailed), firstCommandNanoseconds: nil,
                                     finalOffNanoseconds: clock.nowNanoseconds(), finalOffError: offError,
                                     deadlineMisses: 0, torchErrors: 0, symbolsReached: 0)
        }

        let origin = clock.nowNanoseconds() + leadInNanoseconds
        func deadline(_ index: Int) -> UInt64 { origin + UInt64((Double(index) * periodNanoseconds).rounded()) }
        let plannedEnd = deadline(symbols.count)
        let configuredEnd = origin + UInt64(plan.configuration.durationSeconds) * 1_000_000_000
        updateProgress {
            $0.running = true
            $0.totalSymbols = symbols.count
            $0.originNanoseconds = origin
            $0.plannedEndNanoseconds = plannedEnd
        }
        safety.append(TransmitterSafetyEvent(nanoseconds: origin, kind: "trial_origin",
                                             message: "monotonic origin of symbol 0; lead-in \(leadInNanoseconds) ns",
                                             thermal: thermalProvider()))

        var current = false
        var misses = 0
        var consecutiveMisses = 0
        var torchErrors = 0
        var firstCommand: UInt64?
        var failure: StopReason?
        var reached = 0

        for index in 0..<symbols.count {
            let scheduled = deadline(index)
            let desired = symbols[index]
            var entry = TransmitterSymbolLog(index: index, expectedOn: desired, segment: plan.segments[index],
                                             scheduledNanoseconds: scheduled, commandNeeded: desired != current,
                                             invocationNanoseconds: nil, completionNanoseconds: nil, reportedOn: nil,
                                             status: "pending", error: nil, thermal: nil)
            if currentCancelReason != nil { break }
            clock.wait(until: scheduled, wake: wake)
            if currentCancelReason != nil { break }

            let thermal = thermalProvider()
            if thermal.requiresStop {
                failure = .thermal
                safety.append(TransmitterSafetyEvent(nanoseconds: clock.nowNanoseconds(), kind: "thermal_stop",
                                                     message: "thermal state \(thermal.rawValue)", thermal: thermal))
                break
            }
            if !driver.isTorchAvailable() {
                failure = .torchUnavailable
                safety.append(TransmitterSafetyEvent(nanoseconds: clock.nowNanoseconds(), kind: "torch_unavailable",
                                                     message: "isTorchAvailable became false", thermal: thermal))
                break
            }
            let now = clock.nowNanoseconds()
            if now > configuredEnd + timeoutGraceNanoseconds {
                failure = .timeout
                safety.append(TransmitterSafetyEvent(nanoseconds: now, kind: "timeout",
                                                     message: "schedule overran configured duration", thermal: thermal))
                break
            }
            reached = index + 1
            if !entry.commandNeeded {
                entry.status = "no_command"
                entry.thermal = thermal
                logs.append(entry)
                continue
            }
            let lateness = now > scheduled ? now - scheduled : 0
            if Double(lateness) > periodNanoseconds {
                failure = .deadlineOverrun
                entry.status = "skipped_overdue"
                entry.thermal = thermal
                logs.append(entry)
                safety.append(TransmitterSafetyEvent(nanoseconds: now, kind: "deadline_overrun",
                                                     message: "command \(lateness) ns late (> 1 symbol); not replayed",
                                                     thermal: thermal))
                break
            }
            if Double(lateness) > periodNanoseconds / 2 {
                misses += 1
                consecutiveMisses += 1
            } else {
                consecutiveMisses = 0
            }

            commandLock.lock()
            if generation != myGeneration || currentCancelReason != nil {
                commandLock.unlock()
                break
            }
            let invocation = clock.nowNanoseconds()
            var commandError: String?
            do {
                try driver.setTorch(on: desired, level: level)
            } catch {
                commandError = "\(error)"
            }
            let completion = clock.nowNanoseconds()
            let reported = driver.reportedTorchIsOn()
            commandLock.unlock()

            if firstCommand == nil { firstCommand = invocation }
            entry.invocationNanoseconds = invocation
            entry.completionNanoseconds = completion
            entry.reportedOn = reported
            entry.thermal = thermal
            if let commandError {
                torchErrors += 1
                entry.status = "error"
                entry.error = commandError
            } else {
                entry.status = Double(lateness) > periodNanoseconds / 2 ? "late" : "ok"
                current = desired
            }
            logs.append(entry)
            updateProgress {
                $0.symbolIndex = index + 1
                $0.commandedOn = current
                $0.deadlineMisses = misses
                $0.torchErrors = torchErrors
            }
            if torchErrors >= maxTorchErrors {
                failure = .torchErrors
                safety.append(TransmitterSafetyEvent(nanoseconds: completion, kind: "torch_errors",
                                                     message: "\(torchErrors) torch command errors", thermal: thermal))
                break
            }
            if consecutiveMisses >= maxConsecutiveMisses || misses >= maxTotalMisses {
                failure = .deadlineOverrun
                safety.append(TransmitterSafetyEvent(nanoseconds: completion, kind: "deadline_misses",
                                                     message: "\(misses) late commands (\(consecutiveMisses) consecutive)",
                                                     thermal: thermal))
                break
            }
        }
        updateProgress { $0.symbolIndex = reached }

        // Final explicit OFF: at the planned end when the schedule completed,
        // immediately otherwise. Never waits when cancelled or failed.
        let cancelled = currentCancelReason
        if cancelled == nil && failure == nil {
            clock.wait(until: plannedEnd, wake: wake)
        }
        commandLock.lock()
        generation += 1
        let offInvocation = clock.nowNanoseconds()
        var offError = driver.forceOff()
        if offError != nil { offError = driver.forceOff().map { "retry failed: \($0)" } }
        commandLock.unlock()
        driver.finish()
        updateProgress {
            $0.running = false
            $0.commandedOn = false
        }
        stateLock.lock()
        let earlierForcedOff = forcedOffAt
        let earlierForcedError = forcedOffError
        stateLock.unlock()
        safety.append(TransmitterSafetyEvent(nanoseconds: offInvocation, kind: "final_off",
                                             message: offError.map { "final OFF failed: \($0)" } ?? "final OFF commanded",
                                             thermal: thermalProvider()))
        if let earlierForcedOff {
            safety.append(TransmitterSafetyEvent(nanoseconds: earlierForcedOff, kind: "cancel_off",
                                                 message: earlierForcedError.map { "cancel OFF failed: \($0)" } ?? "cancel OFF commanded",
                                                 thermal: nil))
        }

        let outcome: TransmitOutcome
        if let failure {
            outcome = .failed(failure)
        } else if let cancelled = currentCancelReason {
            outcome = .stopped(cancelled)
        } else if offError != nil {
            outcome = .failed(.torchErrors)
        } else {
            outcome = .completed
        }
        return TransmitterRecord(plan: plan, originNanoseconds: origin, symbolLogs: logs, safetyEvents: safety,
                                 outcome: outcome, firstCommandNanoseconds: firstCommand,
                                 finalOffNanoseconds: offInvocation, finalOffError: offError,
                                 deadlineMisses: misses, torchErrors: torchErrors, symbolsReached: reached)
    }
}
