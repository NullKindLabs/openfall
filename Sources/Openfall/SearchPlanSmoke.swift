#if DEBUG
  import Foundation
  import OpenfallCore

  @MainActor extension Panel {
    func checkSearchPlan() async {
      let expectedGoal = "open Safari then search for C++ & Swift then open Calculator"
      let expectedSteps: [Action] = [
        .open("Safari"), .search("C++ & Swift"), .open("Calculator"),
      ]
      let expectedURL = URL(string: "https://www.google.com/search?q=C%2B%2B%20%26%20Swift")!
      let afterSearchHistory = ["Open Safari", "Web search"]
      let finalHistory = ["Open Safari", "Web search", "Open Calculator"]

      guard
        await searchPlanWait(160, interval: 50, until: {
          goal == expectedGoal && sequence == nil && action == nil && history.isEmpty
            && context == nil && target == "Safari" && !busy
            && Desktop.testSearchURL == nil
            && Smoke.frames["Preview next step"] != nil
        })
      else { searchPlanFail("initial state was not ready") }
      try? await Task.sleep(for: .milliseconds(500))

      guard goal == expectedGoal, sequence == nil, action == nil, history.isEmpty,
        context == nil, target == "Safari", !busy, Desktop.testSearchURL == nil
      else { searchPlanFail("initial state changed before preview") }

      guard Smoke.press("Preview next step") else {
        searchPlanFail("Preview next step press failed")
      }
      guard
        await searchPlanWait(120, interval: 50, until: {
          !busy && sequence?.steps == expectedSteps && sequence?.steps.count == 3
            && sequence?.index == 0 && sequence?.current == .open("Safari")
            && sequence?.canRunRemainingLaunches == false && action == nil && context == nil
            && history.isEmpty && target == "Safari" && Desktop.testSearchURL == nil
            && status.contains("Step 1 of 3")
        })
      else { searchPlanFail("preview did not produce the exact three-step sequence") }
      try? await Task.sleep(for: .milliseconds(500))

      guard goal == expectedGoal, sequence?.steps == expectedSteps,
        sequence?.steps.count == 3, sequence?.index == 0,
        sequence?.current == .open("Safari"), sequence?.canRunRemainingLaunches == false,
        action == nil, context == nil, history.isEmpty, target == "Safari", !busy,
        Desktop.testSearchURL == nil, status.contains("Step 1 of 3")
      else { searchPlanFail("sequence steps changed before first approval") }

      guard Smoke.press("Approve and run once") else {
        searchPlanFail("first Approve and run once press failed")
      }
      guard
        await searchPlanWait(120, interval: 100, until: {
          !busy && sequence?.steps == expectedSteps && sequence?.index == 1
            && sequence?.current == .search("C++ & Swift") && action == nil && context == nil
            && history == ["Open Safari"] && target == "Safari"
            && Desktop.testSearchURL == nil && status.contains("Step 2 of 3")
        })
      else { searchPlanFail("first approval did not open Safari and stop at search") }
      try? await Task.sleep(for: .milliseconds(500))

      guard goal == expectedGoal, sequence?.steps == expectedSteps,
        sequence?.steps.count == 3, sequence?.index == 1,
        sequence?.current == .search("C++ & Swift"), sequence?.canRunRemainingLaunches == false,
        action == nil, context == nil, history == ["Open Safari"], target == "Safari", !busy,
        Desktop.testSearchURL == nil, status.contains("Step 2 of 3")
      else { searchPlanFail("search ran or sequence changed before second approval") }

      guard Smoke.press("Approve and run once") else {
        searchPlanFail("second Approve and run once press failed")
      }
      guard
        await searchPlanWait(160, interval: 100, until: {
          !busy && sequence?.steps == expectedSteps && sequence?.steps.count == 3
            && sequence?.index == 2 && sequence?.current == .open("Calculator")
            && action == nil && context == nil && history == afterSearchHistory
            && target == "Safari" && Desktop.testSearchURL == expectedURL
            && status.contains("Step 3 of 3")
        })
      else { searchPlanFail("second approval did not record the redacted search") }
      try? await Task.sleep(for: .milliseconds(500))

      guard goal == expectedGoal, sequence?.steps == expectedSteps,
        sequence?.steps.count == 3, sequence?.index == 2,
        sequence?.current == .open("Calculator"), action == nil, context == nil,
        history == afterSearchHistory, target == "Safari", !busy,
        Desktop.testSearchURL == expectedURL, status.contains("Step 3 of 3")
      else { searchPlanFail("search state changed before third approval") }

      guard Smoke.press("Approve and run once") else {
        searchPlanFail("third Approve and run once press failed")
      }
      guard
        await searchPlanWait(160, interval: 100, until: {
          guard !busy, sequence?.steps == expectedSteps, sequence?.steps.count == 3,
            sequence?.index == 3, sequence?.current == nil, action == nil, context == nil,
            history == finalHistory, target == "Calculator",
            Desktop.testSearchURL == expectedURL,
            status == "Sequence complete · all 3 steps approved.",
            let app = Desktop.running("Calculator"), app.isActive,
            Desktop.hasWindow(app.processIdentifier)
          else { return false }
          return true
        })
      else { searchPlanFail("third approval did not complete with Calculator visible") }
      try? await Task.sleep(for: .milliseconds(500))

      guard goal == expectedGoal, sequence?.steps == expectedSteps,
        sequence?.steps.count == 3, sequence?.index == 3, sequence?.current == nil,
        action == nil, context == nil, history == finalHistory, target == "Calculator",
        !busy, Desktop.testSearchURL == expectedURL,
        status == "Sequence complete · all 3 steps approved.",
        let app = Desktop.running("Calculator"), app.isActive,
        Desktop.hasWindow(app.processIdentifier)
      else { searchPlanFail("final state changed after completion") }

      print(
        "PASS search plan → 3 separate approvals → redacted search → Safari target → Calculator visible → completion"
      )
      exit(0)
    }

    private func searchPlanWait(
      _ ticks: Int, interval: Int = 100, until condition: @MainActor () -> Bool
    ) async -> Bool {
      for _ in 0..<ticks {
        if condition() { return true }
        try? await Task.sleep(for: .milliseconds(interval))
      }
      return condition()
    }

    private func searchPlanFail(_ reason: String) -> Never {
      print("Search plan check failed: \(reason) · status: \(status)")
      exit(1)
    }
  }
#endif
