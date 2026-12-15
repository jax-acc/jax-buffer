import Foundation
@testable import JaxBufferApp
import PetCore
import PetScenarios
import XCTest

@MainActor
final class PresentationContractTests: XCTestCase {
  func testSchedulerEmitsSnapshotOfCategoryIntent() {
    let scheduler = PetSchedulerService()
    var signal: PetSignal?
    let board = InMemoryContextBlackboard()
    scheduler.start(emittingTo: { signal = $0 }, blackboard: board)
    defer { scheduler.stop() }
    let kinds: [(ReminderCategoryKind, String)] = [(.water, "reminder.water"), (.stretch, "reminder.stretch"), (.eyes, "reminder.eyes"), (.custom, "social.wave")]
    for (kind, expected) in kinds {
      let id = UUID().uuidString
      scheduler.registerRule(ScheduledRule(id: id, moduleId: "wellness", title: "", message: "", presentationIntent: kind.presentationIntent,
        trigger: .interval(minutes: 60, activeUsageOnly: false)))
      scheduler.triggerNow(ruleId: id)
      XCTAssertEqual(signal?.payload["presentationIntent"]?.stringValue, expected)
      XCTAssertEqual(signal?.payload["ruleId"]?.stringValue, id)
    }
  }


  func testAnimationTransitionsFallbackAndOverlayUseManifestSemantics() throws {
    let registry = makeScenarioRegistry()
    let form = try XCTUnwrap(registry.forms["origin"])
    let walk = try XCTUnwrap(registry.resolvePerformance(intentId: "patrol.walk", forFormId: form.formId))
    XCTAssertEqual(walk.recipe.frameAssets, ["walk-a.png", "walk-b.png"])
    XCTAssertEqual(walk.recipe.frameRate, 12)
    XCTAssertEqual(walk.recipe.loopStartIndex, 1)
    XCTAssertTrue(walk.recipe.looping)
    let outward = registry.resolveTransition(from: "idle.base", to: "patrol.walk", forFormId: form.formId)
    let inward = registry.resolveTransition(from: "patrol.walk", to: "idle.base", forFormId: form.formId)
    XCTAssertEqual(outward?.viaFrames, ["turn-a.png", "turn-b.png"])
    XCTAssertEqual(inward?.viaFrames, ["turn-b.png", "turn-a.png"])
    XCTAssertEqual(registry.preferredIntent("missing", fallback: "reaction.tap", formId: form.formId), "reaction.tap")
    let fallback = try XCTUnwrap(registry.resolvePerformance(intentId: "missing", forFormId: form.formId))
    XCTAssertTrue(fallback.didFallback)
    XCTAssertEqual(fallback.resolvedIntent, "idle.base")
    let mixer = PresentationCompositor()
    let bubble = try XCTUnwrap(registry.resolvePerformance(intentId: "autonomous.checkin", forFormId: form.formId))
    XCTAssertTrue(mixer.apply(walk, on: .ambient, equippedAttachments: [:]).restartsPose)
    XCTAssertFalse(mixer.apply(bubble, on: .foreground, equippedAttachments: [:]).restartsPose)
    let state = try XCTUnwrap(mixer.composedState(for: ActorRef.primaryPet.id, equippedAttachments: [:]))
    XCTAssertEqual(state.pose?.resolvedIntent, "patrol.walk")
    XCTAssertEqual(state.restartsPose, false)
  }
}

/// In-memory signals, poses and progression rules for exercising the architecture independently of shipped artwork.
@MainActor
func makeScenarioRegistry() -> PackRegistry {
  func form(_ id: String, style: String) -> FormManifest {
    let intents = Set(PetExperience.allCases.map(\.rawValue) + [
      "reaction.tap", "reaction.shy", "physical.lifted", "physical.shakeFloating",
      "physical.shakeSpit", "physical.shakeEmpty", "physical.dropped", "ambient.meeting",
    ])
    var recipes = Dictionary(uniqueKeysWithValues: intents.map { ($0, PerformanceRecipe(intentId: $0)) })
    recipes["idle.base"] = PerformanceRecipe(intentId: "idle.base", visualAsset: "fixture-idle.png")
    recipes["patrol.walk"] = PerformanceRecipe(intentId: "patrol.walk", frameAssets: ["walk-a.png", "walk-b.png"],
      loopStartIndex: 1, frameRate: 12, looping: true)
    recipes["gesture.lifted"] = PerformanceRecipe(intentId: "gesture.lifted", frameAssets: [style + "-lift.png"])
    recipes["autonomous.checkin"] = PerformanceRecipe(intentId: "autonomous.checkin",
      channels: [.bubble], dialogueKey: "checkin")
    var manifest = FormManifest(formId: id, displayName: id, supportedSlots: ["eyes", "head_top"], intents: recipes,
      transitions: [
        PoseTransitionSpec(fromIntent: "idle.base", toIntent: "patrol.walk", viaFrames: ["turn-a.png", "turn-b.png"]),
        PoseTransitionSpec(fromIntent: "patrol.walk", toIntent: "idle.base", viaFrames: ["turn-b.png", "turn-a.png"]),
      ])
    manifest.outfitId = style
    manifest.outfitName = style
    return manifest
  }
  var forms: [String: FormManifest] = [:]
  for id in ["origin", "middle", "advanced", "decorated"] {
    var base = form(id, style: "primary")
    base.outfits["variant"] = form(id, style: "variant")
    forms[id] = base
  }
  let graph = ProgressionGraph(initialFormId: "origin", transitions: [
    ProgressionTransition(id: "first", fromFormId: "origin", toFormId: "middle",
      condition: .metric(key: "growth_xp", op: .gte, value: 50), autoActivate: false),
    ProgressionTransition(id: "second", fromFormId: "middle", toFormId: "advanced",
      condition: .metric(key: "growth_xp", op: .gte, value: 120), autoActivate: false),
    ProgressionTransition(id: "third", fromFormId: "advanced", toFormId: "decorated",
      condition: .metric(key: "growth_xp", op: .gte, value: 125),
      transitionScenarioId: FormEvolutionCelebrationScenario.scenarioId, unlockEquipment: ["eyes": "fixture-badge"]),
  ])
  let registry = PackRegistry()
  registry.registerInMemoryPack(CharacterPackManifest(packId: "test.scenarios", displayName: "Scenario fixtures",
    forms: forms, dialogue: ["checkin": [DialogueEntry(text: "Check in")]], progression: graph), layer: .builtIn)
  return registry
}
