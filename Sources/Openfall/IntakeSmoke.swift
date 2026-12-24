#if DEBUG
  import Foundation
  import OpenfallCore

  @MainActor extension Panel {
    func checkIntake() async {
      let finalText = "Please open Safari, then launch Calculator."
      let sequenceSteps: [Action] = [.open("Safari"), .open("Calculator")]
      let draftID = UUID()

      guard
        await intakeWait(160, interval: 50, until: {
          goal.isEmpty && sequence == nil && action == nil && context == nil
            && history.isEmpty && !busy && Desktop.testSearchURL == nil
            && Smoke.frames["Preview next step"] != nil
        })
      else { intakeFail("initial state was not ready") }
      try? await Task.sleep(for: .milliseconds(500))

      guard goal.isEmpty, sequence == nil, action == nil, context == nil, history.isEmpty, !busy,
        Desktop.testSearchURL == nil
      else { intakeFail("initial state changed before the draft") }

      receiveInput("open Safari", id: draftID, isFinal: false)
      guard
        await intakeWait(20, interval: 50, until: {
          goal.lowercased() == "open safari" && sequence == nil && action == nil
            && context == nil && history.isEmpty && !busy && Desktop.testSearchURL == nil
        })
      else { intakeFail("draft 'open Safari' did not stay proposal-free") }
      try? await Task.sleep(for: .milliseconds(500))
      guard goal.lowercased() == "open safari", sequence == nil, action == nil, context == nil,
        history.isEmpty, !busy, Desktop.testSearchURL == nil
      else { intakeFail("draft 'open Safari' changed state") }

      receiveInput(finalText, id: draftID, isFinal: true)
      guard
        await intakeWait(40, interval: 50, until: {
          sequence?.steps == sequenceSteps && sequence?.steps.count == 2
            && sequence?.index == 0 && sequence?.current == .open("Safari")
            && action == nil && context == nil && history.isEmpty && !busy
            && !goal.isEmpty && Desktop.testSearchURL == nil
        })
      else { intakeFail("final transcript did not preview the local sequence") }
      try? await Task.sleep(for: .milliseconds(500))
      guard sequence?.steps == sequenceSteps, sequence?.steps.count == 2,
        sequence?.index == 0, sequence?.current == .open("Safari"), action == nil,
        context == nil, history.isEmpty, !busy, !goal.isEmpty, Desktop.testSearchURL == nil
      else { intakeFail("local sequence changed or ran before approval") }

      let goalBeforeDuplicate = goal
      receiveInput("open Notes", id: draftID, isFinal: true)
      try? await Task.sleep(for: .milliseconds(500))
      guard goal == goalBeforeDuplicate, sequence?.steps == sequenceSteps,
        sequence?.steps.count == 2, sequence?.index == 0,
        sequence?.current == .open("Safari"), action == nil, context == nil,
        history.isEmpty, !busy, Desktop.testSearchURL == nil
      else { intakeFail("duplicate final with the same id was not ignored") }

      receiveInput("approve", id: UUID(), isFinal: true)
      guard
        await intakeWait(40, interval: 50, until: {
          sequence == nil && action == nil && context == nil && history.isEmpty && !busy
            && Desktop.testSearchURL == nil
        })
      else { intakeFail("standalone approve did not clear proposals without running") }
      try? await Task.sleep(for: .milliseconds(500))
      guard sequence == nil, action == nil, context == nil, history.isEmpty, !busy,
        Desktop.testSearchURL == nil
      else { intakeFail("standalone approve changed state after clearing") }

      receiveInput("Could you please launch Safari?", id: UUID(), isFinal: true)
      guard
        await intakeWait(40, interval: 50, until: {
          action == .open("Safari") && sequence == nil && context == nil
            && history.isEmpty && !busy && Desktop.testSearchURL == nil
        })
      else { intakeFail("polite native preview did not produce .open Safari") }
      try? await Task.sleep(for: .milliseconds(500))
      guard action == .open("Safari"), sequence == nil, context == nil, history.isEmpty, !busy,
        Desktop.testSearchURL == nil
      else { intakeFail("Safari preview changed before the next draft") }

      receiveInput("open Calculator", id: UUID(), isFinal: false)
      guard
        await intakeWait(40, interval: 50, until: {
          action == nil && sequence == nil && context == nil && history.isEmpty && !busy
            && Desktop.testSearchURL == nil
        })
      else { intakeFail("partial draft did not invalidate the old preview") }
      try? await Task.sleep(for: .milliseconds(500))
      guard action == nil, sequence == nil, context == nil, history.isEmpty, !busy,
        Desktop.testSearchURL == nil
      else { intakeFail("old Safari preview returned after the partial draft") }

      receiveInput("Could you please launch Safari?", id: UUID(), isFinal: true)
      guard
        await intakeWait(40, interval: 50, until: {
          action == .open("Safari") && sequence == nil && context == nil
            && history.isEmpty && !busy && Desktop.testSearchURL == nil
        })
      else { intakeFail("fresh preview before stop failed") }
      try? await Task.sleep(for: .milliseconds(500))

      receiveInput("stop", id: UUID(), isFinal: true)
      guard
        await intakeWait(40, interval: 50, until: {
          action == nil && sequence == nil && context == nil && history.isEmpty && !busy
            && Desktop.testSearchURL == nil
        })
      else { intakeFail("fresh-id final stop did not clear the proposal") }
      try? await Task.sleep(for: .milliseconds(500))
      guard action == nil, sequence == nil, context == nil, history.isEmpty, !busy,
        Desktop.testSearchURL == nil
      else { intakeFail("proposal returned after stop") }

      goal = "Please scroll down."
      guard
        await intakeWait(40, interval: 50, until: {
          goal == "Please scroll down." && sequence == nil && action == nil && context == nil
            && history.isEmpty && !busy && Desktop.testSearchURL == nil
            && Smoke.frames["Preview next step"] != nil
        })
      else { intakeFail("typed goal was not ready before Preview next step") }
      try? await Task.sleep(for: .milliseconds(500))
      guard goal == "Please scroll down.", sequence == nil, action == nil, context == nil,
        history.isEmpty, !busy, Desktop.testSearchURL == nil,
        Smoke.frames["Preview next step"] != nil
      else { intakeFail("typed goal state was not clean before preview") }
      guard Smoke.press("Preview next step") else {
        intakeFail("Preview next step press failed")
      }
      guard
        await intakeWait(80, interval: 50, until: {
          action == .scroll("down") && sequence == nil && context == nil
            && history.isEmpty && !busy && Desktop.testSearchURL == nil
        })
      else { intakeFail("typed 'Please scroll down.' did not preview .scroll down") }
      try? await Task.sleep(for: .milliseconds(500))
      guard action == .scroll("down"), sequence == nil, context == nil, history.isEmpty, !busy,
        Desktop.testSearchURL == nil
      else { intakeFail("typed scroll preview changed without approval") }

      print(
        "PASS intake → draft no preview → final local sequence → duplicate ignored → approve cleared → Safari preview → draft invalidated preview → stop cleared → typed scroll preview · no approvals"
      )
      exit(0)
    }

    private func intakeWait(
      _ ticks: Int, interval: Int = 50, until condition: @MainActor () -> Bool
    ) async -> Bool {
      for _ in 0..<ticks {
        if condition() { return true }
        try? await Task.sleep(for: .milliseconds(interval))
      }
      return condition()
    }

    private func intakeFail(_ reason: String) -> Never {
      print("Intake check failed: \(reason) · goal: \(goal) · status: \(status)")
      exit(1)
    }
  }
#endif
