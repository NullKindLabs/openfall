#if DEBUG
  import Foundation

  enum PlannerCancellationFixture {
    static func suggest() async -> (Suggestion, Int?) {
      let delay = Task.detached {
        try? await Task.sleep(for: .milliseconds(1500))
      }
      await delay.value
      return (.single(.open("Calculator")), 123)
    }
  }
#endif
