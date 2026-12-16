import Foundation

struct CatalogError: Error, CustomStringConvertible {
  let description: String
  init(_ description: String) { self.description = description }
}

/// The host supplies provenance out of band. No JSON field can select a layer or a plugin owner.
public struct CatalogLayer: Sendable {
  struct IntentDocument: Codable, Sendable {
    let schemaVersion: Int
    let intents: [CatalogIntent]
    let reservedPose: ReservedPose?
    let pluginTitles: [String: String]?
    let pokeCounterIntents, independentAI, directChatExtras: [String]?
  }

  struct ChoreographyDocument: Codable, Sendable {
    let schemaVersion: Int
    let choreographies: [PoseChoreography]
    let routines: [PoseRoutine]?
  }

  let layer: PackLayer
  let owner: String
  let intents: IntentDocument?
  let poses: ChoreographyDocument?
  let theater: ThinkingTheater?

  public init(layer: PackLayer, owner: String, intents: Data? = nil, choreographies: Data? = nil,
              thinking: Data? = nil) throws {
    self.layer = layer
    self.owner = owner
    func decode<T: Codable>(_ name: String, _ data: Data?) throws -> T? {
      guard let data else {
        if layer == .builtIn { throw CatalogError("Missing \(name)") }
        return nil
      }
      do {
        guard data.count <= 1_048_576 else { throw CatalogError("File too large") }
        let value = try JSONDecoder().decode(T.self, from: data)
        // Synthesized Decodable silently ignores unknown fields. A lossless round trip also
        // rejects nested unknown keys and explicit nulls for optional, non-null fields.
        let original = try JSONSerialization.jsonObject(with: data) as? NSDictionary
        let decoded = try JSONSerialization.jsonObject(with: JSONEncoder().encode(value)) as? NSDictionary
        guard let original, original == decoded else { throw CatalogError("Unexpected or invalid field") }
        return value
      } catch {
        throw CatalogError("\(name): \(error)")
      }
    }
    self.intents = try decode("intent_catalog.json", intents)
    self.poses = try decode("choreographies.json", choreographies)
    self.theater = try decode("thinking_theater.json", thinking)
    try CatalogValidator.validateLayer(self)
  }
}

public enum CatalogLoader {
  public static let filenames = ["intent_catalog.json", "choreographies.json", "thinking_theater.json"]
  public typealias IntegrityCheck = @Sendable (_ filename: String, _ bytes: Data) -> Bool

  public static func readLayer(at directory: URL, layer: PackLayer, owner: String,
                               verify: IntegrityCheck? = nil) throws -> CatalogLayer? {
    func read(_ name: String) throws -> Data? {
      let path = directory.appendingPathComponent(name)
      guard FileManager.default.fileExists(atPath: path.path) else { return nil }
      guard let url = PackPathSecurity.resolveSafeURL(relativePath: name, inside: directory),
            url.path == directory.resolvingSymlinksInPath().appendingPathComponent(name).path,
            let info = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
            info.isRegularFile == true, let size = info.fileSize, size <= 1_048_576,
            let bytes = try? Data(contentsOf: url), verify?(name, bytes) != false else {
        throw CatalogError("Unreadable, redirected, oversized or unverified \(name)")
      }
      return bytes
    }
    let intents = try read("intent_catalog.json")
    let poses = try read("choreographies.json")
    let thinking = try read("thinking_theater.json")
    guard layer == .builtIn || intents != nil || poses != nil || thinking != nil else { return nil }
    return try CatalogLayer(layer: layer, owner: owner, intents: intents, choreographies: poses, thinking: thinking)
  }

  /// Standalone loading for immutable, nonisolated host APIs. The live registry uses the same
  /// loader/merger with the current form, active plugin owners and verified pack layers.
  public static func loadBuiltin(at directory: URL, verify: IntegrityCheck? = nil) -> DeclarativeCatalog {
    do {
      guard let layer = try readLayer(at: directory, layer: .builtIn, owner: "builtin.default_naiwa", verify: verify),
            let formURL = PackPathSecurity.resolveSafeURL(relativePath: "forms/adult_naiwa.json", inside: directory),
            let packURL = PackPathSecurity.resolveSafeURL(relativePath: "pack.json", inside: directory) else {
        throw CatalogError("Missing default pack")
      }
      let form = try JSONDecoder().decode(FormManifest.self, from: Data(contentsOf: formURL))
      try CatalogValidator.validateBuiltin(layer, form: form)
      let pack = try JSONDecoder().decode(CharacterPackManifest.self, from: Data(contentsOf: packURL))
      return CatalogMerger.merge(builtin: layer, recipes: form.intents, audioKeys: Set(pack.audioFiles.keys))
    } catch {
      return .safeDefault(String(describing: error))
    }
  }
}
