import Foundation

/// Enforces sandboxed path resolution inside character/audio packs so malicious
/// or malformed third-party manifests can never read files outside their pack root.
public enum PackPathSecurity {
  public static func isSafeRelativePath(_ relativePath: String) -> Bool {
    if relativePath.hasPrefix("plugin://") {
      return parsePluginAssetURI(relativePath) != nil
    }
    return isSafeFilePath(relativePath)
  }

  public static func isSafePluginModuleId(_ moduleId: String) -> Bool {
    !moduleId.isEmpty && moduleId != "." && !moduleId.contains("..") &&
      moduleId.utf8.allSatisfy { byte in
        (65...90).contains(byte) || (97...122).contains(byte) ||
          (48...57).contains(byte) || byte == 46 || byte == 95 || byte == 45
      }
  }

  public static func parsePluginAssetURI(_ path: String) -> (moduleId: String, relativePath: String)? {
    guard path.hasPrefix("plugin://") else { return nil }
    let components = path.dropFirst("plugin://".count).split(
      separator: "/", maxSplits: 1, omittingEmptySubsequences: false
    )
    guard components.count == 2 else { return nil }
    let moduleId = String(components[0])
    let relativePath = String(components[1])
    guard isSafePluginModuleId(moduleId), isSafeFilePath(relativePath),
          !relativePath.contains(where: { "%?#".contains($0) }) else { return nil }
    return (moduleId, relativePath)
  }

  private static func isSafeFilePath(_ path: String) -> Bool {
    guard !path.isEmpty, path == path.trimmingCharacters(in: .whitespacesAndNewlines),
          !path.hasPrefix("~"), !path.contains("\\"), !path.contains(":"),
          path.utf8.allSatisfy({ $0 >= 32 && $0 != 127 }) else { return false }
    return path.split(separator: "/", omittingEmptySubsequences: false)
      .allSatisfy { !$0.isEmpty && $0 != "." && $0 != ".." }
  }

  /// Resolves `relativePath` strictly inside `baseDirectory`, returning `nil` if
  /// the standardized or symlink-resolved target escapes the root directory.
  public static func resolveSafeURL(relativePath: String, inside baseDirectory: URL) -> URL? {
    guard isSafeFilePath(relativePath) else { return nil }
    let root = baseDirectory.standardizedFileURL.resolvingSymlinksInPath()
    let candidate = root.appendingPathComponent(relativePath).standardizedFileURL.resolvingSymlinksInPath()
    let rootPrefix = root.path.hasSuffix("/") ? root.path : root.path + "/"
    guard candidate.path.hasPrefix(rootPrefix) else { return nil }
    return candidate
  }
}
