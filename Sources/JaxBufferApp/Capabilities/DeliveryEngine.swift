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

public enum BufferDropTargetClassification: Equatable, Sendable {
  case petBody
  case internalPanel
  case internalReorder
  case externalApplication(DeliveryEngine.ExternalDropTarget)
  case desktop
  case cancelled
  case unknown
}

/// Native macOS multimodal delivery engine:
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
    public let windowNumber: Int?
    public let screenLayoutRevision: UInt64?

    public init(pid: pid_t, bundleIdentifier: String?, localizedName: String?) {
      self.init(pid: pid, bundleIdentifier: bundleIdentifier, localizedName: localizedName, windowNumber: nil)
    }

    public init(
      pid: pid_t, bundleIdentifier: String?, localizedName: String?,
      windowNumber: Int?, screenLayoutRevision: UInt64? = nil
    ) {
      self.pid = pid
      self.bundleIdentifier = bundleIdentifier
      self.localizedName = localizedName
      self.windowNumber = windowNumber
      self.screenLayoutRevision = screenLayoutRevision
    }

    func matches(_ actual: Self) -> Bool {
      pid == actual.pid && bundleIdentifier != nil && bundleIdentifier == actual.bundleIdentifier
        && (windowNumber == nil || windowNumber == actual.windowNumber)
        && (screenLayoutRevision == nil || screenLayoutRevision == actual.screenLayoutRevision)
    }
  }

  enum MixedDropFollowUpPlan: Equatable, Sendable {
    case none
    case skipFinderOrDesktop
    case autoPasteTrailingText(target: ExternalDropTarget)
    case copyTextAndPromptAccessibility(targetName: String?)
  }

  private var isSerialPasteInFlight = false
  fileprivate private(set) var internalDragGeneration: UInt64 = 0
  /// Business deduplication only. Pointer routing uses DesktopInputOwnershipController.
  public var isInternalDragActive: Bool = false {
    didSet { if self === DeliveryEngine.shared { input.internalDropPending = isInternalDragActive } }
  }

  public var isInternalDragSessionActive: Bool {
    inputGeneration == input.generation && input.owner == .internalCardDrag
  }

  private let ipc: WindowListIPC
  private let input: DesktopInputOwnershipController
  private var inputGeneration: UInt64?

  init(ipc: WindowListIPC = .shared, input: DesktopInputOwnershipController = .shared) {
    self.ipc = ipc
    self.input = input
  }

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

  /// The source frame alone does not cover sibling panels, sheets or the main window.
  static var ownWindowFrames: [CGRect] { DesktopWindowGeometry.ownWindowFrames }

  nonisolated static func localDropTarget(
    at point: CGPoint, operation: NSDragOperation, petBodyHit: Bool, internalReorder: Bool,
    ownWindowFrames: [CGRect]
  ) -> BufferDropTargetClassification? {
    if operation.isEmpty { return .cancelled }
    if petBodyHit { return .petBody }
    if internalReorder { return .internalReorder }
    if ownWindowFrames.contains(where: { $0.contains(point) }) { return .internalPanel }
    return nil
  }

  public nonisolated static func classifyDropTarget(
    at point: CGPoint, operation: NSDragOperation, petBodyHit: Bool, internalReorder: Bool,
    ownWindowFrames: [CGRect], windowList: WindowListQueryResult, ownPID: pid_t,
    resolveApplication: (WindowRectInfo) -> ExternalDropTarget?
  ) -> BufferDropTargetClassification {
    if let local = localDropTarget(
      at: point, operation: operation, petBodyHit: petBodyHit, internalReorder: internalReorder,
      ownWindowFrames: ownWindowFrames
    ) { return local }
    guard let windows = windowList.records else { return .unknown }
    guard let front = windows.first(where: { $0.frame.contains(point) }) else { return .desktop }
    guard front.ownerPID != ownPID else { return .internalPanel }
    guard let app = resolveApplication(front), app.pid == front.ownerPID else { return .unknown }
    return .externalApplication(app)
  }

  private nonisolated static func externalTarget(
    at point: CGPoint, windows: WindowListQueryResult, frames: [CGRect], revision: UInt64
  ) -> BufferDropTargetClassification {
    classifyDropTarget(
      at: point, operation: .copy, petBodyHit: false, internalReorder: false,
      ownWindowFrames: frames, windowList: windows, ownPID: ProcessInfo.processInfo.processIdentifier
    ) { info in
      guard let app = NSRunningApplication(processIdentifier: info.ownerPID), !app.isTerminated else { return nil }
      let bundle = app.bundleIdentifier
      if let bundle, bundle == Bundle.main.bundleIdentifier { return nil }
      return ExternalDropTarget(
        pid: info.ownerPID, bundleIdentifier: bundle, localizedName: app.localizedName,
        windowNumber: info.windowNumber, screenLayoutRevision: revision
      )
    }
  }

  public func resolveExternalDropTarget(atAppKitPoint screenPoint: NSPoint) -> ExternalDropTarget? {
    let frames = Self.ownWindowFrames
    guard !frames.contains(where: { $0.contains(screenPoint) }) else { return nil }
    let (windows, _) = ipc.readSync(caller: "delivery.target.sync")
    let classification = Self.externalTarget(
      at: screenPoint, windows: windows, frames: frames, revision: ipc.screenLayoutRevision
    )
    guard case .externalApplication(let target) = classification else { return nil }
    return target
  }

  public func classifyDropTargetAsync(
    at point: CGPoint, operation: NSDragOperation, petBodyHit: Bool, internalReorder: Bool,
    ownWindowFrames: [CGRect]
  ) async -> BufferDropTargetClassification {
    if let local = Self.localDropTarget(
      at: point, operation: operation, petBodyHit: petBodyHit, internalReorder: internalReorder,
      ownWindowFrames: ownWindowFrames
    ) { return local }
    guard !Task.isCancelled else { return .cancelled }
    let revision = ipc.screenLayoutRevision
    let result = await withCheckedContinuation { (continuation: CheckedContinuation<BufferDropTargetClassification, Never>) in
      ipc.query(caller: "delivery.target") { windows, _ in
        Self.externalTarget(at: point, windows: windows, frames: ownWindowFrames, revision: revision)
      } receive: { target, current in
        guard current, self.ipc.screenLayoutRevision == revision else {
          continuation.resume(returning: .unknown)
          return false
        }
        if Self.ownWindowFrames.contains(where: { $0.contains(point) }) {
          continuation.resume(returning: .internalPanel)
        } else {
          continuation.resume(returning: target)
        }
        return true
      }
    }
    return Task.isCancelled ? .cancelled : result
  }

  public func resolveExternalDropTargetAsync(atAppKitPoint point: NSPoint) async -> ExternalDropTarget? {
    let result = await classifyDropTargetAsync(
      at: point, operation: .copy, petBodyHit: false, internalReorder: false, ownWindowFrames: Self.ownWindowFrames
    )
    guard case .externalApplication(let target) = result else { return nil }
    return target
  }

  func beginInternalDrag() -> UInt64 {
    if let previous = inputGeneration {
      input.release(.cancel, generation: previous)
    }
    guard let next = input.beginDrag(.internalCardDrag) else { return internalDragGeneration }
    inputGeneration = next
    internalDragGeneration &+= 1
    isInternalDragActive = true
    return internalDragGeneration
  }

  /// AppKit's terminal callback must release capture in the same main-actor turn.
  func releaseInternalDragInput(generation: UInt64) {
    guard generation == internalDragGeneration, let inputGeneration else { return }
    input.release(.mouseUp, generation: inputGeneration)
    self.inputGeneration = nil
  }

  func endInternalDrag(generation: UInt64) async {
    releaseInternalDragInput(generation: generation)
    // Only business deduplication survives the native session. Late SwiftUI drops
    // must not duplicate attachments or retire a subsequent drag.
    try? await Task.sleep(for: .milliseconds(120))
    guard internalDragGeneration == generation else { return }
    isInternalDragActive = false
  }

  /// Captures every pasteboard item & representation currently on `NSPasteboard.general`.
  public func captureClipboardSnapshot() -> [[NSPasteboard.PasteboardType: Data]] {
    let start = CACurrentMediaTime()
    defer {
      PetPerfLogger.shared.recordMainThreadTask(kind: "delivery.clipboardSnapshot", ms: (CACurrentMediaTime() - start) * 1000)
    }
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

  /// Compatibility entry point for callers that don't own a BufferStore ticket.
  public func deliverTrailingTextAfterFileDrop(
    text: String, target: ExternalDropTarget, dropScreenPoint: NSPoint,
    completion: (@MainActor (DeliveryOutcome) -> Void)? = nil
  ) {
    let generation = internalDragGeneration
    Task { @MainActor in
      let outcome = await pasteTrailingText(text, target: target, at: dropScreenPoint) {
        self.internalDragGeneration == generation
      }
      switch outcome {
      case .autoPasteDispatched:
        completion?(.deliveredViaPaste(targetAppName: target.localizedName ?? "目标应用"))
      case .copiedToClipboardFallback:
        completion?(.copiedFallback(reason: "需要辅助功能权限以自动补发正文，已将正文放入剪贴板"))
      case .notApplicable where !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty:
        completion?(.deliveredNativeDrag(hadFiles: true, hadText: false))
      case .notApplicable, .pending, .cancelled:
        completion?(.cancelled)
      }
    }
  }

  /// Re-read the *live* activation at each boundary. The store also verifies
  /// attemptID, itemRevision, item identity and that the item is still on the canvas.
  public func deliverTrailingTextAfterFileDrop(
    text: String, target: ExternalDropTarget, dropScreenPoint: NSPoint,
    attempt: BufferDeliveryAttempt, store: BufferStore, currentActivationID: @MainActor () -> UUID?
  ) async -> BufferTrailingTextOutcome {
    guard let item = store.items.first(where: { $0.id == attempt.itemId }),
          item.text.trimmingCharacters(in: .whitespacesAndNewlines)
            == text.trimmingCharacters(in: .whitespacesAndNewlines) else { return .cancelled }
    return await pasteTrailingText(text, target: target, at: dropScreenPoint) {
      store.isCurrentDeliveryAttempt(attempt, activationID: currentActivationID())
    }
  }

  /// The query can suspend while the user edits a card or disables the module.
  /// Check ownership on both sides, including after synchronous AX work.
  static func revalidateTrailingText(
    initial: ExternalDropTarget, isCurrent: @MainActor () -> Bool,
    resolve: @MainActor () async -> ExternalDropTarget?,
    hasSameEditableFocus: @MainActor (ExternalDropTarget) -> Bool
  ) async -> Bool {
    guard initial.windowNumber != nil, !Task.isCancelled, isCurrent(), let actual = await resolve(),
          initial.matches(actual), !Task.isCancelled, isCurrent(),
          hasSameEditableFocus(actual) else { return false }
    return !Task.isCancelled && isCurrent()
  }

  fileprivate func pasteTrailingText(
    _ text: String, target: ExternalDropTarget, at point: NSPoint, isCurrent: @MainActor () -> Bool
  ) async -> BufferTrailingTextOutcome {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !Task.isCancelled, isCurrent() else { return .cancelled }
    guard !trimmed.isEmpty, !Self.shouldSkipTrailingTextPaste(forBundleIdentifier: target.bundleIdentifier) else {
      return .notApplicable
    }
    guard !isSerialPasteInFlight else { return .cancelled }
    isSerialPasteInFlight = true
    defer { isSerialPasteInFlight = false }

    // Even a legacy PID-only target must acquire a concrete window before the delay.
    let pasteboard = NSPasteboard.general
    let originalCount = pasteboard.changeCount
    guard let initial = await resolveExternalDropTargetAsync(atAppKitPoint: point),
          target.matches(initial), !Task.isCancelled, isCurrent(), pasteboard.changeCount == originalCount else {
      return .cancelled
    }
    guard AXIsProcessTrusted() else {
      pasteboard.clearContents()
      return pasteboard.setString(trimmed, forType: .string) ? .copiedToClipboardFallback : .cancelled
    }

    // Never steal focus back with a synthetic click if the user switched windows.
    guard let focus = Self.editableFocus(in: initial, at: point) else { return .cancelled }
    do { try await Task.sleep(for: .milliseconds(240)) } catch { return .cancelled }
    guard isCurrent(), pasteboard.changeCount == originalCount else { return .cancelled }
    let snapshot = captureClipboardSnapshot()
    let verified = await Self.revalidateTrailingText(
      initial: initial, isCurrent: isCurrent,
      resolve: { await self.resolveExternalDropTargetAsync(atAppKitPoint: point) },
      hasSameEditableFocus: { target in
        guard let finalFocus = Self.editableFocus(in: target, at: point) else { return false }
        return CFEqual(focus, finalFocus)
      }
    )
    guard verified, pasteboard.changeCount == originalCount else { return .cancelled }

    pasteboard.clearContents()
    let written = pasteboard.setString(trimmed, forType: .string)
    let pasteCount = pasteboard.changeCount
    defer {
      if pasteboard.changeCount == pasteCount {
        if snapshot.isEmpty { pasteboard.clearContents() } else { restoreClipboardSnapshot(snapshot) }
      }
    }
    guard written, isCurrent(), !Task.isCancelled, Self.isFrontmost(initial),
          pasteboard.changeCount == pasteCount, Self.postCommandV() else { return .cancelled }
    // A cancellation during restoration cannot undo a command already dispatched.
    try? await Task.sleep(for: .milliseconds(500))
    return .autoPasteDispatched
  }

  public func requestAccessibilityPermissionAndOpenSettings() {
    guard !AXIsProcessTrusted() else { return }
    let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
    _ = AXIsProcessTrustedWithOptions(options)
    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
      NSWorkspace.shared.open(url)
    }
  }

  private static func isFrontmost(_ target: ExternalDropTarget) -> Bool {
    guard let front = NSWorkspace.shared.frontmostApplication else { return false }
    return front.processIdentifier == target.pid && front.bundleIdentifier == target.bundleIdentifier
  }

  /// Check both the focused element and the AX window at the original drop point.
  /// A different editor belonging to the same PID is not a valid paste target.
  private static func editableFocus(in target: ExternalDropTarget, at point: CGPoint) -> AXUIElement? {
    let start = CACurrentMediaTime()
    defer {
      PetPerfLogger.shared.recordMainThreadTask(kind: "delivery.axFocus", ms: (CACurrentMediaTime() - start) * 1000)
    }
    guard isFrontmost(target), let height = NSScreen.screens.first?.frame.maxY else { return nil }
    let app = AXUIElementCreateApplication(target.pid)
    func element(_ source: AXUIElement, _ attribute: String) -> AXUIElement? {
      var value: CFTypeRef?
      guard AXUIElementCopyAttributeValue(source, attribute as CFString, &value) == .success,
            let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
      return (value as! AXUIElement)
    }
    let cg = cgPoint(fromAppKitPoint: point, primaryScreenHeight: height)
    var hit: AXUIElement?
    guard let focused = element(app, kAXFocusedUIElementAttribute),
          let focusedWindow = element(app, kAXFocusedWindowAttribute),
          AXUIElementCopyElementAtPosition(app, Float(cg.x), Float(cg.y), &hit) == .success,
          let hit, CFEqual(element(hit, kAXWindowAttribute) ?? hit, focusedWindow),
          let editorWindow = element(focused, kAXWindowAttribute), CFEqual(editorWindow, focusedWindow) else { return nil }
    var role: CFTypeRef?
    if AXUIElementCopyAttributeValue(focused, kAXRoleAttribute as CFString, &role) == .success,
       let role = role as? String, ["AXTextArea", "AXTextField", "AXComboBox", "AXSearchField"].contains(role) {
      return focused
    }
    var settable = DarwinBoolean(false)
    guard AXUIElementIsAttributeSettable(focused, kAXSelectedTextAttribute as CFString, &settable) == .success,
          settable.boolValue else { return nil }
    return focused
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

  @discardableResult
  private static func postCommandV() -> Bool {
    guard let src = CGEventSource(stateID: .hidSystemState) else { return false }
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

    guard let cmdDown, let keyDown, let keyUp, let cmdUp else { return false }
    cmdDown.post(tap: .cghidEventTap)
    keyDown.post(tap: .cghidEventTap)
    keyUp.post(tap: .cghidEventTap)
    cmdUp.post(tap: .cghidEventTap)
    return true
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

/// A host with a live module supplies its activation and consumes the precise text
/// receipt with the same ticket. Older drag sources can keep their existing callbacks.
@MainActor
struct NativeBufferDeliveryContext {
  let store: BufferStore
  let activationID: UUID
  let currentActivationID: @MainActor () -> UUID?
  var prepareForDrag: (@MainActor (BufferItem, NSPoint?) -> Bool)? = nil
  let onOutcome: @MainActor (BufferDeliveryAttempt, BufferTrailingTextOutcome, NSPoint, String?) -> Void

  func begin(for item: BufferItem) -> BufferDeliveryAttempt? {
    guard currentActivationID() == activationID,
          store.items.contains(where: { $0.id == item.id && $0.updatedAtMs == item.updatedAtMs }) else { return nil }
    return store.beginDeliveryAttempt(itemId: item.id, activationID: activationID)
  }

  func prepareDrag(of item: BufferItem, from screenPoint: NSPoint?) -> Bool {
    guard currentActivationID() == activationID else { return false }
    if let prepareForDrag {
      return prepareForDrag(item, screenPoint)
    }
    return store.canStartDelivery(of: item)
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

  var deliveryContext: NativeBufferDeliveryContext? = nil

  public static func dismantleNSView(_ nsView: NativeBufferDragHandleNSView, coordinator: ()) {
    nsView.handle = nil
  }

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
public final class NativeBufferDragHandleNSView: NSView, NSDraggingSource, PetInternalDragSource {
  public var sourceModuleID: String { CapabilityModuleId.bufferCharge }
  static let internalRowType = NSPasteboard.PasteboardType("top.jaxcn.buffer.row-reorder")
  // NSPasteboardItem requires a UTI for the legacy filename-list representation.
  private static let legacyFileNamesType = UTType(
    tag: "NSFilenamesPboardType", tagClass: UTTagClass(rawValue: "com.apple.nspboard-type"), conformingTo: nil
  ).map { NSPasteboard.PasteboardType($0.identifier) }
  var handle: NativeBufferDragHandle? {
    didSet {
      if handle?.item.id != oldValue?.item.id || handle?.isEnabled != oldValue?.isEnabled {
        activationID = UUID()
      }
    }
  }
  private var activationID = UUID()

  private var mouseDownEvent: NSEvent?
  private var suppressedDragForCurrentPress = false
  private var preparedDragForCurrentPress = false
  private var activeHandle: NativeBufferDragHandle?
  private var dragGeneration: UInt64?
  private var dropOnPetConfirmed = false
  private var draggedTrailingText: String?
  private weak var sourceWindow: NSWindow?

  public override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

  public override func resetCursorRects() {
    super.resetCursorRects()
    guard !isHidden else { return }
    addCursorRect(bounds, cursor: .openHand)
  }

  /// Validates and runs the single-gesture pre-drag gate (pending local recovery retry /
  /// attachment completeness / active owner check) inside DeliveryEngine before any pasteboard
  /// or NSDraggingSession is created.
  func evaluatePreDragGate(for event: NSEvent, in targetWindow: NSWindow?) -> Bool {
    switch event.type {
    case .leftMouseDown:
      mouseDownEvent = event
      suppressedDragForCurrentPress = false
      preparedDragForCurrentPress = false
      if let context = handle?.deliveryContext, context.currentActivationID() != context.activationID {
        suppressedDragForCurrentPress = true
        return false
      }
      return true
    case .leftMouseUp:
      suppressedDragForCurrentPress = false
      preparedDragForCurrentPress = false
      return true
    case .leftMouseDragged:
      if suppressedDragForCurrentPress { return false }
      guard let down = mouseDownEvent, let handle else { return true }
      let dx = event.locationInWindow.x - down.locationInWindow.x
      let dy = event.locationInWindow.y - down.locationInWindow.y
      guard hypot(dx, dy) > 4.5 else { return true }
      guard handle.isEnabled else {
        suppressedDragForCurrentPress = true
        return false
      }
      if preparedDragForCurrentPress { return true }
      let dragOrigin = (targetWindow ?? window)?.convertPoint(toScreen: down.locationInWindow)
      if let context = handle.deliveryContext {
        guard context.prepareDrag(of: handle.item, from: dragOrigin) else {
          // Consume the entire drag gesture even if local-only recovery refreshes/removes the row.
          suppressedDragForCurrentPress = true
          return false
        }
      } else {
        let urls = DeliveryEngine.shared.validFileURLs(for: handle.item)
        guard urls.count == handle.item.attachments.count else {
          suppressedDragForCurrentPress = true
          return false
        }
      }
      preparedDragForCurrentPress = true
      return true
    default:
      return true
    }
  }

  public override func mouseDown(with event: NSEvent) {
    _ = evaluatePreDragGate(for: event, in: window)
  }

  public override func mouseDragged(with event: NSEvent) {
    guard activeHandle == nil, let down = mouseDownEvent, let handle else { return }
    let dx = event.locationInWindow.x - down.locationInWindow.x
    let dy = event.locationInWindow.y - down.locationInWindow.y
    guard hypot(dx, dy) > 4.5 else { return }
    guard evaluatePreDragGate(for: event, in: window) else { return }
    ClayHoverTooltipController.shared.hideAll()
    beginNativeDrag(handle, event: down)
  }

  public override func mouseUp(with event: NSEvent) {
    let hadDown = mouseDownEvent != nil
    let wasSuppressed = suppressedDragForCurrentPress
    _ = evaluatePreDragGate(for: event, in: window)
    defer { mouseDownEvent = nil }
    if hadDown && !wasSuppressed && activeHandle == nil && event.clickCount == 2 {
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
    guard handle.isEnabled else { return }
    let item = handle.item
    if !preparedDragForCurrentPress {
      let origin = window?.convertPoint(toScreen: event.locationInWindow)
      if let context = handle.deliveryContext {
        guard context.prepareDrag(of: item, from: origin) else {
          suppressedDragForCurrentPress = true
          return
        }
      }
      preparedDragForCurrentPress = true
    }
    let urls = DeliveryEngine.shared.validFileURLs(for: item)
    guard urls.count == item.attachments.count else {
      suppressedDragForCurrentPress = true
      return
    }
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

    let delivery = DeliveryEngine.shared
    let generation = delivery.beginInternalDrag()
    guard delivery.isInternalDragSessionActive else { return }
    sourceWindow = window
    activeHandle = handle
    dropOnPetConfirmed = false
    draggedTrailingText = !urls.isEmpty && !text.isEmpty ? text : nil
    dragGeneration = generation
    let session = beginDraggingSession(with: [first] + attachments, event: event, source: self)
    session.animatesToStartingPositionsOnCancelOrFail = false
  }

  public func confirmDropOnPet() -> Bool {
    guard activeHandle != nil, dragGeneration == DeliveryEngine.shared.internalDragGeneration,
          DeliveryEngine.shared.isInternalDragSessionActive else { return false }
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
    let delivery = DeliveryEngine.shared
    let owned = dragGeneration == delivery.internalDragGeneration && delivery.isInternalDragSessionActive
    if let dragGeneration {
      delivery.releaseInternalDragInput(generation: dragGeneration)
      Task { await delivery.endInternalDrag(generation: dragGeneration) }
    }
    defer {
      activeHandle = nil
      sourceWindow = nil
      mouseDownEvent = nil
      dropOnPetConfirmed = false
      draggedTrailingText = nil
      dragGeneration = nil
    }
    guard let activeHandle, let generation = dragGeneration else { return }
    let id = activeHandle.item.id
    let frames = DeliveryEngine.ownWindowFrames
    let local = DeliveryEngine.localDropTarget(
      at: screenPoint, operation: owned ? operation : [], petBodyHit: dropOnPetConfirmed,
      internalReorder: sourceWindow is JaxBufferPanel && sourceWindow?.frame.contains(screenPoint) == true,
      ownWindowFrames: frames
    )
    activeHandle.onDragReorderEnded(id, screenPoint, local == .internalReorder)
    if local == .petBody { activeHandle.onDropOnPet(id) }
    guard local == nil else { return }

    let trailingText = draggedTrailingText
    let activation = activationID
    let layout = WindowListIPC.shared.screenLayoutRevision
    let itemRevision = activeHandle.item.updatedAtMs
    // A compatibility source has no domain ticket. Tie it to its mounted view,
    // the exact drag and the original card revision until the host supplies one.
    let sourceIsCurrent: @MainActor () -> Bool = { [weak self] in
      guard let self, self.activationID == activation, let live = self.handle else { return false }
      return live.item.id == id && live.item.updatedAtMs == itemRevision && live.isEnabled
        && delivery.internalDragGeneration == generation && WindowListIPC.shared.screenLayoutRevision == layout
    }
    Task { @MainActor in
      guard sourceIsCurrent() else { return }
      let classification = await delivery.classifyDropTargetAsync(
        at: screenPoint, operation: operation, petBodyHit: false, internalReorder: false, ownWindowFrames: frames
      )
      guard sourceIsCurrent() else { return }
      let target: DeliveryEngine.ExternalDropTarget?
      switch classification {
      case .externalApplication(let app): target = app
      case .desktop: target = nil
      case .cancelled, .internalPanel, .internalReorder, .petBody, .unknown: return
      }

      if let context = activeHandle.deliveryContext {
        guard let attempt = context.begin(for: activeHandle.item) else { return }
        let outcome: BufferTrailingTextOutcome
        if let trailingText, let target {
          context.onOutcome(attempt, .pending, screenPoint, target.localizedName)
          outcome = await delivery.deliverTrailingTextAfterFileDrop(
            text: trailingText, target: target, dropScreenPoint: screenPoint,
            attempt: attempt, store: context.store, currentActivationID: context.currentActivationID
          )
        } else {
          outcome = .notApplicable
        }
        guard context.store.isCurrentDeliveryAttempt(attempt, activationID: context.currentActivationID()) else { return }
        context.onOutcome(attempt, outcome, screenPoint, target?.localizedName)
        return
      }

      if let trailingText {
        guard let target else { return }
        let outcome = await delivery.pasteTrailingText(
          trailingText, target: target, at: screenPoint, isCurrent: sourceIsCurrent
        )
        // The old Boolean callback unconditionally reports a successful delivery.
        // It cannot safely represent pending, copied-only or cancelled text.
        guard outcome == .autoPasteDispatched, sourceIsCurrent() else { return }
      }
      if let detailed = activeHandle.onDeliveredExternallyAt {
        detailed(id, false, screenPoint, target?.localizedName)
      } else {
        activeHandle.onDeliveredExternally(id, false)
      }
    }
  }
}
