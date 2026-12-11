import XCTest
import Dispatch
@testable import OptiFlashCore

final class MockTorch: TorchDriving {
    let lock = NSLock()
    var commands: [(on: Bool, time: UInt64)] = []
    var available = true
    var failOn: Set<Int> = []
    var failPrepare = false
    var cancelReturnedAt: UInt64?
    var onAfterCancel = 0
    let clock: EngineClock
    var forceOffCount = 0
    private var callIndex = 0
    var commandDelay: UInt64 = 0
    weak var virtualClock: VirtualClock?

    init(clock: EngineClock) { self.clock = clock }

    func prepare() throws { if failPrepare { throw NSError(domain: "mock", code: 1) } }
    func setTorch(on: Bool, level: Double) throws {
        lock.lock(); defer { lock.unlock() }
        callIndex += 1
        if failOn.contains(callIndex) { throw NSError(domain: "mock", code: 2) }
        if on, cancelReturnedAt != nil { onAfterCancel += 1 }
        commands.append((on, clock.nowNanoseconds()))
        if commandDelay > 0 { virtualClock?.advance(commandDelay) }
    }
    func reportedTorchIsOn() -> Bool? { lock.lock(); defer { lock.unlock() }; return commands.last?.on }
    func isTorchAvailable() -> Bool { available }
    func forceOff() -> String? { lock.lock(); forceOffCount += 1; commands.append((false, clock.nowNanoseconds())); lock.unlock(); return nil }
    func finish() {}
}

/// Virtual clock: waiting jumps time forward instantly (tests only).
final class VirtualClock: EngineClock {
    private let lock = NSLock()
    private var now: UInt64 = 1_000_000_000
    var onWait: ((UInt64) -> Void)?
    func nowNanoseconds() -> UInt64 { lock.lock(); defer { lock.unlock() }; return now }
    func advance(_ delta: UInt64) { lock.lock(); now += delta; lock.unlock() }
    func wait(until deadline: UInt64, wake: DispatchSemaphore) {
        lock.lock()
        if deadline > now { now = deadline }
        let current = now
        lock.unlock()
        onWait?(current)
    }
}

final class TransmitEngineTests: XCTestCase {
    func plan(rate: Int = 20, seconds: Int = 15, pattern: TestPattern = .alternating) throws -> ReferencePlan {
        try ReferencePlan(configuration: TestConfiguration(testID: "TX1", seed: 1, symbolRate: rate, pattern: pattern, durationSeconds: seconds))
    }

    func testCompletedRunCommandsOnlyTransitionsAndEndsOff() throws {
        let clock = VirtualClock()
        let torch = MockTorch(clock: clock)
        let plan = try plan()
        let engine = TransmitEngine(plan: plan, driver: torch, clock: clock, thermalProvider: { .nominal })
        let record = engine.run()
        XCTAssertEqual(record.outcome, .completed)
        var transitions = 0
        var state = false
        for symbol in plan.symbols where symbol != state { transitions += 1; state = symbol }
        XCTAssertEqual(record.symbolLogs.filter { $0.invocationNanoseconds != nil }.count, transitions)
        XCTAssertEqual(record.symbolLogs.count, plan.symbols.count)
        XCTAssertEqual(torch.commands.last?.on, false, "final explicit OFF")
        XCTAssertNil(record.finalOffError)
        XCTAssertLessThanOrEqual(Double(plan.symbols.count) / 20.0, 15.0)
    }

    func testThermalSeriousStopsAndForcesOff() throws {
        let clock = VirtualClock()
        let torch = MockTorch(clock: clock)
        var calls = 0
        let engine = TransmitEngine(plan: try plan(), driver: torch, clock: clock, thermalProvider: {
            calls += 1
            return calls > 40 ? .serious : .nominal
        })
        let record = engine.run()
        XCTAssertEqual(record.outcome, .failed(.thermal))
        XCTAssertEqual(torch.commands.last?.on, false)
        XCTAssertLessThan(record.symbolsReached, record.plan.symbols.count)
    }

    func testTorchUnavailableStops() throws {
        let clock = VirtualClock()
        let torch = MockTorch(clock: clock)
        clock.onWait = { _ in if torch.commands.count > 10 { torch.available = false } }
        let record = TransmitEngine(plan: try plan(), driver: torch, clock: clock, thermalProvider: { .nominal }).run()
        XCTAssertEqual(record.outcome, .failed(.torchUnavailable))
        XCTAssertEqual(torch.commands.last?.on, false)
    }

    func testRepeatedTorchErrorsAbort() throws {
        let clock = VirtualClock()
        let torch = MockTorch(clock: clock)
        torch.failOn = [3, 4, 5]
        let record = TransmitEngine(plan: try plan(), driver: torch, clock: clock, thermalProvider: { .nominal }).run()
        XCTAssertEqual(record.outcome, .failed(.torchErrors))
        XCTAssertEqual(record.torchErrors, 3)
    }

    func testOverdueTransitionIsNotReplayed() throws {
        let clock = VirtualClock()
        let torch = MockTorch(clock: clock)
        torch.virtualClock = clock
        torch.commandDelay = 120_000_000   // each command takes 120 ms at 20 symbols/s (50 ms period)
        let record = TransmitEngine(plan: try plan(), driver: torch, clock: clock, thermalProvider: { .nominal }).run()
        XCTAssertEqual(record.outcome, .failed(.deadlineOverrun))
        XCTAssertLessThan(record.symbolLogs.filter { $0.invocationNanoseconds != nil }.count, 5)
    }

    func testPrepareFailureLeavesTorchOff() throws {
        let clock = VirtualClock()
        let torch = MockTorch(clock: clock)
        torch.failPrepare = true
        let record = TransmitEngine(plan: try plan(), driver: torch, clock: clock, thermalProvider: { .nominal }).run()
        XCTAssertEqual(record.outcome, .failed(.prepareFailed))
        XCTAssertTrue(torch.commands.allSatisfy { !$0.on })
    }

    func testCancelFromAnotherThreadNeverAllowsLaterOn() throws {
        // Real clock, fast schedule, repeated to probe the cancel race. On a
        // loaded machine the engine may legitimately abort on its own
        // (deadline overrun) before the cancel arrives; the safety property
        // (no ON after cancel returns, final command OFF) must hold either way.
        var userStops = 0
        for attempt in 0..<20 {
            let clock = SystemMonotonicClock()
            let torch = MockTorch(clock: clock)
            let plan = try plan(rate: 40, seconds: 15)
            let engine = TransmitEngine(plan: plan, driver: torch, clock: clock, leadInNanoseconds: 0, thermalProvider: { .nominal })
            let done = expectation(description: "run \(attempt)")
            var record: TransmitterRecord?
            Thread.detachNewThread {
                record = engine.run()
                done.fulfill()
            }
            Thread.sleep(forTimeInterval: 0.02 + Double(attempt % 5) * 0.013)
            engine.cancel(.userStop)
            torch.lock.lock(); torch.cancelReturnedAt = clock.nowNanoseconds(); torch.lock.unlock()
            engine.cancel(.userStop) // idempotent
            wait(for: [done], timeout: 5)
            XCTAssertEqual(torch.onAfterCancel, 0, "ON command after cancel returned")
            let outcome = record?.outcome
            XCTAssertTrue(outcome == .stopped(.userStop) || outcome == .failed(.deadlineOverrun),
                          "unexpected outcome \(String(describing: outcome))")
            if outcome == .stopped(.userStop) { userStops += 1 }
            XCTAssertEqual(torch.commands.last?.on, false)
        }
        XCTAssertGreaterThan(userStops, 0, "cancel race never exercised: every run overran first")
    }

    func testStateMachineRejectsInvalidTransitions() {
        var machine = SessionStateMachine()
        XCTAssertFalse(machine.transition(to: .running))
        XCTAssertTrue(machine.transition(to: .preparing))
        XCTAssertTrue(machine.transition(to: .armed))
        XCTAssertTrue(machine.transition(to: .running))
        XCTAssertFalse(machine.transition(to: .armed), "no automatic re-arm/resume")
        XCTAssertTrue(machine.transition(to: .interrupted))
        XCTAssertFalse(machine.transition(to: .running), "no resumption after interruption")
        XCTAssertTrue(machine.transition(to: .idle))
    }

    func testSafetyBlockers() {
        let ok = SafetyInputs(thermal: .nominal, appActive: true, torchAvailable: true, hasTorch: true,
                              confirmationGiven: true, configurationIssues: [], otherSessionActive: false)
        XCTAssertTrue(SafetyPolicy.transmitBlockers(ok).isEmpty)
        var unconfirmed = ok
        unconfirmed.confirmationGiven = false
        XCTAssertFalse(SafetyPolicy.transmitBlockers(unconfirmed).isEmpty)
        var hot = ok
        hot.thermal = .serious
        XCTAssertFalse(SafetyPolicy.transmitBlockers(hot).isEmpty)
        var noTorch = ok
        noTorch.hasTorch = false
        XCTAssertFalse(SafetyPolicy.transmitBlockers(noTorch).isEmpty)
        var badConfig = ok
        badConfig.configurationIssues = TestConfiguration(symbolRate: 4, pattern: .framed, durationSeconds: 15).validate(role: .transmitter)
        XCTAssertFalse(SafetyPolicy.transmitBlockers(badConfig).isEmpty)
        XCTAssertEqual(SafetyPolicy.transmitStopReason(thermal: .critical, appActive: true, torchAvailable: true, interrupted: false), .thermal)
        XCTAssertEqual(SafetyPolicy.transmitStopReason(thermal: .nominal, appActive: false, torchAvailable: true, interrupted: false), .appInactive)
        XCTAssertNil(SafetyPolicy.transmitStopReason(thermal: .fair, appActive: true, torchAvailable: true, interrupted: false))
    }
}
