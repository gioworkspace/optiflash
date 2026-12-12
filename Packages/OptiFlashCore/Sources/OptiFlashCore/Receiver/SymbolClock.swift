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
    /// Edge-asymmetry mode (light messages): a real torch turns ON later than
    /// it turns OFF (or the reverse), which shortens or lengthens every ON run
    /// by a fixed amount. When enabled the clock measures the mean rising and
    /// falling edge offsets separately, moves each observed edge back by half
    /// their difference, and decides each slot from the edge-corrected
    /// waveform. Slots with no usable sample stay erasures.
    public let compensatesAsymmetry: Bool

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
    // Asymmetry mode state.
    private var knownTimes: [Double] = []
    private var correctedEdges: [(time: Double, rising: Bool)] = []
    private var riseOffset = 0.0
    private var fallOffset = 0.0
    private var riseCount = 0
    private var fallCount = 0

    public init(nominalRate: Double, maxDriftFraction: Double = 0.03, compensatesAsymmetry: Bool = false) {
        nominalPeriod = 1.0 / nominalRate
        period = nominalPeriod
        self.maxDriftFraction = maxDriftFraction
        self.compensatesAsymmetry = compensatesAsymmetry
    }

    /// Estimated half-difference between rising and falling edge offsets
    /// (positive = ON runs look shorter than sent). 0 until both edge kinds
    /// were seen twice; bounded to 30% of a symbol.
    public var edgeAsymmetry: Double {
        guard compensatesAsymmetry, riseCount >= 2, fallCount >= 2 else { return 0 }
        let half = (riseOffset - fallOffset) / 2
        return min(max(half, -0.3 * period), 0.3 * period)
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
                events += observeTransition(from: lastKnownTime, to: time, rising: value)
            }
            lastKnownValue = value
            lastKnownTime = time
            if isLocked && compensatesAsymmetry { knownTimes.append(time) }
        }
        if isLocked {
            if compensatesAsymmetry {
                events += finalizeCorrectedSlots(upTo: time)
            } else {
                pendingTimes.append(time)
                pendingStates.append(state)
                events += finalizeSlots(upTo: time)
            }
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
        knownTimes.removeAll()
        correctedEdges.removeAll()
        riseOffset = 0
        fallOffset = 0
        riseCount = 0
        fallCount = 0
    }

    private func observeTransition(from a: Double, to b: Double, rising: Bool) -> [ClockEvent] {
        let rawBoundary = (a + b) / 2
        let width = b - a
        if !isLocked {
            guard width <= period else { return [] }
            isLocked = true
            phaseOrigin = rawBoundary
            originIndex = 0
            nextSlot = 0
            periodAnchor = (0, rawBoundary)
            consecutiveEmpty = 0
            slotsSinceTransition = 0
            pendingTimes.removeAll()
            pendingStates.removeAll()
            knownTimes = [b]
            correctedEdges = [(rawBoundary, rising)]
            return [.locked(at: rawBoundary)]
        }
        let asymmetry = edgeAsymmetry
        let boundary = rising ? rawBoundary - asymmetry : rawBoundary + asymmetry
        let j = originIndex + Int(((boundary - phaseOrigin) / period).rounded())
        let predicted = slotStart(j)
        let error = boundary - predicted
        if compensatesAsymmetry && width < 0.5 * period {
            let offset = rawBoundary - predicted
            if rising {
                riseOffset += (offset - riseOffset) * (riseCount < 4 ? 0.5 : 0.15)
                riseCount += 1
            } else {
                fallOffset += (offset - fallOffset) * (fallCount < 4 ? 0.5 : 0.15)
                fallCount += 1
            }
        }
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
        if compensatesAsymmetry { correctedEdges.append((boundary, rising)) }
        return []
    }

    /// ON fraction of the edge-corrected waveform over [lower, upper]; nil
    /// when no edge before `lower` says what the level was.
    private func correctedOnFraction(_ lower: Double, _ upper: Double) -> Double? {
        var state: Bool?
        var covered = 0.0
        var last = lower
        for edge in correctedEdges {
            if edge.time <= lower { state = edge.rising; continue }
            if edge.time >= upper { break }
            if state == true { covered += edge.time - last }
            if state == nil, !edge.rising { covered += edge.time - last }
            last = edge.time
            state = edge.rising
        }
        guard let final = state else { return nil }
        if final { covered += upper - last }
        return covered / max(upper - lower, 1e-9)
    }

    private func finalizeCorrectedSlots(upTo time: Double) -> [ClockEvent] {
        var events: [ClockEvent] = []
        while isLocked && time >= slotStart(nextSlot + 1) + 0.5 * period {
            let start = slotStart(nextSlot)
            let p = period
            let known = knownTimes.reduce(0) { $0 + (($1 >= start + 0.1 * p && $1 <= start + 0.9 * p) ? 1 : 0) }
            var value: Bool?
            var mixed = false
            if known > 0, let fraction = correctedOnFraction(start + 0.2 * p, start + 0.8 * p) {
                if fraction >= 0.65 { value = true } else if fraction <= 0.35 { value = false }
                mixed = fraction > 0.02 && fraction < 0.98
            }
            events.append(.symbol(RecoveredSymbol(index: nextSlot, value: value, slotStart: start,
                                                  knownSamples: known, mixed: mixed)))
            consecutiveEmpty = known == 0 ? consecutiveEmpty + 1 : 0
            slotsSinceTransition += 1
            nextSlot += 1
            let keepFrom = slotStart(nextSlot) - p
            if let first = knownTimes.firstIndex(where: { $0 >= keepFrom }) {
                if first > 0 { knownTimes.removeFirst(first) }
            } else {
                knownTimes.removeAll()
            }
            if let lastBefore = correctedEdges.lastIndex(where: { $0.time < keepFrom }), lastBefore > 0 {
                correctedEdges.removeFirst(lastBefore)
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
