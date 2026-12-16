import Foundation
@testable import PetCore
import XCTest

final class DeclarativeCatalogTests: XCTestCase {
  private var root: URL {
    let package = (0..<5).reduce(URL(fileURLWithPath: #filePath)) { path, _ in path.deletingLastPathComponent() }
    let project = FileManager.default.fileExists(atPath: package.appendingPathComponent("scripts/export_public_repo.sh").path)
      ? package.deletingLastPathComponent().deletingLastPathComponent() : package
    return project.appendingPathComponent("assets")
  }

  private var pack: URL { root.appendingPathComponent("packs/builtin/default_naiwa") }

  private func data(_ file: String) throws -> Data { try Data(contentsOf: pack.appendingPathComponent(file)) }

  private func fixture() throws -> (CatalogLayer, FormManifest, Set<String>) {
    let layer = try XCTUnwrap(CatalogLoader.readLayer(at: pack, layer: .builtIn, owner: "builtin.default_naiwa"))
    let form = try JSONDecoder().decode(FormManifest.self, from: data("forms/adult_naiwa.json"))
    let metadata = try JSONDecoder().decode(CharacterPackManifest.self, from: data("pack.json"))
    return (layer, form, Set(metadata.audioFiles.keys))
  }

  func testBuiltinMatchesAllRecipesAndImmutableBrainCeilings() throws {
    let (_, form, _) = try fixture()
    let value = CatalogLoader.loadBuiltin(at: pack)
    XCTAssertFalse(value.isFallback, "\(value.diagnostics)")
    XCTAssertTrue(value.diagnostics.isEmpty)
    XCTAssertEqual(Set(value.intents.map(\.intentId)), Set(form.intents.keys))
    XCTAssertEqual(value.independentAI, NaiwaBrainActionWhitelist.allowedActionIds)
    XCTAssertEqual(value.directChatExtras, NaiwaBrainActionWhitelist.directChatExtraActionIds)
    XCTAssertEqual(value.intents.filter { $0.audioSync?.mode == .audioClocked }.count, 7)
    XCTAssertEqual(value.intents.filter { $0.audioSync?.mode == .accompaniment }.count, 3)
    XCTAssertEqual(value.choreographies.count, 12)
    XCTAssertEqual(value.routines.count, 3)
    for (id, pose) in value.choreographies {
      XCTAssertEqual(pose.stages.map(\.id), ["entry", "peak", "exit"])
      XCTAssertEqual(pose.stages.last?.endFrame, try XCTUnwrap(form.intents[id]?.clipFrameCount) - 1)
      XCTAssertEqual(value.allowedAIAction(id, directChat: false), "idle.front")
      XCTAssertEqual(value.allowedAIAction(id, directChat: true), id)
    }
  }

  private struct Vectors: Decodable {
    struct Layer: Decodable {
      let layer, owner: String
      let intentCatalog: CatalogLayer.IntentDocument?
      let choreographies: CatalogLayer.ChoreographyDocument?

      func input() throws -> CatalogLayer {
        let kinds: [String: PackLayer] = ["external": .external, "userOverride": .userOverride, "pluginOverlay": .pluginOverlay]
        return try CatalogLayer(layer: XCTUnwrap(kinds[layer]), owner: owner,
          intents: intentCatalog.map(JSONEncoder().encode), choreographies: choreographies.map(JSONEncoder().encode))
      }
    }

    struct Expected: Decodable {
      let winkTitle: String
      let winkCap: Int
      let kungfuCap: Int?
      let diagnostic: String?
      let fallback: Bool?
      let independentAI, directChatExtras: [String]?
    }

    struct Step: Decodable {
      let activePlugins: [String]
      let expect: Expected
    }

    struct Scenario: Decodable {
      let name: String
      let layers: [Layer]
      let steps: [Step]
      let corrupt: String?
    }

    struct Thinking: Decodable {
      let message, seed: String
      let expected: [ThinkingTheater.Beat]
    }

    let schemaVersion: Int
    let cases: [Scenario]
    let thinking: [Thinking]
  }

  func testEveryCrossPlatformContractVector() throws {
    let url = root.appendingPathComponent("schemas/test_vectors/catalog_contract_vectors.json")
    let vectors = try JSONDecoder().decode(Vectors.self, from: Data(contentsOf: url))
    XCTAssertEqual(vectors.schemaVersion, 1)
    XCTAssertGreaterThanOrEqual(vectors.cases.count, 14)
    XCTAssertGreaterThanOrEqual(vectors.thinking.count, 11)
    let (builtin, form, audio) = try fixture()
    for scenario in vectors.cases {
      let layers = try scenario.layers.map { try $0.input() }
      XCTAssertFalse(scenario.steps.isEmpty, scenario.name)
      for step in scenario.steps {
        let result: DeclarativeCatalog
        if let badFile = scenario.corrupt {
          XCTAssertTrue(CatalogLoader.filenames.contains(badFile))
          let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
          try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
          defer { try? FileManager.default.removeItem(at: directory) }
          for name in CatalogLoader.filenames {
            let bytes = try name == badFile ? Data("{".utf8) : data(name)
            try bytes.write(to: directory.appendingPathComponent(name))
          }
          result = CatalogLoader.loadBuiltin(at: directory)
        } else {
          result = CatalogMerger.merge(builtin: builtin, overlays: layers, recipes: form.intents, audioKeys: audio,
                                       activePlugins: Set(step.activePlugins))
        }
        let e = step.expect
        let note = "\(scenario.name) \(step.activePlugins) \(result.diagnostics)"
        XCTAssertEqual(result.isFallback, e.fallback ?? false, note)
        XCTAssertEqual(result.title(for: "fidget.wink"), e.winkTitle, note)
        XCTAssertEqual(result.priority(for: "fidget.wink", source: .explicitMenu).rawValue, e.winkCap, note)
        if let cap = e.kungfuCap {
          XCTAssertEqual(result.choreographies["pose.kungfu"]?.priorityCap, cap, note)
          XCTAssertEqual(result.priority(for: "pose.kungfu", source: .explicitMenu).rawValue, cap, note)
        }
        if let ai = e.independentAI { XCTAssertEqual(result.independentAI, ai, note) }
        if let chat = e.directChatExtras { XCTAssertEqual(result.directChatExtras, chat, note) }
        if let message = e.diagnostic {
          XCTAssertTrue(result.diagnostics.contains { $0.contains(message) }, note)
        }
      }
    }
    let theater = CatalogLoader.loadBuiltin(at: pack).thinking
    for test in vectors.thinking {
      XCTAssertEqual(theater.beats(for: test.message, seed: try XCTUnwrap(Int(test.seed))), test.expected, test.message)
    }
  }

  func testFinalValidationRejectsBrokenFramesTimingReferencesAndInheritedAudio() throws {
    let (base, form, audio) = try fixture()
    let original = try XCTUnwrap(base.poses?.choreographies.first)
    let encoded = try JSONEncoder().encode(original)
    let entry = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
    let badStages: [(String, Any)] = [
      ("id", "exit"), ("startFrame", 1), ("endFrame", Int.max), ("speedMultiplier", 0),
      ("speedMultiplier", 4.01), ("holdAtEndSeconds", -1), ("holdAtEndSeconds", 11),
      ("jellyImpulse", 1.1), ("bubbleDuration", 0), ("lines", []), ("lines", ["  "]),
    ]
    for (field, value) in badStages {
      var stageList = try XCTUnwrap(entry["stages"] as? [[String: Any]])
      stageList[0][field] = value
      var changed = entry
      changed["stages"] = stageList
      let data = try JSONSerialization.data(withJSONObject: ["schemaVersion": 1, "choreographies": [changed]])
      let layer = try CatalogLayer(layer: .userOverride, owner: "bad", choreographies: data)
      let merged = CatalogMerger.merge(builtin: base, overlays: [layer], recipes: form.intents, audioKeys: audio)
      XCTAssertEqual(merged.choreographies[original.intentId], original, field)
      XCTAssertTrue(merged.diagnostics.contains { $0.contains("Rolled back") }, field)
    }
    let broken = Data(#"{"schemaVersion":1,"choreographies":[],"routines":[{"actionId":"pose.martial_warmup","pool":["pose.kungfu"],"followUps":[{"intentId":"pickup.flail","source":"fake"}]}]}"#.utf8)
    let layer = try CatalogLayer(layer: .external, owner: "bad", choreographies: broken)
    let result = CatalogMerger.merge(builtin: base, overlays: [layer], recipes: form.intents, audioKeys: audio)
    XCTAssertTrue(result.diagnostics.contains { $0.contains("follow-up") })
    XCTAssertTrue(CatalogMerger.merge(builtin: base, recipes: form.intents, audioKeys: audio.subtracting(["dance.mvp"])).isFallback)
    var recipes = form.intents
    recipes.removeValue(forKey: original.intentId)
    XCTAssertTrue(CatalogMerger.merge(builtin: base, recipes: recipes, audioKeys: audio).isFallback)
  }

  func testStrictFieldsAndKernelAuthority() throws {
    for bad in [
      #"{"schemaVersion":1,"intents":[],"layer":"builtIn"}"#,
      #"{"schemaVersion":1,"intents":[{"intentId":"pose.kungfu","title":"A","priorityCap":1,"group":"martial","bypassFocus":true}]}"#,
      #"{"schemaVersion":1,"intents":[],"independentAI":["idle.front","idle.front"]}"#,
      #"{"schemaVersion":2,"intents":[]}"#,
    ] {
      XCTAssertThrowsError(try CatalogLayer(layer: .external, owner: "foreign", intents: Data(bad.utf8)))
    }
    let value = CatalogLoader.loadBuiltin(at: pack)
    XCTAssertFalse(value.isFallback, "\(value.diagnostics)")
    for source in [PetStateWriteSource.pickupLift, .gravityFall, .focusSafetyLock, .spatialSafety] {
      XCTAssertEqual(value.capped(.init(targetIntent: "idle.front", source: source, reason: "lock")).priority, .p0PhysicalOrSafety)
    }
    let forged = PetStateTransitionRequest(targetIntent: "pose.kungfu", source: .explicitMenu,
                                            priority: .p0PhysicalOrSafety, reason: "forged")
    XCTAssertEqual(value.capped(forged).priority, .p1ExplicitUser)
    XCTAssertEqual(value.priority(for: "pose.kungfu", source: .autonomousFastBrain), .p3Autonomous)
    XCTAssertEqual(value.priority(for: "pose.kungfu", source: .directPoke), .p2DirectTouch)
  }

  @MainActor
  func testArbiterCannotBePreemptedByForgedPhysicalPriority() {
    let machine = PetActionStateMachine()
    let lift = PetStateTransitionRequest(targetIntent: "pickup.flail", source: .pickupLift,
                                         reason: "lift", locksMidair: true)
    guard case .accept = machine.arbitrateTransition(lift) else { return XCTFail("Physical lift should win") }
    for source in [PetStateWriteSource.autonomousSlowBrain, .explicitMenu, .directChat, .directPoke, .feeding] {
      let forged = PetStateTransitionRequest(targetIntent: "plugin.demo", source: source,
        priority: .p0PhysicalOrSafety, reason: "forged", locksMidair: true)
      XCTAssertEqual(forged.priority, source.defaultPriority)
      XCTAssertFalse(forged.locksMidair)
      guard case .reject = machine.arbitrateTransition(forged) else { return XCTFail("Lost physical lock") }
    }
    guard case .accept = machine.arbitrateTransition(.init(targetIntent: "idle.front", source: .focusSafetyLock,
                                                          reason: "focus")) else { return XCTFail("Lost focus protection") }
  }
}
