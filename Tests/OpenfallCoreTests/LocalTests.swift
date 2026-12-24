import OpenfallCore

struct LocalActionTests {
  func opensAllowedApps() {
    expect(localAction("open Safari") == .open("Safari"))
    expect(localAction("open Finder") == .open("Finder"))
    expect(localAction("open Notes") == .open("Notes"))
    expect(localAction("open Calculator") == .open("Calculator"))
    expect(localAction("open TextEdit") == .open("TextEdit"))
    expect(localAction("  Open   Safari \n") == .open("Safari"))
  }

  func handlesShortcutsAndScrolling() {
    expect(localAction("new tab") == .shortcut("newTab"))
    expect(localAction("find") == .shortcut("find"))
    expect(localAction("reload") == .shortcut("reload"))
    expect(localAction("scroll up") == .scroll("up"))
    expect(localAction("scroll down") == .scroll("down"))
    expect(localAction("  Scroll   Down  ") == .scroll("down"))
  }

  func clicksExactLabel() {
    expect(localAction("click Save") == .click("Save"))
    expect(localAction("click Sign In") == .click("Sign In"))
    expect(localAction("Click  Save Changes  ") == .click("Save Changes"))
    expect(localAction("click Save and Close") == .click("Save and Close"))
    expect(localAction("click Agree & Continue") == .click("Agree & Continue"))
    expect(localAction("click Next, then Finish") == .click("Next, then Finish"))
    expect(localAction("click Find and Replace") == .click("Find and Replace"))
    expect(localAction("click 保存") == .click("保存"))
  }

  func rejectsUnsafeOrAmbiguousCommands() {
    expect(localAction("") == nil)
    expect(localAction("   \n") == nil)
    expect(localAction("open Terminal") == nil)
    expect(localAction("open Safari --args") == nil)
    expect(localAction("open") == nil)
    expect(localAction("open the Safari") == nil)
    expect(localAction("scroll sideways") == nil)
    expect(localAction("click") == nil)
    expect(localAction("click   ") == nil)
    expect(localAction("clickSave") == nil)
    expect(localAction("done") == nil)
    expect(localAction("ask what now") == nil)

    expect(localAction("open Safari and Notes") == nil)
    expect(localAction("open Safari then reload") == nil)
    expect(localAction("open Safari; reload") == nil)
    expect(localAction("open Safari\nreload") == nil)
    expect(localAction("new tab then find") == nil)
    expect(localAction("find and reload") == nil)
    expect(localAction("scroll down then reload") == nil)

    expect(localAction("click Save and open Safari") == nil)
    expect(localAction("click Save then click Cancel") == nil)
    expect(localAction("click Save; reload") == nil)
    expect(localAction("click Save, scroll down") == nil)
    expect(localAction("click Save. Then reload") == nil)
    expect(localAction("click Save and new tab") == nil)
    expect(localAction("click Save\nopen Safari") == nil)
  }
}

func checkPercentages() throws {
  let original = try require(
    Percentage("I need to calculate how much 15% of 8500 is. Open the appropriate application."))
  expect(original.result == "1275")
  expect(original.openCalculator)
  expect(Percentage("what is 12.5 percent of 8,500?")?.result == "1062.5")
  expect(Percentage("15% of 8500")?.openCalculator == false)
  expect(Percentage("Calculate 0.1% of 0.1 and open Calculator")?.result == "0.0001")
  expect(Percentage("15% of -100")?.result == "-15")
  expect(Percentage("0% of 10")?.result == "0")
  for bad in [
    "15% of 8500 and send it", "15% of 3,40", "15% of 8500. Don't open Calculator.",
    "2% of 3% of 4", "15% of 8500 and open Terminal",
  ] {
    expect(Percentage(bad) == nil)
  }
}
