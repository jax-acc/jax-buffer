import SwiftUI

struct WellnessReminderDashboardView: View {
  @Bindable var module: WellnessReminderCapabilityModule
  let scheduler: PetSchedulerService
  let themeController: ThemeController

  @State private var showComposer = false
  @State private var expandedRule: String?
  @State private var title = ""
  @State private var mode: Mode = .countdown
  @State private var urgency = "gentle"
  @State private var minutes = 15
  @State private var hour = 18
  @State private var minute = 30
  @State private var saveFailed = false

  private enum Mode { case countdown, daily }
  private var theme: ThemeController { themeController }
  private let drawerSpring = Animation.spring(response: 0.28, dampingFraction: 0.84)
  private let urgencyOptions = [
    ClayTextSegmentedOption(value: "gentle", label: "温和避让", tooltip: "全屏演示、会议或游戏期间自动延后，不打断专注"),
    ClayTextSegmentedOption(value: "strict", label: "强提醒", tooltip: "重要事项准点送达，即使全屏或专注期间也会提醒"),
  ]

  var body: some View {
    let _ = scheduler.tickRevision
    VStack(alignment: .leading, spacing: ClayMetrics.itemSpacing * 2) {
      hero
      if showComposer {
        composer.transition(.opacity.combined(with: .move(edge: .top)))
      }
      let custom = module.rules.filter { !$0.isPreset }
      if !custom.isEmpty { ruleGroup("我的定时", rules: custom) }
      ruleGroup("日常照顾", rules: module.rules.filter(\.isPreset))
    }

  }

  private var hero: some View {
    let next = module.nextReminder
    return VStack(alignment: .leading, spacing: ClayMetrics.itemSpacing) {
      HStack(alignment: .firstTextBaseline, spacing: ClayMetrics.itemSpacing) {
        Text(next.map { "下一条 · \($0.rule.title)" } ?? "暂无运行中的提醒")
          .font(ClayMetrics.fontSubTitle)
          .foregroundStyle(theme.inkPrimary)
          .lineLimit(1)
        Spacer(minLength: 4)
        Text("今日已照顾自己 \(module.todayTotalCompleted) 次")
          .font(ClayMetrics.fontSettingCaption)
          .foregroundStyle(theme.inkMuted)
          .fixedSize()
      }

      HStack(spacing: ClayMetrics.itemSpacing) {
        Text(next.map { countdownDigits($0.seconds) } ?? "--:--")
          .font(ClayMetrics.fontReminderCountdown)
          .foregroundStyle(theme.inkPrimary)
          .contentTransition(.numericText())
        Spacer(minLength: 4)
        HStack(spacing: 5) {
          Circle()
            .fill(theme.accentPrimary)
            .frame(width: 5, height: 5)
          Text(module.guardStatus)
            .font(ClayMetrics.fontTag)
            .foregroundStyle(theme.inkSecondary)
        }
        .padding(.horizontal, ClayMetrics.itemSpacing)
        .padding(.vertical, 4)
        .background(theme.controlTrackSurface, in: Capsule())
        .clayHoverTooltip("当前提醒守卫状态：全屏、会议或小游戏期间温和规则会自动避让", theme: theme)
      }

      GeometryReader { proxy in
        Capsule().fill(theme.controlTrackSurface)
        Capsule()
          .fill(theme.accentPrimary.opacity(intervalProgress == nil ? 0.28 : 1))
          .frame(width: proxy.size.width * (intervalProgress ?? 0.08))
      }
      .frame(height: 4)

      HStack(spacing: ClayMetrics.itemSpacing) {
        HStack(spacing: ClayMetrics.itemSpacing) {
          ClayToggle(isOn: $module.followToFocusEnabled, theme: theme)
            .accessibilityLabel("跟随提醒")
          VStack(alignment: .leading, spacing: 2) {
            Text("跟随提醒").font(ClayMetrics.fontSettingTitle).foregroundStyle(theme.inkPrimary)
            Text("到点跳到当前焦点旁").font(ClayMetrics.fontSettingCaption).foregroundStyle(theme.inkMuted)
          }
        }
        .clayHoverTooltip("开启后，到点提醒时奶蛙会轻轻跳到你正在使用的窗口旁边", theme: theme)
        Spacer(minLength: 4)
        ClayActionChip(
          title: showComposer ? "收起" : "+ 新建提醒",
          theme: theme,
          primary: true,
          minHeight: ClayMetrics.navButtonHeight,
          tooltip: showComposer ? "收起新建提醒表单" : "新建一条倒计时或每日定点提醒"
        ) {
          withAnimation(drawerSpring) { showComposer.toggle() }
        }
      }
      .padding(.top, 4)
    }
    .padding(ClayMetrics.itemPadding)
    .background(theme.itemSurface, in: RoundedRectangle(cornerRadius: ClayMetrics.radiusSurface))
  }

  private func countdownDigits(_ seconds: Int) -> String {
    if seconds >= 3600 { return String(format: "%02d:%02d:%02d", seconds / 3600, (seconds / 60) % 60, seconds % 60) }
    return String(format: "%02d:%02d", seconds / 60, seconds % 60)
  }

  private var intervalProgress: Double? {
    guard let next = module.nextReminder,
          case .interval(let minutes, _) = next.rule.trigger,
          !scheduler.isSnoozed(ruleId: next.rule.id) else { return nil }
    return min(1, max(0, 1 - Double(next.seconds) / (Double(max(1, minutes)) * 60)))
  }

  private var composer: some View {
    VStack(alignment: .leading, spacing: ClayMetrics.itemSpacing) {
      ClayCompactTextField(
        text: $title, placeholder: "提醒事项，例如：取外卖、团队站会、起身喝水",
        theme: theme, onSubmit: submit
      )
      HStack(spacing: ClayMetrics.itemSpacing) {
        ClayTextSegmentedControl(selection: $mode, options: [
          .init(value: .countdown, label: "倒计时", tooltip: "从现在起倒数若干分钟后提醒一次"),
          .init(value: .daily, label: "每日定点", tooltip: "每天在固定时间点重复提醒"),
        ], theme: theme)
        .accessibilityLabel("提醒时间")
        Spacer(minLength: 0)
        ClayTextSegmentedControl(selection: $urgency, options: urgencyOptions, theme: theme)
          .accessibilityLabel("提醒方式")
      }
      if mode == .countdown {
        HStack(spacing: 5) {
          ForEach([5, 15, 30, 60], id: \.self) { value in
            ClayActionChip(title: value == 60 ? "1小时" : "\(value)分", theme: theme,
                           primary: minutes == value) { minutes = value }
          }
          Spacer(minLength: 0)
          adjuster("\(minutes)分", label: "分钟数", decrease: { minutes = max(1, minutes - 1) },
                   increase: { minutes = min(240, minutes + 1) })
        }
      } else {
        HStack(spacing: 5) {
          adjuster(String(format: "%02d", hour), label: "小时",
                   decrease: { hour = (hour + 23) % 24 }, increase: { hour = (hour + 1) % 24 })
          Text(":").font(ClayMetrics.fontMonoMeta).foregroundStyle(theme.inkMuted)
          adjuster(String(format: "%02d", minute), label: "分钟",
                   decrease: { minute = (minute + 55) % 60 }, increase: { minute = (minute + 5) % 60 })
        }
        HStack(spacing: 5) {
          ForEach([600, 840, 1110, 1320], id: \.self) { time in
            ClayActionChip(title: String(format: "%02d:%02d", time / 60, time % 60), theme: theme,
                           primary: hour * 60 + minute == time) {
              hour = time / 60
              minute = time % 60
            }
          }
        }
      }
      HStack {
        if saveFailed {
          Text("提醒未保存，请重试").font(ClayMetrics.fontSettingCaption).foregroundStyle(theme.inkSecondary)
        }
        Spacer()
        ClayActionChip(title: "交给奶蛙", theme: theme, primary: true, minHeight: ClayMetrics.navButtonHeight, action: submit)
          .disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
          .opacity(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? 0.58 : 1)
      }
    }
    .padding(ClayMetrics.itemPadding)
    .background(theme.itemSurface, in: RoundedRectangle(cornerRadius: ClayMetrics.radiusSurface))
  }

  private func adjuster(_ value: String, label: String, decrease: @escaping () -> Void, increase: @escaping () -> Void) -> some View {
    HStack(spacing: 4) {
      ClayActionChip(title: "−", theme: theme, action: decrease).accessibilityLabel("减少\(label)")
      Text(value).font(ClayMetrics.fontMonoCount).foregroundStyle(theme.inkPrimary).fixedSize()
      ClayActionChip(title: "+", theme: theme, action: increase).accessibilityLabel("增加\(label)")
    }
  }

  private func submit() {
    let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !cleanTitle.isEmpty else { return }
    let trigger: ScheduleTriggerKind = mode == .countdown
      ? .oneShot(fireAtEpochMs: Int64(Date().timeIntervalSince1970 * 1000) + Int64(minutes) * 60_000)
      : .dailyClock(hour: hour, minute: minute, weekdays: [])
    guard module.addParsedNaturalReminder(.init(title: cleanTitle, trigger: trigger, urgency: urgency, confirmationSummary: "")) else {
      saveFailed = true
      return
    }
    saveFailed = false
    title = ""
    withAnimation(drawerSpring) { showComposer = false }
  }

  private func ruleGroup(_ title: String, rules: [ReminderRuleModel]) -> some View {
    VStack(alignment: .leading, spacing: ClayMetrics.itemSpacing) {
      ClaySectionHeader(title, theme: theme)
      ForEach(rules) { rule in ruleCard(rule) }
    }
  }

  private func ruleCard(_ rule: ReminderRuleModel) -> some View {
    let expanded = (module.snapshotExpandedRuleId ?? expandedRule) == rule.id
    return VStack(alignment: .leading, spacing: ClayMetrics.itemSpacing) {
      HStack(spacing: ClayMetrics.itemSpacing) {
        Button {
          withAnimation(drawerSpring) { expandedRule = expanded ? nil : rule.id }
        } label: {
          HStack(spacing: ClayMetrics.itemSpacing) {
            Image(systemName: "chevron.right")
              .font(ClayMetrics.fontTag)
              .foregroundStyle(theme.inkMuted)
              .rotationEffect(.degrees(expanded ? 90 : 0))
              .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
              HStack(spacing: 5) {
                Text(rule.title)
                  .font(ClayMetrics.fontSettingTitle.weight(.semibold))
                  .foregroundStyle(theme.inkPrimary)
                  .lineLimit(1)
                if rule.urgency == "strict" { tag("强提醒", tooltip: "重要事项：专注或全屏期间也会准点提醒") }
                if scheduler.isSnoozed(ruleId: rule.id) || rule.snoozedUntilEpochMs != nil { tag("已推迟", tooltip: "已稍后推迟，到新时间后再次提醒") }
                if module.deliveryCoordinator.pendingRuleIds.contains(rule.id) { tag("待递送", tooltip: "当前正在专注避让中，空闲后会立刻递送") }
              }
              Text(scheduleDescription(rule))
                .font(ClayMetrics.fontMonoMeta)
                .foregroundStyle(theme.inkMuted)
                .lineLimit(1)
            }
            Spacer(minLength: 0)
          }
          .contentShape(Rectangle())
        }
        .buttonStyle(.clayPlain)
        .focusEffectDisabled()
        .accessibilityHint(expanded ? "收起提醒详情" : "展开提醒详情")
        ClayToggle(isOn: Binding(get: { rule.enabled }, set: { module.setRuleEnabled(id: rule.id, enabled: $0) }), theme: theme)
          .accessibilityLabel("启用\(rule.title)")
      }
      if expanded {
        expandedControls(rule).transition(.opacity)
      }
    }
    .padding(ClayMetrics.itemPadding)
    .background(theme.itemSurface, in: RoundedRectangle(cornerRadius: ClayMetrics.radiusSurface))
  }

  private func tag(_ title: String, tooltip: String) -> some View {
    Text(title)
      .font(ClayMetrics.fontTag)
      .foregroundStyle(theme.inkSecondary)
      .padding(.horizontal, 5)
      .padding(.vertical, 2)
      .background(theme.controlTrackSurface, in: Capsule())
      .fixedSize()
      .clayHoverTooltip(tooltip, theme: theme)
  }

  private func expandedControls(_ rule: ReminderRuleModel) -> some View {
    VStack(alignment: .leading, spacing: ClayMetrics.itemSpacing) {
      if case .interval(let frequency, let activeOnly) = rule.trigger {
        HStack(spacing: ClayMetrics.itemSpacing) {
          ClayTextSegmentedControl(
            selection: Binding(get: { frequency }, set: { module.updateInterval(id: rule.id, minutes: $0) }),
            options: [20, 30, 45, 60].map { .init(value: $0, label: "\($0)分") },
            theme: theme, horizontalPadding: 7
          )
          .accessibilityLabel("提醒频率")
          Spacer(minLength: 0)
          HStack(spacing: ClayMetrics.itemSpacing) {
            Text("仅计活跃使用").font(ClayMetrics.fontSettingCaption).foregroundStyle(theme.inkSecondary).fixedSize()
            ClayToggle(isOn: Binding(get: { activeOnly }, set: {
              module.updateInterval(id: rule.id, minutes: frequency, activeUsageOnly: $0)
            }), theme: theme)
            .accessibilityLabel("仅计活跃使用")
          }
          .clayHoverTooltip("开启后只在你使用电脑时累计计时，离开座位自动暂停", theme: theme)
        }
      } else {
        ClayTextSegmentedControl(
          selection: Binding(get: { rule.urgency }, set: { module.setUrgency(id: rule.id, urgency: $0) }),
          options: urgencyOptions, theme: theme
        )
        .accessibilityLabel("提醒方式")
      }
      HStack(spacing: ClayMetrics.itemSpacing) {
        ClayActionChip(
          title: "预演效果",
          theme: theme,
          tooltip: "立刻让奶蛙演示一次这条提醒的动画与卡片"
        ) { module.triggerRuleTestNow(id: rule.id) }
        ClayActionChip(
          title: "我已完成",
          theme: theme,
          tooltip: "直接记作完成一次，并重置下轮倒计时"
        ) { module.checkInFromDashboard(rule) }
        Spacer(minLength: 0)
        if !rule.isPreset {
          ClayIconButton(theme: theme, tooltip: "删除", action: { module.deleteRule(id: rule.id) }) {
            ClayTrashCanIcon(theme: theme)
          }
        }
      }
    }
  }

  private func scheduleDescription(_ rule: ReminderRuleModel) -> String {
    let description: String
    switch rule.trigger {
    case .interval(let frequency, let activeOnly):
      description = "每 \(frequency) 分钟\(activeOnly ? "（活跃计时）" : "")"
    case .dailyClock(let hour, let minute, _):
      description = String(format: "每日 %02d:%02d", hour, minute)
    case .oneShot(let epoch):
      let date = Date(timeIntervalSince1970: Double(epoch) / 1000)
      description = "一次性 \(date.formatted(date: .omitted, time: .shortened))"
    }
    if let remaining = scheduler.remainingSeconds(for: rule.id) {
      return description + " · 还剩 " + WellnessReminderCapabilityModule.formatCompactCountdown(remaining)
    }
    if module.deliveryCoordinator.pendingRuleIds.contains(rule.id) { return description }
    return description + " · 已暂停"
  }
}
