import Cocoa
import Observation
import PetCore
import SettingsDomain
import SwiftUI

/// First-class pluggable AI Chat & Slow-Brain Companion module (`defaultEnabled = false`).
/// Regular users who do not install/configure an LLM see ZERO chat inputs and ZERO API forms.
/// Once enabled AND configured with a ready model, unlocks the single-line Quick Card chat input
/// and the dedicated `对话` workspace tab.
@MainActor
@Observable
public final class AIChatCapabilityModule: PetCapabilityModule {
  public let descriptor = CapabilityModuleDescriptor(
    id: CapabilityModuleId.aiChat,
    displayName: "AI 对话",
    tagline: "接入大模型与奶蛙轻声聊天、自然语言点舞",
    detailDescription: "支持 OpenAI 兼容接口与本地模型；开启并配好接口后，右键卡片自动解锁轻对话输入框。",
    categoryLabel: "智能陪伴",
    iconKind: .aiChat,
    defaultEnabled: false
  )

  public private(set) var isActive: Bool = false
  @ObservationIgnored private weak var runtimeContext: CapabilityRuntimeContext?

  public init() {}

  public var isReadyForChat: Bool {
    guard isActive, let autonomy = runtimeContext?.autonomyController else { return false }
    return autonomy.isSlowBrainConfigured
  }

  public func bindRuntime(_ context: CapabilityRuntimeContext) {
    runtimeContext = context
  }

  public func activate(context: CapabilityRuntimeContext) {
    guard !isActive else { return }
    runtimeContext = context
    isActive = true
    context.autonomyController?.allowsAutonomousReflection = true
  }

  public func deactivate(context: CapabilityRuntimeContext) {
    guard isActive else { return }
    context.revokePlayback(moduleId: descriptor.id)
    isActive = false
    context.autonomyController?.allowsAutonomousReflection = false
  }

  public func homeSummaryBadge() -> String? {
    guard isActive, let autonomy = runtimeContext?.autonomyController else { return nil }
    if autonomy.isSlowBrainConfigured {
      let profile = autonomy.activeBrainProfile
      let model = profile.modelId.isEmpty ? profile.shortLabel : profile.modelId
      return "\(model) · 已就绪"
    }
    return "待配置模型接口"
  }

  public func disabledDataHint() -> String? {
    guard let autonomy = runtimeContext?.autonomyController else { return nil }
    let profile = autonomy.activeBrainProfile
    if profile.kind != .offlineRules && !profile.modelId.isEmpty {
      return "已保留模型配置 · \(profile.modelId)"
    }
    return nil
  }

  public func contributedTabs() -> [CapabilityTabDescriptor] {
    guard isActive else { return [] }
    return [
      CapabilityTabDescriptor(
        routeId: PetHubRouteId.aiChat,
        moduleId: descriptor.id,
        title: "对话",
        tooltip: isReadyForChat ? "和奶蛙轻声聊天与模型设置" : "配置 AI 模型以解锁对话",
        iconKind: .aiChat,
        badgeCount: nil,
        hasHighlightDot: isReadyForChat
      ),
    ]
  }

  public func makeTabView(routeId: String, context: CapabilityRuntimeContext) -> AnyView? {
    guard isActive, routeId == PetHubRouteId.aiChat, let autonomy = context.autonomyController else { return nil }
    return AnyView(AIChatDashboardView(module: self, autonomy: autonomy, theme: context.themeController))
  }

  public func quickSurfaceDescriptor(context: CapabilityRuntimeContext) -> CapabilityQuickSurfaceDescriptor? {
    guard isActive else { return nil }
    let ready = isReadyForChat
    let status = ready
      ? "\(homeSummaryBadge() ?? "已就绪") · 卡片顶栏可直接聊"
      : "待配置模型（配好后卡片自动解锁输入框）"
    return CapabilityQuickSurfaceDescriptor(
      moduleId: descriptor.id,
      title: descriptor.displayName,
      statusLine: status,
      iconKind: .aiChat,
      badgeCount: nil,
      hasHighlightDot: ready,
      primaryRouteId: PetHubRouteId.aiChat,
      supportsQuickFlyout: true,
      quickActions: ready
        ? []
        : [
          CapabilityQuickAction(
            id: "ai_chat.open",
            title: "去配置",
            tooltip: "填写大模型接口后，右键卡片将自动解锁轻对话输入框",
            isPrimary: true,
            dismissesQuickMenu: true
          ) {
            context.onExpandMainWindowToRoute?(PetHubRouteId.aiChat)
          },
        ]
    )
  }

  public func makeQuickFlyoutView(
    context: CapabilityRuntimeContext,
    onDismissAll: @escaping @MainActor () -> Void,
    onInteract: @escaping @MainActor () -> Void
  ) -> AnyView? {
    guard isActive, let autonomy = context.autonomyController else { return nil }
    return AnyView(
      AIChatQuickFlyoutView(
        module: self,
        autonomy: autonomy,
        theme: context.themeController,
        onOpenFullWorkspace: {
          onDismissAll()
          context.onExpandMainWindowToRoute?(PetHubRouteId.aiChat)
        },
        onInteract: onInteract
      )
    )
  }
}

// MARK: - Dedicated AI Chat & Model Connection Dashboard (Clay UI Kit v1.0)

@MainActor
struct AIChatDashboardView: View {
  let module: AIChatCapabilityModule
  let autonomy: PetAutonomyController
  @Bindable var theme: ThemeController

  @State private var chatDraft: String = ""
  @State private var showConnectionSettings: Bool = false
  @State private var brainProfileId: String = "custom_openai"
  @State private var baseURLDraft: String = ""
  @State private var modelIdDraft: String = ""
  @State private var apiKeyDraft: String = ""
  @State private var hasSavedKey: Bool = false
  @State private var privacyRedacted: Bool = true
  @State private var autonomyIntervalSeconds: Int = 120
  @State private var brainEnabled: Bool = true
  @State private var isThinking: Bool = false
  @State private var isConfigured: Bool = false
  @State private var statusText: String = ""
  @State private var pendingMessage: String? = nil
  @State private var activeThought: String? = nil
  @State private var chatTurns: [BrainChatTurn] = []
  @State private var testResult: BrainConnectionTestResult? = nil
  @State private var pollTimer: Timer? = nil
  @State private var lastSyncedProfileId: String? = nil

  private var activePreset: BrainModelProfile {
    BrainModelProfile.preset(id: brainProfileId)
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      if isConfigured {
        chatSection
      } else {
        unconfiguredNotice
      }
      connectionSection
    }
    .onAppear {
      syncFromAutonomy(forceProfileFields: true)
      showConnectionSettings = !isConfigured
      startPolling()
    }
    .onDisappear {
      pollTimer?.invalidate()
      pollTimer = nil
    }
  }

  private var unconfiguredNotice: some View {
    VStack(alignment: .leading, spacing: 6) {
      HStack(spacing: 6) {
        Circle()
          .fill(theme.stampMuted)
          .frame(width: 6, height: 6)
        Text("配置模型后解锁对话")
          .font(ClayMetrics.fontSubTitle)
          .foregroundStyle(theme.inkPrimary)
      }
      Text("填写下方模型接口并开启开关后，右键随手卡片会自动显示轻对话输入框，你可以直接聊天或用自然语言点播全套 60fps 动作。")
        .font(ClayMetrics.fontSettingCaption)
        .foregroundStyle(theme.inkSecondary)
        .fixedSize(horizontal: false, vertical: true)
    }
    .padding(ClayMetrics.itemPadding)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(theme.itemSurface, in: RoundedRectangle(cornerRadius: ClayMetrics.radiusSurface, style: .continuous))
  }

  private var chatSection: some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack(spacing: 6) {
        ClaySectionHeader("和奶蛙说句话", theme: theme)
        Spacer(minLength: 4)
        Text("\(activePreset.shortLabel) · \(modelIdDraft.isEmpty ? "已连" : modelIdDraft)")
          .font(ClayMetrics.fontTag)
          .foregroundStyle(theme.isDark ? theme.accentPrimary : theme.inkPrimary)
          .padding(.horizontal, 7)
          .padding(.vertical, 2.5)
          .background(theme.activeWashSurface, in: RoundedRectangle(cornerRadius: ClayMetrics.radiusSegment, style: .continuous))
        if !chatTurns.isEmpty {
          ClayActionChip(title: "清空", theme: theme) {
            autonomy.clearBrainChatHistory()
            syncFromAutonomy(forceProfileFields: false)
          }
        }
      }

      VStack(alignment: .leading, spacing: 9) {
        if chatTurns.isEmpty && pendingMessage == nil {
          Text("随时写一句话，奶蛙会在桌面用动作和气泡回应你；也可以直接点名“跳社会摇 / 端杯水 / 装晕 / 15分钟后提醒…”。")
            .font(ClayMetrics.fontSettingCaption)
            .foregroundStyle(theme.inkMuted)
            .fixedSize(horizontal: false, vertical: true)
        } else {
          VStack(alignment: .leading, spacing: 6) {
            ForEach(chatTurns.suffix(8)) { turn in
              chatTurnRow(turn)
            }
            if let pending = pendingMessage {
              optimisticRow(pending)
            }
            if isThinking {
              thinkingRow(activeThought ?? "小脑瓜正在偷偷组织语言…")
            }
          }
        }

        HStack(spacing: 6) {
          ClayCompactTextField(
            text: $chatDraft,
            placeholder: isThinking ? "奶蛙正在组织语言…" : "跟奶蛙说句悄悄话，或点一支舞…",
            theme: theme,
            onSubmit: sendChat
          )
          .disabled(isThinking)

          ClayActionChip(
            title: isThinking ? "想一想…" : "发送",
            theme: theme,
            primary: !chatDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !isThinking
          ) {
            sendChat()
          }
          .disabled(isThinking)
        }
      }
      .padding(ClayMetrics.itemPadding)
      .frame(maxWidth: .infinity, alignment: .leading)
      .background(theme.itemSurface, in: RoundedRectangle(cornerRadius: ClayMetrics.radiusSurface, style: .continuous))
    }
  }

  private var connectionSection: some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack(spacing: 6) {
        ClaySectionHeader("模型连接配置", theme: theme)
        Spacer(minLength: 4)
        HStack(spacing: 5) {
          Circle()
            .fill(isConfigured ? theme.accentPrimary : (brainEnabled ? theme.stampMuted : theme.inkFaint))
            .frame(width: 6, height: 6)
          Text(isConfigured ? "已就绪" : (brainEnabled ? "待配置" : "已停用"))
            .font(ClayMetrics.fontTag)
            .foregroundStyle(isConfigured ? (theme.isDark ? theme.accentPrimary : theme.inkPrimary) : theme.inkMuted)
        }
        if isConfigured {
          ClayActionChip(title: showConnectionSettings ? "收起" : "展开配置", theme: theme) {
            withAnimation(.easeOut(duration: 0.16)) {
              showConnectionSettings.toggle()
            }
          }
        }
      }

      if showConnectionSettings || !isConfigured {
        VStack(alignment: .leading, spacing: 11) {
          ClaySettingRow(title: "启用模型连接", subtitle: statusText, theme: theme) {
            ClayToggle(
              isOn: Binding(
                get: { brainEnabled },
                set: { enabled in
                  brainEnabled = enabled
                  autonomy.updateBrainConfig { $0.enabled = enabled }
                  syncFromAutonomy(forceProfileFields: false)
                }
              ),
              theme: theme
            )
          }

          VStack(alignment: .leading, spacing: 5) {
            Text("模型来源")
              .font(ClayMetrics.fontSettingCaption)
              .foregroundStyle(theme.inkMuted)
            let remotePresets = BrainModelProfile.presets.filter { $0.kind != .offlineRules }
            let row1 = Array(remotePresets.prefix(4))
            let row2 = Array(remotePresets.dropFirst(4))
            VStack(alignment: .leading, spacing: 5) {
              HStack(spacing: 5) {
                ForEach(row1) { presetPill($0) }
                Spacer(minLength: 0)
              }
              if !row2.isEmpty {
                HStack(spacing: 5) {
                  ForEach(row2) { presetPill($0) }
                  Spacer(minLength: 0)
                }
              }
            }
          }

          ClaySettingRow(title: "接口地址", subtitle: "OpenAI 兼容", theme: theme) {
            ClayCompactTextField(
              text: Binding(
                get: { baseURLDraft },
                set: { baseURLDraft = $0; commitDrafts() }
              ),
              placeholder: activePreset.baseURL.isEmpty ? "https://你的接口/v1" : activePreset.baseURL,
              theme: theme,
              isMonospace: true,
              onSubmit: commitDrafts
            )
            .frame(width: 248)
          }

          ClaySettingRow(title: "模型名称", subtitle: "可填任意模型", theme: theme) {
            ClayCompactTextField(
              text: Binding(
                get: { modelIdDraft },
                set: { modelIdDraft = $0; commitDrafts() }
              ),
              placeholder: activePreset.modelId,
              theme: theme,
              isMonospace: true,
              onSubmit: commitDrafts
            )
            .frame(width: 248)
          }

          ClaySettingRow(
            title: "API 密钥",
            subtitle: hasSavedKey ? "已存钥匙串" : (activePreset.requiresAPIKey ? "仅存钥匙串" : "本地可留空"),
            theme: theme
          ) {
            HStack(spacing: 6) {
              ClayCompactSecureField(
                text: $apiKeyDraft,
                placeholder: hasSavedKey ? "••••••••（已保存）" : "粘贴 sk-…",
                theme: theme,
                onSubmit: saveKeyDraft
              )
              .frame(width: (!apiKeyDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || hasSavedKey) ? 188 : 248)

              if !apiKeyDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                ClayActionChip(title: "存入", theme: theme, primary: true, action: saveKeyDraft)
              } else if hasSavedKey {
                ClayActionChip(title: "清除", theme: theme) {
                  _ = autonomy.clearBrainAPIKey(forProfileId: brainProfileId)
                  syncFromAutonomy(forceProfileFields: false)
                }
              }
            }
          }

          ClaySettingRow(title: "隐私脱敏", subtitle: "仅传场景大类，不传窗口标题", theme: theme) {
            ClayToggle(
              isOn: Binding(
                get: { privacyRedacted },
                set: { val in
                  privacyRedacted = val
                  autonomy.updateBrainConfig { $0.privacyRedacted = val }
                  syncFromAutonomy(forceProfileFields: false)
                }
              ),
              theme: theme
            )
          }

          ClaySettingRow(title: "自主思考节律", subtitle: "安静演戏，少弹气泡", theme: theme) {
            ClayTextSegmentedControl(
              selection: Binding(
                get: { autonomyIntervalSeconds },
                set: { sec in
                  autonomyIntervalSeconds = sec
                  autonomy.updateBrainConfig { $0.autonomyIntervalSeconds = sec }
                  syncFromAutonomy(forceProfileFields: false)
                }
              ),
              options: [
                ClayTextSegmentedOption(value: 0, label: "仅聊"),
                ClayTextSegmentedOption(value: 60, label: "1m"),
                ClayTextSegmentedOption(value: 120, label: "2m"),
                ClayTextSegmentedOption(value: 240, label: "4m"),
              ],
              theme: theme,
              horizontalPadding: 7
            )
            .fixedSize(horizontal: true, vertical: false)
          }

          HStack(spacing: 6) {
            ClayActionChip(title: isThinking ? "检测中…" : "测试连接", theme: theme, primary: true) {
              commitDrafts()
              let key = apiKeyDraft.trimmingCharacters(in: .whitespacesAndNewlines)
              if !key.isEmpty, autonomy.saveBrainAPIKey(key, forProfileId: brainProfileId) {
                apiKeyDraft = ""
              }
              Task { @MainActor in
                _ = await autonomy.testBrainConnection()
                syncFromAutonomy(forceProfileFields: false)
              }
            }
            .disabled(isThinking)

            if isConfigured {
              ClayActionChip(title: "思考一次", theme: theme) {
                commitDrafts()
                Task { @MainActor in
                  await autonomy.triggerSlowBrainReflectionNow()
                  syncFromAutonomy(forceProfileFields: false)
                }
              }
              .disabled(isThinking)
            }

            Spacer(minLength: 4)

            if let res = testResult {
              Text(res.success ? "✓ \(res.latencyMs)ms" : "未连通")
                .font(ClayMetrics.fontMonoMeta)
                .foregroundStyle(res.success ? (theme.isDark ? theme.accentPrimary : theme.inkPrimary) : theme.destructiveWarm)
                .lineLimit(1)
            }
          }
        }
        .padding(ClayMetrics.itemPadding)
        .background(theme.itemSurface, in: RoundedRectangle(cornerRadius: ClayMetrics.radiusSurface, style: .continuous))
      }
    }
  }

  private func presetPill(_ preset: BrainModelProfile) -> some View {
    let selected = (brainProfileId == preset.id)
    return Button {
      autonomy.selectBrainProfile(preset.id)
      syncFromAutonomy(forceProfileFields: true)
    } label: {
      Text(preset.shortLabel)
        .font(ClayMetrics.fontSegment)
        .foregroundStyle(selected ? theme.onAccentText : theme.inkSecondary)
        .lineLimit(1)
        .fixedSize(horizontal: true, vertical: false)
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(
          RoundedRectangle(cornerRadius: ClayMetrics.radiusSegment, style: .continuous)
            .fill(selected ? theme.accentPrimary : theme.controlTrackSurface)
        )
    }
    .buttonStyle(.clayPlain)
    .focusEffectDisabled()
  }

  private func chatTurnRow(_ turn: BrainChatTurn) -> some View {
    let isUser = (turn.role == .user)
    return VStack(alignment: .leading, spacing: 3) {
      HStack(spacing: 6) {
        Text(isUser ? "你" : "奶蛙")
          .font(ClayMetrics.fontTag)
          .foregroundStyle(isUser ? theme.inkSecondary : (theme.isDark ? theme.accentPrimary : theme.inkPrimary))
          .padding(.horizontal, 5)
          .padding(.vertical, 1)
          .background(
            RoundedRectangle(cornerRadius: ClayMetrics.radiusSegment, style: .continuous)
              .fill(isUser ? theme.controlTrackSurface : theme.activeWashSurface)
          )
        if !isUser, let act = turn.actionId, !act.isEmpty, act != "idle.front" {
          Text(PetAutonomyController.intentTitle(act))
            .font(ClayMetrics.fontTag)
            .foregroundStyle(theme.inkMuted)
        }
      }
      Text(turn.text)
        .font(ClayMetrics.fontSettingTitle)
        .foregroundStyle(theme.inkPrimary)
        .fixedSize(horizontal: false, vertical: true)
    }
    .padding(.horizontal, 10)
    .padding(.vertical, 7)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(
      RoundedRectangle(cornerRadius: ClayMetrics.radiusSegment, style: .continuous)
        .fill(isUser ? theme.controlTrackSurface.opacity(0.65) : theme.activeWashSurface.opacity(0.42))
    )
  }

  private func optimisticRow(_ text: String) -> some View {
    VStack(alignment: .leading, spacing: 3) {
      Text("你")
        .font(ClayMetrics.fontTag)
        .foregroundStyle(theme.inkSecondary)
        .padding(.horizontal, 5)
        .padding(.vertical, 1)
        .background(theme.controlTrackSurface, in: RoundedRectangle(cornerRadius: ClayMetrics.radiusSegment, style: .continuous))
      Text(text)
        .font(ClayMetrics.fontSettingTitle)
        .foregroundStyle(theme.inkPrimary)
        .fixedSize(horizontal: false, vertical: true)
    }
    .padding(.horizontal, 10)
    .padding(.vertical, 7)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(theme.controlTrackSurface.opacity(0.65), in: RoundedRectangle(cornerRadius: ClayMetrics.radiusSegment, style: .continuous))
  }

  private func thinkingRow(_ thought: String) -> some View {
    VStack(alignment: .leading, spacing: 4) {
      HStack(spacing: 6) {
        Circle().fill(theme.accentPrimary).frame(width: 6, height: 6)
        Text("奶蛙 · 脑内小剧场")
          .font(ClayMetrics.fontTag)
          .foregroundStyle(theme.isDark ? theme.accentPrimary : theme.inkPrimary)
      }
      Text(thought)
        .font(ClayMetrics.fontSettingCaption.italic())
        .foregroundStyle(theme.inkSecondary)
        .fixedSize(horizontal: false, vertical: true)
    }
    .padding(.horizontal, 10)
    .padding(.vertical, 8)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(theme.activeWashSurface.opacity(0.45), in: RoundedRectangle(cornerRadius: ClayMetrics.radiusSegment, style: .continuous))
  }

  private func sendChat() {
    let trimmed = chatDraft.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty, !isThinking else { return }
    chatDraft = ""
    pendingMessage = trimmed
    isThinking = true
    Task { @MainActor in
      _ = await autonomy.sendChatMessageToNaiwa(trimmed)
      syncFromAutonomy(forceProfileFields: false)
    }
  }

  private func commitDrafts() {
    let pid = brainProfileId
    let url = baseURLDraft.trimmingCharacters(in: .whitespacesAndNewlines)
    let model = modelIdDraft.trimmingCharacters(in: .whitespacesAndNewlines)
    autonomy.updateBrainConfig { cfg in
      var ov = cfg.profileOverrides[pid] ?? BrainProfileOverride()
      ov.baseURL = url.isEmpty ? nil : url
      ov.modelId = model.isEmpty ? nil : model
      cfg.profileOverrides[pid] = ov
    }
    syncFromAutonomy(forceProfileFields: false)
  }

  private func saveKeyDraft() {
    let key = apiKeyDraft.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !key.isEmpty else { return }
    if autonomy.saveBrainAPIKey(key, forProfileId: brainProfileId) {
      apiKeyDraft = ""
      syncFromAutonomy(forceProfileFields: false)
    }
  }

  private func startPolling() {
    pollTimer?.invalidate()
    let t = Timer(timeInterval: 0.45, repeats: true) { _ in
      MainActor.assumeIsolated {
        syncFromAutonomy(forceProfileFields: false)
      }
    }
    t.tolerance = 0.1
    RunLoop.main.add(t, forMode: .common)
    pollTimer = t
  }

  private func syncFromAutonomy(forceProfileFields: Bool) {
    let cfg = autonomy.brainConfig
    let profile = cfg.resolvedActiveProfile
    brainEnabled = cfg.enabled
    brainProfileId = profile.id
    privacyRedacted = cfg.privacyRedacted
    autonomyIntervalSeconds = cfg.autonomyIntervalSeconds
    isConfigured = autonomy.isSlowBrainConfigured
    isThinking = autonomy.isBrainThinking
    pendingMessage = autonomy.pendingUserChatMessage
    activeThought = autonomy.activeThinkingThought
    statusText = autonomy.lastBrainStatusText
    testResult = autonomy.lastBrainTestResult
    chatTurns = autonomy.brainChatTurns
    hasSavedKey = autonomy.hasBrainAPIKey(forProfileId: profile.id)
    if forceProfileFields || lastSyncedProfileId != profile.id {
      lastSyncedProfileId = profile.id
      baseURLDraft = profile.baseURL
      modelIdDraft = profile.modelId
      apiKeyDraft = ""
    }
  }
}

extension AIChatCapabilityModule: WindowPresentationCapability {
  public var windowRoute: String { PetHubRouteId.aiChat }
  public var routeAlias: String { "ai" }
  public var windowLayout: CapabilityWindowLayout { .conversation }
}
