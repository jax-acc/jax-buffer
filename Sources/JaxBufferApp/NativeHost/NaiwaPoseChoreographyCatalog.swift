import Foundation
import PetCore

/// Translate validated, renderer-independent stages at the boundary to the macOS view.
@MainActor
enum NaiwaPoseChoreographyCatalog {
  private static var variantCursor: UInt = 0

  private static func pick(_ lines: [String]) -> String {
    defer { variantCursor &+= 1 }
    return lines[Int(variantCursor % UInt(lines.count))]
  }

  static func choreography(
    for intentId: String,
    customEntryLine: String? = nil,
    customPeakLine: String? = nil,
    onStageEntered: (@MainActor (LayeredPetView.MultiStageClipChoreography.Stage) -> Void)? = nil
  ) -> LayeredPetView.MultiStageClipChoreography? {
    choreography(for: intentId, in: AssetRootLocator.defaultCatalog, customEntryLine: customEntryLine,
                 customPeakLine: customPeakLine, onStageEntered: onStageEntered)
  }

  static func choreography(
    for intentId: String, in catalog: DeclarativeCatalog,
    customEntryLine: String? = nil,
    customPeakLine: String? = nil,
    onStageEntered: (@MainActor (LayeredPetView.MultiStageClipChoreography.Stage) -> Void)? = nil
  ) -> LayeredPetView.MultiStageClipChoreography? {
    guard let pose = catalog.choreographies[intentId] else { return nil }
    let stages = pose.stages.map { stage in
      // A custom line must not consume a variant; all poses share the original rotating cursor.
      let custom = stage.id == "entry" ? customEntryLine : (stage.id == "peak" ? customPeakLine : nil)
      return LayeredPetView.MultiStageClipChoreography.Stage(
        id: stage.id, startFrame: stage.startFrame, endFrame: stage.endFrame,
        speedMultiplier: stage.speedMultiplier, holdAtEndSeconds: stage.holdAtEndSeconds,
        bubbleText: custom ?? pick(stage.lines), bubbleStyle: style(stage.bubbleStyle, stage.mood),
        bubbleDuration: stage.bubbleDuration, foleyCue: stage.foleyCue.flatMap { PetFoleyCue(rawValue: $0.rawValue) },
        jellyImpulse: stage.jellyImpulse)
    }
    return .init(intentId: intentId, stages: stages, onStageEntered: onStageEntered)
  }

  static func style(_ style: PoseChoreography.Bubble, _ mood: CatalogMood?) -> PetBubbleStyle {
    switch style {
    case .thought: return .thought(mood: mood.flatMap { PetThoughtMood(rawValue: $0.rawValue) } ?? .daydream)
    case .spark: return .spark
    case .speech: return .speech
    }
  }
}
