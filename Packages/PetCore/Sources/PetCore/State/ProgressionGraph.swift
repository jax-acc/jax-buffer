import Foundation

public enum ComparisonOperator: String, Sendable, Codable, Equatable {
  case eq = "=="
  case neq = "!="
  case gt = ">"
  case gte = ">="
  case lt = "<"
  case lte = "<="
}

/// Safe, zero-code declarative predicate tree used by data-driven progression rules
/// and future JSON scenario guards.
public indirect enum PredicateExpression: Sendable, Codable, Equatable {
  case alwaysTrue
  case all([PredicateExpression])
  case any([PredicateExpression])
  case not(PredicateExpression)
  case metric(key: String, op: ComparisonOperator, value: Double)
  case hasFlag(String)
  case hasForm(String)
  case activeFormEquals(String)
  case inventoryAtLeast(itemId: String, count: Int)
  case blackboard(key: String, op: ComparisonOperator, value: JSONValue)

  public func evaluate(
    profile: PetProfile,
    blackboard: [String: JSONValue] = [:]
  ) -> Bool {
    switch self {
    case .alwaysTrue:
      return true
    case .all(let children):
      return children.allSatisfy { $0.evaluate(profile: profile, blackboard: blackboard) }
    case .any(let children):
      return children.contains { $0.evaluate(profile: profile, blackboard: blackboard) }
    case .not(let inner):
      return !inner.evaluate(profile: profile, blackboard: blackboard)
    case .metric(let key, let op, let target):
      let current = profile.metrics[key] ?? 0
      return Self.compareNumbers(current, op, target)
    case .hasFlag(let flag):
      return profile.flags.contains(flag)
    case .hasForm(let formId):
      return profile.unlockedFormIds.contains(formId)
    case .activeFormEquals(let formId):
      return profile.activeFormId == formId
    case .inventoryAtLeast(let itemId, let count):
      return (profile.inventory[itemId] ?? 0) >= count
    case .blackboard(let key, let op, let expected):
      guard let current = blackboard[key] else { return false }
      return Self.compareJSON(current, op, expected)
    }
  }

  private static func compareNumbers(_ lhs: Double, _ op: ComparisonOperator, _ rhs: Double) -> Bool {
    switch op {
    case .eq: return lhs == rhs
    case .neq: return lhs != rhs
    case .gt: return lhs > rhs
    case .gte: return lhs >= rhs
    case .lt: return lhs < rhs
    case .lte: return lhs <= rhs
    }
  }

  private static func compareJSON(_ lhs: JSONValue, _ op: ComparisonOperator, _ rhs: JSONValue) -> Bool {
    if let ln = lhs.doubleValue, let rn = rhs.doubleValue {
      return compareNumbers(ln, op, rn)
    }
    switch op {
    case .eq: return lhs == rhs
    case .neq: return lhs != rhs
    case .gt, .gte, .lt, .lte:
      if let ls = lhs.stringValue, let rs = rhs.stringValue {
        switch op {
        case .gt: return ls > rs
        case .gte: return ls >= rs
        case .lt: return ls < rs
        case .lte: return ls <= rs
        default: return false
        }
      }
      return false
    }
  }
}

/// One directed edge in a fully data-driven growth/evolution graph.
public struct ProgressionTransition: Sendable, Codable, Equatable {
  public let id: String
  public let fromFormId: String
  public let toFormId: String
  public let condition: PredicateExpression
  public let autoActivate: Bool
  public let transitionScenarioId: String?
  public let unlockEquipment: [String: String]?

  public init(
    id: String,
    fromFormId: String,
    toFormId: String,
    condition: PredicateExpression,
    autoActivate: Bool = true,
    transitionScenarioId: String? = nil,
    unlockEquipment: [String: String]? = nil
  ) {
    self.id = id
    self.fromFormId = fromFormId
    self.toFormId = toFormId
    self.condition = condition
    self.autoActivate = autoActivate
    self.transitionScenarioId = transitionScenarioId
    self.unlockEquipment = unlockEquipment
  }
}

/// Arbitrary-stage growth graph loaded from JSON (supports linear or branching forms).
public struct ProgressionGraph: Sendable, Codable, Equatable {
  public let schemaVersion: Int
  public let initialFormId: String
  public let transitions: [ProgressionTransition]

  public init(
    schemaVersion: Int = 1,
    initialFormId: String = "default",
    transitions: [ProgressionTransition] = []
  ) {
    self.schemaVersion = schemaVersion
    self.initialFormId = initialFormId
    self.transitions = transitions
  }

  public func eligibleTransitions(
    for profile: PetProfile,
    blackboard: [String: JSONValue] = [:]
  ) -> [ProgressionTransition] {
    transitions.filter { edge in
      edge.fromFormId == (profile.growthFormBeforePreview ?? profile.activeFormId) &&
      !profile.unlockedFormIds.contains(edge.toFormId) &&
      edge.condition.evaluate(profile: profile, blackboard: blackboard)
    }
  }
}
