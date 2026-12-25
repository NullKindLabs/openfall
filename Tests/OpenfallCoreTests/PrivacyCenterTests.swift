import Foundation
import OpenfallCore

/// Offline fixture tests for privacy-center profiles, read-only mode, private browsing exclusions,
/// sensitive-content detection and redaction, capture/upload fail-closed gates, outgoing previews,
/// network metadata logging, adaptive sampling, battery savings, indicators, and visual consent.
struct PrivacyCenterTests {
  private func visionSelection(
    provider: Provider = .go,
    modelID: String = "vision-model"
  ) -> ModelSelection {
    let caps = ModelCapabilities(
      supportsChat: true,
      supportsTextInput: true,
      supportsTextOutput: true,
      supportsImageInput: true,
      supportsReasoning: false,
      reasoningEfforts: [],
      tokenLimitParameter: provider.transport == .responses ? .maxOutputTokens : .maxTokens,
      isVerified: true
    )
    let descriptor = ModelDescriptor(
      id: modelID,
      displayName: modelID,
      provider: provider,
      transport: provider.transport,
      capabilities: caps,
      isCustom: false
    )
    return ModelSelection(
      account: provider == .chatGPT
        ? ProviderAccountRef(provider: .chatGPT, accountID: "acct-1")
        : .openCodeDefault(provider: provider),
      model: descriptor)
  }

  private func sampleFrame(taskID: UUID, bytes: Int = 256) -> CapturedFrame {
    CapturedFrame(
      source: .still,
      targetAppName: "Brave Browser",
      targetBundleID: "com.brave.Browser",
      targetWindowID: 101,
      targetScopeKey: "window:101:com.brave.browser",
      mimeType: "image/jpeg",
      imageData: Data(repeating: 0xAB, count: bytes),
      width: 640,
      height: 480,
      detail: .auto,
      isSensitiveContext: false,
      targetApproved: true,
      taskID: taskID)
  }

  func permissionProfilesAppsSitesAndPrecedence() throws {
    var profile = PermissionProfile(
      name: "Work",
      appRules: [
        AppPermissionRule(pattern: "com.apple.notes", permission: .readOnly),
        AppPermissionRule(pattern: "Terminal", permission: .block),
        AppPermissionRule(pattern: "com.apple.*", permission: .block),
        AppPermissionRule(pattern: "com.apple.Safari", permission: .allow),
      ],
      siteRules: [
        SitePermissionRule(pattern: "*.example.com", permission: .block),
        SitePermissionRule(pattern: "safe.example.com", permission: .allow),
        SitePermissionRule(pattern: "internal.example.com", permission: .readOnly),
        SitePermissionRule(pattern: "docs.example.com", permission: .allow),
      ],
      defaultAppPermission: .allow,
      defaultSitePermission: .readOnly)

    expect(PrivacyPolicyEngine.permission(forApp: "Notes", bundleID: "com.apple.Notes", in: profile) == .readOnly)
    expect(PrivacyPolicyEngine.permission(forApp: "Terminal", bundleID: nil, in: profile) == .block)
    expect(PrivacyPolicyEngine.permission(forApp: "Mail", bundleID: "com.apple.mail", in: profile) == .block)
    // Exact Safari rule is more specific than the wildcard block.
    expect(PrivacyPolicyEngine.permission(forApp: "Safari", bundleID: "com.apple.Safari", in: profile) == .allow)
    expect(PrivacyPolicyEngine.permission(forApp: "Finder", bundleID: "com.apple.finder", in: nil) == .allow)

    expect(PrivacyPolicyEngine.permission(forHost: "safe.example.com", in: profile) == .allow)
    expect(PrivacyPolicyEngine.permission(forHost: "a.example.com", in: profile) == .block)
    expect(PrivacyPolicyEngine.permission(forHost: "internal.example.com", in: profile) == .readOnly)
    expect(PrivacyPolicyEngine.permission(forHost: "other.org", in: profile) == .readOnly)
    expect(PrivacyPolicyEngine.permission(forHost: "", in: profile) == .block)
    let url = try require(URL(string: "https://tracker.example.com/path?q=1"))
    expect(PrivacyPolicyEngine.permission(for: url, in: profile) == .block)

    // Equal specificity ties fail closed to the most restrictive rule.
    profile.siteRules = [
      SitePermissionRule(pattern: "same.example.com", permission: .allow),
      SitePermissionRule(pattern: "same.example.com", permission: .block),
    ]
    expect(PrivacyPolicyEngine.permission(forHost: "same.example.com", in: profile) == .block)
    expect(SitePermissionRule.normalize("HTTPS://User@Example.COM:443/path?q=1") == "example.com")
    expect(AppPermissionRule(pattern: "  Brave Browser ".capitalized, permission: .allow).pattern == "brave browser")
  }

  func readOnlyAndStepGating() throws {
    let notes = ScreenState(
      app: "Notes", window: "Plan",
      lines: [.control(ScreenControl(id: 1, kind: .button, label: "Delete")), .text("body")])
    let browser = ScreenState(
      app: "Google Chrome", window: "New Incognito Window", isBrowser: true,
      lines: [.text("private")])

    var policy = PrivacyPolicy(readOnlyMode: true)
    expect(policy.isReadOnly)
    expect(PrivacyPolicyEngine.evaluate(step: .click(1), on: notes, policy: policy) != .allow)
    expect(PrivacyPolicyEngine.evaluate(step: .type(id: 1, text: "x", submit: false), on: notes, policy: policy) != .allow)
    expect(PrivacyPolicyEngine.evaluate(step: .press(.enter), on: notes, policy: policy) != .allow)
    expect(PrivacyPolicyEngine.evaluate(step: .open("Notes"), on: notes, policy: policy) != .allow)
    expect(PrivacyPolicyEngine.evaluate(step: .search("cats"), on: notes, policy: policy) != .allow)
    let url = try require(URL(string: "https://example.com"))
    expect(PrivacyPolicyEngine.evaluate(step: .url(url), on: notes, policy: policy) != .allow)
    expect(PrivacyPolicyEngine.evaluate(step: .scroll("down"), on: notes, policy: policy) == .allow)
    expect(PrivacyPolicyEngine.evaluate(step: .wait, on: notes, policy: policy) == .allow)
    expect(PrivacyPolicyEngine.evaluate(step: .answer("Done"), on: notes, policy: policy) == .allow)
    expect(PrivacyPolicyEngine.evaluate(step: .ask("Which one?"), on: notes, policy: policy) == .allow)

    // Profile-level read-only app and blocked site.
    var profile = PermissionProfile(name: "Restricted")
    profile.appRules = [AppPermissionRule(pattern: "Notes", permission: .readOnly)]
    profile.siteRules = [
      SitePermissionRule(pattern: "blocked.example.com", permission: .block),
      SitePermissionRule(pattern: "readonly.example.com", permission: .readOnly),
    ]
    profile.defaultSitePermission = .block
    policy = PrivacyPolicy(profiles: [profile], activeProfileID: profile.id)
    expect(policy.isReadOnly == false)
    let allowedScreen = ScreenState(app: "Finder", window: "Documents", lines: [])
    expect(PrivacyPolicyEngine.evaluate(step: .click(1), on: notes, policy: policy) != .allow)
    expect(PrivacyPolicyEngine.evaluate(step: .scroll("down"), on: notes, policy: policy) == .allow)
    expect(PrivacyPolicyEngine.evaluate(step: .open("Notes"), on: allowedScreen, policy: policy) == .allow)

    let blockedURL = try require(URL(string: "https://blocked.example.com/page"))
    let readOnlyURL = try require(URL(string: "https://readonly.example.com/page"))
    expect(PrivacyPolicyEngine.evaluate(step: .url(blockedURL), on: allowedScreen, policy: policy) != .allow)
    expect(PrivacyPolicyEngine.evaluate(step: .url(readOnlyURL), on: allowedScreen, policy: policy) != .allow)
    expect(PrivacyPolicyEngine.evaluate(step: .search("cats"), on: allowedScreen, policy: policy) != .allow)
    expect(PrivacyPolicyEngine.evaluate(step: .open("Terminal"), on: allowedScreen, policy: policy) != .allow)

    // Private browsing windows are refused by profile + capture policy.
    policy = PrivacyPolicy(profiles: [profile], activeProfileID: profile.id)
    expect(PrivacyPolicyEngine.evaluate(step: .scroll("down"), on: browser, policy: policy) != .allow)
  }

  func privateBrowsingDetection() throws {
    expect(
      PrivateBrowsingDetector.isPrivateBrowsingWindow(
        appName: "Google Chrome", bundleID: "com.google.Chrome",
        windowTitle: "New Incognito Window"))
    expect(
      PrivateBrowsingDetector.isPrivateBrowsingWindow(
        appName: "Safari", bundleID: "com.apple.Safari", windowTitle: "Private Browsing"))
    expect(
      PrivateBrowsingDetector.isPrivateBrowsingWindow(
        appName: "Brave Browser", bundleID: "com.brave.Browser",
        windowTitle: "New Private Window"))
    expect(
      PrivateBrowsingDetector.isPrivateBrowsingWindow(
        appName: "Microsoft Edge", bundleID: "com.microsoft.edgemac",
        windowTitle: "InPrivate window"))
    expect(
      PrivateBrowsingDetector.isPrivateBrowsingWindow(
        appName: "Mozilla Firefox", bundleID: "org.mozilla.firefox",
        windowTitle: "Private Browsing"))
    // Unknown apps still fail closed when the window title carries an explicit marker.
    expect(
      PrivateBrowsingDetector.isPrivateBrowsingWindow(
        appName: "Mystery", bundleID: nil, windowTitle: "Incognito docs"))
    expect(
      PrivateBrowsingDetector.isPrivateBrowsingWindow(
        appName: "Notes", bundleID: "com.apple.Notes", windowTitle: "My Notes") == false)
    expect(
      PrivateBrowsingDetector.isPrivateBrowsingWindow(
        appName: "Safari", bundleID: "com.apple.Safari", windowTitle: "Apple") == false)
    expect(
      PrivateBrowsingDetector.isPrivateBrowsingWindow(
        appName: "Safari", bundleID: "com.apple.Safari", windowTitle: "Private notes") == true)
    expect(
      PrivateBrowsingDetector.isPrivateBrowsingWindow(
        appName: "Safari", bundleID: "com.apple.Safari", windowTitle: nil) == false)
  }

  func sensitiveContentDetectionAndRedaction() throws {
    let samples: [(String, String, SensitiveCategory)] = [
      ("Authorization: Bearer abcdefgh12345678", "abcdefgh12345678", .credential),
      ("password=hunter2-secret", "hunter2-secret", .credential),
      ("api_key=sk-abc123456789", "sk-abc123456789", .secret),
      ("token=eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiIxMjM0NTY3ODkwIn0.SflKxwRJSMeKKF2QT4fwpMeJf36POk6yJV_adQssw5c", "eyJhbGciOi", .secret),
      ("-----BEGIN PRIVATE KEY-----\nMIIabc\n-----END PRIVATE KEY-----", "MIIabc", .privateKey),
      ("contact sam@example.com", "sam@example.com", .email),
      ("ssn 123-45-6789", "123-45-6789", .governmentID),
      ("card 4111 1111 1111 1111", "4111 1111 1111 1111", .paymentCard),
    ]
    for (text, secret, category) in samples {
      let redacted = PrivacyRedactor.redact(text)
      expect(!redacted.contains(secret))
      expect(redacted.contains("[redacted"))
      expect(SensitiveContentDetector.containsSensitiveContent(text))
      expect(SensitiveContentDetector.categories(in: text).contains(category))
      expect(PrivacyRedactor.redact(redacted) == redacted)
      expect(PrivacyRedactor.containsSecret(text))
    }
    expect(PrivacyRedactor.redact("Just a normal sentence about Notes and Safari") == "Just a normal sentence about Notes and Safari")
    expect(!SensitiveContentDetector.containsSensitiveContent("Just a normal sentence about Notes and Safari"))
    let long = "api_key=sk-abc123456789 " + String(repeating: "word ", count: 40)
    let concise = PrivacyRedactor.concise(long, limit: 60)
    expect(concise.count <= 60)
    expect(!concise.contains("sk-abc123456789"))
    expect(!concise.contains("\n"))
  }

  func captureAssessmentAndRedactionPlan() throws {
    var policy = PrivacyPolicy()
    let privateAssessment = PrivacyPolicyEngine.captureAssessment(
      policy: policy, appName: "Google Chrome", bundleID: "com.google.Chrome",
      windowTitle: "New Incognito Window", observedText: "normal")
    if case .pause(let reason) = privateAssessment.decision {
      expect(reason.contains("Private browsing"))
      expect(privateAssessment.reason == "private-browsing")
      expect(!privateAssessment.isAllowed)
    } else {
      fatalError("Expected private browsing capture pause")
    }

    let sensitiveAssessment = PrivacyPolicyEngine.captureAssessment(
      policy: policy, appName: "Brave Browser", bundleID: "com.brave.Browser",
      windowTitle: "Login", observedText: "password=hunter2")
    if case .pause = sensitiveAssessment.decision {
      expect(sensitiveAssessment.reason == "sensitive-content")
    } else {
      fatalError("Expected sensitive content capture pause")
    }

    let normal = PrivacyPolicyEngine.captureAssessment(
      policy: policy, appName: "Brave Browser", bundleID: "com.brave.Browser",
      windowTitle: "Dashboard", observedText: "Nothing sensitive here")
    expect(normal.decision == .allow)
    expect(normal.redactionPlan.hasWork == false)
    expect(normal.redactionPlan.attestation.applied)
    expect(normal.redactionPlan.attestation.regionCount == 0)

    let region = NormalizedRedactionRegion(x: 0.8, y: 0.9, width: 0.5, height: 0.5)
    expect(abs(region.width - 0.2) < 0.0001)
    expect(abs(region.height - 0.1) < 0.0001)
    expect(region.isValid)
    expect(!NormalizedRedactionRegion(x: 0, y: 0, width: 0, height: 1).isValid)
    expect(!NormalizedRedactionRegion(x: 2, y: 0, width: 0.2, height: 1).isValid)

    policy.capture.redaction.regions = [NormalizedRedactionRegion(x: 0, y: 0, width: 1, height: 0.05)]
    let redacted = PrivacyPolicyEngine.captureAssessment(
      policy: policy, appName: "Brave Browser", bundleID: "com.brave.Browser",
      windowTitle: "Dashboard", observedText: "normal")
    expect(redacted.decision == .allowRedacted)
    expect(redacted.redactionPlan.hasWork)
    expect(redacted.redactionPlan.attestation.regionCount == 1)
    expect(redacted.redactionPlan.attestation.applied)

    // Whole-frame fallback when pause-on-sensitive is off.
    policy.capture.pauseOnSensitiveContent = false
    policy.capture.redaction.redactWholeFrameForSensitiveContent = true
    let whole = PrivacyPolicyEngine.captureAssessment(
      policy: policy, appName: "Brave Browser", bundleID: "com.brave.Browser",
      windowTitle: "Login", observedText: "password=hunter2")
    expect(whole.decision == .allowRedacted)
    expect(whole.redactionPlan.redactWholeFrame)
    expect(whole.redactionPlan.attestation.wholeFrameRedacted)
  }

  func visualUploadGatePrivacyFailClosedAndConsentPreserved() throws {
    let selection = visionSelection()
    let taskID = UUID()
    let capturePolicy = CapturePolicy(mode: .screenshot)

    var privacy = PrivacyPolicy()
    privacy.capture.pauseOnSensitiveContent = true
    let plan = ScreenshotRedactionPlan(
      regions: [NormalizedRedactionRegion(x: 0, y: 0, width: 1, height: 0.05)])
    let attested = plan.attestation

    let consent = VisualConsentStore()
    consent.grantForProvider(selection: selection, now: Date())
    let frame = sampleFrame(taskID: taskID)
    let success = VisualUploadGate.authorize(
      frame: frame, policy: capturePolicy, selection: selection, consentStore: consent,
      activeTaskID: taskID, allowedTargetApps: ["Brave Browser"],
      privacyPolicy: privacy, targetWindowTitle: "Dashboard",
      observedText: "Normal dashboard text", redaction: attested)
    switch success {
    case .success(let authorized):
      expect(authorized.redactionApplied)
      expect(authorized.redaction?.regionCount == 1)
      expect(authorized.description.contains("redacted"))
    case .failure(let denial):
      fatalError("Expected authorized frame, got \(denial)")
    }

    let missingRedaction = VisualUploadGate.authorize(
      frame: frame, policy: capturePolicy, selection: selection, consentStore: consent,
      activeTaskID: taskID, allowedTargetApps: ["Brave Browser"],
      privacyPolicy: privacy, targetWindowTitle: "Dashboard",
      observedText: "Normal dashboard text", redaction: nil)
    if case .failure(.redactionRequired(_)) = missingRedaction {
      // expected fail closed
    } else {
      fatalError("Expected redactionRequired")
    }

    let privateWindow = VisualUploadGate.authorize(
      frame: frame, policy: capturePolicy, selection: selection, consentStore: consent,
      activeTaskID: taskID, allowedTargetApps: ["Brave Browser"],
      privacyPolicy: privacy, targetWindowTitle: "New Incognito Window",
      observedText: "Normal dashboard text", redaction: attested)
    if case .failure(.privateBrowsingExcluded(_)) = privateWindow {
      // expected fail closed
    } else {
      fatalError("Expected privateBrowsingExcluded")
    }

    let sensitive = VisualUploadGate.authorize(
      frame: frame, policy: capturePolicy, selection: selection, consentStore: consent,
      activeTaskID: taskID, allowedTargetApps: ["Brave Browser"],
      privacyPolicy: privacy, targetWindowTitle: "Login",
      observedText: "password=hunter2", redaction: attested)
    if case .failure(.sensitiveContentDetected(_)) = sensitive {
      // expected fail closed
    } else {
      fatalError("Expected sensitiveContentDetected")
    }

    // Existing callers without a privacy policy keep the original consent-only behavior.
    let legacy = VisualUploadGate.authorize(
      frame: frame, policy: capturePolicy, selection: selection, consentStore: consent,
      activeTaskID: taskID, allowedTargetApps: ["Brave Browser"])
    if case .success(let authorized) = legacy {
      expect(authorized.redactionApplied == false)
    } else {
      fatalError("Expected legacy privacy-agnostic gate call to pass")
    }

    // A one-time consent must not be consumed by a privacy refusal.
    let onceConsent = VisualConsentStore()
    let onceFrame = sampleFrame(taskID: taskID, bytes: 300)
    onceConsent.grantOnce(frame: onceFrame, selection: selection, taskID: taskID, now: Date())
    let onceRefused = VisualUploadGate.authorize(
      frame: onceFrame, policy: capturePolicy, selection: selection, consentStore: onceConsent,
      activeTaskID: taskID, allowedTargetApps: ["Brave Browser"],
      privacyPolicy: privacy, targetWindowTitle: "Dashboard",
      observedText: "Normal dashboard text", redaction: nil)
    if case .failure(.redactionRequired(_)) = onceRefused {
      // expected: refusal happened before consuming the one-time consent
    } else {
      fatalError("Expected redactionRequired before consuming consent")
    }
    expect(onceConsent.matchesOnce(frame: onceFrame, selection: selection, taskID: taskID))
    let onceAllowed = VisualUploadGate.authorize(
      frame: onceFrame, policy: capturePolicy, selection: selection, consentStore: onceConsent,
      activeTaskID: taskID, allowedTargetApps: ["Brave Browser"],
      privacyPolicy: privacy, targetWindowTitle: "Dashboard",
      observedText: "Normal dashboard text", redaction: attested)
    if case .success = onceAllowed {
      expect(!onceConsent.matchesOnce(frame: onceFrame, selection: selection, taskID: taskID))
    } else {
      fatalError("Expected one-time consent to succeed after privacy checks pass")
    }
  }

  func outgoingPreviewAndNetworkActivityLog() throws {
    let textPreview = OutgoingDataPreviewBuilder.text(
      user: "Password: password=hunter2 and email sam@example.com",
      system: "System prompt",
      destination: "OpenCode Go · model-a",
      provider: "OpenCode Go", modelID: "model-a", sourceApps: ["Brave Browser"])
    expect(textPreview.kind == .text)
    expect(textPreview.includesImage == false)
    expect(textPreview.containsRedactions)
    expect(!textPreview.redactedPreview.contains("hunter2"))
    expect(!textPreview.redactedPreview.contains("sam@example.com"))
    expect(textPreview.includedSections.contains { $0.contains("System instructions") })
    expect(textPreview.excludedSections.contains { $0.contains("Password") })
    expect(textPreview.warnings.count == 1)

    let visualPreview = OutgoingDataPreviewBuilder.visual(
      targetAppName: "Brave Browser", width: 640, height: 480, byteCount: 1234,
      destination: "OpenCode Go · vision-model", provider: "OpenCode Go", modelID: "vision-model",
      redaction: ScreenshotRedactionAttestation(applied: true, regionCount: 2, wholeFrameRedacted: false))
    expect(visualPreview.kind == .visual)
    expect(visualPreview.includesImage)
    expect(visualPreview.containsRedactions)
    expect(visualPreview.redactedPreview.contains("2 redaction region(s) applied"))
    expect(visualPreview.warnings.contains { $0.contains("Explicit visual consent") })
    let noRedaction = OutgoingDataPreviewBuilder.visual(
      targetAppName: "Brave Browser", width: 1, height: 1, byteCount: 1,
      destination: "dest", redaction: .notApplied)
    expect(noRedaction.warnings.contains { $0.contains("refused") })

    let safeURL = try require(URL(string: "https://user:pass@example.com/path?token=leak#frag"))
    let urlPreview = OutgoingDataPreviewBuilder.url(safeURL)
    expect(urlPreview.kind == .url)
    expect(urlPreview.destination == "example.com")
    expect(!urlPreview.redactedPreview.contains("token=leak"))
    expect(!urlPreview.redactedPreview.contains("frag"))
    expect(!urlPreview.redactedPreview.contains("pass"))

    let searchPreview = OutgoingDataPreviewBuilder.search(query: "api_key=sk-abc123456789 weather")
    expect(searchPreview.kind == .search)
    expect(searchPreview.containsRedactions)
    expect(!searchPreview.redactedPreview.contains("sk-abc123456789"))

    let memoryPreview = OutgoingDataPreviewBuilder.memory(
      text: "Preference: Browser → Brave", destination: "Prompt")
    expect(memoryPreview.kind == .memory)

    expect(NetworkActivityLog.sanitizeHost("https://user:pass@api.example.com:8443/path?token=leak") == "api.example.com")
    expect(NetworkActivityLog.sanitizeHost("Bearer abcdefgh@api.example.com") == "api.example.com")
    expect(NetworkActivityLog.sanitizeHost("https://[2001:db8::1]:443/x") == "2001:db8::1")
    expect(NetworkActivityLog.sanitizeHost("   ") == "unknown")

    var log = NetworkActivityLog(limit: 10)
    for index in 0..<12 {
      log.record(
        host: "https://user:pass@api.example.com/path?token=leak",
        method: "post",
        purpose: .modelInference,
        taskID: UUID(),
        outcome: "ok password=hunter2 \(index)")
    }
    expect(log.entries.count == 10)
    expect(log.entries.allSatisfy { $0.host == "api.example.com" })
    expect(log.entries.allSatisfy { $0.method == "POST" })
    expect(log.entries.allSatisfy { !$0.outcome.contains("hunter2") })
    expect(log.entries.allSatisfy { !$0.outcome.contains("token=leak") })
    log.prune(keeping: 10)
    expect(log.entries.count == 10)
    log.clear()
    expect(log.entries.isEmpty)

    var entry = NetworkActivityEntry(
      host: "user:pass@api.example.com?token=x", method: "get", purpose: .searchNavigation,
      outcome: "sam@example.com")
    expect(entry.host == "api.example.com")
    expect(entry.method == "GET")
    expect(!entry.outcome.contains("sam@example.com"))
    entry = NetworkActivityEntry(host: "", method: "POST", purpose: .connectionTest)
    expect(entry.host == "unknown")
  }

  func adaptiveSamplingBatterySavingsAndAdvisor() throws {
    let unchanged = try require(VisualFrameSignature(width: 1, height: 1, luma: [0]))
    let changed = try require(VisualFrameSignature(width: 1, height: 1, luma: [255]))
    var policy = AdaptiveSamplingPolicy(
      isEnabled: true, baseIntervalSeconds: 1.5, idleBackoffMultiplier: 2,
      maximumIntervalSeconds: 20, batterySaverIntervalMultiplier: 2,
      lowPowerModeMultiplier: 2)
    var sampler = AdaptiveFrameSampler(threshold: 0.04, policy: policy)

    let initial = sampler.evaluate(signature: unchanged, at: 0)
    expect(initial.shouldSample && initial.decision == .initialFrame)
    expect(initial.effectiveIntervalSeconds == 1.5)
    let cooldown = sampler.evaluate(signature: changed, at: 1)
    expect(!cooldown.shouldSample && cooldown.decision == .cooldownActive)
    let idle = sampler.evaluate(signature: unchanged, at: 2)
    expect(!idle.shouldSample && idle.decision == .unchanged)
    expect(sampler.idleStreak == 1)
    // Effective interval after one idle frame is 1.5 * 2 = 3s, so t=2.5 is still cooling down.
    let backedOff = sampler.evaluate(signature: changed, at: 2.5)
    expect(!backedOff.shouldSample && backedOff.decision == .cooldownActive)
    expect(backedOff.effectiveIntervalSeconds == 3.0)
    let significant = sampler.evaluate(signature: changed, at: 4)
    expect(significant.shouldSample && significant.decision == .significantChange)
    expect(abs(significant.delta - 1.0) < 0.0001)
    expect(sampler.idleStreak == 0)
    expect(sampler.sampledCount == 2)
    let invalid = sampler.evaluate(signature: nil, at: 10)
    expect(!invalid.shouldSample && invalid.decision == .invalidSignature)
    sampler.reset()
    expect(sampler.sampledCount == 0 && sampler.idleStreak == 0)

    let normal = policy.effectiveInterval(idleStreak: 0, power: PowerState())
    expect(normal.interval == 1.5 && !normal.batterySaverActive)
    let lowBattery = formatBatteryInterval(policy: policy, power: PowerState(batteryLevel: 0.15))
    expect(lowBattery.interval > normal.interval)
    expect(lowBattery.batterySaverActive)
    let lowPower = formatBatteryInterval(policy: policy, power: PowerState(isLowPowerMode: true))
    expect(lowPower.interval > lowBattery.interval)
    expect(lowPower.batterySaverActive)
    let thermal = formatBatteryInterval(policy: policy, power: PowerState(thermalState: .serious))
    expect(thermal.batterySaverActive)
    let healthy = formatBatteryInterval(policy: policy, power: PowerState(batteryLevel: 0.9))
    expect(!healthy.batterySaverActive)
    expect(healthy.interval == 1.5)

    policy.batterySaverEnabled = false
    let disabledSaver = formatBatteryInterval(policy: policy, power: PowerState(isLowPowerMode: true))
    expect(!disabledSaver.batterySaverActive)
    expect(disabledSaver.interval == 1.5)
    policy.isEnabled = false
    let disabledAdaptive = formatBatteryInterval(policy: policy, power: PowerState())
    expect(disabledAdaptive.interval == 1.5)

    let performance = PerformancePolicy()
    let lowPowerPlan = PerformanceAdvisor.plan(
      policy: performance, power: PowerState(batteryLevel: 0.8, isLowPowerMode: true),
      mode: .live, replayRequested: true)
    expect(lowPowerPlan.allowLiveStream)
    expect(!lowPowerPlan.allowReplayRecording)
    expect(lowPowerPlan.batterySaverActive)
    expect(lowPowerPlan.liveFramesPerSecond == 1)
    expect(lowPowerPlan.recordingFramesPerSecond == 5)
    expect(lowPowerPlan.reason.contains("Battery saver"))

    let criticalPlan = PerformanceAdvisor.plan(
      policy: performance, power: PowerState(batteryLevel: 0.05),
      mode: .live, replayRequested: true)
    expect(!criticalPlan.allowLiveStream)
    expect(!criticalPlan.allowReplayRecording)
    expect(criticalPlan.reason.contains("critically low"))

    let normalPlan = PerformanceAdvisor.plan(
      policy: performance, power: PowerState(batteryLevel: 0.9),
      mode: .live, replayRequested: true)
    expect(normalPlan.allowLiveStream && normalPlan.allowReplayRecording)
    expect(!normalPlan.batterySaverActive)
    expect(normalPlan.liveFramesPerSecond == 2)
    expect(normalPlan.recordingFramesPerSecond == 15)

    var strict = PerformancePolicy()
    strict.pauseLiveCaptureInLowPowerMode = true
    let strictPlan = PerformanceAdvisor.plan(
      policy: strict, power: PowerState(isLowPowerMode: true),
      mode: .live, replayRequested: false)
    expect(!strictPlan.allowLiveStream)
    expect(strictPlan.reason.contains("Low Power Mode"))

    // PowerState decoding defaults safely.
    let decoded = try JSONDecoder().decode(PowerState.self, from: Data("{}".utf8))
    expect(decoded == PowerState())
    let decodedPolicy = try JSONDecoder().decode(AdaptiveSamplingPolicy.self, from: Data("{}".utf8))
    expect(decodedPolicy.baseIntervalSeconds == 1.5)
  }

  private func formatBatteryInterval(
    policy: AdaptiveSamplingPolicy, power: PowerState
  ) -> (interval: Double, batterySaverActive: Bool) {
    let result = policy.effectiveInterval(idleStreak: 0, power: power)
    return (interval: result.interval, batterySaverActive: result.batterySaverActive)
  }

  func indicatorReflectsCaptureAndModes() throws {
    let defaultPolicy = PrivacyPolicy()
    let quiet = PrivacyIndicatorBuilder.make(
      captureStatus: .accessibilityOnly, policy: defaultPolicy)
    expect(quiet.title == "Private by default")
    expect(quiet.level == .quiet)
    expect(!quiet.isCaptureActive)
    expect(!quiet.isReadOnly)

    let readOnlyPolicy = PrivacyPolicy(readOnlyMode: true)
    let readOnly = PrivacyIndicatorBuilder.make(
      captureStatus: .accessibilityOnly, policy: readOnlyPolicy)
    expect(readOnly.title == "Read-only mode")
    expect(readOnly.level == .attention)
    expect(readOnly.isReadOnly)

    let privatePolicy = PrivacyPolicy(privateMode: true)
    let privateIndicator = PrivacyIndicatorBuilder.make(
      captureStatus: .accessibilityOnly, policy: privatePolicy,
      memoryEnabled: true)
    expect(privateIndicator.title == "Private mode")
    expect(privateIndicator.isPrivateMode)
    expect(!privateIndicator.memoryEnabled)

    let recording = PrivacyIndicatorBuilder.make(
      captureStatus: .live(
        target: "Brave Browser window", sampledFrames: 4, droppedIdleFrames: 2,
        isRecording: true, recordingSeconds: 12),
      policy: defaultPolicy)
    expect(recording.title == "Local screen recording")
    expect(recording.level == .danger)
    expect(recording.isRecording && recording.isCaptureActive)
    expect(recording.detail.contains("Audio off"))

    let live = PrivacyIndicatorBuilder.make(
      captureStatus: .live(
        target: "Brave Browser window", sampledFrames: 4, droppedIdleFrames: 2,
        isRecording: false, recordingSeconds: 0),
      policy: defaultPolicy)
    expect(live.title == "Live screen capture")
    expect(live.level == .active)

    let paused = PrivacyIndicatorBuilder.make(
      captureStatus: .pausedSensitive(reason: "Secure input active"), policy: defaultPolicy)
    expect(paused.title == "Capture paused")
    expect(paused.level == .attention)

    let pending = PrivacyIndicatorBuilder.make(
      captureStatus: .accessibilityOnly, policy: defaultPolicy,
      hasPendingApproval: true, hasPendingVisualConsent: true)
    expect(pending.title == "Approval needed")
    expect(pending.level == .attention)
    expect(pending.hasPendingApproval)

    let listening = PrivacyIndicatorBuilder.make(
      captureStatus: .accessibilityOnly, policy: defaultPolicy, isListening: true)
    expect(listening.title == "Microphone listening")
    expect(listening.isListening)
  }

  func all() throws {
    try permissionProfilesAppsSitesAndPrecedence()
    try readOnlyAndStepGating()
    try privateBrowsingDetection()
    try sensitiveContentDetectionAndRedaction()
    try captureAssessmentAndRedactionPlan()
    try visualUploadGatePrivacyFailClosedAndConsentPreserved()
    try outgoingPreviewAndNetworkActivityLog()
    try adaptiveSamplingBatterySavingsAndAdvisor()
    try indicatorReflectsCaptureAndModes()
  }
}
