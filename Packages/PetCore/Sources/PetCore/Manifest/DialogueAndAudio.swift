import Foundation

/// Pluggable dialogue resolver (default: JSON template pool with `{var}` interpolation;
/// future: swappable with dynamic LLM/contextual generator with safe template fallback).
@MainActor
public protocol DialogueProvider: AnyObject {
  func resolveText(
    forKey key: String,
    variables: [String: JSONValue],
    catalog: [String: [DialogueEntry]]
  ) -> String?
}

@MainActor
public final class ManifestDialogueProvider: DialogueProvider {
  private let randomUnit: @Sendable () -> Double

  public init(randomUnit: @escaping @Sendable () -> Double = { Double.random(in: 0..<1) }) {
    self.randomUnit = randomUnit
  }

  public func resolveText(
    forKey key: String,
    variables: [String: JSONValue],
    catalog: [String: [DialogueEntry]]
  ) -> String? {
    guard let entries = catalog[key], !entries.isEmpty else { return nil }
    let totalWeight = entries.reduce(0.0) { $0 + $1.weight }
    let pick = max(0.0, min(0.999999, randomUnit())) * max(0.01, totalWeight)
    var acc = 0.0
    var selected = entries[0].text
    for entry in entries {
      acc += entry.weight
      if pick <= acc {
        selected = entry.text
        break
      }
    }
    return interpolate(selected, variables: variables)
  }

  public func interpolate(_ template: String, variables: [String: JSONValue]) -> String {
    guard !variables.isEmpty else { return template }
    var result = template
    for (key, value) in variables {
      result = result.replacingOccurrences(of: "{\(key)}", with: value.interpolatedString)
    }
    return result
  }
}

/// Resolves logical audio keys across layered pack roots (`UserOverride > External > BuiltIn`)
/// while strictly enforcing `PackPathSecurity` against directory traversal.
@MainActor
public protocol AudioAssetResolver: AnyObject {
  func resolveAudioURL(
    forKey key: String,
    audioFiles: [String: String],
    searchDirectories: [URL]
  ) -> URL?
}

@MainActor
public final class LayeredAudioAssetResolver: AudioAssetResolver {
  public init() {}

  public static func resolveMappedAudioURL(_ path: String, inside root: URL) -> URL? {
    existingAudioURL(candidates: [path, "sounds/\(path)"], inside: root)
  }

  private static func existingAudioURL(candidates: [String], inside root: URL) -> URL? {
    for relativePath in candidates {
      if let url = PackPathSecurity.resolveSafeURL(relativePath: relativePath, inside: root),
         (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true {
        return url
      }
    }
    return nil
  }

  public func resolveAudioURL(
    forKey key: String,
    audioFiles: [String: String],
    searchDirectories: [URL]
  ) -> URL? {
    let relativeCandidates: [String]
    if let mapped = audioFiles[key] {
      relativeCandidates = [mapped, "sounds/\(mapped)"]
    } else {
      relativeCandidates = ["\(key).wav", "sounds/\(key).wav", "\(key).m4a", "sounds/\(key).m4a"]
    }

    for dir in searchDirectories {
      if let url = Self.existingAudioURL(candidates: relativeCandidates, inside: dir) {
        return url
      }
    }
    return nil
  }
}
