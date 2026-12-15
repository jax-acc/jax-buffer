import Foundation

/// Uniform contract implemented by every modular scenario (Swift `async/await` module
/// today, or a future `JSONScenarioAdapter` loaded via `ScenarioLoader`).
@MainActor
public protocol ScenarioProtocol: AnyObject {
  var descriptor: ScenarioDescriptor { get }
  func execute(context: ScenarioContext, trigger: PetSignal) async
  func cleanup(context: ScenarioContext) async
}

public extension ScenarioProtocol {
  func cleanup(context: ScenarioContext) async {}
}

/// Reserved pluggable loader boundary for loading external/declarative scenarios
/// (e.g., future `JSONScenarioAdapter` packages) without changing `ScenarioDirector`.
@MainActor
public protocol ScenarioLoader: AnyObject {
  var loaderId: String { get }
  func loadScenarios() throws -> [any ScenarioProtocol]
}
