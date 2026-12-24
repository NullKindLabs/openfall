#if DEBUG
  import Foundation
  import OpenfallCore

  @MainActor extension Panel {
    func checkBatch() async {
      let expectedGoal = "open Safari then open Calculator"
      let expectedSteps: [Action] = [.open("Safari"), .open("Calculator")]

      try? await Task.sleep(for: .milliseconds(800))
      guard goal == expectedGoal, sequence == nil, action == nil, history.isEmpty, context == nil,
        !busy
      else { batchFail("goal was not prefilled or initial state was not clean") }

      guard Smoke.press("Preview next step") else { batchFail("Preview next step press failed") }
      guard
        await batchWait(100, interval: 50, until: {
          !busy && sequence?.steps == expectedSteps && sequence?.steps.count == 2
            && sequence?.index == 0 && sequence?.current == .open("Safari") && action == nil
            && context == nil && history.isEmpty
        })
      else { batchFail("preview did not produce the fixed sequence") }
      try? await Task.sleep(for: .milliseconds(400))

      guard goal == expectedGoal, sequence?.steps == expectedSteps, sequence?.steps.count == 2,
        sequence?.index == 0, sequence?.current == .open("Safari"), history.isEmpty,
        action == nil, context == nil, !busy
      else { batchFail("sequence steps were not fixed before first batch") }
      guard Smoke.press("Run remaining steps") else {
        batchFail("Run remaining steps press failed")
      }

      var firstAt: ContinuousClock.Instant?
      let sawFirst = await batchWait(240, interval: 25, until: {
        if history == ["Open Safari"], sequence?.index == 1,
          sequence?.current == .open("Calculator")
        {
          firstAt = ContinuousClock.now
          return true
        }
        return false
      })
      guard sawFirst, let observedFirst = firstAt else {
        batchFail("first batch launch was not recorded")
      }
      try? await Task.sleep(for: .milliseconds(350))
      guard history == ["Open Safari"], sequence?.steps == expectedSteps,
        sequence?.index == 1, sequence?.current == .open("Calculator"), action == nil,
        context == nil, busy
      else { batchFail("batch state changed before Stop") }

      var stopPressed = false
      for _ in 0..<12 {
        if Smoke.press("Stop") {
          stopPressed = true
          break
        }
        try? await Task.sleep(for: .milliseconds(50))
      }
      guard stopPressed else { batchFail("Stop press failed during the 2-second gap") }
      guard await batchWait(100, interval: 50, until: { !busy }) else {
        batchFail("Stop did not clear the busy state")
      }

      let elapsed = ContinuousClock.now - observedFirst
      if elapsed < .milliseconds(2600) {
        let remaining = Duration.milliseconds(2600) - elapsed
        try? await Task.sleep(for: remaining)
      }

      guard history == ["Open Safari"], sequence?.steps == expectedSteps,
        sequence?.index == 1, sequence?.current == .open("Calculator"), action == nil,
        context == nil, !busy
      else { batchFail("a further launch happened after Stop or the remaining step changed") }

      guard goal == expectedGoal, sequence?.steps == expectedSteps, sequence?.index == 1,
        sequence?.current == .open("Calculator"), history == ["Open Safari"], action == nil,
        context == nil, !busy
      else { batchFail("remaining step was not fixed before approval") }
      guard Smoke.press("Approve and run once") else {
        batchFail("Approve and run once press failed for the remaining step")
      }
      guard
        await batchWait(150, interval: 100, until: {
          guard history == ["Open Safari", "Open Calculator"],
            sequence?.steps == expectedSteps, sequence?.index == 2, sequence?.current == nil,
            action == nil, context == nil, !busy,
            let app = Desktop.running("Calculator"), app.isActive,
            Desktop.hasWindow(app.processIdentifier)
          else { return false }
          return true
        })
      else { batchFail("remaining Calculator launch did not finish in order or was not visible") }
      try? await Task.sleep(for: .milliseconds(400))
      guard history == ["Open Safari", "Open Calculator"], sequence?.steps == expectedSteps,
        sequence?.index == 2, sequence?.current == nil, action == nil, context == nil, !busy,
        let calculator = Desktop.running("Calculator"), calculator.isActive,
        Desktop.hasWindow(calculator.processIdentifier)
      else { batchFail("remaining Calculator state changed before Reset") }

      guard Smoke.press("Reset") else { batchFail("Reset press failed") }
      guard
        await batchWait(100, interval: 50, until: {
          goal.isEmpty && sequence == nil && action == nil && history.isEmpty && context == nil
            && !busy && status == "Ready"
        })
      else { batchFail("Reset did not clear batch state") }

      goal = expectedGoal
      try? await Task.sleep(for: .milliseconds(400))
      guard goal == expectedGoal, sequence == nil, action == nil, history.isEmpty, context == nil,
        !busy
      else { batchFail("state was not clean after setting the goal again") }

      guard Smoke.press("Preview next step") else {
        batchFail("second Preview next step press failed")
      }
      guard
        await batchWait(100, interval: 50, until: {
          !busy && sequence?.steps == expectedSteps && sequence?.steps.count == 2
            && sequence?.index == 0 && sequence?.current == .open("Safari") && action == nil
            && context == nil && history.isEmpty
        })
      else { batchFail("second preview did not produce the fixed sequence") }
      try? await Task.sleep(for: .milliseconds(400))

      guard goal == expectedGoal, sequence?.steps == expectedSteps, sequence?.steps.count == 2,
        sequence?.index == 0, sequence?.current == .open("Safari"), history.isEmpty,
        action == nil, context == nil, !busy
      else { batchFail("sequence steps were not fixed before uninterrupted batch") }
      guard Smoke.press("Run remaining steps") else {
        batchFail("second Run remaining steps press failed")
      }

      var batchFirstAt: ContinuousClock.Instant?
      var batchSecondAt: ContinuousClock.Instant?
      let finished = await batchWait(250, interval: 100, until: {
        if batchFirstAt == nil, history == ["Open Safari"] {
          batchFirstAt = ContinuousClock.now
        }
        guard history == ["Open Safari", "Open Calculator"],
          sequence?.steps == expectedSteps, sequence?.index == 2, sequence?.current == nil,
          action == nil, context == nil, !busy,
          let app = Desktop.running("Calculator"), app.isActive,
          Desktop.hasWindow(app.processIdentifier)
        else { return false }
        batchSecondAt = ContinuousClock.now
        return true
      })
      guard finished, let observedBatchFirst = batchFirstAt,
        let observedBatchSecond = batchSecondAt
      else {
        batchFail(
          "uninterrupted batch did not complete both launches in order with Calculator visible")
      }
      guard observedBatchSecond - observedBatchFirst >= .milliseconds(1500) else {
        batchFail("uninterrupted batch did not keep the 2-second gap")
      }
      try? await Task.sleep(for: .milliseconds(400))
      guard history == ["Open Safari", "Open Calculator"],
        sequence?.steps == expectedSteps, sequence?.index == 2, sequence?.current == nil,
        action == nil, context == nil, !busy,
        let calculator = Desktop.running("Calculator"), calculator.isActive,
        Desktop.hasWindow(calculator.processIdentifier)
      else { batchFail("uninterrupted batch left unexpected state") }

      print(
        "PASS batch → Stop within 2s gap → no further launch → manual Calculator → reset → uninterrupted batch → Calculator visible"
      )
      exit(0)
    }

    private func batchWait(
      _ ticks: Int, interval: Int = 100, until condition: @MainActor () -> Bool
    ) async -> Bool {
      for _ in 0..<ticks {
        if condition() { return true }
        try? await Task.sleep(for: .milliseconds(interval))
      }
      return condition()
    }

    private func batchFail(_ reason: String) -> Never {
      print("Batch check failed: \(reason) · status: \(status)")
      exit(1)
    }
  }
#endif
