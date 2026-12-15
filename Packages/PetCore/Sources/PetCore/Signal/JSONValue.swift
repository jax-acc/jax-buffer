import Foundation

/// Strongly typed, `Sendable` dynamic JSON container used across signals,
/// blackboard telemetry, scenario payloads, manifests, and social envelopes.
public enum JSONValue: Sendable, Hashable, Codable {
  case null
  case bool(Bool)
  case number(Double)
  case string(String)
  case array([JSONValue])
  case object([String: JSONValue])

  public init(from decoder: Decoder) throws {
    let container = try decoder.singleValueContainer()
    if container.decodeNil() {
      self = .null
    } else if let b = try? container.decode(Bool.self) {
      self = .bool(b)
    } else if let n = try? container.decode(Double.self) {
      self = .number(n)
    } else if let s = try? container.decode(String.self) {
      self = .string(s)
    } else if let a = try? container.decode([JSONValue].self) {
      self = .array(a)
    } else if let o = try? container.decode([String: JSONValue].self) {
      self = .object(o)
    } else {
      throw DecodingError.dataCorruptedError(
        in: container,
        debugDescription: "Unsupported JSON value"
      )
    }
  }

  public func encode(to encoder: Encoder) throws {
    var container = encoder.singleValueContainer()
    switch self {
    case .null:
      try container.encodeNil()
    case .bool(let b):
      try container.encode(b)
    case .number(let n):
      try container.encode(n)
    case .string(let s):
      try container.encode(s)
    case .array(let a):
      try container.encode(a)
    case .object(let o):
      try container.encode(o)
    }
  }

  public var boolValue: Bool? {
    if case .bool(let v) = self { return v }
    return nil
  }

  public var doubleValue: Double? {
    if case .number(let v) = self { return v }
    return nil
  }

  public var intValue: Int? {
    if case .number(let v) = self { return Int(v) }
    return nil
  }

  public var stringValue: String? {
    if case .string(let v) = self { return v }
    return nil
  }

  public var arrayValue: [JSONValue]? {
    if case .array(let v) = self { return v }
    return nil
  }

  public var objectValue: [String: JSONValue]? {
    if case .object(let v) = self { return v }
    return nil
  }

  /// Renders a concise display string for template variable interpolation.
  public var interpolatedString: String {
    switch self {
    case .null: return ""
    case .bool(let b): return b ? "true" : "false"
    case .number(let n):
      if n.rounded() == n, abs(n) < Double(Int.max) {
        return String(Int(n))
      }
      return String(n)
    case .string(let s): return s
    case .array(let a): return a.map(\.interpolatedString).joined(separator: ", ")
    case .object: return "{...}"
    }
  }

  /// Computes maximum nesting depth to enforce payload safety bounds.
  public var nestingDepth: Int {
    switch self {
    case .null, .bool, .number, .string:
      return 1
    case .array(let items):
      return 1 + (items.map(\.nestingDepth).max() ?? 0)
    case .object(let map):
      return 1 + (map.values.map(\.nestingDepth).max() ?? 0)
    }
  }
}

extension JSONValue: ExpressibleByNilLiteral {
  public init(nilLiteral: ()) { self = .null }
}

extension JSONValue: ExpressibleByBooleanLiteral {
  public init(booleanLiteral value: Bool) { self = .bool(value) }
}

extension JSONValue: ExpressibleByIntegerLiteral {
  public init(integerLiteral value: Int) { self = .number(Double(value)) }
}

extension JSONValue: ExpressibleByFloatLiteral {
  public init(floatLiteral value: Double) { self = .number(value) }
}

extension JSONValue: ExpressibleByStringLiteral {
  public init(stringLiteral value: String) { self = .string(value) }
}

extension JSONValue: ExpressibleByArrayLiteral {
  public init(arrayLiteral elements: JSONValue...) { self = .array(elements) }
}

extension JSONValue: ExpressibleByDictionaryLiteral {
  public init(dictionaryLiteral elements: (String, JSONValue)...) {
    self = .object(Dictionary(uniqueKeysWithValues: elements))
  }
}
