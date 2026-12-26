import Foundation

func expect(_ condition: Bool, file: StaticString = #file, line: UInt = #line) {
  if !condition { fatalError("Expectation failed", file: file, line: line) }
}
func expect(
  _ condition: Bool, _ message: String, file: StaticString = #file, line: UInt = #line
) {
  if !condition { fatalError("Expectation failed: \(message)", file: file, line: line) }
}
func expect<E: Error>(
  throws type: E.Type, file: StaticString = #file, line: UInt = #line,
  _ operation: () throws -> Void
) {
  do { try operation() } catch is E { return } catch {
    fatalError("Unexpected error: \(error)", file: file, line: line)
  }
  fatalError("Expected error", file: file, line: line)
}
func require<T>(_ value: T?, file: StaticString = #file, line: UInt = #line) throws -> T {
  guard let value else { fatalError("Missing value", file: file, line: line) }
  return value
}
if CommandLine.arguments.contains("--live-agent") {
  let key = String(decoding: FileHandle.standardInput.readDataToEndOfFile(), as: UTF8.self)
    .trimmingCharacters(in: .whitespacesAndNewlines)
  await liveAgentCheck(key: key)
}
try PlannerTests().requestContract()
PlannerTests().requestRejectsEmptyKey()
try PlannerTests().decodesValidActionsAndTokens()
try PlannerTests().handlesMissingUsageAndLongAsk()
try PlannerTests().rejectsUnknownActions()
try PlannerTests().rejectsInvalidClicks()
try PlannerTests().rejectsMalformedReplies()
LocalActionTests().opensAllowedApps()
LocalActionTests().handlesShortcutsAndScrolling()
LocalActionTests().clicksExactLabel()
LocalActionTests().rejectsUnsafeOrAmbiguousCommands()
try SequenceTests().parsesSupportedSequences()
try SequenceTests().rejectsMalformedAndUnsupportedSequences()
try SequenceTests().advancesOneStepAtATime()
try LaunchBatchTests().singleRemainingLaunchCannotBatch()
try LaunchBatchTests().mixedPlansBatchOnlyRemainingLaunches()
try LaunchBatchTests().searchBlocksLaunchBatchingUntilApproved()
try LaunchBatchTests().rejectsMismatchedLaunch()
try LaunchBatchTests().rejectsNonLaunchActions()
try LaunchBatchTests().rejectsUnsupportedAppLaunches()
try LaunchBatchTests().handlesCompletePlan()
try SuggestionTests().decodesSingleSuggestionsCompatibly()
try SuggestionTests().decodesValidSequencesAndUsage()
try SuggestionTests().rejectsMalformedAndMixedSuggestions()
try SuggestionTests().rejectsInvalidSequenceSteps()
SearchTests().parsesLocalSearchCommands()
try SearchTests().buildsEncodedSearchURLs()
try SearchTests().rejectsInvalidSearchQueries()
try SearchTests().decodesGoalDerivedSearchSuggestions()
try SearchTests().parsesLocalSearchSequences()
SearchTests().rejectsInvalidLocalSearchSequences()
try SearchTests().decodesAISequenceSearchSuggestions()
try SearchTests().rejectsInvalidAISequenceSearchQueries()
try SearchTests().rejectsMalformedSearchSequences()
try WorkflowTests().roundTripsThroughNewStore()
try WorkflowTests().preservesLiteralThenInAISearchQueries()
try WorkflowTests().preservesOrderingAndDeletesByID()
try WorkflowTests().rejectsInvalidAndDuplicateNames()
try WorkflowTests().rejectsBadTargetsAndProgressedPlans()
try WorkflowTests().rejectsCorruptAndInvalidSavedData()
try checkPercentages()
IntakeTests().emitsDraftsForPartialsAndPreviewsForFinals()
IntakeTests().deduplicatesTerminalEventIDs()
IntakeTests().ignoresBusyInputExceptFinalStop()
IntakeTests().recognizesStandaloneStops()
IntakeTests().blocksStandaloneApprovals()
IntakeTests().blocksUnsafeText()
IntakeTests().normalizesSpokenCommands()
IntakeTests().preservesPayloadsUnknownAndNegatedCommands()
InstalledAppTests().opensInstalledAppsLocally()
try InstalledAppTests().parsesInstalledAppSequences()
try InstalledAppTests().reviewsOnlyMentionedLaunchApps()
try InstalledAppTests().decodesOnlyReviewedInstalledApps()
try InstalledAppTests().keepsInstalledAppsOutOfLaunchBatches()
try await AgentTests().all()
try await TransportTests().all()
try await SpeedTests().all()
try VoiceTurnBufferTests().all()
SpokenNameReconcilerTests().all()
try VoiceDirectiveIntentTests().all()
try await ConversationRegressionTests().all()
BarTests().cutsPhrases()
BarTests().hearsTheName()
BarTests().routesRequests()
BarTests().waitsForTheRest()
BarTests().findsMySites()
BarTests().allowsOnlyMyInsecureSites()
BarTests().closesWhenTold()
BarTests().asksOnlyWhenItMatters()
BarTests().tellsActionsFromTitles()
try await ProviderTests().all()
try await ChatGPTTests().all()
try await PrivacyTests().all()
try await ScreenCaptureTests().all()
try VisualConsentSessionTests().all()
print("Passed 70 offline test groups, agent loop tests, transport tests, provider/ChatGPT tests, privacy tests, screen capture tests, session visual consent tests, and voice conversation regression tests")
