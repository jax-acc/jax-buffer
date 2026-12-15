import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Sandboxed local multimodal attachment manager for `BufferDomain`.
/// Copies external files and pasted images into `Application Support/top.jaxcn.buffer/attachments/`
/// with deterministic UUID-prefixed names, generates lightweight thumbnails in `thumbnails/`,
/// and relies on `SandboxedAttachmentFileCleaner` for leak-free reclamation when items are purged.
public final class AttachmentVault: Sendable {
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

  /// Copies a local file into the managed vault, classifies its `AttachmentKind`,
  /// and generates a compact thumbnail when the file is an image.
  public func ingestFile(at sourceURL: URL) throws -> BufferAttachment {
    let fm = FileManager.default
    try ensureDirectoriesExist()

    let cleanSource = sourceURL.standardizedFileURL
    let originalName = sanitizeDisplayName(cleanSource.lastPathComponent)
    let ext = cleanSource.pathExtension.lowercased()
    let id = UUID().uuidString
    let managedFilename = ext.isEmpty ? id : "\(id).\(ext)"
    let destURL = attachmentsDirectory.appendingPathComponent(managedFilename)

    if fm.fileExists(atPath: destURL.path) {
      try fm.removeItem(at: destURL)
    }
    try fm.copyItem(at: cleanSource, to: destURL)

    let kind = Self.classifyKind(for: cleanSource)
    let attrs = try? fm.attributesOfItem(atPath: destURL.path)
    let sizeBytes = (attrs?[.size] as? NSNumber)?.int64Value ?? 0

    var thumbPath: String? = nil
    if kind == .image {
      thumbPath = generateImageThumbnail(from: destURL, attachmentId: id)?.path
    }

    return BufferAttachment(
      id: id,
      name: originalName,
      path: destURL.path,
      kind: kind,
      sizeBytes: sizeBytes,
      durationMs: nil,
      thumbnailPath: thumbPath
    )
  }

  /// Saves raw pasted image bytes (PNG/JPEG/TIFF) into the managed vault with a thumbnail.
  public func ingestImageData(_ data: Data, suggestedName: String = "screenshot.png") throws -> BufferAttachment {
    try ensureDirectoriesExist()

    let id = UUID().uuidString
    let safeName = sanitizeDisplayName(suggestedName)
    let ext = URL(fileURLWithPath: safeName).pathExtension.lowercased()
    let finalExt = ext.isEmpty ? "png" : ext
    let destURL = attachmentsDirectory.appendingPathComponent("\(id).\(finalExt)")
    try data.write(to: destURL, options: .atomic)

    let thumbPath = generateImageThumbnail(from: destURL, attachmentId: id)?.path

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

  public static func classifyKind(for url: URL) -> AttachmentKind {
    let ext = url.pathExtension.lowercased()
    if let utType = UTType(filenameExtension: ext) {
      if utType.conforms(to: .image) { return .image }
      if utType.conforms(to: .movie) || utType.conforms(to: .video) { return .video }
      if utType.conforms(to: .audio) { return .audio }
    }
    switch ext {
    case "png", "jpg", "jpeg", "webp", "gif", "heic", "tiff", "bmp", "svg":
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
  }

  private func sanitizeDisplayName(_ raw: String) -> String {
    let cleaned = raw
      .replacingOccurrences(of: "/", with: "_")
      .replacingOccurrences(of: ":", with: "_")
      .trimmingCharacters(in: .whitespacesAndNewlines)
    return cleaned.isEmpty ? "attachment" : cleaned
  }

  private func generateImageThumbnail(from imageURL: URL, attachmentId: String, maxPixelSize: Int = 160) -> URL? {
    guard let src = CGImageSourceCreateWithURL(imageURL as CFURL, nil) else { return nil }
    let opts: [CFString: Any] = [
      kCGImageSourceCreateThumbnailFromImageAlways: true,
      kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
      kCGImageSourceCreateThumbnailWithTransform: true,
    ]
    guard let cgThumb = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else { return nil }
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
    guard CGImageDestinationFinalize(dest) else { return nil }
    return thumbURL
  }
}
