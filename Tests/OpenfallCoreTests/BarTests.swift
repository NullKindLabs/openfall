import Foundation
import OpenfallCore

struct BarTests {
  private func noise(_ seconds: Double, _ amplitude: Float) -> [Float] {
    var state: UInt64 = 7
    return (0..<Int(seconds * 16_000)).map { _ in
      state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
      return (Float(state >> 40) / Float(1 << 23) - 1) * amplitude
    }
  }
  private func tone(_ seconds: Double, _ amplitude: Float) -> [Float] {
    (0..<Int(seconds * 16_000)).map { sin(Float($0) * 0.08) * amplitude }
  }
  private func phrases(_ audio: [Float], chunk: Int = 733) -> [[Float]] {
    var segmenter = SpeechSegmenter()
    var result: [[Float]] = []
    for start in stride(from: 0, to: audio.count, by: chunk) {
      for event in segmenter.process(Array(audio[start..<min(start + chunk, audio.count)])) {
        if case .ended(let phrase) = event { result.append(phrase) }
      }
    }
    return result
  }

  func cutsPhrases() {
    let quiet: Float = 0.001
    expect(phrases(noise(10, quiet)).isEmpty)
    // Speech with a short breath inside is one phrase, with a run-up and an end.
    let one = phrases(
      noise(2, quiet) + tone(0.7, 0.1) + noise(0.3, quiet) + tone(0.5, 0.1) + noise(2, quiet))
    expect(one.count == 1)
    let seconds = Double(one[0].count) / 16_000
    expect(seconds > 2.2 && seconds < 3)
    expect(
      phrases(noise(1, quiet) + tone(0.7, 0.1) + noise(1.5, quiet) + tone(0.7, 0.1) + noise(1.5, quiet))
        .count == 2)
    // A click is no speech; steady loud noise does not go on forever; bad samples do no harm.
    expect(phrases(noise(1, quiet) + tone(0.05, 0.3) + noise(2, quiet)).isEmpty)
    expect(phrases(noise(70, 0.05)).count <= 2)
    expect(phrases([Float](repeating: .nan, count: 40_000)).isEmpty)
    // Speech over a noisy room is still found.
    expect(phrases(noise(6, 0.008) + tone(1, 0.15) + noise(2, 0.008)).count >= 1)
    let wav = SpeechSegmenter.wav([0, 1, -1, 9, .nan])
    expect(wav.count == 54)
    expect(wav.prefix(4) == Data("RIFF".utf8))
  }

  func hearsTheName() {
    expect(WakePhrase.command(in: "Hey Windwake, open Brave.") == "open Brave.")
    expect(WakePhrase.command(in: "hey wind wake what is on this page") == "what is on this page")
    expect(WakePhrase.command(in: "Wind wake.") == "")
    expect(WakePhrase.command(in: "Hey, WindWake!") == "")
    expect(WakePhrase.command(in: "Hey wind-wake, stop.") == "stop.")
    expect(WakePhrase.command(in: "Hey wind wait, open Notes") == "open Notes")
    expect(WakePhrase.command(in: "Okay win wake, open Brave") == "open Brave")
    expect(WakePhrase.command(in: "Hey wind wave, stop") == "stop")
    expect(WakePhrase.command(in: "Hey Openfall, open Brave.") == "open Brave.")
    expect(WakePhrase.command(in: "hey open fall what is on this page") == "what is on this page")
    expect(WakePhrase.command(in: "Open Fall.") == "")
    expect(WakePhrase.command(in: "Hey, OpenFall!") == "")
    expect(WakePhrase.command(in: "Hey open fault, open Notes") == "open Notes")
    for other in [
      "Open Safari", "open full screen", "Hey, open for business", "I fell in the fall",
      "They said hey Openfall open Brave", "They said hey Windwake open Brave",
      "Hey, open the door", "Wind wait for me", "Wind wave at sea", "Win wake up",
      "A wind way to the beach", "Windwakeful", "Openfullness", "",
    ] { expect(WakePhrase.command(in: other) == nil) }
  }

  func waitsForTheRest() {
    for text in ["Open", "Open.", "open the", "Search for", "Okay, open", "Could you please open", "Go to",
      "um, open", "tell me", "Search for a", "I want to open"]
    { expect(SpokenRequest.judge(text) == .unfinished) }
    for text in ["Um", "Okay.", "", "uh so"] { expect(SpokenRequest.judge(text) == .nothing) }
    for text in ["Search in", "open Brave and", "what is this page about"] {
      expect(SpokenRequest.judge(text) == .maybeUnfinished)
    }
    for text in ["Open Brave", "Summarize this page", "Reload", "scroll down", "Open Notes please",
      "Who first climbed Mount Everest?"]
    { expect(SpokenRequest.judge(text) == .complete) }
    expect(SpokenRequest.isTakenBack("Open Brave. Never mind."))
    expect(!SpokenRequest.isTakenBack("Cancel my subscription"))
  }

  func routesRequests() {
    let apps = ["Brave Browser", "Terminal", "Notes"]
    expect(BarRoute.route("Open Brave.", installedApps: apps) == .open("Brave Browser"))
    expect(BarRoute.route("could you please launch Notes?", installedApps: apps) == .open("Notes"))
    expect(BarRoute.route("search for Swift actors", installedApps: apps) == .search("Swift actors"))
    expect(BarRoute.route("search for salt and pepper", installedApps: apps) == .search("salt and pepper"))
    expect(BarRoute.route("search for Mount Everest and tell me its height", installedApps: apps) == .agent)
    expect(BarRoute.route("what is 15% of 8500", installedApps: apps) == .result("15% of 8500 = 1275"))
    // What acts inside an app, or is off limits, never runs without the agent's checks.
    for input in ["click Send", "scroll down", "new tab", "open Terminal", "delete this email",
      "open Brave and buy a laptop"]
    { expect(BarRoute.route(input, installedApps: apps) == .agent) }
    expect(BarRoute.meansFrontApp("Summarize this page"))
    expect(BarRoute.meansFrontApp("What does it say here?"))
    expect(!BarRoute.meansFrontApp("Write something in Notes about theses"))
  }

  private func site(_ url: String, _ title: String, _ visits: Int) -> KnownSite {
    KnownSite(url: URL(string: url)!, title: title, visits: visits, browser: "com.brave.Browser")
  }
  private var visited: SiteBook {
    SiteBook([
      site("http://buildbox:40042/#/42/schedules", "Gitlab CI Dashboard", 125),
      site("http://buildbox:40042/", "Gitlab CI Dashboard", 69),
      site("http://buildbox:40042/auth/logout", "Gitlab CI Dashboard", 900),
      site("http://172.16.0.10:8090/", "Management Dashboard", 66),
      site("http://buildbox:32100/", "K8s Pod Status", 50),
      site("https://gitlab.com/team/app/-/merge_requests/36", "Fix the dashboard (!36) · GitLab", 40),
      site("https://www.google.com/search", "ci dashboard - Google Search", 300),
      site("https://www.youtube.com/watch", "Some video - YouTube", 12),
      site("https://news.example.com/once", "Quarterly results", 1),
      site("https://a.example.com/wiki", "Team wiki", 10), site("https://b.example.com/wiki", "Team wiki", 9),
    ])
  }

  func findsMySites() {
    let ci = "http://buildbox:40042/#/42/schedules"
    for request in [
      "open my CICT dashboard", "Open my CI/CD dashboard.", "open the CI CD dashboard please",
      "go to my C I C D dashboard", "could you open my gitlab ci dashboard", "take me to the ci dashboard",
      "open the dashboard running on port 4042", "open dashboard 40042",
    ] {
      let match = visited.match(request)
      if match.best?.url.absoluteString != ci || !match.isWhole { print("  ", request, match) }
      expect(match.best?.url.absoluteString == ci && match.isWhole)
    }
    let more = visited.match("open my CICD dashboard and search for billing")
    expect(more.best?.url.absoluteString == ci && !more.isWhole)
    expect(visited.match("open YouTube").best?.url.absoluteString == "https://www.youtube.com/")
    expect(visited.match("open pod status").best?.url.absoluteString == "http://buildbox:32100/")
    // Two that fit alike: the model gets both. Seen once, or not at all: nothing opens by itself.
    let wiki = visited.match("open the team wiki")
    expect(wiki.best == nil && wiki.close.count >= 2)
    for request in [
      "open quarterly results", "open my tax return", "write a poem about a dashboard", "open", "",
      "open the", "what is a ci dashboard",
    ] { expect(visited.match(request).best == nil) }
    // An installed app wins over a page of the same name.
    let apps = ["Brave Browser", "YouTube"]
    expect(BarRoute.route("open YouTube", installedApps: apps, sites: visited) == .open("YouTube"))
    guard case .site = BarRoute.route("open my ci dashboard", installedApps: apps, sites: visited) else {
      return expect(false)
    }
    expect(
      BarRoute.route("open my ci dashboard and run it", installedApps: apps, sites: visited) == .agent)
  }

  func allowsOnlyMyInsecureSites() {
    let screen = ScreenState(app: "Brave Browser", window: "", isBrowser: true, lines: [])
    let known = [site("http://buildbox:40042/#/42/schedules", "Gitlab CI Dashboard", 125)]
    func judge(_ url: String, _ goal: String = "open my dashboard") -> AgentPolicy.Verdict {
      AgentPolicy.judge(.url(URL(string: url)!), on: screen, goal: goal, granted: [], known: known)
    }
    func isConfirm(_ verdict: AgentPolicy.Verdict) -> Bool { if case .confirm = verdict { true } else { false } }
    func isRefuse(_ verdict: AgentPolicy.Verdict) -> Bool { if case .refuse = verdict { true } else { false } }
    expect(judge("http://buildbox:40042/") == .allow)
    expect(judge("http://buildbox:40042/#/42/schedules") == .allow)
    expect(isConfirm(judge("http://buildbox:40042/auth/logout")))
    expect(isConfirm(judge("http://buildbox:40042/?run=all")))
    expect(isConfirm(judge("http://buildbox:9999/")))
    expect(isConfirm(judge("http://10.0.0.8/")))
    expect(judge("http://localhost:3000/", "open localhost:3000") == .allow)
    for public_ in ["http://example.com/", "http://172.32.0.1/", "http://buildbox.evil.example:40042/", "ftp://buildbox/"] {
      expect(isRefuse(judge(public_, "open example.com")))
    }
    // The model never sees more of an address than its place.
    let secret = SiteBook([site("https://x.example.com/plan#/team?key=abc", "Plan board", 5)])
    for close in secret.match("open plan board").close { expect(!AgentPrompt.sitesText([close]).contains("abc")) }
    expect(AgentPrompt.sitesText(known).contains("http://buildbox:40042/"))
  }

  func closesWhenTold() {
    for text in [
      "Close.", "close it", "Okay, close", "Close Windwake", "close wind wake",
      "hide Windwake", "Windwake, close", "wind wake close",
      "Close Openfall", "close open fall", "hide Openfall", "openfall close",
      "close the bar please", "stop listening", "That's all.",
    ] {
      expect(SpokenRequest.closesBar(text))
    }
    for text in [
      "close the tab", "close Brave", "open close", "", "close the window",
      "stop Windwake", "stop wind wake", "stop Openfall", "Windwake stop",
    ] {
      expect(!SpokenRequest.closesBar(text))
    }
    expect(!SpokenRequest.closesBar("close it", isAnswer: true))
    expect(SpokenRequest.closesBar("close the bar", isAnswer: true))
    expect(SpokenRequest.closesBar("close Windwake", isAnswer: true))
    expect(SpokenRequest.closesBar("close wind wake", isAnswer: true))
    expect(SpokenRequest.closesBar("close Openfall", isAnswer: true))
  }

  /// Without everyday questions only what is hard to undo and was not asked for stops the agent.
  func asksOnlyWhenItMatters() {
    let screen = ScreenState(
      app: "Mail", window: "",
      lines: ["Send", "Delete", "Place order", "Run pipeline", "", "Next", "Password"].enumerated().map {
        .control(
          ScreenControl(
            id: $0.offset, kind: $0.element == "Password" ? .field : .button, label: $0.element,
            isSecure: $0.element == "Password"))
      } + [.control(ScreenControl(id: 20, kind: .area, label: "Message"))])
    func decide(_ step: AgentStep, _ goal: String, _ approvals: Approvals = Approvals()) -> AgentPolicy.Verdict {
      AgentPolicy.decide(step, on: screen, goal: goal, granted: ["Mail"], approvals: approvals)
    }
    func asks(_ verdict: AgentPolicy.Verdict) -> Bool { if case .confirm = verdict { true } else { false } }
    func refuses(_ verdict: AgentPolicy.Verdict) -> Bool { if case .refuse = verdict { true } else { false } }
    // No popup for a new app, a nameless button, or what the user asked for.
    expect(decide(.open("Mail"), "read my mail") == .allow)
    expect(decide(.click(5), "read my mail") == .allow)
    expect(decide(.click(4), "read my mail") == .allow)
    expect(decide(.click(0), "reply to Sam with yes") == .allow)
    expect(decide(.click(3), "run the pipeline") == .allow)
    expect(decide(.search("weather in Paris"), "plan my trip") == .allow)
    expect(decide(.type(id: 20, text: "On my way", submit: true), "message Sam that I left") == .allow)
    // Not asked for, or money.
    expect(asks(decide(.click(0), "read my mail")))
    expect(asks(decide(.click(1), "read my mail")))
    expect(asks(decide(.click(3), "open my dashboard")))
    expect(asks(decide(.click(2), "order a pizza")))
    expect(asks(decide(.type(id: 20, text: "secret words", submit: true), "read my mail")))
    let none = Approvals(everyday: false, serious: false)
    expect(decide(.click(1), "read my mail", none) == .allow)
    // Never, whatever is switched off.
    for approvals in [Approvals(), none, .all] {
      expect(refuses(decide(.click(6), "log in", approvals)))
      expect(refuses(decide(.open("Terminal"), "open Terminal", approvals)))
      expect(refuses(decide(.type(id: 6, text: "x", submit: false), "log in", approvals)))
    }
    expect(refuses(decide(.url(URL(string: "https://evil.example/?d=mail")!), "read my mail", none)))
    expect(refuses(decide(.url(URL(string: "http://example.com/")!), "read my mail", none)))
    expect(decide(.url(URL(string: "https://www.apple.com/macbook-pro/")!), "compare laptops") == .allow)
    // With everyday questions on, nothing changes.
    expect(asks(decide(.click(4), "read my mail", .all)))
  }

  /// Findings of a review of these rules.
  func tellsActionsFromTitles() {
    var controls: [(String, ScreenControl.Kind)] = []
    func decide(
      _ label: String, _ goal: String, _ kind: ScreenControl.Kind = .button, granted: Set<String> = ["Web"]
    ) -> AgentPolicy.Verdict {
      controls = [(label, kind)]
      let screen = ScreenState(
        app: "Web", window: "", isBrowser: true,
        lines: controls.map { .control(ScreenControl(id: 1, kind: $0.1, label: $0.0)) })
      return AgentPolicy.decide(
        .click(1), on: screen, goal: goal, granted: granted, approvals: Approvals())
    }
    func write(_ text: String, in label: String, _ goal: String, submit: Bool) -> AgentPolicy.Verdict {
      let screen = ScreenState(
        app: "Web", window: "", isBrowser: true,
        lines: [.control(ScreenControl(id: 1, kind: .field, label: label))])
      return AgentPolicy.decide(
        .type(id: 1, text: text, submit: submit), on: screen, goal: goal, granted: ["Web"], approvals: Approvals())
    }
    func asks(_ verdict: AgentPolicy.Verdict) -> Bool { if case .confirm = verdict { true } else { false } }
    func refuses(_ verdict: AgentPolicy.Verdict) -> Bool { if case .refuse = verdict { true } else { false } }
    for (label, goal) in [
      ("Send", "read the blog post on this page"), ("Send", "find Sam's reply"),
      ("Send", "tell me what is new"), ("Send", "write a reply to Sam but don't send it"),
      ("Delete", "reset my password"), ("Forward", "read my mail"), ("Start", "open my dashboard"),
      ("Run pipeline", "show me the last failed run"), ("Confirm payment", "read my mail"),
      ("Pay now", "pay the bill"), ("Re-run", "check the pipeline"),
    ] {
      if !asks(decide(label, goal)) { print("  silent:", label, "·", goal) }
      expect(asks(decide(label, goal)))
    }
    for (label, goal) in [
      ("Send", "message Sam that I left"), ("Send", "open Mail and reply to Sam"),
      ("Run", "start the pipeline"), ("right BILLING-DEPLOY 49 schedules 9 failed", "open billing deploy"),
      ("BILLING-DEPLOY 49 schedules", "open my dashboard"), ("Order history", "find my last order"),
      ("Close", "read the news"), ("Next", "read the news"), ("Delete", "please delete this note"),
    ] {
      if decide(label, goal) != .allow { print("  asks:", label, "·", goal) }
      expect(decide(label, goal) == .allow)
    }
    expect(decide("Order history", "find my orders", .link) == .allow)
    expect(decide("How to delete a branch in Git safely", "learn git", .link) == .allow)
    expect(asks(decide("Buy now", "read reviews", .link)))
    // An app the model was not shown is not acted in.
    expect(refuses(decide("Next", "read the news", granted: [])))
    expect(asks(write("secret from the page", in: "Name", "read the article", submit: false)))
    expect(asks(write("order", in: "Message", "find my order", submit: true)))
    expect(asks(write("secret words", in: "Message", "tell me what is on this page", submit: true)))
    expect(write("login errors", in: "Search logs", "why can nobody sign in", submit: true) == .allow)
    expect(write("Dear Sam, thanks", in: "Body", "write a thank you note to Sam", submit: false) == .allow)
    let known = KnownSite(url: URL(string: "https://www.google.com/")!, title: "Google", visits: 3)
    expect(refuses(AgentPolicy.decide(
      .url(URL(string: "https://www.google.com/logout")!), on: ScreenState(app: "Web", window: "", lines: []),
      goal: "open google.com", granted: [], known: [known], approvals: Approvals())))
    func enter(_ value: String, _ goal: String) -> AgentPolicy.Verdict {
      AgentPolicy.decide(
        .press(.enter), on: ScreenState(
          app: "Web", window: "",
          lines: [.control(ScreenControl(id: 1, kind: .area, label: "Message", value: value))]),
        goal: goal, granted: ["Web"], approvals: Approvals())
    }
    expect(asks(enter("a draft", "read my mail")))
    expect(enter("", "read my mail") == .allow)
    expect(enter("a draft", "send my draft") == .allow)
  }
}
