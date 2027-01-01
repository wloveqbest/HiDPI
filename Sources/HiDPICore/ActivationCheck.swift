/// Validate freshly enumerated modes after a display reconnect. The caller owns
/// the display identity check, the interval between reads and the deadline.
public struct ActivationCheck: Sendable {
  public enum Result: Equatable, Sendable {
    case waiting
    /// A fresh, stable mode to use. This does not mean it is already selected.
    case ready(AirMode)
    case unavailable
    case originalUnavailable
  }

  public let original: AirMode
  public let requested: DesktopSize?

  private struct Sample: Sendable {
    let current: AirMode
    let original: AirMode
    let target: AirMode?
  }
  private var previous: Sample?

  /// Pass nil for a restore, or the exact logical size of a new HiDPI mode.
  public init(original: AirMode, requested: DesktopSize?) {
    self.original = original
    self.requested = requested
  }

  /// Mode numbers can be reassigned during enumeration. Neither a similar
  /// refresh rate nor the same logical size at another density is equivalent.
  public func matchesOriginal(_ mode: AirMode) -> Bool {
    mode.sameRendering(as: original)
  }

  public func originalMode(in modes: [AirMode]) -> AirMode? {
    modes.first(where: { $0 == original }) ?? modes.first(where: matchesOriginal)
  }

  /// Only a readable sample with usable handles can establish the desktop.
  fileprivate var lastWasOriginal: Bool {
    guard let previous else { return false }
    return matchesOriginal(previous.current)
  }

  /// Sample at least twice, passing [] and nil while the screen is absent.
  /// A final sample can still complete the pair at the deadline.
  public mutating func observe(_ modes: [AirMode], current: AirMode?,
                               timedOut: Bool = false) -> Result {
    guard let current, modes.contains(current), let fallback = originalMode(in: modes) else {
      previous = nil
      return timedOut ? .originalUnavailable : .waiting
    }

    let target: AirMode?
    if let requested {
      target = AirProfile.matchingMode(in: modes, size: requested, hiDPI: true, current: original)
    } else {
      target = fallback
    }

    let prior = previous
    previous = Sample(current: current, original: fallback, target: target)
    guard let prior, prior.current == current, prior.original == fallback else {
      return timedOut ? .originalUnavailable : .waiting
    }
    guard let target, prior.target == target else {
      return timedOut ? .unavailable : .waiting
    }
    return .ready(target)
  }
}

/// A software reconnect may reset the session mode. Publishing an override
/// without a reconnect never gives us permission to undo another app's change.
public struct ActivationRecovery: Sendable {
  public enum Step: Equatable, Sendable {
    case waiting, changedExternally, originalUnavailable, targetUnavailable
    case restore(AirMode), ready(AirMode)
  }

  private enum Policy: Sendable { case readOnly, mayRestore, verifying, settled }
  private var policy: Policy
  private var check: ActivationCheck
  private let requested: DesktopSize?
  private var deadline: Double
  private var lastDisplayID: UInt32?
  private var lastObservation: Double
  // Polls are 350 ms apart. Allow one missed interval for enumeration jitter.
  private static let maximumGap = 0.70

  public init(original: AirMode, requested: DesktopSize?, attemptedReconnect: Bool, now: Double) {
    policy = attemptedReconnect ? .mayRestore : .readOnly
    check = ActivationCheck(original: original, requested: requested)
    self.requested = requested
    deadline = now + 9
    lastObservation = now
  }

  /// Supply monotonic uptime in seconds. A restore is issued at most once,
  /// and its pre-write samples cannot count toward post-write verification.
  public mutating func observe(_ modes: [AirMode], current: AirMode?, now: Double,
                               displayID: UInt32? = nil) -> Step {
    guard now.isFinite, deadline.isFinite, now >= lastObservation else { return .originalUnavailable }
    let consecutive = now > lastObservation && now <= lastObservation + Self.maximumGap
    lastObservation = now
    let expired = now >= deadline
    let changed = current.map { !check.matchesOriginal($0) } ?? false
    if policy == .readOnly && current == nil { return .changedExternally }
    if changed && (policy == .readOnly || policy == .settled) { return .changedExternally }

    // Recover a stable fallback promptly, even while the requested mode is
    // still missing. During verification a stale read must reset the pair.
    let goal = changed ? nil : requested
    // Reconnecting the same serialized panel may assign a new display ID
    // while recycling mode IDs. Never combine observations across those IDs.
    if check.requested != goal || lastDisplayID != displayID {
      check = ActivationCheck(original: check.original, requested: goal)
    }
    lastDisplayID = displayID
    let wasOriginal = check.lastWasOriginal
    let result = check.observe(modes, current: current, timedOut: expired)
    // Two reads of the original desktop still revoke permission to restore
    // even if a stall or a mode ID change prevents approving a preview.
    if policy != .readOnly && wasOriginal && check.lastWasOriginal { policy = .settled }
    switch result {
    case .waiting: return .waiting
    case .originalUnavailable: return .originalUnavailable
    case .unavailable: return .targetUnavailable
    case .ready(let mode):
      // A late poll can still diagnose a missing target above, but cannot
      // authorize a write or preview. After a stall, observe() has already
      // saved this reading as the first sample of a new pair.
      guard consecutive, now <= deadline else { return expired ? .originalUnavailable : .waiting }
      guard changed else { return .ready(mode) }
      guard policy == .mayRestore else { return expired ? .originalUnavailable : .waiting }
      policy = .verifying
      check = ActivationCheck(original: check.original, requested: requested)
      // A fallback that first stabilizes near the deadline still gets six
      // polling intervals for WindowServer to publish the restored state.
      deadline = max(deadline, now + 2.1)
      return .restore(mode)
    }
  }
}
