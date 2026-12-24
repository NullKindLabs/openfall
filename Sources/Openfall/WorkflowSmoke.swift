#if DEBUG
  import Foundation
  import OpenfallCore

  @MainActor extension Panel {
    func checkWorkflows() async {
      let expectedGoal = "open Safari then open Calculator"
      let expectedSteps: [Action] = [.open("Safari"), .open("Calculator")]
      let name = "Smoke workflow"
      let store = URL.temporaryDirectory
        .appendingPathComponent("OpenfallSmoke-\(ProcessInfo.processInfo.processIdentifier)", isDirectory: true)
        .appendingPathComponent("workflows.json")

      if goal != expectedGoal { goal = expectedGoal }
      guard
        await workflowWait(160, interval: 50, until: {
          goal == expectedGoal && sequence == nil && action == nil && history.isEmpty
            && context == nil && target == "Safari" && !busy && workflows.isEmpty
            && Smoke.frames["Preview next step"] != nil
        })
      else { workflowFail("initial state was not ready") }
      try? await Task.sleep(for: .milliseconds(500))

      guard goal == expectedGoal, sequence == nil, action == nil, history.isEmpty,
        context == nil, target == "Safari", !busy, workflows.isEmpty
      else { workflowFail("initial state changed before preview") }

      guard Smoke.press("Preview next step") else { workflowFail("Preview next step press failed") }
      guard
        await workflowWait(150, interval: 50, until: {
          !busy && sequence?.steps == expectedSteps && sequence?.steps.count == 2
            && sequence?.index == 0 && sequence?.current == .open("Safari")
            && action == nil && context == nil && history.isEmpty && target == "Safari"
        })
      else { workflowFail("preview did not produce the exact two-step sequence") }
      try? await Task.sleep(for: .milliseconds(500))

      guard goal == expectedGoal, sequence?.steps == expectedSteps, sequence?.steps.count == 2,
        sequence?.index == 0, sequence?.current == .open("Safari"), action == nil, context == nil,
        history.isEmpty, target == "Safari", !busy
      else { workflowFail("sequence changed before saving") }

      workflowName = name
      try? await Task.sleep(for: .milliseconds(500))
      guard
        await workflowWait(80, interval: 50, until: {
          workflowName == name && Smoke.frames["Save workflow"] != nil
        })
      else { workflowFail("Save workflow button did not render") }
      guard Smoke.press("Save workflow") else { workflowFail("Save workflow press failed") }
      guard
        await workflowWait(150, interval: 50, until: {
          guard !busy, workflows.count == 1, let item = workflows.first else { return false }
          guard item.name == name, item.target == "Safari" else { return false }
          guard FileManager.default.fileExists(atPath: store.path) else { return false }
          let contents = try? String(contentsOf: store, encoding: .utf8)
          return contents?.contains(name) == true
        })
      else { workflowFail("Save workflow did not persist to the isolated store") }
      guard let saved = workflows.first(where: { $0.name == name }) else {
        workflowFail("saved workflow was missing from memory")
      }
      try? await Task.sleep(for: .milliseconds(500))

      guard !busy, workflows.count == 1, saved.id == workflows.first?.id,
        FileManager.default.fileExists(atPath: store.path)
      else { workflowFail("saved workflow changed after render") }

      workflows = []
      guard workflows.isEmpty else { workflowFail("in-memory workflow list was not cleared") }
      guard
        await workflowWait(80, interval: 50, until: { Smoke.frames["Reset"] != nil }),
        Smoke.press("Reset")
      else { workflowFail("Reset press failed") }
      guard
        await workflowWait(150, interval: 50, until: {
          goal.isEmpty && sequence == nil && action == nil && history.isEmpty && context == nil
            && !busy && status == "Ready"
        })
      else { workflowFail("Reset did not clear task state") }
      try? await Task.sleep(for: .milliseconds(500))
      guard goal.isEmpty, sequence == nil, action == nil, history.isEmpty, context == nil, !busy,
        workflows.isEmpty
      else { workflowFail("Reset state changed after render") }

      reloadWorkflows()
      guard
        await workflowWait(150, interval: 50, until: {
          guard !busy, workflows.count == 1, let item = workflows.first else { return false }
          return item.id == saved.id && item.name == name && item.target == "Safari"
        })
      else { workflowFail("reloadWorkflows did not restore the saved workflow from disk") }
      guard let reloaded = workflows.first(where: { $0.id == saved.id }) else {
        workflowFail("reloaded workflow id was missing")
      }
      try? await Task.sleep(for: .milliseconds(500))

      target = "Notes"
      guard target == "Notes" else { workflowFail("target could not be changed before load") }
      loadWorkflow(reloaded)
      guard
        await workflowWait(150, interval: 50, until: {
          !busy && target == "Safari" && sequence?.steps == expectedSteps
            && sequence?.steps.count == 2 && sequence?.index == 0
            && sequence?.current == .open("Safari") && action == nil && context == nil
            && history.isEmpty
        })
      else { workflowFail("loadWorkflow did not restore target and step zero") }
      try? await Task.sleep(for: .milliseconds(500))

      guard !busy, target == "Safari", sequence?.steps == expectedSteps,
        sequence?.steps.count == 2, sequence?.index == 0, sequence?.current == .open("Safari"),
        action == nil, context == nil, history.isEmpty
      else { workflowFail("workflow ran or changed before first approval") }

      guard Smoke.press("Approve and run once") else {
        workflowFail("Approve and run once press failed for Safari")
      }
      guard
        await workflowWait(200, interval: 100, until: {
          !busy && history == ["Open Safari"] && sequence?.steps == expectedSteps
            && sequence?.index == 1 && sequence?.current == .open("Calculator")
            && action == nil && context == nil && target == "Safari"
        })
      else { workflowFail("Safari approval did not advance to Calculator") }
      try? await Task.sleep(for: .milliseconds(500))

      guard !busy, history == ["Open Safari"], sequence?.steps == expectedSteps,
        sequence?.index == 1, sequence?.current == .open("Calculator"), action == nil,
        context == nil, target == "Safari"
      else { workflowFail("a second dispatch ran without approval or state changed") }

      guard
        await workflowWait(80, interval: 50, until: { Smoke.frames["Reset"] != nil }),
        Smoke.press("Reset")
      else { workflowFail("second Reset press failed") }
      guard
        await workflowWait(150, interval: 50, until: {
          goal.isEmpty && sequence == nil && action == nil && history.isEmpty && context == nil
            && !busy && status == "Ready"
        })
      else { workflowFail("second Reset did not clear task state") }
      try? await Task.sleep(for: .milliseconds(500))
      guard goal.isEmpty, sequence == nil, action == nil, history.isEmpty, context == nil, !busy
      else { workflowFail("second Reset state changed after render") }
      reloadWorkflows()
      guard
        await workflowWait(120, interval: 50, until: {
          workflows.contains(where: { $0.id == saved.id })
        }),
        let reloadedAgain = workflows.first(where: { $0.id == saved.id })
      else { workflowFail("saved workflow was missing before second load") }

      target = "Notes"
      guard target == "Notes" else { workflowFail("target could not be changed before second load") }
      loadWorkflow(reloadedAgain)
      guard
        await workflowWait(150, interval: 50, until: {
          !busy && target == "Safari" && sequence?.steps == expectedSteps
            && sequence?.steps.count == 2 && sequence?.index == 0
            && sequence?.current == .open("Safari") && action == nil && context == nil
            && history.isEmpty
        })
      else { workflowFail("second load did not start at a fresh index zero") }
      try? await Task.sleep(for: .milliseconds(500))

      guard !busy, target == "Safari", sequence?.steps == expectedSteps,
        sequence?.steps.count == 2, sequence?.index == 0, sequence?.current == .open("Safari"),
        action == nil, context == nil, history.isEmpty
      else { workflowFail("second load auto-ran or did not keep a fresh index") }

      deleteWorkflow(reloadedAgain)
      guard
        await workflowWait(120, interval: 50, until: {
          !workflows.contains(where: { $0.id == saved.id })
        })
      else { workflowFail("deleteWorkflow did not remove the workflow from memory") }
      try? await Task.sleep(for: .milliseconds(500))
      reloadWorkflows()
      guard
        await workflowWait(120, interval: 50, until: {
          guard workflows.isEmpty else { return false }
          let contents = try? String(contentsOf: store, encoding: .utf8)
          return contents?.contains(name) != true
        })
      else { workflowFail("reloadWorkflows did not confirm the workflow was deleted from disk") }
      try? await Task.sleep(for: .milliseconds(500))
      guard workflows.isEmpty else { workflowFail("deleted workflow returned after render") }

      try? FileManager.default.removeItem(at: store.deletingLastPathComponent())
      print(
        "PASS workflow → save before approval → isolated reload → load at step 0 → Safari once → no second dispatch → reset and fresh load → delete → empty"
      )
      exit(0)
    }

    private func workflowWait(
      _ ticks: Int, interval: Int = 100, until condition: @MainActor () -> Bool
    ) async -> Bool {
      for _ in 0..<ticks {
        if condition() { return true }
        try? await Task.sleep(for: .milliseconds(interval))
      }
      return condition()
    }

    private func workflowFail(_ reason: String) -> Never {
      print("Workflow check failed: \(reason) · status: \(status)")
      exit(1)
    }
  }
#endif
