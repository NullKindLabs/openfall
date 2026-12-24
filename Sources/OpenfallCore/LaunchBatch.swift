import Foundation

public extension SequencePlan {
  /// Whether at least two remaining steps are launches of supported apps.
  var canRunRemainingLaunches: Bool {
    let remaining = steps.dropFirst(index)
    guard remaining.count >= 2 else { return false }
    return remaining.allSatisfy { action in
      guard case .open(let app) = action else { return false }
      return Self.supportedLaunchApps.contains(app)
    }
  }

  /// Records a supported app launch only when it matches the current step, then advances.
  mutating func recordLaunch(_ action: Action) throws {
    guard case .open(let app) = action, Self.supportedLaunchApps.contains(app) else {
      throw Problem("Only supported app launches can be recorded.")
    }
    try advance(after: action)
  }

  private static let supportedLaunchApps: Set<String> = [
    "Safari", "Finder", "Notes", "TextEdit", "Calculator",
  ]
}
