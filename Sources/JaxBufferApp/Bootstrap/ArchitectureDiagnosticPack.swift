import Foundation
import PetCore
import PetScenarios

/// A semantic fixture for the command-line diagnostics. It contains no artwork and
/// is never registered with the application's production kernel.
@MainActor
enum ArchitectureDiagnosticPack {
  private static func form(_ id: String, poses: [String]) -> FormManifest {
    var intents = Dictionary(uniqueKeysWithValues: poses.map { ($0, PerformanceRecipe(intentId: $0)) })
    intents["idle.base"] = PerformanceRecipe(intentId: "idle.base")
    intents["autonomous.checkin"] = PerformanceRecipe(
      intentId: "autonomous.checkin", channels: [.bubble, .audio],
      audioKey: "checkin", dialogueKey: "checkin"
    )
    return FormManifest(formId: id, displayName: id, intents: intents)
  }

  private static var manifest: CharacterPackManifest {
    let first = form("default", poses: [
      "reaction.shy", "reaction.stare", "reaction.dizzy", "physical.lifted",
      "physical.shakeFloating", "physical.shakeSpit", "physical.shakeEmpty", "physical.dropped",
      "ambient.coding", "ambient.meetingQuiet",
    ])
    let second = form("stage_beta", poses: ["progression.evolved"])
    return CharacterPackManifest(
      packId: "diagnostic.architecture", displayName: "Architecture fixture",
      forms: [first.formId: first, second.formId: second],
      dialogue: ["checkin": [DialogueEntry(text: "{app}")]],
      audioFiles: ["checkin": "checkin.wav"]
    )
  }

  /// Returns a token to the recording stage so the policy check can distinguish
  /// an allowed audio cue from a suppressed one without playing sound.
  private final class RecordingAudioResolver: AudioAssetResolver {
    func resolveAudioURL(forKey key: String, audioFiles: [String: String], searchDirectories: [URL]) -> URL? {
      guard let name = audioFiles[key] else { return nil }
      return URL(string: "diagnostic-audio://fixture/" + name)
    }
  }

  static func makeRegistry() -> PackRegistry {
    let registry = PackRegistry(audioResolver: RecordingAudioResolver())
    registry.registerInMemoryPack(manifest, layer: .builtIn)
    return registry
  }

  /// Exercises the same two-file JSON loader used for a real progression pack.
  static func makeProgressionRegistry(in directory: URL) throws -> PackRegistry {
    let transition = ProgressionTransition(
      id: "qualify", fromFormId: "default", toFormId: "stage_beta",
      condition: .metric(key: "energy_fed", op: .gte, value: 3),
      transitionScenarioId: FormEvolutionCelebrationScenario.scenarioId,
      unlockEquipment: ["slot_a": "item_a"]
    )
    let graph = ProgressionGraph(initialFormId: "default", transitions: [transition])
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let encoder = JSONEncoder()
    try encoder.encode(manifest).write(to: directory.appendingPathComponent("pack.json"))
    try encoder.encode(graph).write(to: directory.appendingPathComponent("progression.json"))
    let registry = PackRegistry()
    registry.registerPackDirectory(directory, layer: .builtIn)
    return registry
  }
}
