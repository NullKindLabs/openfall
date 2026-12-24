#if DEBUG
  import AppKit
  import Foundation
  import OpenfallCore

  @MainActor extension Panel {
    func checkBrave() async {
      let input = "Open Brave Browser"
      let expectedApp = "Brave Browser"
      let bundleID = "com.brave.Browser"

      guard Desktop.apps[expectedApp] == bundleID,
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) != nil
      else { braveFail("Brave Browser is not installed or is missing from Desktop.apps") }

      guard
        await braveWait(160, interval: 50, until: {
          goal.isEmpty && sequence == nil && action == nil && context == nil && history.isEmpty
            && target == "Safari" && !busy && Desktop.testSearchURL == nil
            && Smoke.frames["Preview next step"] != nil
        })
      else { braveFail("initial state was not ready") }
      try? await Task.sleep(for: .milliseconds(400))

      guard goal.isEmpty, sequence == nil, action == nil, context == nil, history.isEmpty,
        target == "Safari", !busy, Desktop.testSearchURL == nil
      else { braveFail("initial state changed before input") }

      receiveInput(input, id: UUID(), isFinal: true)
      guard
        await braveWait(120, interval: 50, until: {
          goal.lowercased() == "open brave browser" && action == .open(expectedApp)
            && sequence == nil && context == nil && history.isEmpty && !busy
            && Smoke.frames["Approve and run once"] != nil
        })
      else { braveFail("local preview did not produce .open(\"Brave Browser\") without context") }
      try? await Task.sleep(for: .milliseconds(400))

      guard goal.lowercased() == "open brave browser", action == .open(expectedApp),
        sequence == nil, context == nil, history.isEmpty, target == "Safari", !busy,
        Desktop.testSearchURL == nil
      else { braveFail("Brave Browser preview changed before approval") }

      guard Smoke.press("Approve and run once") else {
        braveFail("Approve and run once press failed")
      }
      guard
        await braveWait(180, interval: 100, until: {
          guard !busy, action == nil, sequence == nil, context == nil,
            history == ["Open Brave Browser"], target == expectedApp
          else { return false }
          return NSWorkspace.shared.runningApplications.contains {
            $0.bundleIdentifier == bundleID
          }
        })
      else { braveFail("approved launch did not open com.brave.Browser and update the target") }
      try? await Task.sleep(for: .milliseconds(400))

      guard !busy, action == nil, sequence == nil, context == nil,
        history == ["Open Brave Browser"], target == expectedApp,
        NSWorkspace.shared.runningApplications.contains(where: { $0.bundleIdentifier == bundleID })
      else { braveFail("Brave Browser launch state changed after verification") }

      print(
        "PASS brave → Open Brave Browser → local preview no context → approve once → com.brave.Browser running → target Brave Browser"
      )
      exit(0)
    }

    private func braveWait(
      _ ticks: Int, interval: Int = 100, until condition: @MainActor () -> Bool
    ) async -> Bool {
      for _ in 0..<ticks {
        if condition() { return true }
        try? await Task.sleep(for: .milliseconds(interval))
      }
      return condition()
    }

    private func braveFail(_ reason: String) -> Never {
      print(
        "Brave check failed: \(reason) · status: \(status) · target: \(target) · goal: \(goal)"
      )
      exit(1)
    }
  }
#endif
