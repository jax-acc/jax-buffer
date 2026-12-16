import AppKit
import BufferDomain
import PetCore
import SwiftUI
import UniformTypeIdentifiers

// MARK: - 1. Buffer 充能 Level-2 Hover Flyout (Browse, Quick-Add, Copy, Swallow, Spit & Real Drag-Out Delivery)

@MainActor
struct BufferChargeQuickFlyoutView: View {
  enum Mode: Hashable { case workbench, belly }

  let module: BufferChargeCapabilityModule
  let context: CapabilityRuntimeContext
  let onDismissAll: @MainActor () -> Void
  let onInteract: @MainActor () -> Void

  @Environment(\.quickFlyoutIsActive) private var isFlyoutActive
  @Environment(\.quickFlyoutEditingChanged) private var onEditingChanged
  @State private var mode: Mode = (NaiwaQuickMenuStateStore.shared.state.lastBufferFlyoutMode == "belly") ? .belly : .workbench
  @State private var draft: String = ""
  @State private var pending: [BufferAttachment] = []
  @State private var imports: Set<UUID> = []
  @State private var isDropTargeted: Bool = false
  @State private var pasteMonitor: Any? = nil
  @State private var clearConfirmation: Task<Void, Never>? = nil
  @State private var editingItemId: String? = nil
  @State private var feedback: String? = nil
  @State private var copiedItemId: String? = nil
  @State private var tummyBounceScale: CGFloat = 1.0
  @SwiftUI.FocusState private var inputFocused: Bool

  private var theme: ThemeController { context.themeController }
  private var hasDraft: Bool { !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !pending.isEmpty }

  var body: some View {
    VStack(alignment: .leading, spacing: 6.5) {
      headerRow
      modeAndQuickBar
      if mode == .workbench {
        if module.showAccessibilityTipForMixedDrop {
          mixedDropAccessibilityTip
        }
        quickComposerRow
        workbenchList
      } else {
        bellyList
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    .onDrop(of: [
      UTType.fileURL.identifier,
      UTType.image.identifier,
      UTType.utf8PlainText.identifier,
      NativeBufferDragHandleNSView.internalRowType.rawValue,
    ], isTargeted: $isDropTargeted) { providers in
      if DeliveryEngine.shared.isInternalDragActive {
        return false
      }
      return acceptDrop(providers)
    }
    .animation(.spring(response: 0.25, dampingFraction: 0.84), value: module.canvasItems.map(\.id))
    .animation(.spring(response: 0.25, dampingFraction: 0.84), value: module.bellyItems.map(\.id))
    .animation(.easeOut(duration: 0.14), value: pending.map(\.id))
    .onChange(of: module.bellyBounceRevision) { _, _ in
      withAnimation(.spring(response: 0.20, dampingFraction: 0.45)) {
        tummyBounceScale = 1.26
      }
      Task { @MainActor in
        try? await Task.sleep(for: .milliseconds(210))
        withAnimation(.spring(response: 0.25, dampingFraction: 0.70)) {
          tummyBounceScale = 1.0
        }
      }
    }
    .onChange(of: inputFocused) { _, focused in
      if focused { onInteract() }
    }
    .onChange(of: mode) { _, next in
      cancelClearConfirmation()
      if next != .workbench {
        editingItemId = nil
        onEditingChanged?(false)
      }
      NaiwaQuickMenuStateStore.shared.saveBufferFlyoutMode(next == .belly ? "belly" : "workbench")
    }
    .onChange(of: module.bellyItems.isEmpty) { _, empty in
      if empty { cancelClearConfirmation() }
    }
    .onChange(of: editingItemId) { _, next in
      onEditingChanged?(next != nil)
    }
    .onChange(of: isFlyoutActive) { _, active in
      if active {
        module.refreshAccessibilityStatus()
        let saved: Mode = (NaiwaQuickMenuStateStore.shared.state.lastBufferFlyoutMode == "belly") ? .belly : .workbench
        if mode != saved { mode = saved }
      } else {
        if inputFocused { inputFocused = false }
        if editingItemId != nil {
          editingItemId = nil
          onEditingChanged?(false)
        }
        cancelClearConfirmation()
      }
    }
    .onAppear {
      installPasteMonitor()
      module.refreshAccessibilityStatus()
    }
    .onDisappear {
      if let pasteMonitor { NSEvent.removeMonitor(pasteMonitor) }
      pasteMonitor = nil
      cancelClearConfirmation()
      onEditingChanged?(false)
      imports.removeAll()
      module.discardPendingAttachments(pending)
      pending = []
    }
  }

  private var mixedDropAccessibilityTip: some View {
    HStack(spacing: 5) {
      Text("图文同拖补字需「辅助功能」，正文已入剪贴板")
        .font(.system(size: 10, weight: .regular))
        .foregroundStyle(theme.inkSecondary)
        .lineLimit(2)
        .frame(maxWidth: .infinity, alignment: .leading)
      Button {
        onInteract()
        module.openAccessibilitySettings()
      } label: {
        Text("去开启")
          .font(.system(size: 10, weight: .semibold))
          .foregroundStyle(theme.isDark ? theme.accentPrimary : theme.inkPrimary)
          .padding(.horizontal, 6)
          .padding(.vertical, 2.5)
          .background(theme.activeWashSurface, in: RoundedRectangle(cornerRadius: ClayMetrics.radiusSegment, style: .continuous))
      }
      .buttonStyle(.clayPlain)
      .focusEffectDisabled()
      Button {
        onInteract()
        module.showAccessibilityTipForMixedDrop = false
      } label: {
        Text("×")
          .font(.system(size: 11, weight: .semibold))
          .foregroundStyle(theme.inkMuted)
          .frame(width: 18, height: 18)
      }
      .buttonStyle(.clayPlain)
      .focusEffectDisabled()
    }
    .padding(.horizontal, 8)
    .padding(.vertical, 5)
    .background(theme.itemSurface, in: RoundedRectangle(cornerRadius: ClayMetrics.radiusSurface, style: .continuous))
  }

  private var headerRow: some View {
    HStack(spacing: 6) {
      if let img = ClayPropAssetCache.image(relativePath: "props/buffer_charge_card.png") {
        Image(nsImage: img)
          .resizable()
          .interpolation(.high)
          .aspectRatio(contentMode: .fit)
          .frame(width: 17, height: 17)
      } else {
        Image(systemName: "bolt.fill")
          .font(.system(size: 12, weight: .semibold))
          .foregroundStyle(theme.accentPrimary)
      }
      Text("Buffer 充能")
        .font(ClayMetrics.fontSubTitle)
        .foregroundStyle(theme.inkPrimary)
        .lineLimit(1)
      Spacer(minLength: 4)
      Button {
        onDismissAll()
        context.onExpandMainWindowToRoute?(PetHubRouteId.bufferCharge)
      } label: {
        HStack(spacing: 3) {
          Text("工作台")
            .font(ClayMetrics.fontTag)
          Image(systemName: "arrow.up.right")
            .font(.system(size: 8.5, weight: .semibold))
        }
        .foregroundStyle(theme.isDark ? theme.accentPrimary : theme.inkPrimary)
        .padding(.horizontal, 7)
        .padding(.vertical, 3)
        .background(theme.activeWashSurface, in: RoundedRectangle(cornerRadius: ClayMetrics.radiusSegment, style: .continuous))
      }
      .buttonStyle(.clayPlain)
      .focusEffectDisabled()
      .clayHoverTooltip("展开完整充能工作台与大画布视图", theme: theme)
      ClayFlyoutCloseButton(theme: theme)
    }
  }

  private var modeAndQuickBar: some View {
    HStack(spacing: 5) {
      HStack(spacing: 2) {
        modePill(.workbench, title: "工作台(\(module.canvasItems.count))")
        modePill(.belly, title: "肚皮(\(module.bellyItems.count))")
      }
      .padding(2)
      .background(theme.controlTrackSurface, in: RoundedRectangle(cornerRadius: ClayMetrics.radiusSegment, style: .continuous))

      Spacer(minLength: 2)

      if mode == .workbench {
        HStack(spacing: 4) {
          Text("自动吞")
            .font(.system(size: 10, weight: .medium))
            .foregroundStyle(theme.inkMuted)
            .fixedSize()
          ClayToggle(
            isOn: Binding(
              get: { module.autoSwallowAfterDelivery },
              set: { next in
                onInteract()
                module.autoSwallowAfterDelivery = next
              }
            ),
            theme: theme
          )
        }
        .clayHoverTooltip("拖出投递后自动飞进奶蛙肚皮收纳", theme: theme)

        Button {
          onInteract()
          pasteFromAction()
        } label: {
          HStack(spacing: 3) {
            Image(systemName: "doc.on.clipboard")
              .font(.system(size: 9.5, weight: .semibold))
            Text("粘贴")
              .font(ClayMetrics.fontTag)
          }
          .foregroundStyle(theme.isDark ? theme.accentPrimary : theme.inkPrimary)
          .padding(.horizontal, 7)
          .padding(.vertical, 4)
          .background(theme.activeWashSurface, in: RoundedRectangle(cornerRadius: ClayMetrics.radiusSegment, style: .continuous))
        }
        .buttonStyle(.clayPlain)
        .focusEffectDisabled()
        .clayHoverTooltip("把当前剪贴板的文字、截图或文件一键粘贴进来（输入时支持直接 ⌘V 贴附件）", theme: theme)
      } else if !module.bellyItems.isEmpty {
        if let latest = module.bellyItems.first {
          Button {
            onInteract()
            module.restoreCardFromBelly(itemId: latest.id, targetScreenPoint: NSEvent.mouseLocation)
            mode = .workbench
            showFeedback("已吐回最近一张")
          } label: {
            Text("吐回最新")
              .font(ClayMetrics.fontTag)
              .foregroundStyle(theme.isDark ? theme.accentPrimary : theme.inkPrimary)
              .padding(.horizontal, 6.5)
              .padding(.vertical, 4)
              .background(theme.activeWashSurface, in: RoundedRectangle(cornerRadius: ClayMetrics.radiusSegment, style: .continuous))
          }
          .buttonStyle(.clayPlain)
          .focusEffectDisabled()
          .clayHoverTooltip("把肚皮里最近收纳的一张卡片吐回工作台", theme: theme)
        }

        Button(action: confirmClearBelly) {
          HStack(spacing: 3) {
            ClaySweepIcon(theme: theme, size: 11.5)
            Text(clearConfirmation == nil ? "清空" : "确认清空？")
              .font(ClayMetrics.fontTag)
              .foregroundStyle(clearConfirmation != nil ? theme.onAccentText : theme.destructiveWarm)
          }
          .padding(.horizontal, 6.5)
          .padding(.vertical, 4)
          .background(
            clearConfirmation != nil ? theme.destructiveWarm : theme.controlTrackSurface,
            in: RoundedRectangle(cornerRadius: ClayMetrics.radiusSegment, style: .continuous)
          )
        }
        .buttonStyle(.clayPlain)
        .focusEffectDisabled()
        .clayHoverTooltip(
          clearConfirmation == nil ? "清空奶蛙肚皮里已收纳的全部卡片（需二次确认）" : "再次点击将永久清空肚皮里所有卡片",
          theme: theme
        )
      }
    }
  }

  private func modePill(_ target: Mode, title: String) -> some View {
    let active = (mode == target)
    return Button {
      onInteract()
      withAnimation(.spring(response: 0.22, dampingFraction: 0.84)) { mode = target }
    } label: {
      HStack(spacing: 3.5) {
        if target == .workbench {
          ClayChargeSparkIcon(theme: theme, active: active, size: 12)
        } else {
          ClayFrogTummyIcon(theme: theme, active: active, hasItems: !module.bellyItems.isEmpty, size: 13)
            .scaleEffect(tummyBounceScale)
        }
        Text(title)
          .font(ClayMetrics.fontTag)
          .monospacedDigit()
          .foregroundStyle(active ? (theme.isDark ? theme.accentPrimary : theme.inkPrimary) : theme.inkSecondary)
      }
      .padding(.horizontal, 6.5)
      .padding(.vertical, 3)
      .background(
        RoundedRectangle(cornerRadius: ClayMetrics.radiusSegment - 1, style: .continuous)
          .fill(active ? theme.activeWashSurface : Color.clear)
      )
    }
    .buttonStyle(.clayPlain)
    .focusEffectDisabled()
  }

  private var quickComposerRow: some View {
    let targeted = isDropTargeted && !DeliveryEngine.shared.isInternalDragActive
    return VStack(alignment: .leading, spacing: 4.5) {
      HStack(spacing: 5.5) {
        Circle()
          .fill(inputFocused || hasDraft ? theme.accentPrimary : theme.inkFaint)
          .frame(width: 5, height: 5)
          .animation(.easeOut(duration: 0.14), value: inputFocused || hasDraft)

        ZStack(alignment: .leading) {
          if draft.isEmpty {
            Text(pending.isEmpty ? "记一句、⌘V 贴截图/文件，或拖文件进来…" : "补一句正文，回车连附件一起存入")
              .font(ClayMetrics.fontTag)
              .foregroundStyle(theme.inkMuted)
              .lineLimit(1)
              .allowsHitTesting(false)
          }
          TextField("", text: $draft)
            .textFieldStyle(.plain)
            .focusEffectDisabled()
            .focused($inputFocused)
            .font(ClayMetrics.fontTag)
            .foregroundStyle(theme.inkPrimary)
            .tint(theme.accentPrimary)
            .onSubmit(submitDraft)
        }

        Button {
          onInteract()
          openFiles()
        } label: {
          ClayPaperclipIcon(theme: theme, size: 12.5)
            .frame(width: 22, height: 22)
            .background(theme.controlTrackSurface, in: RoundedRectangle(cornerRadius: ClayMetrics.radiusSegment, style: .continuous))
        }
        .buttonStyle(.clayPlain)
        .focusEffectDisabled()
        .clayHoverTooltip("选择图片或文件作为附件（也可直接 ⌘V 粘贴或拖进来）", theme: theme)

        if hasDraft && imports.isEmpty {
          Button(action: submitDraft) {
            Text("存入")
              .font(ClayMetrics.fontTag)
              .foregroundStyle(theme.onAccentText)
              .padding(.horizontal, 6.5)
              .padding(.vertical, 3)
              .background(theme.accentPrimary, in: RoundedRectangle(cornerRadius: ClayMetrics.radiusSegment, style: .continuous))
          }
          .buttonStyle(.clayPlain)
          .focusEffectDisabled()
          .clayHoverTooltip("生成新的充能卡片（含正文与已贴附件）", theme: theme)
        }
      }

      if !pending.isEmpty {
        _BufferFlyoutAttachmentStrip(
          attachments: pending,
          theme: theme,
          onInteract: onInteract,
          onCopyFeedback: { showFeedback("已复制附件") },
          onDelete: { attachment in
            onInteract()
            module.discardPendingAttachments([attachment])
            pending.removeAll { $0.id == attachment.id }
          }
        )
      }

      if targeted {
        HStack(spacing: 5) {
          ClayChargeSparkIcon(theme: theme, active: true, size: 12)
          Text("松手收进充能工作台，奶蛙帮你守着")
            .font(ClayMetrics.fontTag)
            .foregroundStyle(theme.isDark ? theme.accentPrimary : theme.inkPrimary)
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
          theme.activeWashSurface,
          in: RoundedRectangle(cornerRadius: ClayMetrics.radiusSegment, style: .continuous)
        )
      }
    }
    .padding(.horizontal, 8)
    .padding(.vertical, 5.5)
    .background(
      RoundedRectangle(cornerRadius: ClayMetrics.radiusSurface, style: .continuous)
        .fill(inputFocused ? theme.inputFocusSurface : theme.inputSurface)
    )
    .overlay {
      if targeted {
        RoundedRectangle(cornerRadius: ClayMetrics.radiusSurface, style: .continuous)
          .strokeBorder(theme.accentPrimary, style: StrokeStyle(lineWidth: 1.4, dash: [5, 3]))
          .allowsHitTesting(false)
      }
    }
    .overlay(alignment: .bottomLeading) {
      if let feedback {
        Text(feedback)
          .font(.system(size: 10, weight: .medium))
          .foregroundStyle(theme.isDark ? theme.accentPrimary : theme.inkSecondary)
          .lineLimit(1)
          .offset(y: 14)
      }
    }
    .padding(.bottom, feedback == nil ? 0 : 12)
  }

  private var workbenchList: some View {
    ScrollView(.vertical) {
      VStack(spacing: 5.5) {
        if module.canvasItems.isEmpty {
          VStack(spacing: 4) {
            Text("工作台空空的")
              .font(ClayMetrics.fontSegment)
              .foregroundStyle(theme.inkSecondary)
            Text("点上方「粘贴」/ ⌘V 贴图、拖文件进来，或直接拖给桌面奶蛙。")
              .font(ClayMetrics.fontTag)
              .foregroundStyle(theme.inkMuted)
              .multilineTextAlignment(.center)
          }
          .frame(maxWidth: .infinity)
          .padding(.vertical, 24)
          .padding(.horizontal, 12)
          .background(theme.itemSurface, in: RoundedRectangle(cornerRadius: ClayMetrics.radiusSurface, style: .continuous))
        } else {
          ForEach(module.canvasItems) { item in
            _BufferFlyoutWorkbenchCardRow(
              module: module,
              item: item,
              theme: theme,
              isFlyoutActive: isFlyoutActive,
              isCopied: copiedItemId == item.id,
              isEditing: Binding(
                get: { editingItemId == item.id },
                set: { active in
                  if active {
                    editingItemId = item.id
                  } else if editingItemId == item.id {
                    editingItemId = nil
                  }
                }
              ),
              onInteract: onInteract,
              onCopyCard: { copyItem(item) },
              onFeedback: { showFeedback($0) }
            )
          }
        }

        // Blank area below cards: double-click dismisses persistent panel smoothly!
        Color.clear
          .frame(maxWidth: .infinity, minHeight: 44)
          .contentShape(Rectangle())
          .onTapGesture(count: 2) {
            onDismissAll()
          }
      }
      .padding(.bottom, 2)
    }
    .scrollIndicators(.hidden)
    .scrollDisabled(!isFlyoutActive)
  }

  private var bellyStatusCopy: String {
    let n = module.bellyItems.count
    switch module.bellyFullnessTier {
    case .empty:
      return "奶蛙肚皮空空的，拖给奶蛙的卡片会收在这里"
    case .cozy:
      return "肚皮暖乎乎（\(n) 张）· 拎起左右摇晃奶蛙可连续吐回"
    case .snug:
      return "肚皮快成小仓库啦（\(n) 张）· 摇一摇吐回或顺手清理"
    case .stuffed:
      return "肚皮圆溜溜（\(n) 张）· 摇一摇吐回或点右上角清空"
    }
  }

  private var bellyList: some View {
    ScrollView(.vertical) {
      VStack(alignment: .leading, spacing: 5.5) {
        if module.bellyItems.isEmpty {
          VStack(spacing: 4) {
            Text("奶蛙肚皮空空的")
              .font(ClayMetrics.fontSegment)
              .foregroundStyle(theme.inkSecondary)
            Text("用完的卡片收进肚皮后，吃进去 1 分钟内拎起左右摇晃奶蛙就能吐回来。")
              .font(ClayMetrics.fontTag)
              .foregroundStyle(theme.inkMuted)
              .multilineTextAlignment(.center)
          }
          .frame(maxWidth: .infinity)
          .padding(.vertical, 30)
          .padding(.horizontal, 12)
          .background(theme.itemSurface, in: RoundedRectangle(cornerRadius: ClayMetrics.radiusSurface, style: .continuous))
        } else {
          Text(bellyStatusCopy)
            .font(.system(size: 10, weight: .regular))
            .foregroundStyle(theme.inkMuted)
            .padding(.horizontal, 2)

          ForEach(module.bellyItems) { item in
            VStack(alignment: .leading, spacing: 4.5) {
              HStack(alignment: .top, spacing: 6) {
                VStack(alignment: .leading, spacing: 2) {
                  if !item.text.isEmpty {
                    Text(item.text)
                      .font(ClayMetrics.fontSettingCaption)
                      .foregroundStyle(theme.inkPrimary)
                      .lineLimit(3)
                  } else if let first = item.attachments.first {
                    Text(first.name)
                      .font(ClayMetrics.fontSettingCaption)
                      .foregroundStyle(theme.inkPrimary)
                      .lineLimit(1)
                  }
                  Text(BufferChargeDashboardView.relativeTime(item.updatedAtMs))
                    .font(ClayMetrics.fontMonoMeta)
                    .foregroundStyle(theme.inkMuted)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                HStack(spacing: 3.5) {
                  Button {
                    onInteract()
                    module.restoreCardFromBelly(itemId: item.id, targetScreenPoint: NSEvent.mouseLocation)
                    showFeedback("噗地吐回工作台啦")
                  } label: {
                    HStack(spacing: 3) {
                      ClaySpitBackIcon(theme: theme, size: 12)
                      Text("吐回")
                        .font(ClayMetrics.fontTag)
                        .foregroundStyle(theme.inkPrimary)
                    }
                    .padding(.horizontal, 6.5)
                    .padding(.vertical, 3.5)
                    .background(theme.controlTrackSurface, in: RoundedRectangle(cornerRadius: ClayMetrics.radiusSegment, style: .continuous))
                  }
                  .buttonStyle(.clayPlain)
                  .focusEffectDisabled()
                  .clayHoverTooltip("把这张卡片吐回工作台顶部", theme: theme)

                  Button {
                    onInteract()
                    module.permanentlyDeleteCard(itemId: item.id)
                  } label: {
                    ClayTrashCanIcon(theme: theme, size: 13.5)
                      .frame(width: 22, height: 22)
                      .background(theme.controlTrackSurface, in: RoundedRectangle(cornerRadius: ClayMetrics.radiusSegment, style: .continuous))
                  }
                  .buttonStyle(.clayPlain)
                  .focusEffectDisabled()
                  .clayHoverTooltip("永久删除这张卡片", theme: theme)
                }
              }

              if !item.attachments.isEmpty {
                _BufferFlyoutAttachmentStrip(
                  attachments: item.attachments,
                  theme: theme,
                  onInteract: onInteract,
                  onCopyFeedback: { showFeedback("已复制附件") },
                  onDelete: nil
                )
              }
            }
            .padding(.horizontal, 8.5)
            .padding(.vertical, 6.5)
            .background(theme.itemSurface, in: RoundedRectangle(cornerRadius: ClayMetrics.radiusSurface, style: .continuous))
          }
        }

        Color.clear
          .frame(maxWidth: .infinity, minHeight: 44)
          .contentShape(Rectangle())
          .onTapGesture(count: 2) {
            onDismissAll()
          }
      }
      .padding(.bottom, 2)
    }
    .scrollIndicators(.hidden)
    .scrollDisabled(!isFlyoutActive)
  }

  private func submitDraft() {
    guard imports.isEmpty else { showFeedback("附件正在导入，请稍候"); return }
    let trimmed = draft.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty || !pending.isEmpty else { return }
    onInteract()
    if module.commitComposedCard(text: trimmed, pendingAttachments: pending, source: "二级面板") != nil {
      draft = ""
      pending = []
      showFeedback("已存入充能工作台")
    } else {
      showFeedback("未能保存，请检查附件后重试")
    }
  }

  private func showImportResult(_ result: BufferChargeCapabilityModule.ImportResult) {
    switch result {
    case .committed: showFeedback("已收进充能工作台")
    case .invalidAttachment: showFeedback("附件无法读取，未存入")
    case .saveFailed: showFeedback("保存失败，请重试")
    }
  }

  private func pasteFromAction() {
    if inputFocused && pasteAttachmentsIntoPending() { return }
    if !module.ingestFromPasteboard(onResult: showImportResult) { showFeedback("剪贴板为空") }
  }

  private func pasteAttachmentsIntoPending() -> Bool {
    let (files, data) = BufferChargeCapabilityModule.pasteboardFilesAndImage(.general)
    return stageDraft(files: files, images: data.map { [$0] } ?? [])
  }

  private func stageDraft(files: [URL], images: [Data]) -> Bool {
    let id = UUID()
    let accepted = module.stageAttachments(files: files, images: images, onFinish: {
      imports.remove(id)
    }, onFailure: {
      if imports.contains(id) { showFeedback("附件无法读取，请重新选择") }
    }) { attachments in
      guard imports.contains(id) else { return false }
      pending += attachments
      showFeedback("已添加 \(attachments.count) 个附件，回车存入")
      return true
    }
    if accepted {
      imports.insert(id)
      showFeedback("正在导入附件…")
    }
    return accepted
  }

  private func installPasteMonitor() {
    guard pasteMonitor == nil else { return }
    pasteMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
      let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
      guard isFlyoutActive,
            mode == .workbench,
            editingItemId == nil,
            modifiers == .command,
            event.charactersIgnoringModifiers?.lowercased() == "v",
            let win = event.window,
            (win is NaiwaQuickSecondaryPanel || win is NaiwaQuickMenuPanel) else {
        return event
      }
      onInteract()
      if inputFocused { return pasteAttachmentsIntoPending() ? nil : event }
      return module.ingestFromPasteboard(onResult: showImportResult) ? nil : event
    }
  }

  private func openFiles() {
    let panel = NSOpenPanel()
    panel.canChooseDirectories = false
    panel.allowsMultipleSelection = true
    panel.level = AttachmentQuickLookController.previewWindowLevel
    let activationID = module.activationID
    panel.begin { response in
      Task { @MainActor in
        guard response == .OK, module.activationID == activationID else { return }
        _ = stageDraft(files: panel.urls, images: [])
      }
    }
  }

  private func acceptDrop(_ providers: [NSItemProvider]) -> Bool {
    let rowType = NativeBufferDragHandleNSView.internalRowType.rawValue
    guard !providers.isEmpty,
          !providers.contains(where: { $0.registeredTypeIdentifiers.contains(rowType) }),
          !DeliveryEngine.shared.isInternalDragActive,
          let activationID = module.activationID else { return false }
    onInteract()
    mode = .workbench
    cancelClearConfirmation()
    Task { @MainActor in
      var files: [URL] = []
      var texts: [String] = []
      var images: [Data] = []
      for provider in providers {
        if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
          if let url = await Self.loadDroppedFileURL(provider) { files.append(url) }
        } else if let imageType = provider.registeredTypeIdentifiers.first(where: { UTType($0)?.conforms(to: .image) == true }) {
          if let image = try? await Self.loadDroppedData(provider, type: imageType) { images.append(image) }
        } else if let data = try? await Self.loadDroppedData(provider, type: UTType.utf8PlainText.identifier),
                  let string = String(data: data, encoding: .utf8) {
          texts.append(string)
        }
      }
      guard module.activationID == activationID, !DeliveryEngine.shared.isInternalDragActive else { return }
      guard files.count + images.count + texts.count == providers.count else {
        showImportResult(.invalidAttachment)
        return
      }
      if !module.enqueueDrop(text: texts.joined(separator: "\n"), fileURLs: files, images: images,
                             fromDesktopPet: false, onResult: showImportResult) {
        showFeedback("未找到可保存的内容")
      }
    }
    return true
  }

  private static func loadDroppedFileURL(_ provider: NSItemProvider) async -> URL? {
    await withCheckedContinuation { continuation in
      provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier) { item, _ in
        let url = item as? URL ?? (item as? Data).flatMap { URL(dataRepresentation: $0, relativeTo: nil) }
        continuation.resume(returning: url)
      }
    }
  }

  private static func loadDroppedData(_ provider: NSItemProvider, type identifier: String) async throws -> Data? {
    try await withCheckedThrowingContinuation { continuation in
      provider.loadDataRepresentation(forTypeIdentifier: identifier) { data, error in
        if let error { continuation.resume(throwing: error) }
        else { continuation.resume(returning: data) }
      }
    }
  }

  private func confirmClearBelly() {
    onInteract()
    if clearConfirmation != nil {
      cancelClearConfirmation()
      module.emptyBelly()
      showFeedback("已清空奶蛙肚皮")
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

  private func copyItem(_ item: BufferItem) {
    DeliveryEngine.shared.copyItemToPasteboard(item)
    copiedItemId = item.id
    showFeedback("已复制到剪贴板")
    Task { @MainActor in
      try? await Task.sleep(for: .milliseconds(1200))
      if copiedItemId == item.id { copiedItemId = nil }
    }
  }

  private func showFeedback(_ msg: String) {
    feedback = msg
    Task { @MainActor in
      try? await Task.sleep(for: .milliseconds(1800))
      if feedback == msg { feedback = nil }
    }
  }
}

/// Interactive attachment thumbnail & Quick Look preview strip for Level-2 Buffer cards and composer.
@MainActor
private struct _BufferFlyoutAttachmentStrip: View {
  let attachments: [BufferAttachment]
  let theme: ThemeController
  let onInteract: @MainActor () -> Void
  let onCopyFeedback: @MainActor () -> Void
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
    HStack(spacing: 4.5) {
      ForEach(Array(attachments.enumerated()), id: \.element.id) { index, attachment in
        ClayAttachmentChip(
          attachment: attachment,
          theme: theme,
          onPreview: {
            onInteract()
            // Pass `hostWindow: nil` so Quick Look floats crisply above Quick Panel without activating hidden big window!
            AttachmentQuickLookController.shared.preview(
              attachments: attachments,
              selectedIndex: index,
              hostWindow: nil
            )
          },
          onCopy: {
            onInteract()
            let url = URL(fileURLWithPath: attachment.path)
            if FileManager.default.fileExists(atPath: url.path) {
              NSPasteboard.general.clearContents()
              NSPasteboard.general.writeObjects([url as NSURL])
              onCopyFeedback()
            }
          },
          onRevealInFinder: {
            onInteract()
            AttachmentQuickLookController.shared.revealInFinder(attachment: attachment)
          },
          onDelete: onDelete.map { remove in { remove(attachment) } }
        )
      }
    }
  }
}

/// Full-parity workbench card inside Level-2 Buffer Charge: drag-out delivery, drop-on-pet swallow,
/// attachment thumbnail preview & removal, double-click inline editing, copy, and highlight stamp feedback.
@MainActor
private struct _BufferFlyoutWorkbenchCardRow: View {
  let module: BufferChargeCapabilityModule
  let item: BufferItem
  let theme: ThemeController
  let isFlyoutActive: Bool
  let isCopied: Bool
  @Binding var isEditing: Bool
  let onInteract: @MainActor () -> Void
  let onCopyCard: @MainActor () -> Void
  let onFeedback: @MainActor (String) -> Void

  @State private var editText: String = ""
  @State private var isHovered: Bool = false
  @State private var stampScale: CGFloat = 1.0
  @State private var editorKeyMonitor: Any? = nil
  @SwiftUI.FocusState private var editorFocused: Bool

  private var isHighlighted: Bool {
    module.lastHighlightedItemId == item.id
      || module.lastCreatedItemId == item.id
      || module.lastDeliveredItemId == item.id
  }

  var body: some View {
    let activationID = module.activationID
    let needsLocalSave = module.store?.pendingLocalRecoveryIds.contains(item.id) == true
    VStack(alignment: .leading, spacing: 4.5) {
      HStack(alignment: .top, spacing: 6) {
        VStack(alignment: .leading, spacing: 3) {
          if isEditing {
            TextField("编辑正文…", text: $editText, axis: .vertical)
              .textFieldStyle(.plain)
              .focusEffectDisabled()
              .font(ClayMetrics.fontSettingCaption)
              .foregroundStyle(theme.inkPrimary)
              .tint(theme.accentPrimary)
              .focused($editorFocused)
              .onSubmit(saveEdit)
              .onExitCommand { cancelEdit() }
              .onAppear {
                editorFocused = true
                installEditorKeyMonitor()
              }
              .onDisappear {
                removeEditorKeyMonitor()
              }
          } else if !item.text.isEmpty {
            Text(item.text)
              .font(ClayMetrics.fontSettingCaption)
              .foregroundStyle(theme.inkPrimary)
              .lineLimit(3)
              .frame(maxWidth: .infinity, alignment: .leading)
              .allowsHitTesting(false)
          } else if let first = item.attachments.first {
            Text(first.name)
              .font(ClayMetrics.fontSettingCaption)
              .foregroundStyle(theme.inkPrimary)
              .lineLimit(1)
              .allowsHitTesting(false)
          }

          HStack(spacing: 4.5) {
            if item.lifecycle == .sent {
              ClayDeliveredDartIcon(theme: theme, size: 11.5)
                .scaleEffect(stampScale)
            } else {
              Circle()
                .fill(theme.accentPrimary)
                .frame(width: 4.5, height: 4.5)
            }
            Text(needsLocalSave ? "已投递，记录未保存" : (item.lifecycle == .staged ? "待发" : "已投递 \(item.sentCount)次"))
              .font(.system(size: 10, weight: .regular))
              .foregroundStyle(needsLocalSave ? theme.inkSecondary : theme.inkMuted)
            Text("· \(BufferChargeDashboardView.relativeTime(item.updatedAtMs))")
              .font(ClayMetrics.fontMonoMeta)
              .foregroundStyle(theme.inkMuted)
              .lineLimit(1)
          }
          .allowsHitTesting(false)
        }
        .frame(maxWidth: .infinity, alignment: .leading)

        if needsLocalSave {
          Button {
            guard module.activationID == activationID else { return }
            onInteract()
            let saved = module.retryPendingLocalRecovery(itemId: item.id)
            onFeedback(saved ? "已保存投递记录" : "保存失败，未重复投递")
          } label: {
            Text("重试保存")
              .font(ClayMetrics.fontTag)
              .foregroundStyle(theme.isDark ? theme.onAccentText : theme.inkPrimary)
              .padding(.horizontal, 6.5)
              .padding(.vertical, 3)
              .background(theme.accentPrimary, in: RoundedRectangle(cornerRadius: ClayMetrics.radiusSegment))
          }
          .buttonStyle(.clayPlain)
          .focusEffectDisabled()
          .clayHoverTooltip("仅保存到本机，不会再次投递", theme: theme)
        } else if isEditing {
          HStack(spacing: 3) {
            Button(action: saveEdit) {
              Text("保存")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(theme.onAccentText)
                .padding(.horizontal, 6.5)
                .padding(.vertical, 3)
                .background(theme.accentPrimary, in: RoundedRectangle(cornerRadius: ClayMetrics.radiusSegment, style: .continuous))
            }
            .buttonStyle(.clayPlain)
            .focusEffectDisabled()
          }
        } else {
          HStack(spacing: 3) {
            Button {
              onInteract()
              onCopyCard()
            } label: {
              Group {
                if isCopied {
                  Image(systemName: "checkmark")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(theme.accentPrimary)
                } else {
                  ClayCopySheetsIcon(theme: theme, size: 13)
                }
              }
              .frame(width: 22, height: 22)
              .background(theme.controlTrackSurface, in: RoundedRectangle(cornerRadius: ClayMetrics.radiusSegment, style: .continuous))
            }
            .buttonStyle(.clayPlain)
            .focusEffectDisabled()
            .clayHoverTooltip(isCopied ? "已复制到剪贴板" : "复制卡片内容（双击卡片可编辑正文，按住可拖出投递）", theme: theme)

            Button {
              onInteract()
              module.swallowCard(
                itemId: item.id,
                source: "二级面板",
                launchFromScreenPoint: NSEvent.mouseLocation
              )
              onFeedback("飞进奶蛙肚皮啦")
            } label: {
              ClayFeedFrogIcon(theme: theme, size: 14)
                .frame(width: 22, height: 22)
                .background(theme.controlTrackSurface, in: RoundedRectangle(cornerRadius: ClayMetrics.radiusSegment, style: .continuous))
            }
            .buttonStyle(.clayPlain)
            .focusEffectDisabled()
            .clayHoverTooltip("抛进奶蛙肚皮收纳", theme: theme)
          }
        }
      }

      if !item.attachments.isEmpty {
        _BufferFlyoutAttachmentStrip(
          attachments: item.attachments,
          theme: theme,
          onInteract: onInteract,
          onCopyFeedback: { onFeedback("已复制附件") },
          onDelete: { attachment in
            onInteract()
            module.removeAttachment(fromItemId: item.id, attachmentId: attachment.id)
          }
        )
      }
    }
    .padding(.horizontal, 8.5)
    .padding(.vertical, 6.5)
    .background {
      RoundedRectangle(cornerRadius: ClayMetrics.radiusSurface, style: .continuous)
        .fill(isHovered ? theme.itemHoverSurface : theme.itemSurface)
        .allowsHitTesting(false)
    }
    .background {
      if !isEditing {
        NativeBufferDragHandle(
          item: item,
          theme: theme.activeTheme,
          isEnabled: isFlyoutActive,
          onDoubleClick: {
            onInteract()
            beginEdit()
          },
          onSwallowFromMenu: {
            onInteract()
            module.swallowCard(
              itemId: item.id,
              source: "二级面板菜单",
              launchFromScreenPoint: NSEvent.mouseLocation
            )
          },
          onDragReorderMoved: { _, _ in },
          onDragReorderEnded: { _, _, _ in },
          onDropOnPet: { id in
            guard module.activationID == activationID else { return }
            module.swallowCard(itemId: id, source: "二级面板拖喂")
          },
          onDeliveredExternally: { _, _ in },
          deliveryContext: module.deliveryContext()
        )
        .accessibilityHidden(true)
      }
    }
    .overlay {
      if isHighlighted {
        RoundedRectangle(cornerRadius: ClayMetrics.radiusSurface, style: .continuous)
          .strokeBorder(theme.accentPrimary, lineWidth: 1.4)
          .allowsHitTesting(false)
      }
    }
    .onHover { isHovered = $0 }
    .onChange(of: module.deliveredStampRevision) { _, _ in
      guard module.lastDeliveredItemId == item.id else { return }
      stampScale = 1.45
      withAnimation(.spring(response: 0.28, dampingFraction: 0.52)) {
        stampScale = 1.0
      }
    }
    .contextMenu {
      Button("复制内容") {
        onInteract()
        onCopyCard()
      }
      Button("编辑正文") {
        onInteract()
        beginEdit()
      }
      Button("喂进肚皮") {
        onInteract()
        module.swallowCard(
          itemId: item.id,
          source: "二级面板菜单",
          launchFromScreenPoint: NSEvent.mouseLocation
        )
      }
    }
  }

  private func beginEdit() {
    editText = item.text
    isEditing = true
  }

  private func saveEdit() {
    guard isEditing else { return }
    removeEditorKeyMonitor()
    isEditing = false
    module.updateCardText(itemId: item.id, text: editText)
  }

  private func cancelEdit() {
    removeEditorKeyMonitor()
    isEditing = false
  }

  private func installEditorKeyMonitor() {
    guard editorKeyMonitor == nil else { return }
    editorKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
      guard editorFocused,
            let window = event.window,
            window is NaiwaQuickSecondaryPanel,
            (window.firstResponder as? NSTextView)?.hasMarkedText() != true else {
        return event
      }
      switch event.keyCode {
      case 36, 76:
        saveEdit()
        return nil
      case 53:
        cancelEdit()
        return nil
      default:
        return event
      }
    }
  }

  private func removeEditorKeyMonitor() {
    if let editorKeyMonitor { NSEvent.removeMonitor(editorKeyMonitor) }
    editorKeyMonitor = nil
  }
}

// MARK: - 2. 定时提醒 Level-2 Hover Flyout (Natural Quick-Add, Live Countdown, Toggles & Interval Chips)

@MainActor
struct WellnessReminderQuickFlyoutView: View {
  @Bindable var module: WellnessReminderCapabilityModule
  let scheduler: PetSchedulerService
  @Bindable var themeController: ThemeController
  let onNaturalSubmit: @MainActor (String) -> String?
  let onOpenFullWorkspace: @MainActor () -> Void
  let onDismissAll: @MainActor () -> Void
  let onInteract: @MainActor () -> Void

  @Environment(\.quickFlyoutIsActive) private var isFlyoutActive
  @State private var quickDraft: String = ""
  @State private var feedback: String? = nil
  @State private var expandedRuleId: String? = nil
  @SwiftUI.FocusState private var inputFocused: Bool

  private static let hhmmFormatter: DateFormatter = {
    let f = DateFormatter()
    f.dateFormat = "HH:mm"
    return f
  }()

  private var theme: ThemeController { themeController }

  var body: some View {
    // Only subscribe to 1Hz countdown ticks while this flyout is actually visible!
    let _ = isFlyoutActive ? scheduler.tickRevision : 0
    VStack(alignment: .leading, spacing: 7) {
      headerRow
      quickInputBar
      rulesScrollList
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    .onChange(of: inputFocused) { _, focused in
      if focused { onInteract() }
    }
    .onChange(of: isFlyoutActive) { _, active in
      if !active && inputFocused {
        inputFocused = false
      }
    }
  }

  private var headerRow: some View {
    HStack(spacing: 6) {
      if let img = ClayPropAssetCache.image(relativePath: "props/reminder_water_badge.png") {
        Image(nsImage: img)
          .resizable()
          .interpolation(.high)
          .aspectRatio(contentMode: .fit)
          .frame(width: 17, height: 17)
      } else {
        Image(systemName: "drop.fill")
          .font(.system(size: 12, weight: .semibold))
          .foregroundStyle(theme.accentPrimary)
      }
      Text("定时提醒")
        .font(ClayMetrics.fontSubTitle)
        .foregroundStyle(theme.inkPrimary)
      Spacer(minLength: 4)
      Button {
        onDismissAll()
        module.triggerRuleTestNow(id: "preset.water")
      } label: {
        Text("预演递水")
          .font(ClayMetrics.fontTag)
          .foregroundStyle(theme.inkSecondary)
          .padding(.horizontal, 6.5)
          .padding(.vertical, 3)
          .background(theme.controlTrackSurface, in: RoundedRectangle(cornerRadius: ClayMetrics.radiusSegment, style: .continuous))
      }
      .buttonStyle(.clayPlain)
      .focusEffectDisabled()
      .clayHoverTooltip("立刻让奶蛙端水杯预演一次喝水提醒", theme: theme)

      Button(action: onOpenFullWorkspace) {
        HStack(spacing: 3) {
          Text("完整")
            .font(ClayMetrics.fontTag)
          Image(systemName: "arrow.up.right")
            .font(.system(size: 8.5, weight: .semibold))
        }
        .foregroundStyle(theme.isDark ? theme.accentPrimary : theme.inkPrimary)
        .padding(.horizontal, 7)
        .padding(.vertical, 3)
        .background(theme.activeWashSurface, in: RoundedRectangle(cornerRadius: ClayMetrics.radiusSegment, style: .continuous))
      }
      .buttonStyle(.clayPlain)
      .focusEffectDisabled()
      .clayHoverTooltip("打开完整定时提醒大工作台", theme: theme)
      ClayFlyoutCloseButton(theme: theme)
    }
  }

  private var quickInputBar: some View {
    let hasText = !quickDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    return VStack(alignment: .leading, spacing: 3) {
      HStack(spacing: 6) {
        ZStack(alignment: .leading) {
          if quickDraft.isEmpty {
            Text("一句话速记：如“15分钟后取外卖”或“18:30下班”")
              .font(ClayMetrics.fontTag)
              .foregroundStyle(theme.inkMuted)
              .lineLimit(1)
              .allowsHitTesting(false)
          }
          TextField("", text: $quickDraft)
            .textFieldStyle(.plain)
            .focusEffectDisabled()
            .focused($inputFocused)
            .font(ClayMetrics.fontTag)
            .foregroundStyle(theme.inkPrimary)
            .tint(theme.accentPrimary)
            .onSubmit(submitQuick)
        }
        if hasText {
          Button(action: submitQuick) {
            Text("记下")
              .font(ClayMetrics.fontTag)
              .foregroundStyle(theme.onAccentText)
              .padding(.horizontal, 6.5)
              .padding(.vertical, 2.5)
              .background(theme.accentPrimary, in: RoundedRectangle(cornerRadius: ClayMetrics.radiusSegment, style: .continuous))
          }
          .buttonStyle(.clayPlain)
          .focusEffectDisabled()
        }
      }
      .padding(.horizontal, 8)
      .frame(height: 28)
      .background(
        RoundedRectangle(cornerRadius: ClayMetrics.radiusSurface, style: .continuous)
          .fill(inputFocused ? theme.inputFocusSurface : theme.inputSurface)
      )

      if let feedback {
        Text(feedback)
          .font(ClayMetrics.fontTag)
          .foregroundStyle(theme.isDark ? theme.accentPrimary : theme.inkSecondary)
          .lineLimit(2)
      }
    }
  }

  private var rulesScrollList: some View {
    let ordered = module.rules.filter { !$0.isPreset } + module.rules.filter(\.isPreset)
    return ScrollView(.vertical) {
      VStack(spacing: 5.5) {
        ForEach(ordered) { rule in
          flyoutRuleRow(rule)
        }
      }
      .padding(.bottom, 2)
    }
    .scrollIndicators(.hidden)
    .scrollDisabled(!isFlyoutActive)
  }

  private func flyoutRuleRow(_ rule: ReminderRuleModel) -> some View {
    let isInterval: Int? = {
      if case .interval(let m, _) = rule.trigger { return m }
      return nil
    }()
    let isExpanded = (expandedRuleId == rule.id && isInterval != nil)
    let rem = scheduler.remainingSeconds(for: rule.id)

    return VStack(alignment: .leading, spacing: 5) {
      HStack(spacing: 6) {
        Button {
          onInteract()
          guard isInterval != nil else { return }
          withAnimation(.easeOut(duration: 0.14)) {
            expandedRuleId = isExpanded ? nil : rule.id
          }
        } label: {
          HStack(spacing: 5) {
            if isInterval != nil {
              Image(systemName: "chevron.right")
                .font(.system(size: 8.5, weight: .semibold))
                .foregroundStyle(theme.inkMuted)
                .rotationEffect(.degrees(isExpanded ? 90 : 0))
            }
            VStack(alignment: .leading, spacing: 1.5) {
              Text(rule.title)
                .font(ClayMetrics.fontSegment)
                .foregroundStyle(theme.inkPrimary)
                .lineLimit(1)
              Text(ruleSubtitle(rule: rule, remaining: rem))
                .font(ClayMetrics.fontMonoMeta)
                .foregroundStyle(theme.inkMuted)
                .lineLimit(1)
            }
            Spacer(minLength: 2)
          }
          .contentShape(Rectangle())
        }
        .buttonStyle(.clayPlain)
        .focusEffectDisabled()
        .clayHoverTooltip(isInterval != nil ? "点击快捷调整提醒间隔（20/30/45/60分）" : rule.title, theme: theme)

        if !rule.isPreset {
          Button {
            onInteract()
            module.deleteRule(id: rule.id)
          } label: {
            Image(systemName: "trash")
              .font(.system(size: 10, weight: .medium))
              .foregroundStyle(theme.inkMuted)
              .frame(width: 22, height: 22)
              .background(theme.controlTrackSurface, in: RoundedRectangle(cornerRadius: ClayMetrics.radiusSegment, style: .continuous))
          }
          .buttonStyle(.clayPlain)
          .focusEffectDisabled()
          .clayHoverTooltip("删除这条自定义提醒", theme: theme)
        }

        ClayToggle(
          isOn: Binding(
            get: { rule.enabled },
            set: { next in
              onInteract()
              module.setRuleEnabled(id: rule.id, enabled: next)
            }
          ),
          theme: theme
        )
      }

      if isExpanded, let currentMinutes = isInterval {
        HStack(spacing: 4) {
          ForEach([20, 30, 45, 60], id: \.self) { m in
            let selected = (currentMinutes == m)
            Button {
              onInteract()
              module.updateInterval(id: rule.id, minutes: m)
            } label: {
              Text("\(m)分")
                .font(ClayMetrics.fontTag)
                .foregroundStyle(selected ? theme.onAccentText : theme.inkSecondary)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 3.5)
                .background(
                  RoundedRectangle(cornerRadius: ClayMetrics.radiusSegment, style: .continuous)
                    .fill(selected ? theme.accentPrimary : theme.controlTrackSurface)
                )
            }
            .buttonStyle(.clayPlain)
            .focusEffectDisabled()
          }
        }
      }
    }
    .padding(.horizontal, 8.5)
    .padding(.vertical, 6.5)
    .background(theme.itemSurface, in: RoundedRectangle(cornerRadius: ClayMetrics.radiusSurface, style: .continuous))
  }

  private func ruleSubtitle(rule: ReminderRuleModel, remaining: Int?) -> String {
    let base: String
    switch rule.trigger {
    case .interval(let m, _): base = "每 \(m) 分"
    case .dailyClock(let h, let m, _): base = String(format: "每日 %02d:%02d", h, m)
    case .oneShot(let ms):
      let d = Date(timeIntervalSince1970: Double(ms) / 1000)
      base = "定点 \(Self.hhmmFormatter.string(from: d))"
    }
    if rule.enabled, let rem = remaining {
      let countdown = rem < 60 ? "\(max(1, rem))秒后" : "\(Int(ceil(Double(rem) / 60)))分后"
      return "\(base) · \(countdown)"
    }
    return rule.enabled ? base : "\(base) · 已暂停"
  }

  private func submitQuick() {
    let trimmed = quickDraft.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return }
    onInteract()
    if let reply = onNaturalSubmit(trimmed) {
      quickDraft = ""
      feedback = reply
    } else {
      feedback = "没看懂时间，试试“15分钟后喝水”或“18:30下班”"
    }
  }
}

// MARK: - 3. 寻找流泪的奶蛙 Level-2 Quick-Launch Preview (8-Tier Difficulty + 3 Canvas Sizes)

@MainActor
struct MiniGameQuickFlyoutView: View {
  @Bindable var module: MiniGameCapabilityModule
  @Bindable var theme: ThemeController
  let onLaunchRound: @MainActor (CryingNaiwaDifficulty, CryingNaiwaCanvasSize) -> Void
  let onInteract: @MainActor () -> Void

  @State private var selectedDifficulty: CryingNaiwaDifficulty
  @State private var selectedCanvas: CryingNaiwaCanvasSize

  init(
    module: MiniGameCapabilityModule,
    theme: ThemeController,
    onLaunchRound: @escaping @MainActor (CryingNaiwaDifficulty, CryingNaiwaCanvasSize) -> Void,
    onInteract: @escaping @MainActor () -> Void
  ) {
    self.module = module
    self.theme = theme
    self.onLaunchRound = onLaunchRound
    self.onInteract = onInteract
    self._selectedDifficulty = State(initialValue: module.difficulty)
    self._selectedCanvas = State(initialValue: module.canvasSize)
  }

  var body: some View {
    let rows = selectedDifficulty.rows(for: selectedCanvas)
    let cols = selectedDifficulty.cols(for: selectedCanvas)
    let totalFrogs = rows * cols
    let decoys = selectedDifficulty.decoyCount(for: selectedCanvas)
    let zoom = selectedDifficulty.loupeZoom + selectedCanvas.loupeZoomBonus

    VStack(alignment: .leading, spacing: 8) {
      HStack(spacing: 6) {
        Image(systemName: "gamecontroller.fill")
          .font(.system(size: 12, weight: .semibold))
          .foregroundStyle(theme.accentPrimary)
        Text("寻找流泪的奶蛙")
          .font(ClayMetrics.fontSubTitle)
          .foregroundStyle(theme.inkPrimary)
        Spacer(minLength: 4)
        Text(module.homeSummaryBadge() ?? "8档难度")
          .font(ClayMetrics.fontTag)
          .foregroundStyle(theme.inkSecondary)
          .lineLimit(1)
        ClayFlyoutCloseButton(theme: theme)
      }

      // 8-Tier Difficulty Picker (4×2 grid)
      VStack(alignment: .leading, spacing: 5) {
        Text("选择难度")
          .font(ClayMetrics.fontTag)
          .foregroundStyle(theme.inkMuted)
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: 4), spacing: 4.5) {
          ForEach(CryingNaiwaDifficulty.allCases, id: \.self) { tier in
            let isSelected = (selectedDifficulty == tier)
            let count = tier.rows(for: selectedCanvas) * tier.cols(for: selectedCanvas)
            Button {
              onInteract()
              selectedDifficulty = tier
            } label: {
              Text(tier.title)
                .font(ClayMetrics.fontTag)
                .foregroundStyle(isSelected ? theme.onAccentText : theme.inkPrimary)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 5.5)
                .background(
                  RoundedRectangle(cornerRadius: ClayMetrics.radiusSegment, style: .continuous)
                    .fill(isSelected ? theme.accentPrimary : theme.controlTrackSurface)
                )
            }
            .buttonStyle(.clayPlain)
            .focusEffectDisabled()
            .clayHoverTooltip("\(tier.title)难度 · 当前画布 \(count) 只奶蛙（奖励 +\(tier.xpReward) XP）", theme: theme)
          }
        }
      }
      .padding(.horizontal, 9)
      .padding(.vertical, 7.5)
      .background(theme.itemSurface, in: RoundedRectangle(cornerRadius: ClayMetrics.radiusSurface, style: .continuous))

      // 3-Tier Canvas Size Picker
      VStack(alignment: .leading, spacing: 5) {
        HStack {
          Text("画布大小")
            .font(ClayMetrics.fontTag)
            .foregroundStyle(theme.inkMuted)
          Spacer(minLength: 4)
          Text("\(rows)×\(cols) 共 \(totalFrogs) 只")
            .font(ClayMetrics.fontMonoMeta)
            .foregroundStyle(theme.isDark ? theme.accentPrimary : theme.inkPrimary)
        }
        HStack(spacing: 4) {
          ForEach(CryingNaiwaCanvasSize.allCases, id: \.self) { size in
            let isSelected = (selectedCanvas == size)
            Button {
              onInteract()
              selectedCanvas = size
            } label: {
              Text(size.title)
                .font(ClayMetrics.fontTag)
                .foregroundStyle(isSelected ? theme.onAccentText : theme.inkSecondary)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 5)
                .background(
                  RoundedRectangle(cornerRadius: ClayMetrics.radiusSegment, style: .continuous)
                    .fill(isSelected ? theme.accentPrimary : theme.controlTrackSurface)
                )
            }
            .buttonStyle(.clayPlain)
            .focusEffectDisabled()
            .clayHoverTooltip("切到\(size.title)尺寸，奶蛙更密集、视野更大", theme: theme)
          }
        }
        Text(
          decoys > 0
            ? "含 \(decoys) 只伪装蛙 · 放大镜 \(String(format: "%.1fx", zoom)) · 空格开关镜"
            : "纯寻泪模式 · 放大镜 \(String(format: "%.1fx", zoom)) · 空格开关镜"
        )
        .font(ClayMetrics.fontTag)
        .foregroundStyle(theme.inkMuted)
        .lineLimit(1)
      }
      .padding(.horizontal, 9)
      .padding(.vertical, 7.5)
      .background(theme.itemSurface, in: RoundedRectangle(cornerRadius: ClayMetrics.radiusSurface, style: .continuous))

      Spacer(minLength: 0)

      Button {
        onLaunchRound(selectedDifficulty, selectedCanvas)
      } label: {
        HStack(spacing: 5) {
          Text("按此配置开一局")
            .font(ClayMetrics.fontSegment)
          Image(systemName: "arrow.up.right")
            .font(.system(size: 10, weight: .semibold))
        }
        .foregroundStyle(theme.onAccentText)
        .frame(maxWidth: .infinity)
        .padding(.vertical, 7.5)
        .background(theme.accentPrimary, in: RoundedRectangle(cornerRadius: ClayMetrics.radiusSurface, style: .continuous))
      }
      .buttonStyle(.clayPlain)
      .focusEffectDisabled()
      .clayHoverTooltip("直接按「\(selectedDifficulty.title) · \(selectedCanvas.title)」开启棋盘", theme: theme)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
  }
}

// MARK: - 4. AI 对话 Level-2 Hover Flyout (Recent Mini-Stream + Multi-Turn In-Place Chat)

@MainActor
struct AIChatQuickFlyoutView: View {
  let module: AIChatCapabilityModule
  let autonomy: PetAutonomyController
  @Bindable var theme: ThemeController
  let onOpenFullWorkspace: @MainActor () -> Void
  let onInteract: @MainActor () -> Void

  @Environment(\.quickFlyoutIsActive) private var isFlyoutActive
  @State private var chatDraft: String = ""
  @State private var isConfigured: Bool = false
  @State private var isThinking: Bool = false
  @State private var pendingMessage: String? = nil
  @State private var activeThought: String? = nil
  @State private var chatTurns: [BrainChatTurn] = []
  @State private var modelLabel: String = ""
  @State private var pollTimer: Timer? = nil
  @SwiftUI.FocusState private var inputFocused: Bool

  var body: some View {
    VStack(alignment: .leading, spacing: 7) {
      headerRow
      if isConfigured {
        transcriptStream
        chatInputRow
      } else {
        unconfiguredCard
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    .onAppear {
      syncFromAutonomy()
      reconcilePolling()
    }
    .onDisappear {
      stopPolling()
    }
    .onChange(of: isFlyoutActive) { _, active in
      if active {
        syncFromAutonomy()
      } else if inputFocused {
        inputFocused = false
      }
      reconcilePolling()
    }
    .onChange(of: inputFocused) { _, focused in
      if focused { onInteract() }
    }
  }

  private var headerRow: some View {
    HStack(spacing: 6) {
      Image(systemName: "bubble.left.and.text.bubble.right.fill")
        .font(.system(size: 12, weight: .semibold))
        .foregroundStyle(theme.accentPrimary)
      Text("AI 对话")
        .font(ClayMetrics.fontSubTitle)
        .foregroundStyle(theme.inkPrimary)
      if isConfigured && !modelLabel.isEmpty {
        Text(modelLabel)
          .font(ClayMetrics.fontTag)
          .foregroundStyle(theme.inkMuted)
          .lineLimit(1)
      }
      Spacer(minLength: 4)
      Button(action: onOpenFullWorkspace) {
        HStack(spacing: 3) {
          Text(isConfigured ? "完整" : "配置")
            .font(ClayMetrics.fontTag)
          Image(systemName: "arrow.up.right")
            .font(.system(size: 8.5, weight: .semibold))
        }
        .foregroundStyle(theme.isDark ? theme.accentPrimary : theme.inkPrimary)
        .padding(.horizontal, 7)
        .padding(.vertical, 3)
        .background(theme.activeWashSurface, in: RoundedRectangle(cornerRadius: ClayMetrics.radiusSegment, style: .continuous))
      }
      .buttonStyle(.clayPlain)
      .focusEffectDisabled()
      .clayHoverTooltip("打开完整 AI 对话记录与模型连接配置", theme: theme)
      ClayFlyoutCloseButton(theme: theme)
    }
  }

  private var unconfiguredCard: some View {
    VStack(alignment: .leading, spacing: 8) {
      Text("尚未配置大模型接口")
        .font(ClayMetrics.fontSegment)
        .foregroundStyle(theme.inkPrimary)
      Text("支持 OpenAI 兼容接口与本地模型；配好后可直接在右键卡片与侧边面板连续聊天、自然语言点舞或设提醒。")
        .font(ClayMetrics.fontTag)
        .foregroundStyle(theme.inkSecondary)
        .fixedSize(horizontal: false, vertical: true)
      Spacer(minLength: 0)
      Button(action: onOpenFullWorkspace) {
        HStack(spacing: 5) {
          Text("去配置模型接口")
            .font(ClayMetrics.fontSegment)
          Image(systemName: "arrow.up.right")
            .font(.system(size: 10, weight: .semibold))
        }
        .foregroundStyle(theme.onAccentText)
        .frame(maxWidth: .infinity)
        .padding(.vertical, 7.5)
        .background(theme.accentPrimary, in: RoundedRectangle(cornerRadius: ClayMetrics.radiusSurface, style: .continuous))
      }
      .buttonStyle(.clayPlain)
      .focusEffectDisabled()
    }
    .padding(10)
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    .background(theme.itemSurface, in: RoundedRectangle(cornerRadius: ClayMetrics.radiusSurface, style: .continuous))
  }

  private var transcriptStream: some View {
    ScrollViewReader { proxy in
      ScrollView(.vertical) {
        VStack(alignment: .leading, spacing: 5.5) {
          if chatTurns.isEmpty && pendingMessage == nil {
            Text("说句话，或直接点名“跳社会摇 / 端杯水 / 15分钟后提醒我休息”，奶蛙会边回话边在桌面演给你看。")
              .font(ClayMetrics.fontTag)
              .foregroundStyle(theme.inkMuted)
              .fixedSize(horizontal: false, vertical: true)
              .padding(8)
              .frame(maxWidth: .infinity, alignment: .leading)
              .background(theme.itemSurface, in: RoundedRectangle(cornerRadius: ClayMetrics.radiusSurface, style: .continuous))
          } else {
            ForEach(chatTurns.suffix(6)) { turn in
              let isUser = (turn.role == .user)
              VStack(alignment: .leading, spacing: 2) {
                Text(isUser ? "你" : "奶蛙")
                  .font(ClayMetrics.fontTag)
                  .foregroundStyle(isUser ? theme.inkMuted : (theme.isDark ? theme.accentPrimary : theme.inkSecondary))
                Text(turn.text)
                  .font(ClayMetrics.fontSettingCaption)
                  .foregroundStyle(theme.inkPrimary)
                  .fixedSize(horizontal: false, vertical: true)
              }
              .padding(.horizontal, 8.5)
              .padding(.vertical, 6)
              .frame(maxWidth: .infinity, alignment: .leading)
              .background(
                RoundedRectangle(cornerRadius: ClayMetrics.radiusSurface, style: .continuous)
                  .fill(isUser ? theme.controlTrackSurface.opacity(0.75) : theme.activeWashSurface.opacity(0.5))
              )
            }
            if let pending = pendingMessage {
              VStack(alignment: .leading, spacing: 2) {
                Text("你")
                  .font(ClayMetrics.fontTag)
                  .foregroundStyle(theme.inkMuted)
                Text(pending)
                  .font(ClayMetrics.fontSettingCaption)
                  .foregroundStyle(theme.inkPrimary)
                  .fixedSize(horizontal: false, vertical: true)
              }
              .padding(.horizontal, 8.5)
              .padding(.vertical, 6)
              .frame(maxWidth: .infinity, alignment: .leading)
              .background(theme.controlTrackSurface.opacity(0.75), in: RoundedRectangle(cornerRadius: ClayMetrics.radiusSurface, style: .continuous))
            }
            if isThinking {
              HStack(spacing: 5) {
                Circle().fill(theme.accentPrimary).frame(width: 5, height: 5)
                Text(activeThought ?? "小脑瓜正在组织语言…")
                  .font(ClayMetrics.fontTag)
                  .foregroundStyle(theme.inkSecondary)
                  .lineLimit(2)
              }
              .padding(.horizontal, 8.5)
              .padding(.vertical, 6)
              .frame(maxWidth: .infinity, alignment: .leading)
              .background(theme.activeWashSurface.opacity(0.42), in: RoundedRectangle(cornerRadius: ClayMetrics.radiusSurface, style: .continuous))
            }
          }
          Color.clear.frame(height: 1).id("ai_flyout_bottom")
        }
      }
      .scrollIndicators(.hidden)
      .scrollDisabled(!isFlyoutActive)
      .onChange(of: chatTurns.count) { _, _ in
        withAnimation(.easeOut(duration: 0.14)) { proxy.scrollTo("ai_flyout_bottom", anchor: .bottom) }
      }
      .onChange(of: isThinking) { _, _ in
        withAnimation(.easeOut(duration: 0.14)) { proxy.scrollTo("ai_flyout_bottom", anchor: .bottom) }
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
  }

  private var chatInputRow: some View {
    let hasText = !chatDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    return HStack(spacing: 6) {
      ZStack(alignment: .leading) {
        if chatDraft.isEmpty {
          Text(isThinking ? "奶蛙正在组织语言…" : "继续聊两句，回车发送…")
            .font(ClayMetrics.fontTag)
            .foregroundStyle(theme.inkMuted)
            .lineLimit(1)
            .allowsHitTesting(false)
        }
        TextField("", text: $chatDraft)
          .textFieldStyle(.plain)
          .focusEffectDisabled()
          .focused($inputFocused)
          .font(ClayMetrics.fontTag)
          .foregroundStyle(theme.inkPrimary)
          .tint(theme.accentPrimary)
          .disabled(isThinking)
          .onSubmit(send)
      }
      if hasText && !isThinking {
        Button(action: send) {
          Image(systemName: "arrow.up.circle.fill")
            .font(.system(size: 14, weight: .semibold))
            .foregroundStyle(theme.accentPrimary)
            .frame(width: 22, height: 22)
        }
        .buttonStyle(.clayPlain)
        .focusEffectDisabled()
        .clayHoverTooltip("发送 (Enter)", theme: theme)
      }
    }
    .padding(.horizontal, 8.5)
    .frame(height: 29)
    .background(
      RoundedRectangle(cornerRadius: ClayMetrics.radiusSurface, style: .continuous)
        .fill(inputFocused ? theme.inputFocusSurface : theme.inputSurface)
    )
  }

  private func send() {
    let trimmed = chatDraft.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty, !isThinking else { return }
    onInteract()
    chatDraft = ""
    pendingMessage = trimmed
    isThinking = true
    reconcilePolling()
    Task { @MainActor in
      _ = await autonomy.sendChatMessageToNaiwa(trimmed)
      syncFromAutonomy()
      reconcilePolling()
    }
  }

  private func reconcilePolling() {
    if isFlyoutActive && isThinking {
      startPolling()
    } else {
      stopPolling()
    }
  }

  private func startPolling() {
    guard pollTimer == nil else { return }
    let t = Timer(timeInterval: 0.45, repeats: true) { _ in
      MainActor.assumeIsolated {
        syncFromAutonomy()
        if !isThinking || !isFlyoutActive {
          stopPolling()
        }
      }
    }
    t.tolerance = 0.1
    RunLoop.main.add(t, forMode: .common)
    pollTimer = t
  }

  private func stopPolling() {
    pollTimer?.invalidate()
    pollTimer = nil
  }

  private func syncFromAutonomy() {
    let nextConfigured = autonomy.isSlowBrainConfigured
    if isConfigured != nextConfigured { isConfigured = nextConfigured }
    let nextThinking = autonomy.isBrainThinking
    if isThinking != nextThinking { isThinking = nextThinking }
    let nextPending = autonomy.pendingUserChatMessage
    if pendingMessage != nextPending { pendingMessage = nextPending }
    let nextThought = autonomy.activeThinkingThought
    if activeThought != nextThought { activeThought = nextThought }
    let nextTurns = autonomy.brainChatTurns
    if chatTurns != nextTurns { chatTurns = nextTurns }
    let profile = autonomy.activeBrainProfile
    let nextModel = profile.modelId.isEmpty ? profile.shortLabel : profile.modelId
    if modelLabel != nextModel { modelLabel = nextModel }
  }
}
