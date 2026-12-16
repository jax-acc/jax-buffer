import Foundation
import PetCore
import os

public protocol BufferPersistence: Sendable {
  func load() throws -> BufferSnapshot?
  /// Replace the entire committed snapshot atomically. On error the previous
  /// snapshot must remain readable. BufferStore publishes only after success.
  func save(_ snapshot: BufferSnapshot) throws
}

extension BufferAttachment {
  var managedPaths: [String] {
    if let thumbnailPath { return [path, thumbnailPath] }
    return [path]
  }
}

/// Safe physical attachment file cleaner invoked when belly items are permanently removed.
public protocol AttachmentFileCleaner: Sendable {
  @discardableResult
  func deleteManagedFiles(at paths: [String]) -> Int
}

public final class SandboxedAttachmentFileCleaner: AttachmentFileCleaner, Sendable {
  public let allowedRoots: [URL]

  public init(allowedRoots: [URL]) {
    // Vault directories are created lazily. Resolve the existing ancestor once
    // so aliases such as /private/tmp and /tmp match even before first import.
    self.allowedRoots = allowedRoots.filter(\.isFileURL).map { root in
      var ancestor = root.standardizedFileURL
      var suffix: [String] = []
      while ancestor.pathComponents.count > 1, !FileManager.default.fileExists(atPath: ancestor.path) {
        suffix.append(ancestor.lastPathComponent)
        ancestor.deleteLastPathComponent()
      }
      return suffix.reversed().reduce(ancestor.resolvingSymlinksInPath()) {
        $0.appendingPathComponent($1, isDirectory: true)
      }
    }
  }

  public static func defaultCleaner() -> SandboxedAttachmentFileCleaner {
    let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
    let base = appSupport.appendingPathComponent("top.jaxcn.buffer", isDirectory: true)
    return SandboxedAttachmentFileCleaner(allowedRoots: [
      base.appendingPathComponent("attachments", isDirectory: true),
      base.appendingPathComponent("thumbnails", isDirectory: true),
    ])
  }

  @discardableResult
  public func deleteManagedFiles(at paths: [String]) -> Int {
    let fm = FileManager.default
    var deleted = 0
    for raw in paths where !raw.isEmpty {
      let file = URL(fileURLWithPath: raw).standardizedFileURL
      let parent = file.deletingLastPathComponent().resolvingSymlinksInPath()
      let target = file.resolvingSymlinksInPath()
      let isInsideAllowedRoot = allowedRoots.contains { root in
        let prefix = root.path.hasSuffix("/") ? root.path : root.path + "/"
        return (parent.path == root.path || parent.path.hasPrefix(prefix)) && target.path.hasPrefix(prefix)
      }
      guard isInsideAllowedRoot, fm.fileExists(atPath: target.path) else { continue }
      if (try? fm.removeItem(at: file)) != nil {
        deleted += 1
      }
    }
    return deleted
  }
}

public final class InMemoryBufferPersistence: BufferPersistence {
  private let snapshot: OSAllocatedUnfairLock<BufferSnapshot?>

  public init(initial: BufferSnapshot? = nil) {
    snapshot = OSAllocatedUnfairLock(initialState: initial)
  }

  public func load() throws -> BufferSnapshot? {
    snapshot.withLock { $0 }
  }

  public func save(_ snapshot: BufferSnapshot) throws {
    self.snapshot.withLock { $0 = snapshot }
  }
}

/// Atomic local JSON storage with automatic `.corrupt.<ts>.bak` recovery and
/// lossless V1 (`buffer_state.json`) -> V2 (`buffer_v2.json`) migration.
public final class FileBufferPersistence: BufferPersistence, Sendable {
  public let fileURL: URL
  public let legacyV1FileURL: URL?

  public init(fileURL: URL, legacyV1FileURL: URL? = nil) {
    self.fileURL = fileURL
    self.legacyV1FileURL = legacyV1FileURL ?? fileURL
      .deletingLastPathComponent()
      .appendingPathComponent("buffer_state.json")
  }

  public static func defaultURL() -> URL {
    let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
    return appSupport
      .appendingPathComponent("top.jaxcn.buffer", isDirectory: true)
      .appendingPathComponent("buffer_v2.json")
  }

  public func load() throws -> BufferSnapshot? {
    let fm = FileManager.default
    if fm.fileExists(atPath: fileURL.path) {
      do {
        let data = try Data(contentsOf: fileURL)
        return try JSONDecoder().decode(BufferSnapshot.self, from: data)
      } catch {
        let backup = fileURL.deletingLastPathComponent()
          .appendingPathComponent("buffer_v2.corrupt.\(CoreClock.nowMs()).bak")
        try? fm.moveItem(at: fileURL, to: backup)
        throw error
      }
    }

    // Attempt lossless one-time migration from legacy Flutter V1 `buffer_state.json`
    if let legacyURL = legacyV1FileURL, fm.fileExists(atPath: legacyURL.path) {
      if let migrated = try? migrateLegacyV1(from: legacyURL) {
        try? save(migrated)
        return migrated
      }
    }
    return nil
  }

  public func save(_ snapshot: BufferSnapshot) throws {
    try FileManager.default.createDirectory(
      at: fileURL.deletingLastPathComponent(),
      withIntermediateDirectories: true
    )
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    let data = try encoder.encode(snapshot)
    try data.write(to: fileURL, options: .atomic)
  }

  // MARK: Legacy V1 Snapshot Migration

  private struct LegacyV1Snapshot: Decodable {
    let items: [LegacyV1Item]?
  }

  private struct LegacyV1Item: Decodable {
    let id: String
    let text: String?
    let attachments: [LegacyV1Attachment]?
    let lifecycle: String?
    let sentCount: Int?
    let bucketId: String?
    let createdAtMs: Int64?
    let updatedAtMs: Int64?
  }

  private struct LegacyV1Attachment: Decodable {
    let id: String
    let name: String
    let path: String
    let kind: String?
    let sizeBytes: Int64?
    let durationMs: Int?
    let thumbnailPath: String?
  }

  private func migrateLegacyV1(from url: URL) throws -> BufferSnapshot {
    let data = try Data(contentsOf: url)
    let legacy = try JSONDecoder().decode(LegacyV1Snapshot.self, from: data)
    let now = CoreClock.nowMs()
    let rawItems = legacy.items ?? []

    let mapped: [BufferItem] = rawItems.enumerated().map { idx, old in
      let attachments = (old.attachments ?? []).map { att in
        BufferAttachment(
          id: att.id,
          name: att.name,
          path: att.path,
          kind: AttachmentKind(rawValue: att.kind ?? "file") ?? .file,
          sizeBytes: att.sizeBytes ?? 0,
          durationMs: att.durationMs,
          thumbnailPath: att.thumbnailPath
        )
      }
      let normalizedBucket: String? = (old.bucketId == nil || old.bucketId?.isEmpty == true)
        ? nil
        : BufferItem.bellyBucketId
      return BufferItem(
        id: old.id,
        text: old.text ?? "",
        attachments: attachments,
        lifecycle: ItemLifecycle(rawValue: old.lifecycle ?? "staged") ?? .staged,
        sentCount: old.sentCount ?? 0,
        bucketId: normalizedBucket,
        sortOrder: idx,
        createdAtMs: old.createdAtMs ?? now,
        updatedAtMs: old.updatedAtMs ?? now
      )
    }

    return BufferSnapshot(items: mapped, preferences: BufferPreferences())
  }
}
