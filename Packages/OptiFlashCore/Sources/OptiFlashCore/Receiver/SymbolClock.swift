import Foundation

public struct RecoveredSymbol: Equatable, Sendable {
    /// Index since the clock last locked (continuous within one locked span).
    public let index: Int
    /// Decided physical symbol; nil = erasure (no usable samples or ambiguous).
    public let value: Bool?
    /// Estimated slot start, in the sample time base (camera PTS seconds).
    public let slotStart: Double
    /// Known (ON/OFF) samples that fell in the slot's decision window.
    public let knownSamples: Int
    /// True when ON and OFF samples disagreed but a 2:1 majority decided.
    public let mixed: Bool
}

public enum ClockEvent: Equatable, Sendable {
    case locked(at: Double)
    case symbol(RecoveredSymbol)
    case signalLost(at: Double, reason: String)
}

/// Timestamp-aware symbol slicer with transition tracking.
///
/// Locks phase on the first well-localised ON/OFF transition, then decides
/// each symbol slot by majority of the known samples in the slot's central
/// window. Every observed transition nudges the phase toward the observed
/// boundary (gain shrinks with timing uncertainty) and refines the period
/// within a bounded drift band. Slots with no usable samples are erasures; it
/// never fills them in. It does not know the planned sequence.
public final class SymbolClock {
    public let nominalPeriod: Double
    public let maxDriftFraction: Double
    public private(set) var period: Double
    public private(set) var isLocked = false
    public var lossAfterEmptySlots = 4
    public var maxSlotsWithoutTransition = 64
    public var windowStart = 0.15
    public var windowEnd = 0.85

    private var phaseOrigin = 0.0
    private var originIndex = 0
    private var nextSlot = 0
    private var pendingTimes: [Double] = []
    private var pendingStates: [OpticalState] = []
    private var lastKnownTime = 0.0
    private var lastKnownValue: Bool?
    private var periodAnchor: (index: Int, time: Double)?
    public var minimumPeriodBaseline = 16
    private var consecutiveEmpty = 0
    private var slotsSinceTransition = 0

    public init(nominalRate: Double, maxDriftFraction: Double = 0.03) {
        nominalPeriod = 1.0 / nominalRate
        period = nominalPeriod
        self.maxDriftFraction = maxDriftFraction
    }

    public func slotStart(_ index: Int) -> Double {
        phaseOrigin + Double(index - originIndex) * period
    }

    /// Current slot index for a time, if locked (diagnostic only).
    public func estimatedSlot(at time: Double) -> Int? {
        guard isLocked else { return nil }
        return originIndex + Int(((time - phaseOrigin) / period).rounded(.down))
    }

    public func push(time: Double, state: OpticalState) -> [ClockEvent] {
        var events: [ClockEvent] = []
        if state != .unknown {
            let value = state == .on
            if let previous = lastKnownValue, previous != value, time > lastKnownTime {
                events += observeTransition(from: lastKnownTime, to: time)
            }
            lastKnownValue = value
            lastKnownTime = time
        }
        if isLocked {
            pendingTimes.append(time)
            pendingStates.append(state)
            events += finalizeSlots(upTo: time)
        }
        return events
    }

    /// Drops lock without emitting further symbols (e.g. session end).
    public func reset() {
        isLocked = false
        pendingTimes.removeAll()
        pendingStates.removeAll()
        periodAnchor = nil
        consecutiveEmpty = 0
        slotsSinceTransition = 0
        period = nominalPeriod
    }

    private func observeTransition(from a: Double, to b: Double) -> [ClockEvent] {
        let boundary = (a + b) / 2
        let width = b - a
        if !isLocked {
            guard width <= period else { return [] }
            isLocked = true
            phaseOrigin = boundary
            originIndex = 0
            nextSlot = 0
            periodAnchor = (0, boundary)
            consecutiveEmpty = 0
            slotsSinceTransition = 0
            pendingTimes.removeAll()
            pendingStates.removeAll()
            return [.locked(at: boundary)]
        }
        let j = originIndex + Int(((boundary - phaseOrigin) / period).rounded())
        let predicted = slotStart(j)
        let error = boundary - predicted
        let gain = 0.5 * max(0, 1 - width / period)
        // Period refinement only over long baselines (>= 16 slots between
        // well-localised transitions), so single-boundary timing noise cannot
        // swing the period; clamped to the bounded drift band.
        if width < 0.5 * period {
            if let anchor = periodAnchor {
                if j - anchor.index >= minimumPeriodBaseline {
                    let measured = (boundary - anchor.time) / Double(j - anchor.index)
                    let updated = period + 0.25 * (measured - period)
                    period = min(max(updated, nominalPeriod * (1 - maxDriftFraction)), nominalPeriod * (1 + maxDriftFraction))
                    periodAnchor = (j, boundary)
                }
            } else {
                periodAnchor = (j, boundary)
            }
        }
        phaseOrigin = predicted + gain * error
        originIndex = j
        slotsSinceTransition = 0
        return []
    }

    private func finalizeSlots(upTo time: Double) -> [ClockEvent] {
        var events: [ClockEvent] = []
        while isLocked && time >= slotStart(nextSlot + 1) + windowStart * period {
            let start = slotStart(nextSlot)
            let lower = start + windowStart * period
            let upper = start + windowEnd * period
            var on = 0
            var off = 0
            for (index, sampleTime) in pendingTimes.enumerated() where sampleTime >= lower && sampleTime <= upper {
                switch pendingStates[index] {
                case .on: on += 1
                case .off: off += 1
                case .unknown: break
                }
            }
            var value: Bool?
            var mixed = false
            if on > 0 && off == 0 {
                value = true
            } else if off > 0 && on == 0 {
                value = false
            } else if on > 0 && off > 0 {
                mixed = true
                if on >= 2 * off { value = true } else if off >= 2 * on { value = false }
            }
            events.append(.symbol(RecoveredSymbol(index: nextSlot, value: value, slotStart: start,
                                                  knownSamples: on + off, mixed: mixed)))
            consecutiveEmpty = (on + off == 0) ? consecutiveEmpty + 1 : 0
            slotsSinceTransition += 1
            nextSlot += 1
            let keepFrom = slotStart(nextSlot)
            if let firstKept = pendingTimes.firstIndex(where: { $0 >= keepFrom }) {
                if firstKept > 0 {
                    pendingTimes.removeFirst(firstKept)
                    pendingStates.removeFirst(firstKept)
                }
            } else {
                pendingTimes.removeAll()
                pendingStates.removeAll()
            }
            if consecutiveEmpty >= lossAfterEmptySlots {
                events.append(.signalLost(at: start, reason: "\(consecutiveEmpty) consecutive symbol slots without a usable sample"))
                reset()
            } else if slotsSinceTransition >= maxSlotsWithoutTransition {
                events.append(.signalLost(at: start, reason: "no transition for \(slotsSinceTransition) symbols"))
                reset()
            }
        }
        return events
    }
}
