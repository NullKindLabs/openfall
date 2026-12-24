#if DEBUG
  import Foundation
  import OpenfallCore

  @MainActor extension Panel {
    func checkCancel() async {
      let synthetic = Context(goal: "open Notes", app: "Safari", buttons: [], history: [])

      context = synthetic
      try? await Task.sleep(for: .milliseconds(500))
      guard context?.json == synthetic.json, action == nil, sequence == nil, !busy,
        history.isEmpty
      else { cancelFail("synthetic context was not ready before Send") }

      guard Smoke.press("Send") else { cancelFail("Send press failed") }
      try? await Task.sleep(for: .milliseconds(350))
      guard busy, action == nil, sequence == nil, history.isEmpty else {
        cancelFail("Send did not leave a pending cloud request")
      }

      guard Smoke.press("Cancel") else { cancelFail("Cancel press failed") }
      guard
        await cancelWait(20, interval: 10, until: {
          !busy && context == nil && action == nil && sequence == nil && history.isEmpty
        })
      else { cancelFail("Cancel did not promptly clear busy and the reviewed context") }

      receiveInput("open Notes", id: UUID(), isFinal: true)
      guard action == .open("Notes"), context == nil, sequence == nil, !busy, history.isEmpty
      else { cancelFail("local Notes suggestion was not previewed after Cancel") }
      let statusAfterLocalPreview = status

      try? await Task.sleep(for: .milliseconds(2200))
      guard action == .open("Notes"), sequence == nil, context == nil, history.isEmpty, !busy,
        status == statusAfterLocalPreview
      else { cancelFail("late planner result overwrote or ran after Cancel") }

      print(
        "PASS cancel → busy cleared → context cleared → local Notes preview → no late proposal or history"
      )
      exit(0)
    }

    private func cancelWait(
      _ ticks: Int, interval: Int = 10, until condition: @MainActor () -> Bool
    ) async -> Bool {
      for _ in 0..<ticks {
        if condition() { return true }
        try? await Task.sleep(for: .milliseconds(interval))
      }
      return condition()
    }

    private func cancelFail(_ reason: String) -> Never {
      print("Cancel check failed: \(reason) · status: \(status)")
      exit(1)
    }
  }
#endif
