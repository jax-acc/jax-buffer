import BufferDomain
import Cocoa
import SwiftUI
import UniformTypeIdentifiers

@MainActor
struct BufferChargeDashboardView: View {
  enum Mode: Hashable { case workbench, belly }

  let module: BufferChargeCapabilityModule
  let context: CapabilityRuntimeContext

  @State private var mode: Mode = .workbench
  @State private var text = ""
  @State private var pending: [BufferAttachment] = []
  @State private var imports: Set<UUID> = []
  @State private var isDropTargeted = false
  @State private var pasteMonitor: Any?
  @State private var clearConfirmation: Task<Void, Never>?
  @State private var cardFrames: [String: CGRect] = [:]
  @State private var reorderTarget: ReorderTarget?
  @State private var tummyBounceScale: CGFloat = 1.0
  @FocusState private var composerFocused: Bool

  private var theme: ThemeController { context.themeController }
  private var displayedMode: Mode { module.snapshotMode ?? mode }
  private var hasDraft: Bool { !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !pending.isEmpty }

  var body: some View {
    VStack(alignment: .leading, spacing: ClayMetrics.itemSpacing) {
      controlBar
      if displayedMode == .workbench {
        if module.showAccessibilityTipForMixedDrop { mixedDropAccessibilityTip }
        composer
        workbench
      } else {
        belly
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .onDrop(of: [
      UTType.fileURL.identifier, UTType.image.identifier, UTType.utf8PlainText.identifier,
      NativeBufferDragHandleNSView.internalRowType.rawValue,
    ], isTargeted: $isDropTargeted) { providers in
      if DeliveryEngine.shared.isInternalDragActive {
        return displayedMode == .workbench && reorderTarget != nil
      }
      return acceptDrop(providers)
    }
    .onChange(of: mode) { _, _ in cancelClearConfirmation() }
    .onChange(of: module.bellyItems.isEmpty) { _, empty in
      if empty { cancelClearConfirmation() }
    }
    .onChange(of: module.bellyBounceRevision) { _, _ in
      withAnimation(.spring(response: 0.20, dampingFraction: 0.45)) {
        tummyBounceScale = 1.28
      }
      Task { @MainActor in
        try? await Task.sleep(for: .milliseconds(210))
        withAnimation(.spring(response: 0.26, dampingFraction: 0.68)) {
          tummyBounceScale = 1.0
        }
      }
    }
    .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { notification in
      guard let window = notification.object as? NSWindow, window === context.hostWindowProvider?() else { return }
      module.refreshAccessibilityStatus()
    }
    .onAppear {
      installPasteMonitor()
      context.presentWorkbench(module, visible: true)
    }
    .onDisappear {
      context.presentWorkbench(module, visible: false)
      if let pasteMonitor { NSEvent.removeMonitor(pasteMonitor) }
      pasteMonitor = nil
      cancelClearConfirmation()
      imports.removeAll()
      module.discardPendingAttachments(pending)
      pending = []
    }
  }

  private var mixedDropAccessibilityTip: some View {
    HStack(spacing: ClayMetrics.itemSpacing / 2) {
      Text("图文同拖自动补字需开启「辅助功能」，已将正文放入剪贴板")
        .font(ClayMetrics.fontSettingCaption)
        .foregroundStyle(theme.inkSecondary)
        .frame(maxWidth: .infinity, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
      ClayActionChip(title: "去开启", theme: theme, action: module.openAccessibilitySettings)
      ClayIconButton(theme: theme, tooltip: "关闭提示", action: { module.showAccessibilityTipForMixedDrop = false }) {
        Text("×")
          .font(ClayMetrics.fontBody)
          .foregroundStyle(theme.inkSecondary)
      }
    }
    .padding(ClayMetrics.itemSpacing)
    .background(theme.itemSurface, in: RoundedRectangle(cornerRadius: ClayMetrics.radiusSurface, style: .continuous))
  }

  private var controlBar: some View {
    HStack(spacing: 8) {
      modeSegmentedControl
      Spacer(minLength: 0)
      if displayedMode == .workbench {
        ClayActionChip(
          title: "粘贴",
          theme: theme,
          tooltip: "把当前剪贴板里的文字、截图或文件一键存成能量卡",
          action: paste
        )
        HStack(spacing: 5) {
          Text("自动吞")
            .font(ClayMetrics.fontSettingCaption)
            .foregroundStyle(theme.inkSecondary)
            .fixedSize()
          ClayToggle(isOn: Binding(
            get: { module.autoSwallowAfterDelivery },
            set: { module.autoSwallowAfterDelivery = $0 }
          ), theme: theme)
          .accessibilityLabel("自动吞")
          .accessibilityValue(module.autoSwallowAfterDelivery ? "已开启" : "已关闭")
        }
        .clayHoverTooltip("拖出投递后自动飞进奶蛙肚皮收纳", theme: theme)
      } else if !module.bellyItems.isEmpty {
        Button(action: confirmClear) {
          HStack(spacing: 4) {
            ClaySweepIcon(theme: theme, size: 13)
            Text(clearConfirmation == nil ? "清空肚皮" : "确认清空？")
              .font(ClayMetrics.fontSegment)
              .foregroundStyle(clearConfirmation != nil ? theme.onAccentText : theme.destructiveWarm)
          }
          .padding(.horizontal, 9)
          .padding(.vertical, 5)
          .background(
            clearConfirmation != nil ? theme.destructiveWarm : theme.controlTrackSurface,
            in: RoundedRectangle(cornerRadius: ClayMetrics.radiusSurface, style: .continuous)
          )
        }
        .buttonStyle(.clayPlain)
        .focusEffectDisabled()
        .clayHoverTooltip(
          clearConfirmation == nil ? "清空奶蛙肚皮里已收纳的全部卡片（需二次确认）" : "再次点击将永久清空肚皮里的所有卡片",
          theme: theme
        )
      }
    }
  }

  private var modeSegmentedControl: some View {
    HStack(spacing: 2) {
      modeSegmentButton(
        target: .workbench,
        label: countLabel("工作台", count: module.canvasItems.count),
        tooltip: "待投递的能量卡，可直接拖到其他应用输入框投递"
      ) { isActive in
        ClayChargeSparkIcon(theme: theme, active: isActive, size: 14)
      }
      modeSegmentButton(
        target: .belly,
        label: countLabel("肚皮", count: module.bellyItems.count),
        tooltip: "已收进奶蛙肚皮的卡片，拎起摇一摇奶蛙可吐回最近一张"
      ) { isActive in
        ClayFrogTummyIcon(theme: theme, active: isActive, hasItems: !module.bellyItems.isEmpty, size: 15)
          .scaleEffect(tummyBounceScale)
      }
    }
    .padding(2.5)
    .background(
      theme.controlTrackSurface,
      in: RoundedRectangle(cornerRadius: ClayMetrics.radiusSurface, style: .continuous)
    )
  }

  private func modeSegmentButton<Icon: View>(
    target: Mode,
    label: String,
    tooltip: String,
    @ViewBuilder icon: (Bool) -> Icon
  ) -> some View {
    let active = (displayedMode == target)
    return Button {
      mode = target
    } label: {
      HStack(spacing: 4) {
        icon(active)
        Text(label)
          .font(ClayMetrics.fontSegment)
          .monospacedDigit()
          .foregroundStyle(active ? (theme.isDark ? theme.accentPrimary : theme.inkPrimary) : theme.inkSecondary)
          .lineLimit(1)
          .fixedSize()
      }
      .padding(.horizontal, 8)
      .padding(.vertical, 4.5)
      .background(
        RoundedRectangle(cornerRadius: ClayMetrics.radiusSegment, style: .continuous)
          .fill(active ? theme.activeWashSurface : Color.clear)
      )
      .animation(.easeOut(duration: 0.14), value: active)
    }
    .buttonStyle(.clayPlain)
    .focusEffectDisabled()
    .clayHoverTooltip(tooltip, theme: theme)
  }

  private func countLabel(_ label: String, count: Int) -> String {
    count == 0 ? label : "\(label) (\(count))"
  }

  private var composer: some View {
    let targeted = isDropTargeted && !DeliveryEngine.shared.isInternalDragActive
    return VStack(alignment: .leading, spacing: ClayMetrics.itemSpacing) {
      HStack(spacing: ClayMetrics.itemSpacing) {
        Circle()
          .fill(composerFocused || hasDraft ? theme.accentPrimary : theme.inkFaint)
          .frame(width: 6, height: 6)
          .animation(.easeOut(duration: 0.16), value: composerFocused || hasDraft)
          .accessibilityHidden(true)

        ZStack(alignment: .leading) {
          if text.isEmpty {
            Text(pending.isEmpty ? "记一句想法、粘贴截图，或直接拖文件进来…" : "补一句正文")
              .font(ClayMetrics.fontBody)
              .foregroundStyle(theme.inkMuted)
              .lineLimit(1)
              .allowsHitTesting(false)
              .accessibilityHidden(true)
          }
          TextField("", text: $text)
            .textFieldStyle(.plain)
            .focusEffectDisabled()
            .font(ClayMetrics.fontBody)
            .foregroundStyle(theme.inkPrimary)
            .tint(theme.accentPrimary)
            .focused($composerFocused)
            .accessibilityLabel("卡片正文")
            .onSubmit(submit)
        }
        ClayIconButton(theme: theme, tooltip: "添加图片或文件", action: openFiles) {
          ClayPaperclipIcon(theme: theme, size: 14)
        }
        if hasDraft {
          ClayActionChip(
            title: "存入",
            theme: theme,
            primary: true,
            tooltip: "生成一张新的充能卡片（按回车也可快速存入）",
            action: submit
          )
          .disabled(!imports.isEmpty)
          .transition(.scale(scale: 0.88).combined(with: .opacity))
        }
      }
      if !pending.isEmpty {
        attachmentRow(pending) { attachment in
          module.discardPendingAttachments([attachment])
          pending.removeAll { $0.id == attachment.id }
        }
      }
      if targeted {
        HStack(spacing: 5) {
          ClayChargeSparkIcon(theme: theme, active: true, size: 13)
          Text("松手收进充能工作台，奶蛙帮你守着")
            .font(ClayMetrics.fontSettingCaption)
            .foregroundStyle(theme.isDark ? theme.accentPrimary : theme.inkPrimary)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
          theme.activeWashSurface,
          in: RoundedRectangle(cornerRadius: ClayMetrics.radiusSegment, style: .continuous)
        )
        .transition(.opacity.combined(with: .scale(scale: 0.97)))
      }
    }
    .padding(ClayMetrics.itemPadding)
    .background(composerFocused ? theme.inputFocusSurface : theme.inputSurface, in: surface)
    .overlay {
      if targeted {
        surface
          .strokeBorder(theme.accentPrimary, style: StrokeStyle(lineWidth: 1.5, dash: [5, 3]))
          .allowsHitTesting(false)
      }
    }
    .animation(.easeOut(duration: 0.16), value: targeted)
    .animation(.easeOut(duration: 0.16), value: hasDraft)
  }

  private var workbench: some View {
    VStack(alignment: .leading, spacing: ClayMetrics.itemSpacing) {
      if module.canvasItems.isEmpty {
        emptyState(
          "工作台还是空的",
          detail: "把文件或截图直接拖给桌上的奶蛙，或在上方记一条；卡片拖进任意输入框即投递，点小蛙或拖给奶蛙即收进肚皮"
        )
      } else {
        ForEach(module.canvasItems) { item in
          BufferChargeCardView(
            module: module,
            context: context,
            item: item,
            onDragMoved: updateReorderTarget,
            onDragEnded: finishReorder
          )
          .transition(.asymmetric(
            insertion: .opacity.combined(with: .move(edge: .top)),
            removal: .opacity.combined(with: .scale(scale: 0.95))
          ))
          .background {
            GeometryReader { geometry in
              Color.clear.preference(key: CardFrames.self, value: [item.id: geometry.frame(in: .global)])
            }
          }
          .overlay(alignment: reorderTarget?.before == true ? .top : .bottom) {
            if reorderTarget?.id == item.id {
              Capsule().fill(theme.accentPrimary).frame(height: 2).allowsHitTesting(false)
            }
          }
        }
      }
    }
    .onPreferenceChange(CardFrames.self) { cardFrames = $0 }
    .animation(
      module.snapshotMode == nil ? .spring(response: 0.25, dampingFraction: 0.86) : nil,
      value: module.canvasItems.map(\.id)
    )
  }

  private var bellyStatusCopy: String {
    switch module.bellyFullnessTier {
    case .empty:
      return "奶蛙肚皮空空的，把用完的卡片拖给它就会收进来"
    case .cozy:
      return "肚皮暖乎乎的（\(module.bellyItems.count) 张）· 拎起摇三下奶蛙可吐回最近一张"
    case .snug:
      return "肚皮快塞成小仓库啦（\(module.bellyItems.count) 张）· 拎起摇三下可吐回，不用时可清空"
    case .stuffed:
      return "肚皮撑得圆溜溜（\(module.bellyItems.count) 张）· 摇一摇吐回或顺手清理一下吧"
    }
  }

  private var belly: some View {
    VStack(alignment: .leading, spacing: ClayMetrics.itemSpacing) {
      if module.bellyItems.isEmpty {
        emptyState("奶蛙肚皮空空的，把用完的卡片拖给它就会收进来")
      } else {
        Text(bellyStatusCopy)
          .font(ClayMetrics.fontSettingCaption)
          .foregroundStyle(theme.inkMuted)
          .padding(.horizontal, 2)
          .padding(.vertical, 4)
        ForEach(module.bellyItems) { item in
          HStack(alignment: .top, spacing: ClayMetrics.itemSpacing) {
            VStack(alignment: .leading, spacing: ClayMetrics.itemSpacing) {
              if !item.text.isEmpty {
                Text(item.text)
                  .font(ClayMetrics.fontBody)
                  .foregroundStyle(theme.inkPrimary)
                  .fixedSize(horizontal: false, vertical: true)
              }
              if !item.attachments.isEmpty { attachmentRow(item.attachments) }
              Text(Self.relativeTime(item.updatedAtMs))
                .font(ClayMetrics.fontMonoMeta)
                .foregroundStyle(theme.inkMuted)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 4) {
              Button {
                let targetPt = NSEvent.mouseLocation
                module.restoreCardFromBelly(itemId: item.id, targetScreenPoint: targetPt)
              } label: {
                HStack(spacing: 3.5) {
                  ClaySpitBackIcon(theme: theme, size: 14)
                  Text("吐回")
                    .font(ClayMetrics.fontSegment)
                    .foregroundStyle(theme.inkPrimary)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 4.5)
                .background(
                  theme.controlTrackSurface,
                  in: RoundedRectangle(cornerRadius: ClayMetrics.radiusSegment, style: .continuous)
                )
              }
              .buttonStyle(.clayPlain)
              .focusEffectDisabled()
              .clayHoverTooltip("让奶蛙把这张卡片噗地吐回工作台顶部", theme: theme)

              ClayIconButton(theme: theme, tooltip: "永久删除", action: { module.permanentlyDeleteCard(itemId: item.id) }) {
                ClayTrashCanIcon(theme: theme, size: 15)
              }
            }
          }
          .padding(ClayMetrics.itemPadding)
          .background(theme.itemSurface, in: surface)
          .transition(.asymmetric(
            insertion: .opacity.combined(with: .move(edge: .top)),
            removal: .opacity.combined(with: .scale(scale: 0.95))
          ))
        }
      }
    }
    .animation(
      module.snapshotMode == nil ? .spring(response: 0.25, dampingFraction: 0.86) : nil,
      value: module.bellyItems.map(\.id)
    )
  }

  private var surface: RoundedRectangle { RoundedRectangle(cornerRadius: ClayMetrics.radiusSurface, style: .continuous) }

  private func emptyState(_ title: String, detail: String? = nil) -> some View {
    VStack(spacing: ClayMetrics.itemSpacing) {
      Text(title).font(ClayMetrics.fontBody).foregroundStyle(theme.inkPrimary)
      if let detail {
        Text(detail).font(ClayMetrics.fontSettingCaption).foregroundStyle(theme.inkMuted)
      }
    }
    .multilineTextAlignment(.center)
    .frame(maxWidth: .infinity)
    .padding(ClayMetrics.itemPadding)
    .background(theme.itemSurface, in: surface)
  }

  private func attachmentRow(_ attachments: [BufferAttachment], onDelete: ((BufferAttachment) -> Void)? = nil) -> some View {
    BufferChargeAttachmentRow(attachments: attachments, context: context, onDelete: onDelete)
  }

  private func submit() {
    guard imports.isEmpty, module.commitComposedCard(text: text, pendingAttachments: pending) != nil else { return }
    text = ""
    pending = []
  }

  private func openFiles() {
    let panel = NSOpenPanel()
    panel.canChooseDirectories = false
    panel.allowsMultipleSelection = true
    let activationID = module.activationID
    let consume: (NSApplication.ModalResponse) -> Void = { response in
      guard response == .OK, module.activationID == activationID else { return }
      attachToDraft(files: panel.urls, images: [])
    }
    if let window = context.hostWindowProvider?() {
      panel.beginSheetModal(for: window, completionHandler: consume)
    } else {
      consume(panel.runModal())
    }
  }

  private func paste() {
    if !composerFocused || !pasteAttachments() { _ = module.ingestFromPasteboard() }
  }

  private func pasteAttachments() -> Bool {
    let (files, data) = BufferChargeCapabilityModule.pasteboardFilesAndImage(.general)
    return attachToDraft(files: files, images: data.map { [$0] } ?? [])
  }

  @discardableResult
  private func attachToDraft(files: [URL], images: [Data]) -> Bool {
    let id = UUID()
    let accepted = module.stageAttachments(files: files, images: images, onFinish: { imports.remove(id) }) {
      guard imports.contains(id) else { return false }
      pending += $0
      return true
    }
    if accepted { imports.insert(id) }
    return accepted
  }

  private func installPasteMonitor() {
    guard pasteMonitor == nil else { return }
    pasteMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
      let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
      guard event.window != nil, event.window === context.hostWindowProvider?(),
            displayedMode == .workbench, composerFocused, modifiers == .command,
            event.charactersIgnoringModifiers?.lowercased() == "v", pasteAttachments() else { return event }
      return nil
    }
  }

  private func acceptDrop(_ providers: [NSItemProvider]) -> Bool {
    let rowType = NativeBufferDragHandleNSView.internalRowType.rawValue
    guard !providers.isEmpty, !providers.contains(where: { $0.registeredTypeIdentifiers.contains(rowType) }),
          !DeliveryEngine.shared.isInternalDragActive, let activationID = module.activationID else { return false }
    mode = .workbench
    cancelClearConfirmation()
    Task { @MainActor in
      var files: [URL] = []
      var texts: [String] = []
      var images: [Data] = []
      for provider in providers {
        if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
          if let url = await Self.loadFileURL(provider) { files.append(url) }
        } else if let imageType = provider.registeredTypeIdentifiers.first(where: { UTType($0)?.conforms(to: .image) == true }) {
          if let image = try? await provider.loadData(forType: imageType) { images.append(image) }
        } else if let data = try? await provider.loadData(forType: UTType.utf8PlainText.identifier),
                  let string = String(data: data, encoding: .utf8) {
          texts.append(string)
        }
      }
      guard module.activationID == activationID, !DeliveryEngine.shared.isInternalDragActive else { return }
      _ = module.enqueueDrop(text: texts.joined(separator: "\n"), fileURLs: files, images: images, fromDesktopPet: false)
    }
    return true
  }

  private static func loadFileURL(_ provider: NSItemProvider) async -> URL? {
    await withCheckedContinuation { continuation in
      provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier) { item, _ in
        let url = item as? URL ?? (item as? Data).flatMap { URL(dataRepresentation: $0, relativeTo: nil) }
        continuation.resume(returning: url)
      }
    }
  }

  private func confirmClear() {
    if clearConfirmation != nil {
      cancelClearConfirmation()
      module.emptyBelly()
    } else {
      clearConfirmation = Task {
        do { try await Task.sleep(for: .seconds(3)) } catch { return }
        clearConfirmation = nil
      }
    }
  }

  private func cancelClearConfirmation() {
    clearConfirmation?.cancel()
    clearConfirmation = nil
  }

  private struct ReorderTarget: Equatable {
    let id: String
    let before: Bool
  }

  private struct CardFrames: PreferenceKey {
    static let defaultValue: [String: CGRect] = [:]
    static func reduce(value: inout [String: CGRect], nextValue: () -> [String: CGRect]) {
      value.merge(nextValue(), uniquingKeysWith: { _, next in next })
    }
  }

  private func target(at screenPoint: NSPoint) -> ReorderTarget? {
    guard let window = context.hostWindowProvider?(), let content = window.contentView,
          window.frame.contains(screenPoint) else { return nil }
    let point = content.convert(window.convertPoint(fromScreen: screenPoint), from: nil)
    let x = point.x
    let y = content.isFlipped ? point.y : content.bounds.height - point.y
    let sorted = cardFrames.sorted { $0.value.minY < $1.value.minY }
    guard let first = sorted.first?.value, let last = sorted.last?.value,
          (first.minX...first.maxX).contains(x), y >= first.minY, y <= last.maxY else { return nil }
    if let next = sorted.first(where: { y < $0.value.midY }) {
      return ReorderTarget(id: next.key, before: true)
    }
    return sorted.last.map { ReorderTarget(id: $0.key, before: false) }
  }

  private func updateReorderTarget(_ itemId: String, _ screenPoint: NSPoint) {
    reorderTarget = target(at: screenPoint)
  }

  private func finishReorder(_ itemId: String, _ screenPoint: NSPoint, _ committed: Bool) {
    defer { reorderTarget = nil }
    guard committed, let target = target(at: screenPoint), target.id != itemId else { return }
    var ids = module.canvasItems.map(\.id).filter { $0 != itemId }
    guard let index = ids.firstIndex(of: target.id) else { return }
    ids.insert(itemId, at: target.before ? index : index + 1)
    module.reorderCards(orderedIds: ids)
  }

  static func relativeTime(_ milliseconds: Int64) -> String {
    let elapsedSec = Int(Date().timeIntervalSince1970 - Double(milliseconds) / 1000.0)
    if abs(elapsedSec) < 60 { return "刚刚" }
    if elapsedSec < 0 {
      let mins = max(1, (-elapsedSec) / 60)
      return "\(mins) 分钟后"
    }
    let mins = elapsedSec / 60
    if mins < 60 { return "\(mins) 分钟前" }
    let hours = mins / 60
    if hours < 24 { return "\(hours) 小时前" }
    let days = hours / 24
    if days == 1 { return "昨天" }
    if days < 30 { return "\(days) 天前" }
    let months = days / 30
    if months < 12 { return "\(months) 个月前" }
    return "\(days / 365) 年前"
  }
}

@MainActor
private extension NSItemProvider {
  func loadData(forType identifier: String) async throws -> Data? {
    try await withCheckedThrowingContinuation { continuation in
      loadDataRepresentation(forTypeIdentifier: identifier) { data, error in
        if let error { continuation.resume(throwing: error) }
        else { continuation.resume(returning: data) }
      }
    }
  }
}

@MainActor
private struct BufferChargeCardView: View {
  let module: BufferChargeCapabilityModule
  let context: CapabilityRuntimeContext
  let item: BufferItem
  let onDragMoved: (String, NSPoint) -> Void
  let onDragEnded: (String, NSPoint, Bool) -> Void

  @State private var isEditing = false
  @State private var editText = ""
  @State private var hovered = false
  @State private var copied = false
  @State private var stampScale: CGFloat = 1.0
  @State private var editorKeyMonitor: Any?
  @FocusState private var editorFocused: Bool

  private var theme: ThemeController { context.themeController }
  private var surface: RoundedRectangle { RoundedRectangle(cornerRadius: ClayMetrics.radiusSurface, style: .continuous) }
  private var isHighlighted: Bool {
    module.lastHighlightedItemId == item.id
      || module.lastCreatedItemId == item.id
      || module.lastDeliveredItemId == item.id
  }

  var body: some View {
    VStack(alignment: .leading, spacing: ClayMetrics.itemSpacing) {
      if isEditing {
        TextField("正文", text: $editText, axis: .vertical)
          .textFieldStyle(.plain)
          .focusEffectDisabled()
          .font(ClayMetrics.fontBody)
          .foregroundStyle(theme.inkPrimary)
          .tint(theme.accentPrimary)
          .focused($editorFocused)
          .onSubmit(saveEdit)
          .onExitCommand { isEditing = false }
          .onAppear {
            editorFocused = true
            installEditorKeyMonitor()
          }
          .onDisappear {
            if let editorKeyMonitor { NSEvent.removeMonitor(editorKeyMonitor) }
            editorKeyMonitor = nil
          }
      } else if !item.text.isEmpty {
        Text(item.text)
          .font(ClayMetrics.fontBody)
          .foregroundStyle(theme.inkPrimary)
          .fixedSize(horizontal: false, vertical: true)
          .frame(maxWidth: .infinity, alignment: .leading)
          .allowsHitTesting(false)
      }
      if !item.attachments.isEmpty {
        BufferChargeAttachmentRow(attachments: item.attachments, context: context) { attachment in
          module.removeAttachment(fromItemId: item.id, attachmentId: attachment.id)
        }
      }
      HStack(spacing: 5) {
        HStack(spacing: 5) {
          if item.lifecycle == .sent {
            ClayDeliveredDartIcon(theme: theme, size: 13)
              .scaleEffect(stampScale)
              .clayHoverTooltip("已投递 \(item.sentCount) 次（可再次拖出投递）", theme: theme)
          } else {
            Circle().fill(theme.accentPrimary).frame(width: 5, height: 5)
              .accessibilityHidden(true)
          }
          Text(item.lifecycle == .staged ? "待发" : "已投递 \(item.sentCount)次").fixedSize()
          Text("· \(BufferChargeDashboardView.relativeTime(item.updatedAtMs))")
            .lineLimit(1)
        }
        .allowsHitTesting(false)

        Spacer(minLength: 0)

        if hovered && !isEditing {
          HStack(spacing: 4) {
            ClayIconButton(
              theme: theme,
              tooltip: copied ? "已复制到剪贴板" : "复制（也可直接按住卡片拖进其他应用输入框）",
              action: copyCard
            ) {
              if copied {
                Image(systemName: "checkmark")
                  .font(.system(size: 11, weight: .semibold))
                  .foregroundStyle(theme.accentPrimary)
              } else {
                ClayCopySheetsIcon(theme: theme, size: 14)
              }
            }
            ClayIconButton(
              theme: theme,
              tooltip: "喂进奶蛙肚皮收纳",
              action: {
                module.swallowCard(
                  itemId: item.id,
                  source: "充能卡片",
                  launchFromScreenPoint: NSEvent.mouseLocation
                )
              }
            ) {
              ClayFeedFrogIcon(theme: theme, size: 15)
            }
          }
          .transition(.opacity.combined(with: .scale(scale: 0.92)))
        }
      }
      .font(ClayMetrics.fontMonoMeta)
      .foregroundStyle(theme.inkMuted)
    }
    .padding(ClayMetrics.itemPadding)
    .background {
      surface.fill(hovered ? theme.itemHoverSurface : theme.itemSurface)
        .allowsHitTesting(false)
    }
    .background { if !isEditing { dragHandle } }
    .overlay {
      if isHighlighted {
        surface.strokeBorder(theme.accentPrimary, lineWidth: 1.5).allowsHitTesting(false)
      }
    }
    .animation(.easeOut(duration: 0.14), value: hovered)
    .animation(.easeOut(duration: 0.22), value: isHighlighted)
    .onChange(of: module.deliveredStampRevision) { _, _ in
      guard module.lastDeliveredItemId == item.id else { return }
      stampScale = 1.48
      withAnimation(.spring(response: 0.28, dampingFraction: 0.52)) {
        stampScale = 1.0
      }
    }
    .onHover { hovered = $0 }
    .contextMenu {
      Button("复制内容", action: copyCard)
      Button("编辑正文", action: beginEdit)
      Button("喂进肚皮") {
        module.swallowCard(
          itemId: item.id,
          source: "充能卡片菜单",
          launchFromScreenPoint: NSEvent.mouseLocation
        )
      }
    }
  }

  private var dragHandle: some View {
    let activationID = module.activationID
    return NativeBufferDragHandle(
      item: item,
      theme: theme.activeTheme,
      onDoubleClick: beginEdit,
      onSwallowFromMenu: {
        module.swallowCard(
          itemId: item.id,
          source: "充能卡片菜单",
          launchFromScreenPoint: NSEvent.mouseLocation
        )
      },
      onDragReorderMoved: onDragMoved,
      onDragReorderEnded: { id, point, committed in
        onDragEnded(id, point, committed && module.activationID == activationID)
      },
      onDropOnPet: { id in
        guard module.activationID == activationID else { return }
        module.swallowCard(itemId: id, source: "桌面拖拽", launchFromScreenPoint: NSEvent.mouseLocation)
      },
      onDeliveredExternally: { id, needsAccessibilityForText in
        guard module.activationID == activationID else { return }
        module.markCardDeliveredExternally(itemId: id, needsAccessibilityForText: needsAccessibilityForText)
      },
      onDeliveredExternallyAt: { id, needsAccessibilityForText, dropScreenPoint, targetAppName in
        guard module.activationID == activationID else { return }
        let sourcePt = context.hostWindowProvider?()?.frame.origin.applying(
          CGAffineTransform(translationX: 160, y: 260)
        )
        module.markCardDeliveredExternally(
          itemId: id,
          needsAccessibilityForText: needsAccessibilityForText,
          dropScreenPoint: dropScreenPoint,
          targetAppName: targetAppName,
          sourceCardScreenPoint: sourcePt
        )
      },
      deliveryContext: module.deliveryContext(source: context.hostWindowProvider?()?.frame.origin.applying(
        CGAffineTransform(translationX: 160, y: 260)))
    )
    .accessibilityHidden(true)
  }

  private func copyCard() {
    DeliveryEngine.shared.copyItemToPasteboard(item)
    copied = true
    Task { @MainActor in
      try? await Task.sleep(for: .milliseconds(1200))
      copied = false
    }
  }

  private func installEditorKeyMonitor() {
    guard editorKeyMonitor == nil else { return }
    editorKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
      guard editorFocused, let window = event.window, window === context.hostWindowProvider?(),
            (window.firstResponder as? NSTextView)?.hasMarkedText() != true else { return event }
      switch event.keyCode {
      case 36, 76: saveEdit()
      case 53: isEditing = false
      default: return event
      }
      return nil
    }
  }

  private func beginEdit() {
    editText = item.text
    isEditing = true
  }

  private func saveEdit() {
    guard isEditing else { return }
    isEditing = false
    module.updateCardText(itemId: item.id, text: editText)
  }
}

@MainActor
private struct BufferChargeAttachmentRow: View {
  let attachments: [BufferAttachment]
  let context: CapabilityRuntimeContext
  var onDelete: ((BufferAttachment) -> Void)?

  var body: some View {
    ViewThatFits(in: .horizontal) {
      chips.fixedSize(horizontal: true, vertical: false)
      ScrollView(.horizontal) {
        chips
      }
      .scrollIndicators(.hidden)
    }
  }

  private var chips: some View {
    HStack(spacing: 5) {
      ForEach(Array(attachments.enumerated()), id: \.element.id) { index, attachment in
        ClayAttachmentChip(
          attachment: attachment, theme: context.themeController,
          onPreview: {
            AttachmentQuickLookController.shared.preview(
              attachments: attachments, selectedIndex: index, hostWindow: context.hostWindowProvider?()
            )
          },
          onDelete: onDelete.map { remove in { remove(attachment) } }
        )
      }
    }
  }
}

// Shared by the diagnostic and the offscreen layout tests. Callers supply an isolated directory.
@MainActor
enum BufferChargeSnapshotFixtures {
  static func seed(
    module: BufferChargeCapabilityModule, in directory: URL, iconData: () -> Data? = bundledIconData
  ) -> Bool {
    let file = directory.appendingPathComponent("读书会提纲.txt")
    do {
      try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
      try Data("周五读书会：准备讨论的三个问题。".utf8).write(to: file)
    } catch { return false }
    defer { try? FileManager.default.removeItem(at: file) }

    guard let delivered = module.createCard(text: "周五读书会改到下午三点，记得带上最近读完的那本书。", pendingAttachments: []),
          let swallowed = module.createCard(text: "上周的会议纪要已整理归档。", pendingAttachments: []) else { return false }
    module.store?.markItemDelivered(itemId: delivered.id)
    module.store?.swallowItems(ids: [swallowed.id])
    guard let fileAttachment = module.ingestPendingFiles([file]).first else { return false }
    guard let data = iconData() ?? fallbackPNG(), let imageAttachment = module.ingestPendingImageData(data) else {
      module.discardPendingAttachments([fileAttachment])
      return false
    }
    let attachments = [imageAttachment, fileAttachment]
    if module.createCard(text: "把读书会的提纲和封面一起发给小组。", pendingAttachments: attachments) != nil {
      return true
    }
    module.discardPendingAttachments(attachments)
    return false
  }

  nonisolated private static func bundledIconData() -> Data? {
    guard let url = AssetRootLocator.shared?.brand else { return nil }
    return try? Data(contentsOf: url)
  }

  private static func fallbackPNG() -> Data? {
    guard let bitmap = NSBitmapImageRep(
      bitmapDataPlanes: nil, pixelsWide: 32, pixelsHigh: 32, bitsPerSample: 8, samplesPerPixel: 3,
      hasAlpha: false, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
    ), let pixels = bitmap.bitmapData else { return nil }
    memset(pixels, 0xB0, bitmap.bytesPerPlane)
    return bitmap.representation(using: .png, properties: [:])
  }
}
