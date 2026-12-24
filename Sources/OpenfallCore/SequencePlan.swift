import Foundation

/// A validated local multi-step sequence, approved one step at a time.
public struct SequencePlan: Equatable, Sendable {
  public let steps: [Action]
  public private(set) var index: Int

  public var current: Action? {
    steps.indices.contains(index) ? steps[index] : nil
  }

  init(steps: [Action]) {
    self.steps = steps
    self.index = 0
  }

  public static func parse(
    _ input: String, target: String, installedApps: [String] = []
  ) throws -> SequencePlan? {
    let parts = split(input)
    guard parts.count > 1 else { return nil }
    guard parts.count <= 5 else {
      throw Problem("A sequence can have at most 5 steps.")
    }

    var steps: [Action] = []
    steps.reserveCapacity(parts.count)

    for (position, part) in parts.enumerated() {
      let command = part.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !command.isEmpty else {
        throw Problem("Sequence step \(position + 1) is empty.")
      }
      guard let action = localAction(command, installedApps: installedApps) else {
        throw Problem("Unsupported or ambiguous sequence step. Nothing was executed.")
      }
      steps.append(action)
    }

    return try validate(steps: steps, target: target)
  }

  static func validate(steps: [Action], target: String) throws -> SequencePlan {
    guard steps.count >= 2 else {
      throw Problem("A sequence must have at least 2 steps.")
    }
    guard steps.count <= 5 else {
      throw Problem("A sequence can have at most 5 steps.")
    }

    var simulatedTarget = target.trimmingCharacters(in: .whitespacesAndNewlines)
    for action in steps {
      switch action {
      case .open(let app):
        simulatedTarget = app
      case .shortcut:
        guard simulatedTarget == "Safari" else {
          throw Problem("Shortcuts require Safari in a sequence.")
        }
      case .scroll:
        break
      case .search(let query):
        _ = try WebSearch.url(for: query)
        simulatedTarget = "Safari"
      case .click, .done, .ask:
        throw Problem("Only open, shortcut, scroll and search steps are supported in a sequence.")
      }
    }

    return SequencePlan(steps: steps)
  }

  public mutating func advance(after completed: Action) throws {
    guard let expected = current else {
      throw Problem("The sequence is already finished.")
    }
    guard completed == expected else {
      throw Problem("Completed action does not match the current step.")
    }
    index += 1
  }

  private static func split(_ input: String) -> [String] {
    let pattern = #"(?i)(?:\s*,\s*)?(?:\band\s+)?\bthen\b(?:\s*,\s*)?"#
    guard let regex = try? NSRegularExpression(pattern: pattern) else {
      return [input]
    }
    let text = input as NSString
    let matches = regex.matches(in: input, range: NSRange(location: 0, length: text.length))
    guard !matches.isEmpty else { return [input] }

    var parts: [String] = []
    var start = 0
    for match in matches {
      let range = match.range
      parts.append(text.substring(with: NSRange(location: start, length: range.location - start)))
      start = range.location + range.length
    }
    parts.append(text.substring(with: NSRange(location: start, length: text.length - start)))
    return parts
  }
}
