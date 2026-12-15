@preconcurrency import ApplicationServices
import BufferDomain
import Cocoa
import PetCore
import SwiftUI
import UniformTypeIdentifiers

/// Outcome of a cross-app delivery attempt.
public enum DeliveryOutcome: Equatable, Sendable {
  case deliveredNativeDrag(hadFiles: Bool, hadText: Bool)
  case deliveredViaPaste(targetAppName: String)
  case copiedFallback(reason: String)
  case cancelled
}

/// Native macOS multimodal delivery engine (`pet-core-blueprint.md` §4.5):
/// - Preserves & restores the user's `NSPasteboard.general` snapshot cleanly around every serial paste.
/// - Supports both native `NSDraggingSession` drops (files + text) and 1-click delivery to the last frontmost app.
/// - Zero direct dependency on `PetCore` internals; callers notify `BufferStore.markItemDelivered(itemId:)`.
@MainActor
public final class DeliveryEngine {
  public static let shared = DeliveryEngine()

  public struct ExternalDropTarget: Equatable, Sendable {
    public let pid: pid_t
    public let bundleIdentifier: String?
    public let localizedName: String?

    public init(pid: pid_t, bundleIdentifier: String?, localizedName: String?) {
      self.pid = pid
      self.bundleIdentifier = bundleIdentifier
      self.localizedName = localizedName
    }
  }

  enum MixedDropFollowUpPlan: Equatable, Sendable {
    case none
    case skipFinderOrDesktop
    case autoPasteTrailingText(target: ExternalDropTarget)
    case copyTextAndPromptAccessibility(targetName: String?)
  }

  private var isSerialPasteInFlight = false
  private var internalDragGeneration: UInt64 = 0
  /// Guard flag preventing SwiftUI `.onDrop` on the Charge page from catching our OWN internal
  /// `NSDraggingSession` file URLs and cloning attachments into duplicate new cards!
  public var isInternalDragActive: Bool = false

  private init() {}

  public nonisolated static func cgPoint(fromAppKitPoint appKitPoint: NSPoint, primaryScreenHeight: CGFloat) -> CGPoint {
    CGPoint(x: appKitPoint.x, y: primaryScreenHeight - appKitPoint.y)
  }

  public nonisolated static func shouldSkipTrailingTextPaste(forBundleIdentifier bundleId: String?) -> Bool {
    shouldSkipTrailingTextPaste(forBundleIdentifier: bundleId, ownBundleIdentifier: Bundle.main.bundleIdentifier)
  }

  nonisolated static func shouldSkipTrailingTextPaste(forBundleIdentifier bundleId: String?, ownBundleIdentifier: String?) -> Bool {
    guard let bundleId else { return true }
    return bundleId == "com.apple.finder" || bundleId == ownBundleIdentifier
  }

  nonisolated static func mixedDropFollowUpPlan(
    hadFiles: Bool, trailingText: String?, target: ExternalDropTarget?, axTrusted: @autoclosure () -> Bool
  ) -> MixedDropFollowUpPlan {
    guard hadFiles, let trailingText, !trailingText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
      return .none
    }
    guard let target, !shouldSkipTrailingTextPaste(forBundleIdentifier: target.bundleIdentifier) else {
      return .skipFinderOrDesktop
    }
    return axTrusted() ? .autoPasteTrailingText(target: target) : .copyTextAndPromptAccessibility(targetName: target.localizedName)
  }

  public func resolveExternalDropTarget(atAppKitPoint screenPoint: NSPoint) -> ExternalDropTarget? {
    guard let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
      as? [[String: Any]] else { return nil }
    let point = Self.cgPoint(fromAppKitPoint: screenPoint, primaryScreenHeight: NSScreen.screens.first?.frame.height ?? 900)
    let ownPID = ProcessInfo.processInfo.processIdentifier
    for window in windows {
      guard let pid = window[kCGWindowOwnerPID as String] as? pid_t, pid != ownPID,
            window[kCGWindowLayer as String] as? Int == 0,
            let alpha = window[kCGWindowAlpha as String] as? Double, alpha > 0.01,
            let bounds = window[kCGWindowBounds as String] as? [String: Any],
            let rect = CGRect(dictionaryRepresentation: bounds as CFDictionary), rect.contains(point) else { continue }
      let app = NSRunningApplication(processIdentifier: pid)
      return ExternalDropTarget(pid: pid, bundleIdentifier: app?.bundleIdentifier, localizedName: app?.localizedName)
    }
    return nil
  }

  func beginInternalDrag() -> UInt64 {
    internalDragGeneration += 1
    isInternalDragActive = true
    return internalDragGeneration
  }

  func endInternalDrag(generation: UInt64) async {
    // SwiftUI can deliver the drop after AppKit has ended the dragging session.
    do { try await Task.sleep(for: .milliseconds(120)) } catch { return }
    guard internalDragGeneration == generation else { return }
    isInternalDragActive = false
  }

  /// Captures every pasteboard item & representation currently on `NSPasteboard.general`.
  public func captureClipboardSnapshot() -> [[NSPasteboard.PasteboardType: Data]] {
    var itemsData: [[NSPasteboard.PasteboardType: Data]] = []
    for item in NSPasteboard.general.pasteboardItems ?? [] {
      var dict: [NSPasteboard.PasteboardType: Data] = [:]
      for type in item.types {
        if let data = item.data(forType: type) {
          dict[type] = data
        }
      }
      if !dict.isEmpty {
        itemsData.append(dict)
      }
    }
    return itemsData
  }

  /// Restores a previously captured clipboard snapshot cleanly.
  public func restoreClipboardSnapshot(_ snapshot: [[NSPasteboard.PasteboardType: Data]]) {
    guard !snapshot.isEmpty else { return }
    let pb = NSPasteboard.general
    pb.clearContents()
    var newItems: [NSPasteboardItem] = []
    for dict in snapshot {
      let item = NSPasteboardItem()
      for (type, data) in dict {
        item.setData(data, forType: type)
      }
      newItems.append(item)
    }
    pb.writeObjects(newItems)
  }

  /// Copies a single multimodal attachment onto `NSPasteboard.general`:
  /// writes the real file URL AND (for images) raw PNG/TIFF image data so pasting into Finder,
  /// ChatGPT, WeChat, Slack, Cursor, or Notes all work cleanly!
  @discardableResult
  public func copyAttachmentToPasteboard(_ attachment: BufferAttachment) -> Bool {
    let url = URL(fileURLWithPath: attachment.path)
    guard FileManager.default.fileExists(atPath: url.path) else { return false }
    let pb = NSPasteboard.general
    pb.clearContents()

    let pbItem = NSPasteboardItem()
    pbItem.setString(url.absoluteString, forType: .fileURL)
    if attachment.kind == .image, let img = NSImage(contentsOf: url) {
      if let tiff = img.tiffRepresentation {
        pbItem.setData(tiff, forType: .tiff)
        if let rep = NSBitmapImageRep(data: tiff),
           let png = rep.representation(using: .png, properties: [:]) {
          pbItem.setData(png, forType: .png)
        }
      }
    }
    return pb.writeObjects([pbItem])
  }

  /// Writes an item's text and/or valid file URLs onto `NSPasteboard.general` for manual paste.
  public func copyItemToPasteboard(_ item: BufferItem) {
    let pb = NSPasteboard.general
    pb.clearContents()
    let urls = validFileURLs(for: item)
    let trimmed = item.text.trimmingCharacters(in: .whitespacesAndNewlines)

    // Single image with no text: populate both fileURL + PNG/TIFF image data for universal paste!
    if trimmed.isEmpty, urls.count == 1, let firstAtt = item.attachments.first, firstAtt.kind == .image {
      _ = copyAttachmentToPasteboard(firstAtt)
      return
    }

    if !urls.isEmpty {
      var objects: [NSPasteboardWriting] = urls.map { $0 as NSURL }
      if urls.count == 1, let firstAtt = item.attachments.first, firstAtt.kind == .image,
         let img = NSImage(contentsOf: urls[0]), let tiff = img.tiffRepresentation {
        let rich = NSPasteboardItem()
        rich.setString(urls[0].absoluteString, forType: .fileURL)
        rich.setData(tiff, forType: .tiff)
        if let rep = NSBitmapImageRep(data: tiff),
           let png = rep.representation(using: .png, properties: [:]) {
          rich.setData(png, forType: .png)
        }
        if !trimmed.isEmpty {
          rich.setString(trimmed, forType: .string)
        }
        pb.writeObjects([rich])
        return
      }
      if !trimmed.isEmpty {
        // Put text on a companion item / primary pasteboard string without clobbering file URLs
        let first = NSPasteboardItem()
        first.setString(urls[0].absoluteString, forType: .fileURL)
        first.setString(trimmed, forType: .string)
        objects[0] = first
      }
      pb.writeObjects(objects)
    } else if !trimmed.isEmpty {
      pb.setString(trimmed, forType: .string)
    }
  }

  /// Completes a native file drop by pasting only the accompanying text.
  public func deliverTrailingTextAfterFileDrop(
    text: String, target: ExternalDropTarget, dropScreenPoint: NSPoint,
    completion: (@MainActor (DeliveryOutcome) -> Void)? = nil
  ) {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    switch Self.mixedDropFollowUpPlan(hadFiles: true, trailingText: trimmed, target: target, axTrusted: AXIsProcessTrusted()) {
    case .none:
      completion?(.cancelled)
      return
    case .skipFinderOrDesktop:
      completion?(.deliveredNativeDrag(hadFiles: true, hadText: false))
      return
    case .copyTextAndPromptAccessibility:
      let pb = NSPasteboard.general
      pb.clearContents()
      pb.setString(trimmed, forType: .string)
      completion?(.copiedFallback(reason: "需要辅助功能权限以自动补发正文，已将正文放入剪贴板"))
      return
    case .autoPasteTrailingText:
      break
    }

    guard !isSerialPasteInFlight,
          let app = NSRunningApplication(processIdentifier: target.pid),
          app.bundleIdentifier == target.bundleIdentifier else {
      completion?(.cancelled)
      return
    }
    isSerialPasteInFlight = true

    let pb = NSPasteboard.general
    let initialChangeCount = pb.changeCount
    let snapshot = captureClipboardSnapshot()
    if !app.isActive {
      NSApp.yieldActivation(to: app)
      app.activate(from: .current)
    }

    Task { @MainActor in
      let outcome: DeliveryOutcome
      do {
        try await Task.sleep(for: .milliseconds(240))
        outcome = try await pasteTrailingText(
          trimmed, target: target, dropScreenPoint: dropScreenPoint,
          initialSnapshot: snapshot, initialChangeCount: initialChangeCount
        )
      } catch {
        outcome = .cancelled
      }
      isSerialPasteInFlight = false
      completion?(outcome)
    }
  }

  private func pasteTrailingText(
    _ text: String, target: ExternalDropTarget, dropScreenPoint: NSPoint,
    initialSnapshot: [[NSPasteboard.PasteboardType: Data]], initialChangeCount: Int
  ) async throws -> DeliveryOutcome {
    if NSWorkspace.shared.frontmostApplication?.processIdentifier == target.pid,
       Self.isTargetAppFocusedOnEditableText(pid: target.pid) {
      try await Task.sleep(for: .milliseconds(40))
    } else {
      guard resolveExternalDropTarget(atAppKitPoint: dropScreenPoint)?.pid == target.pid else { return .cancelled }
      Self.postLeftClick(atAppKitPoint: dropScreenPoint)
      try await Task.sleep(for: .milliseconds(140))
    }
    guard NSWorkspace.shared.frontmostApplication?.processIdentifier == target.pid else { return .cancelled }

    let pb = NSPasteboard.general
    let snapshot = pb.changeCount == initialChangeCount ? initialSnapshot : captureClipboardSnapshot()
    let hadOriginalClipboard = !snapshot.isEmpty
    pb.clearContents()
    pb.setString(text, forType: .string)
    let pasteChangeCount = pb.changeCount
    defer {
      // A new copy during the paste belongs to the user.
      if pb.changeCount == pasteChangeCount {
        if hadOriginalClipboard {
          restoreClipboardSnapshot(snapshot)
        } else {
          pb.clearContents()
        }
      }
    }
    Self.postCommandV()
    try await Task.sleep(for: .milliseconds(500))
    return .deliveredViaPaste(targetAppName: target.localizedName ?? "目标应用")
  }

  public func requestAccessibilityPermissionAndOpenSettings() {
    guard !AXIsProcessTrusted() else { return }
    let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
    _ = AXIsProcessTrustedWithOptions(options)
    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
      NSWorkspace.shared.open(url)
    }
  }

  private static func isTargetAppFocusedOnEditableText(pid: pid_t) -> Bool {
    let app = AXUIElementCreateApplication(pid)
    var focusedValue: CFTypeRef?
    guard AXUIElementCopyAttributeValue(app, kAXFocusedUIElementAttribute as CFString, &focusedValue) == .success,
          let focusedValue, CFGetTypeID(focusedValue) == AXUIElementGetTypeID() else { return false }
    let focused = focusedValue as! AXUIElement
    var role: CFTypeRef?
    if AXUIElementCopyAttributeValue(focused, kAXRoleAttribute as CFString, &role) == .success,
       let role = role as? String, ["AXTextArea", "AXTextField", "AXComboBox", "AXSearchField"].contains(role) {
      return true
    }
    var settable = DarwinBoolean(false)
    return AXUIElementIsAttributeSettable(focused, kAXSelectedTextAttribute as CFString, &settable) == .success
      && settable.boolValue
  }

  /// Serial clipboard-preserving delivery for 1-click quick-deliver.
  public func deliverSerialPaste(
    fileURLs: [URL],
    text: String?,
    targetApp: NSRunningApplication?,
    clickAtScreenPoint: NSPoint? = nil,
    completion: @escaping @MainActor (DeliveryOutcome) -> Void
  ) {
    let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    guard !fileURLs.isEmpty || !trimmed.isEmpty else {
      completion(.cancelled)
      return
    }
    guard AXIsProcessTrusted() else {
      // Without Accessibility permission, copy cleanly to pasteboard without clobbering expectations
      let pb = NSPasteboard.general
      pb.clearContents()
      if !fileURLs.isEmpty {
        pb.writeObjects(fileURLs as [NSURL])
      }
      if !trimmed.isEmpty {
        pb.setString(trimmed, forType: .string)
      }
      completion(.copiedFallback(reason: "需要辅助功能权限以自动粘贴，已复制到剪贴板"))
      return
    }
    guard !isSerialPasteInFlight else {
      completion(.cancelled)
      return
    }
    isSerialPasteInFlight = true

    let snapshot = captureClipboardSnapshot()
    let targetName = targetApp?.localizedName ?? "目标应用"

    if let targetApp, targetApp.bundleIdentifier != Bundle.main.bundleIdentifier {
      targetApp.activate(options: [])
    }

    var delay: Double = 0.14
    if let clickPt = clickAtScreenPoint {
      DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
        Self.postLeftClick(atAppKitPoint: clickPt)
      }
      delay = 0.24
    }

    if !fileURLs.isEmpty {
      let urlsCopy = fileURLs
      DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.writeObjects(urlsCopy as [NSURL])
        Self.postCommandV()
      }
      delay += 0.34
    }

    if !trimmed.isEmpty {
      let textCopy = trimmed
      DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(textCopy, forType: .string)
        Self.postCommandV()
      }
      delay += 0.36
    }

    DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
      self?.restoreClipboardSnapshot(snapshot)
      self?.isSerialPasteInFlight = false
      completion(.deliveredViaPaste(targetAppName: targetName))
    }
  }

  public func validFileURLs(for item: BufferItem) -> [URL] {
    item.attachments
      .map { URL(fileURLWithPath: $0.path) }
      .filter { FileManager.default.fileExists(atPath: $0.path) }
  }

  private static func postLeftClick(atAppKitPoint appKitPt: NSPoint) {
    guard let src = CGEventSource(stateID: .hidSystemState) else { return }
    let primaryHeight = NSScreen.screens.first?.frame.height ?? 900
    let cgPoint = cgPoint(fromAppKitPoint: appKitPt, primaryScreenHeight: primaryHeight)
    let down = CGEvent(mouseEventSource: src, mouseType: .leftMouseDown, mouseCursorPosition: cgPoint, mouseButton: .left)
    let up = CGEvent(mouseEventSource: src, mouseType: .leftMouseUp, mouseCursorPosition: cgPoint, mouseButton: .left)
    down?.post(tap: .cghidEventTap)
    up?.post(tap: .cghidEventTap)
  }

  private static func postCommandV() {
    guard let src = CGEventSource(stateID: .hidSystemState) else { return }
    let cmdKeyCode: CGKeyCode = 55
    let vKeyCode: CGKeyCode = 9
    let cmdDown = CGEvent(keyboardEventSource: src, virtualKey: cmdKeyCode, keyDown: true)
    cmdDown?.flags = .maskCommand
    let keyDown = CGEvent(keyboardEventSource: src, virtualKey: vKeyCode, keyDown: true)
    keyDown?.flags = .maskCommand
    keyDown?.setIntegerValueField(.keyboardEventAutorepeat, value: 0)
    let keyUp = CGEvent(keyboardEventSource: src, virtualKey: vKeyCode, keyDown: false)
    keyUp?.flags = .maskCommand
    let cmdUp = CGEvent(keyboardEventSource: src, virtualKey: cmdKeyCode, keyDown: false)
    cmdUp?.flags = []

    cmdDown?.post(tap: .cghidEventTap)
    keyDown?.post(tap: .cghidEventTap)
    keyUp?.post(tap: .cghidEventTap)
    cmdUp?.post(tap: .cghidEventTap)
  }

  /// Renders a restrained matte-clay floating drag preview matching the active `UIThemeManifest`
  /// and the real item's thumbnail/text content.
  public func renderClayDragPill(item: BufferItem, theme: UIThemeManifest) -> NSImage {
    let thumbImage: NSImage? = {
      for att in item.attachments {
        if let tp = att.thumbnailPath, let img = NSImage(contentsOfFile: tp) { return img }
        if att.kind == .image, let img = NSImage(contentsOfFile: att.path) { return img }
      }
      return nil
    }()
    let hasThumb = (thumbImage != nil)
    let size = NSSize(width: hasThumb ? 228 : 204, height: hasThumb ? 50 : 42)
    let isDark = (theme.appearanceMode == .dark)
    let bgColor = ThemeColorParser.nsColor(hex: theme.windowBackgroundHex, alpha: 0.98)
    let surfaceWash = ThemeColorParser.nsColor(hex: theme.surfaceElevatedHex, alpha: theme.surfaceElevatedAlpha)
    let borderColor = ThemeColorParser.nsColor(hex: theme.accentPrimaryHex, alpha: isDark ? 0.62 : 0.72)
    let inkColor = ThemeColorParser.nsColor(hex: theme.inkPrimaryHex)
    let mutedColor = ThemeColorParser.nsColor(hex: theme.inkMutedHex)
    let badgeBg = ThemeColorParser.nsColor(hex: theme.controlTrackHex, alpha: theme.controlTrackAlpha)
    let accentDot = ThemeColorParser.nsColor(hex: theme.accentPrimaryHex)

    return NSImage(size: size, flipped: false) { rect in
      guard let ctx = NSGraphicsContext.current?.cgContext else { return true }
      let pill = rect.insetBy(dx: 4, dy: 4)
      let radius = CGFloat(max(6.0, theme.surfaceCornerRadius))

      ctx.saveGState()
      ctx.setShadow(
        offset: CGSize(width: 0, height: -2),
        blur: 6,
        color: NSColor.black.withAlphaComponent(isDark ? 0.42 : 0.18).cgColor
      )
      let path = NSBezierPath(roundedRect: pill, xRadius: radius, yRadius: radius)
      bgColor.setFill()
      path.fill()
      ctx.restoreGState()

      surfaceWash.setFill()
      path.fill()

      borderColor.setStroke()
      path.lineWidth = 1.0
      path.stroke()

      let contentStartX: CGFloat
      if let thumb = thumbImage {
        let thumbRect = NSRect(x: pill.minX + 8, y: pill.midY - 15, width: 30, height: 30)
        ctx.saveGState()
        NSBezierPath(roundedRect: thumbRect, xRadius: 5, yRadius: 5).addClip()
        thumb.draw(in: thumbRect, from: .zero, operation: .sourceOver, fraction: 1.0)
        ctx.restoreGState()
        contentStartX = thumbRect.maxX + 9
      } else {
        let dotRect = NSRect(x: pill.minX + 11, y: pill.midY - 3, width: 6, height: 6)
        accentDot.setFill()
        NSBezierPath(ovalIn: dotRect).fill()
        contentStartX = dotRect.maxX + 8
      }

      let trimmed = item.text
        .replacingOccurrences(of: "\n", with: " ")
        .trimmingCharacters(in: .whitespacesAndNewlines)
      let label: String
      if !trimmed.isEmpty {
        label = String(trimmed.prefix(20))
      } else if let firstAtt = item.attachments.first {
        label = firstAtt.name
      } else {
        label = "充能卡片"
      }

      let titleAttrs: [NSAttributedString.Key: Any] = [
        .font: NSFont.systemFont(ofSize: 11.5, weight: .medium),
        .foregroundColor: inkColor,
      ]
      let subAttrs: [NSAttributedString.Key: Any] = [
        .font: NSFont.systemFont(ofSize: 9.8, weight: .regular),
        .foregroundColor: mutedColor,
      ]
      let textW = max(40, pill.maxX - contentStartX - 10)
      if hasThumb && !item.attachments.isEmpty {
        (label as NSString).draw(
          in: NSRect(x: contentStartX, y: pill.midY + 1, width: textW, height: 15),
          withAttributes: titleAttrs
        )
        let sub = item.attachments.count > 1 ? "含 \(item.attachments.count) 个附件" : item.attachments[0].name
        (sub as NSString).draw(
          in: NSRect(x: contentStartX, y: pill.midY - 14, width: textW, height: 13),
          withAttributes: subAttrs
        )
      } else {
        let attr = NSMutableAttributedString(string: label, attributes: titleAttrs)
        if !item.attachments.isEmpty {
          let chipText = " · \(item.attachments.count)附件"
          attr.append(NSAttributedString(string: chipText, attributes: subAttrs))
        }
        let textRect = NSRect(x: contentStartX, y: pill.midY - 7.5, width: textW, height: 16)
        attr.draw(in: textRect)
        _ = badgeBg
      }
      return true
    }
  }
}

/// One native session carries the card to the list, desktop pet, or an external app.
public struct NativeBufferDragHandle: NSViewRepresentable {
  let item: BufferItem
  let theme: UIThemeManifest
  var isEnabled: Bool = true
  let onDoubleClick: () -> Void
  let onSwallowFromMenu: () -> Void
  let onDragReorderMoved: (_ itemId: String, _ screenPoint: NSPoint) -> Void
  let onDragReorderEnded: (_ itemId: String, _ screenPoint: NSPoint, _ committed: Bool) -> Void
  let onDropOnPet: (_ itemId: String) -> Void
  let onDeliveredExternally: (_ itemId: String, _ needsAccessibilityForText: Bool) -> Void
  var onDeliveredExternallyAt: ((_ itemId: String, _ needsAccessibilityForText: Bool, _ dropScreenPoint: NSPoint, _ targetAppName: String?) -> Void)? = nil

  public func makeNSView(context: Context) -> NativeBufferDragHandleNSView {
    let view = NativeBufferDragHandleNSView()
    view.isHidden = !isEnabled
    return view
  }

  public func updateNSView(_ nsView: NativeBufferDragHandleNSView, context: Context) {
    nsView.handle = self
    let shouldHide = !isEnabled
    if nsView.isHidden != shouldHide {
      nsView.isHidden = shouldHide
    }
  }
}

@MainActor
public final class NativeBufferDragHandleNSView: NSView, NSDraggingSource {
  static let internalRowType = NSPasteboard.PasteboardType("top.jaxcn.buffer.row-reorder")
  // NSPasteboardItem requires a UTI for the legacy filename-list representation.
  private static let legacyFileNamesType = UTType(
    tag: "NSFilenamesPboardType", tagClass: UTTagClass(rawValue: "com.apple.nspboard-type"), conformingTo: nil
  ).map { NSPasteboard.PasteboardType($0.identifier) }
  var handle: NativeBufferDragHandle?

  private var mouseDownEvent: NSEvent?
  private var activeHandle: NativeBufferDragHandle?
  private var dragGeneration: UInt64?
  private var dropOnPetConfirmed = false
  private var draggedHadFiles = false
  private var draggedTrailingText: String?
  private weak var sourceWindow: NSWindow?

  public override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

  public override func resetCursorRects() {
    super.resetCursorRects()
    guard !isHidden else { return }
    addCursorRect(bounds, cursor: .openHand)
  }

  public override func mouseDown(with event: NSEvent) {
    mouseDownEvent = event
  }

  public override func mouseDragged(with event: NSEvent) {
    guard activeHandle == nil, let down = mouseDownEvent, let handle else { return }
    let dx = event.locationInWindow.x - down.locationInWindow.x
    let dy = event.locationInWindow.y - down.locationInWindow.y
    guard hypot(dx, dy) > 4.5 else { return }
    ClayHoverTooltipController.shared.hideAll()
    beginNativeDrag(handle, event: down)
  }

  public override func mouseUp(with event: NSEvent) {
    defer { mouseDownEvent = nil }
    if mouseDownEvent != nil && activeHandle == nil && event.clickCount == 2 {
      handle?.onDoubleClick()
    }
  }

  public override func menu(for event: NSEvent) -> NSMenu? {
    let menu = NSMenu()
    menu.addItem(withTitle: "编辑正文", action: #selector(editText), keyEquivalent: "").target = self
    menu.addItem(withTitle: "喂进肚皮", action: #selector(swallowCard), keyEquivalent: "").target = self
    return menu
  }

  @objc private func editText() { handle?.onDoubleClick() }
  @objc private func swallowCard() { handle?.onSwallowFromMenu() }

  static func primaryPasteboardItem(itemId: String, fileURL: URL?, text: String) -> NSPasteboardItem {
    let primary = NSPasteboardItem()
    primary.setString(itemId, forType: internalRowType)
    if let fileURL {
      primary.setString(fileURL.absoluteString, forType: .fileURL)
      if let legacyFileNamesType {
        primary.setPropertyList([fileURL.path], forType: legacyFileNamesType)
      }
    } else if !text.isEmpty {
      primary.setString(text, forType: .string)
    }
    return primary
  }

  private func beginNativeDrag(_ handle: NativeBufferDragHandle, event: NSEvent) {
    let item = handle.item
    let urls = DeliveryEngine.shared.validFileURLs(for: item)
    let text = item.text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !urls.isEmpty || !text.isEmpty else { return }
    let dragImage = DeliveryEngine.shared.renderClayDragPill(item: item, theme: handle.theme)
    let location = convert(event.locationInWindow, from: nil)
    let previewRect = NSRect(x: location.x - 16, y: location.y - dragImage.size.height / 2,
                             width: dragImage.size.width, height: dragImage.size.height)

    let primary = Self.primaryPasteboardItem(itemId: item.id, fileURL: urls.first, text: text)
    let first = NSDraggingItem(pasteboardWriter: primary)
    first.setDraggingFrame(previewRect, contents: dragImage)
    let attachments = urls.dropFirst().map { url in
      let attachment = NSDraggingItem(pasteboardWriter: url as NSURL)
      attachment.setDraggingFrame(previewRect, contents: NSImage(size: NSSize(width: 1, height: 1)))
      return attachment
    }

    sourceWindow = window
    activeHandle = handle
    dropOnPetConfirmed = false
    draggedHadFiles = !urls.isEmpty
    draggedTrailingText = draggedHadFiles && !text.isEmpty ? text : nil
    dragGeneration = DeliveryEngine.shared.beginInternalDrag()
    let session = beginDraggingSession(with: [first] + attachments, event: event, source: self)
    session.animatesToStartingPositionsOnCancelOrFail = false
  }

  func confirmDropOnPet() -> Bool {
    guard activeHandle != nil else { return false }
    dropOnPetConfirmed = true
    return true
  }

  public func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
    context == .outsideApplication ? [.copy, .generic] : [.move, .copy]
  }

  public func draggingSession(_ session: NSDraggingSession, movedTo screenPoint: NSPoint) {
    guard let activeHandle else { return }
    activeHandle.onDragReorderMoved(activeHandle.item.id, screenPoint)
  }

  public func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
    defer {
      activeHandle = nil
      sourceWindow = nil
      mouseDownEvent = nil
      dropOnPetConfirmed = false
      draggedHadFiles = false
      draggedTrailingText = nil
      if let dragGeneration {
        Task { await DeliveryEngine.shared.endInternalDrag(generation: dragGeneration) }
      }
      dragGeneration = nil
    }
    guard let activeHandle else { return }
    let id = activeHandle.item.id
    let isWithinSourceWindow = sourceWindow?.frame.contains(screenPoint) == true
    activeHandle.onDragReorderEnded(id, screenPoint, !dropOnPetConfirmed && isWithinSourceWindow && !operation.isEmpty)
    guard !operation.isEmpty else { return }
    if dropOnPetConfirmed {
      activeHandle.onDropOnPet(id)
    } else if !isWithinSourceWindow {
      let delivery = DeliveryEngine.shared
      let resolvedTarget = delivery.resolveExternalDropTarget(atAppKitPoint: screenPoint)
      let targetAppName = resolvedTarget?.localizedName
      let notifyDelivered: @MainActor (Bool) -> Void = { needsAccessibility in
        if let detailed = activeHandle.onDeliveredExternallyAt {
          detailed(id, needsAccessibility, screenPoint, targetAppName)
        } else {
          activeHandle.onDeliveredExternally(id, needsAccessibility)
        }
      }
      guard draggedHadFiles, let trailingText = draggedTrailingText,
            let target = resolvedTarget,
            !DeliveryEngine.shouldSkipTrailingTextPaste(forBundleIdentifier: target.bundleIdentifier) else {
        notifyDelivered(false)
        return
      }
      if AXIsProcessTrusted() {
        delivery.deliverTrailingTextAfterFileDrop(text: trailingText, target: target, dropScreenPoint: screenPoint)
        notifyDelivered(false)
        return
      }
      delivery.deliverTrailingTextAfterFileDrop(text: trailingText, target: target, dropScreenPoint: screenPoint) { outcome in
        if case .copiedFallback = outcome {
          notifyDelivered(true)
        } else {
          notifyDelivered(false)
        }
      }
    }
  }
}
