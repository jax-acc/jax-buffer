import Darwin
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Sandboxed local multimodal attachment manager for `BufferDomain`.
/// Copies external files and pasted images into `Application Support/top.jaxcn.buffer/attachments/`
/// with deterministic UUID-prefixed names, generates lightweight thumbnails in `thumbnails/`,
/// and relies on `SandboxedAttachmentFileCleaner` for leak-free reclamation when items are purged.
public final class AttachmentVault: Sendable {
  private static let bufferIO = DispatchQueue(label: "top.jaxcn.buffer.BufferIO", qos: .utility)
  public let attachmentsDirectory: URL
  public let thumbnailsDirectory: URL

  public init(baseDirectory: URL) {
    self.attachmentsDirectory = baseDirectory.appendingPathComponent("attachments", isDirectory: true)
    self.thumbnailsDirectory = baseDirectory.appendingPathComponent("thumbnails", isDirectory: true)
  }

  public static func defaultVault() -> AttachmentVault {
    let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
    let base = appSupport.appendingPathComponent("top.jaxcn.buffer", isDirectory: true)
    return AttachmentVault(baseDirectory: base)
  }

  /// Owns only the fresh files from one import. Saving and transferring
  /// ownership are synchronous on the store's actor, before any suspension.
  @MainActor
  public final class StagedImport {
    public nonisolated let attachments: [BufferAttachment]
    private let cleaner: SandboxedAttachmentFileCleaner
    private var pending = true

    fileprivate nonisolated init(attachments: [BufferAttachment], cleaner: SandboxedAttachmentFileCleaner) {
      self.attachments = attachments
      self.cleaner = cleaner
    }

    /// Return true from save only after createItem or addAttachmentsCommit succeeds.
    @discardableResult
    public func commit(_ save: @MainActor ([BufferAttachment]) -> Bool) async -> Bool {
      guard pending else { return false }
      pending = false
      if !Task.isCancelled && save(attachments) { return true }
      _ = await cleanUp()
      return false
    }

    /// Explicit cancellation, e.g. when the owning plugin was deactivated.
    @discardableResult
    public func discard() async -> Int {
      guard pending else { return 0 }
      pending = false
      return await cleanUp()
    }

    private func cleanUp() async -> Int {
      await withCheckedContinuation { continuation in
        AttachmentVault.bufferIO.async { [attachments, cleaner] in
          continuation.resume(returning: cleaner.deleteManagedFiles(at: attachments.flatMap(\.managedPaths)))
        }
      }
    }

    deinit {
      guard pending else { return }
      AttachmentVault.bufferIO.async { [attachments, cleaner] in
        cleaner.deleteManagedFiles(at: attachments.flatMap(\.managedPaths))
      }
    }
  }

  /// Copy in submission order on one serial worker. The host holds any
  /// security-scoped access until this call returns. No AppKit values cross actors.
  public func stageImport(fileURLs: [URL] = [], images: [Data] = []) async throws -> StagedImport {
    try Task.checkCancellation()
    let batch: StagedImport = try await withCheckedThrowingContinuation { continuation in
      Self.bufferIO.async { [self] in
        let cleaner = SandboxedAttachmentFileCleaner(allowedRoots: [attachmentsDirectory, thumbnailsDirectory])
        var copied: [BufferAttachment] = []
        do {
          for url in fileURLs { copied.append(try ingestFile(at: url)) }
          for data in images { copied.append(try ingestImageData(data)) }
          continuation.resume(returning: StagedImport(attachments: copied, cleaner: cleaner))
        } catch {
          cleaner.deleteManagedFiles(at: copied.flatMap(\.managedPaths))
          continuation.resume(throwing: error)
        }
      }
    }
    if Task.isCancelled {
      await batch.discard()
      throw CancellationError()
    }
    return batch
  }

  /// Copies a local file into the managed vault, classifies its `AttachmentKind`,
  /// and generates a compact thumbnail when the file is an image.
  public func ingestFile(at sourceURL: URL) throws -> BufferAttachment {
    guard sourceURL.isFileURL else { throw CocoaError(.fileReadUnsupportedScheme) }
    // Open once and copy from that descriptor. A renamed source cannot turn
    // into a directory traversal or redirect a validated path through a link.
    var path = sourceURL.path
    if path.hasPrefix("/tmp/") || path.hasPrefix("/var/") { path = "/private" + path }
    let input = open(path, O_RDONLY | O_CLOEXEC | O_NONBLOCK | O_NOFOLLOW_ANY)
    guard input >= 0 else {
      if errno == ENOENT { throw CocoaError(.fileReadNoSuchFile) }
      throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }
    defer { close(input) }
    var info = stat()
    guard fstat(input, &info) == 0, info.st_mode & S_IFMT == S_IFREG else {
      throw CocoaError(.fileReadUnsupportedScheme)
    }

    try ensureDirectoriesExist()
    let originalName = sanitizeDisplayName(sourceURL.lastPathComponent)
    let ext = sourceURL.pathExtension.lowercased()
    let id = UUID().uuidString
    let managedFilename = ext.isEmpty ? id : "\(id).\(ext)"
    let destURL = attachmentsDirectory.appendingPathComponent(managedFilename)
    let kind = Self.classifyKind(for: sourceURL)
    let output = open(destURL.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
    guard output >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    defer { close(output) }
    var thumbPath: String?
    do {
      guard fcopyfile(input, output, nil, copyfile_flags_t(COPYFILE_DATA | COPYFILE_XATTR)) == 0 else {
        throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
      }
      if kind == .image {
        let image = try validatedImage(CGImageSourceCreateWithURL(destURL as CFURL, nil))
        thumbPath = saveThumbnail(image.thumbnail, attachmentId: id)?.path
      }
    } catch {
      try? FileManager.default.removeItem(at: destURL)
      throw error
    }

    return BufferAttachment(
      id: id,
      name: originalName,
      path: destURL.path,
      kind: kind,
      sizeBytes: info.st_size,
      durationMs: nil,
      thumbnailPath: thumbPath
    )
  }

  /// Saves raw pasted image bytes (PNG/JPEG/TIFF) into the managed vault with a thumbnail.
  public func ingestImageData(_ data: Data, suggestedName: String = "screenshot.png") throws -> BufferAttachment {
    let image = try validatedImage(CGImageSourceCreateWithData(data as CFData, nil))
    try ensureDirectoriesExist()
    let id = UUID().uuidString
    let stem = (sanitizeDisplayName(suggestedName) as NSString).deletingPathExtension
    let safeName = "\(stem).\(image.ext)"
    let destURL = attachmentsDirectory.appendingPathComponent("\(id).\(image.ext)")
    try data.write(to: destURL, options: .atomic)
    let thumbPath = saveThumbnail(image.thumbnail, attachmentId: id)?.path

    return BufferAttachment(
      id: id,
      name: safeName,
      path: destURL.path,
      kind: .image,
      sizeBytes: Int64(data.count),
      durationMs: nil,
      thumbnailPath: thumbPath
    )
  }

  /// Batch-imports multiple file URLs, skipping unreadable entries without failing the whole batch.
  public func ingestFiles(at urls: [URL]) -> [BufferAttachment] {
    var results: [BufferAttachment] = []
    for url in urls {
      if let att = try? ingestFile(at: url) {
        results.append(att)
      }
    }
    return results
  }

  public static func isRegularFile(at url: URL) -> Bool {
    guard url.isFileURL,
          let attributes = try? FileManager.default.attributesOfItem(atPath: url.path) else { return false }
    return attributes[.type] as? FileAttributeType == .typeRegular
  }

  public static func classifyKind(for url: URL) -> AttachmentKind {
    classifyKind(filenameExtension: url.pathExtension.lowercased())
  }

  private static func classifyKind(filenameExtension ext: String) -> AttachmentKind {
    if let utType = UTType(filenameExtension: ext) {
      if utType.conforms(to: .image) { return .image }
      if utType.conforms(to: .movie) || utType.conforms(to: .video) { return .video }
      if utType.conforms(to: .audio) { return .audio }
    }
    switch ext {
    case "png", "jpg", "jpeg", "webp", "gif", "heic", "heif", "tiff", "tif", "bmp", "svg":
      return .image
    case "mp4", "mov", "m4v", "mkv", "webm", "avi":
      return .video
    case "mp3", "wav", "m4a", "aac", "flac", "ogg":
      return .audio
    default:
      return .file
    }
  }

  private func ensureDirectoriesExist() throws {
    let fm = FileManager.default
    try fm.createDirectory(at: attachmentsDirectory, withIntermediateDirectories: true)
    try fm.createDirectory(at: thumbnailsDirectory, withIntermediateDirectories: true)
    for root in [attachmentsDirectory, thumbnailsDirectory] {
      guard try fm.attributesOfItem(atPath: root.path)[.type] as? FileAttributeType == .typeDirectory else {
        throw CocoaError(.fileWriteNoPermission)
      }
    }
  }

  private func sanitizeDisplayName(_ raw: String) -> String {
    let cleaned = raw
      .replacingOccurrences(of: "/", with: "_")
      .replacingOccurrences(of: ":", with: "_")
      .trimmingCharacters(in: .whitespacesAndNewlines)
    return cleaned.isEmpty ? "attachment" : cleaned
  }

  private func validatedImage(_ source: CGImageSource?) throws -> (ext: String, thumbnail: CGImage) {
    let opts: [CFString: Any] = [
      kCGImageSourceCreateThumbnailFromImageAlways: true,
      kCGImageSourceThumbnailMaxPixelSize: 160,
      kCGImageSourceCreateThumbnailWithTransform: true,
    ]
    guard let source, CGImageSourceGetCount(source) > 0,
          let identifier = CGImageSourceGetType(source), let type = UTType(identifier as String),
          let ext = type.preferredFilenameExtension,
          type.conforms(to: .image) || Self.classifyKind(filenameExtension: ext) == .image,
          CGImageSourceGetStatus(source) == .statusComplete,
          let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, opts as CFDictionary),
          CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete else {
      throw CocoaError(.fileReadCorruptFile)
    }
    return (ext, thumbnail)
  }

  private func saveThumbnail(_ cgThumb: CGImage, attachmentId: String) -> URL? {
    let thumbURL = thumbnailsDirectory.appendingPathComponent("\(attachmentId)_thumb.png")
    guard let dest = CGImageDestinationCreateWithURL(
      thumbURL as CFURL,
      UTType.png.identifier as CFString,
      1,
      nil
    ) else {
      return nil
    }
    CGImageDestinationAddImage(dest, cgThumb, nil)
    guard CGImageDestinationFinalize(dest) else {
      try? FileManager.default.removeItem(at: thumbURL)
      return nil
    }
    return thumbURL
  }
}
