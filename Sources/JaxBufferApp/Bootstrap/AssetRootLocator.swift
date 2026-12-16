import CryptoKit
import Foundation
import PetCore

/// One validated layout per process. The package anchor is compiler-provided and
/// independent of both the working directory and SwiftPM's scratch directory.
struct AssetRootLocator: Sendable {
  let root: URL
  let builtInPack: URL
  let plugins: URL
  let brand: URL
  let menuBar: URL
  let appIcon: URL
  let catalog: DeclarativeCatalog
  let verifyCatalog: CatalogLoader.IntegrityCheck

  static var defaultCatalog: DeclarativeCatalog {
    shared?.catalog ?? .safeDefault("Runtime asset root unavailable")
  }

  private struct Manifest: Decodable {
    struct Icons: Decodable {
      let brand, menuBar, appIcon: String
    }
    let schemaVersion: Int
    let builtinPacks, requiredPlugins, schemas, nativeAssets, audioClockedIntents: [String]
    let catalogs, testVectors: [String]
    let icons: Icons
    let sha256: [String: String]
  }

  private struct Pack: Decodable {
    let schemaVersion: Int
    let packId: String
  }

  struct InvalidAssets: LocalizedError {
    let reason: String
    var errorDescription: String? { reason }
  }

  static let current = Result {
    try locate(bundleURL: Bundle.main.bundleURL, resourceURL: Bundle.main.resourceURL,
               packageRoot: sourcePackageRoot, environment: ProcessInfo.processInfo.environment)
  }

  static var shared: Self? { try? current.get() }

  static var sourcePackageRoot: URL {
    #if JAX_BUFFER_DISTRIBUTION
    // Don't embed the build machine's path in the shipped Mach-O. A bare
    // distribution binary must run from its package root or use the override.
    URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
    #else
    URL(fileURLWithPath: #filePath, isDirectory: false)
      .deletingLastPathComponent() // Bootstrap
      .deletingLastPathComponent() // JaxBufferApp
      .deletingLastPathComponent() // Sources
      .deletingLastPathComponent()
    #endif
  }

  static func locate(bundleURL: URL, resourceURL: URL?, packageRoot: @autoclosure () -> URL,
                     environment: [String: String]) throws -> Self {
    if bundleURL.pathExtension.lowercased() == "app" {
      let expected = bundleURL.resolvingSymlinksInPath().appendingPathComponent("Contents/Resources", isDirectory: true)
      guard let resourceURL, resourceURL.resolvingSymlinksInPath().path == expected.path else {
        throw InvalidAssets(reason: "Missing or redirected application resources in \(bundleURL.path)")
      }
      return try load(expected.appendingPathComponent("assets", isDirectory: true))
    }

    if let override = environment["JAX_BUFFER_ASSETS_DIR"] {
      guard !override.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
        throw InvalidAssets(reason: "JAX_BUFFER_ASSETS_DIR is empty")
      }
      do {
        return try load(URL(fileURLWithPath: override, isDirectory: true), verifyMedia: true)
      } catch {
        throw InvalidAssets(reason: "Invalid JAX_BUFFER_ASSETS_DIR: \(error.localizedDescription)")
      }
    }

    let package = packageRoot().resolvingSymlinksInPath()
    let files = FileManager.default
    guard files.isReadableFile(atPath: package.appendingPathComponent("Package.swift").path),
          files.isReadableFile(atPath: package.appendingPathComponent("Packages/PetCore/Package.swift").path),
          files.fileExists(atPath: package.appendingPathComponent("Sources/JaxBufferApp").path) else {
      throw InvalidAssets(reason: "Missing Jax Buffer package at \(package.path)")
    }
    // Only the internal package ships the exporter. A public checkout may
    // itself be named apps/jax_buffer, even inside an unrelated workspace.
    let internalLayout = package.lastPathComponent == "jax_buffer"
      && package.deletingLastPathComponent().lastPathComponent == "apps"
      && files.fileExists(atPath: package.appendingPathComponent("scripts/export_public_repo.sh").path)
    let project = internalLayout ? package.deletingLastPathComponent().deletingLastPathComponent() : package
    return try load(project.appendingPathComponent("assets", isDirectory: true))
  }

  private static func load(_ directory: URL, verifyMedia: Bool = false) throws -> Self {
    let info = try directory.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
    guard info.isDirectory == true, info.isSymbolicLink != true else {
      throw InvalidAssets(reason: "Expected an asset directory without redirection: \(directory.path)")
    }
    let root = directory.resolvingSymlinksInPath()

    func file(_ path: String) throws -> URL {
      guard let url = PackPathSecurity.resolveSafeURL(relativePath: path, inside: root),
            url.path == root.appendingPathComponent(path).path else {
        throw InvalidAssets(reason: "Invalid path or redirected asset: \(path)")
      }
      let values = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
      guard values.isRegularFile == true, (values.fileSize ?? 0) > 0 else {
        throw InvalidAssets(reason: "Missing or empty asset: \(path)")
      }
      return url
    }

    let decoder = JSONDecoder()
    let manifest = try decoder.decode(Manifest.self, from: Data(contentsOf: file("runtime_assets_manifest.json")))
    let schema = "schemas/runtime_assets_manifest.schema.json"
    let prefix = "packs/builtin/default_naiwa/"
    let catalogFiles = Set(CatalogLoader.filenames.map { prefix + $0 })
    let catalogSchemas = CatalogLoader.filenames.map { "schemas/" + $0.dropLast(5) + ".schema.json" }
    let icons = manifest.icons
    let lists = [manifest.builtinPacks, manifest.requiredPlugins, manifest.nativeAssets,
                 manifest.schemas, manifest.audioClockedIntents, manifest.catalogs, manifest.testVectors]
    guard manifest.schemaVersion == 1, manifest.schemas.contains(schema),
          Set(manifest.catalogs) == catalogFiles, Set(catalogSchemas).isSubset(of: manifest.schemas),
          manifest.testVectors.contains("schemas/test_vectors/catalog_contract_vectors.json"),
          manifest.builtinPacks.contains("default_naiwa"),
          Set(["buffer_charge", "mini_game", "wellness_reminder"]).isSubset(of: manifest.requiredPlugins),
          lists.allSatisfy({ !$0.isEmpty && Set($0).count == $0.count }),
          manifest.audioClockedIntents.count >= 7, manifest.audioClockedIntents.contains("dance.mvp"),
          icons.brand.hasPrefix("icons/shared/"), icons.menuBar.hasPrefix("icons/"),
          icons.appIcon.hasPrefix("icons/macos/") else {
      throw InvalidAssets(reason: "Invalid runtime asset manifest at \(root.path)")
    }

    let packs = manifest.builtinPacks.map { ("packs/builtin/\($0)", "builtin.\($0)") }
      + manifest.requiredPlugins.map { ("packs/plugins/\($0)", "plugin.\($0)") }
    let required = manifest.schemas + manifest.nativeAssets + manifest.catalogs + manifest.testVectors
      + [icons.brand, icons.menuBar, icons.appIcon]
    guard required.allSatisfy({ manifest.sha256[$0] != nil }) else {
      throw InvalidAssets(reason: "Incomplete inventory at \(root.path)")
    }
    // Staging verifies all media. At startup check the inventory and metadata
    // without hashing 200+ MiB on the UI thread. Explicit overrides get a full check.
    // Only these three documents are recoverable. Verify their actual bytes at decode time
    // (including reloads). Never relax checks on pack recipes, schemas, media or arbitrary paths.
    let verify: CatalogLoader.IntegrityCheck = { name, bytes in
      SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined() == manifest.sha256[prefix + name]
    }
    for (path, digest) in manifest.sha256 {
      guard digest.utf8.count == 64, digest.allSatisfy(\.isHexDigit) else {
        throw InvalidAssets(reason: "Invalid checksum for \(path)")
      }
      if catalogFiles.contains(path) { continue }
      let url = try file(path)
      if verifyMedia || path.hasSuffix(".json") || path.hasPrefix("icons/") {
        let actual = SHA256.hash(data: try Data(contentsOf: url, options: .mappedIfSafe))
        guard actual.map({ String(format: "%02x", $0) }).joined() == digest else {
          throw InvalidAssets(reason: "Checksum mismatch for \(path)")
        }
      }
    }
    for (path, id) in packs {
      let metadata = path + "/pack.json"
      let pack = try decoder.decode(Pack.self, from: Data(contentsOf: file(metadata)))
      guard manifest.sha256[metadata] != nil, manifest.sha256[path + "/forms/adult_naiwa.json"] != nil,
            pack.schemaVersion == 1, pack.packId == id else {
        throw InvalidAssets(reason: "Invalid pack: \(id)")
      }
    }
    let builtin = root.appendingPathComponent("packs/builtin/default_naiwa", isDirectory: true)
    return Self(root: root, builtInPack: builtin,
                plugins: root.appendingPathComponent("packs/plugins", isDirectory: true),
                brand: try file(icons.brand), menuBar: try file(icons.menuBar), appIcon: try file(icons.appIcon),
                catalog: CatalogLoader.loadBuiltin(at: builtin, verify: verify), verifyCatalog: verify)
  }
}
