import BufferDomain
import Cocoa
@preconcurrency import QuickLookUI

/// Native macOS Quick Look attachment previewer supporting images, videos, audio, PDFs,
/// Office documents, Markdown, and code files directly from the floating Clay Buffer panel.
@MainActor
public final class AttachmentQuickLookController: NSObject, QLPreviewPanelDataSource, QLPreviewPanelDelegate {
  public static let shared = AttachmentQuickLookController()

  nonisolated(unsafe) private var previewItems: [QuickLookFileItem] = []

  private override init() {
    super.init()
  }

  /// Quick Look stays above workspace, panels and flight effects.
  public static let previewWindowLevel = WindowLayerRole.quickLook.level

  static func configurePreviewLevel(_ panel: NSPanel) {
    panel.level = previewWindowLevel
  }

  /// Previews a single attachment or a list of attachments starting at `selectedIndex`.
  public func preview(
    attachments: [BufferAttachment],
    selectedIndex: Int = 0,
    hostWindow: NSWindow? = nil
  ) {
    let valid: [QuickLookFileItem] = attachments.compactMap { att in
      let url = URL(fileURLWithPath: att.path)
      guard FileManager.default.fileExists(atPath: url.path) else { return nil }
      return QuickLookFileItem(url: url, title: att.name)
    }
    guard attachments.indices.contains(selectedIndex),
          let targetIndex = valid.firstIndex(where: {
            $0.previewItemURL == URL(fileURLWithPath: attachments[selectedIndex].path)
          }) else { return }

    previewItems = valid

    (hostWindow as? JaxBufferPanel)?.previewProvider = self
    NSApp.activate(ignoringOtherApps: true)
    if let hostWindow {
      hostWindow.makeKeyAndOrderFront(nil)
    }

    guard let panel = QLPreviewPanel.shared() else {
      NSWorkspace.shared.open(valid[targetIndex].url)
      return
    }
    panel.dataSource = self
    panel.delegate = self
    panel.reloadData()
    panel.currentPreviewItemIndex = targetIndex
    Self.configurePreviewLevel(panel)
    panel.makeKeyAndOrderFront(nil)
  }

  public func revealInFinder(attachment: BufferAttachment) {
    let url = URL(fileURLWithPath: attachment.path)
    guard FileManager.default.fileExists(atPath: url.path) else { return }
    NSWorkspace.shared.activateFileViewerSelecting([url])
  }

  // MARK: - QLPreviewPanelDataSource

  public nonisolated func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int {
    previewItems.count
  }

  public nonisolated func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> (any QLPreviewItem)! {
    guard index >= 0 && index < previewItems.count else { return nil }
    return previewItems[index]
  }
}

private final class QuickLookFileItem: NSObject, QLPreviewItem {
  let url: URL
  let title: String

  init(url: URL, title: String) {
    self.url = url
    self.title = title
    super.init()
  }

  var previewItemURL: URL! { url }
  var previewItemTitle: String! { title }
}
