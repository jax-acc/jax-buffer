import Cocoa
import SwiftUI

public struct ReminderCardSpec: Equatable, Sendable {
  public let title: String
  public let message: String
  public let primaryLabel: String
  public let isStrict: Bool

  public init(title: String, message: String, primaryLabel: String, isStrict: Bool) {
    self.title = title
    self.message = message
    self.primaryLabel = primaryLabel
    self.isStrict = isStrict
  }
}

extension PetChoiceBubbleController {
  var activeCardKind: ReminderCardKind {
    switch occupiedSlot {
    case .persistent: return .strictReminder
    case .transient: return .gentleReminder
    case .story: return .storyQBE
    case .none: return .none
    }
  }

  func dismissReminderCard() { dismissAccessory() }
  public func updateReminderQueueBadgeCount(_ count: Int) { setAccessoryCount(count) }

  public func presentReminderCard(
    spec: ReminderCardSpec, anchorFrame: NSRect, theme: ThemeController,
    onSelect: @escaping @MainActor (String) -> Void
  ) {
    showReminder(spec, above: anchorFrame, theme: theme, beacon: false, onSelect: onSelect)
  }

  public func presentStrictReminderBeacon(
    spec: ReminderCardSpec, anchorFrame: NSRect, theme: ThemeController,
    onSelect: @escaping @MainActor (String) -> Void
  ) {
    showReminder(spec, above: anchorFrame, theme: theme, beacon: true, onSelect: onSelect)
  }

  private func showReminder(
    _ spec: ReminderCardSpec, above anchor: NSRect, theme: ThemeController, beacon: Bool,
    onSelect: @escaping @MainActor (String) -> Void
  ) {
    presentAccessory(above: anchor, persistent: spec.isStrict, collapsed: beacon, timeout: 45,
                     onSelect: onSelect) { state, isBeacon, select in
      ClayReminderFloatingView(spec: spec, state: state, theme: theme, isBeacon: isBeacon,
                               started: Date(), onSelect: select)
    }
  }

  static func captureReminderFloatingSnapshotPNG(theme: ThemeController, to url: URL) -> Bool {
    let state = AccessoryBadgeState()
    state.queueCount = 1
    let view = NSHostingView(rootView: ClayReminderFloatingView(
      spec: .init(title: "取外卖", message: "外卖到了，记得去取一下。", primaryLabel: "好，去做", isStrict: true),
      state: state, theme: theme, isBeacon: false, started: Date(), onSelect: { _ in }
    ))
    view.safeAreaRegions = []
    view.setFrameSize(accessoryPanelSize(fitting: view.fittingSize))
    view.layoutSubtreeIfNeeded()

    let bounds = view.bounds
    guard bounds.width > 1, bounds.height > 1,
          let rep = view.bitmapImageRepForCachingDisplay(in: bounds) else { return false }
    view.cacheDisplay(in: bounds, to: rep)
    guard let png = rep.representation(using: .png, properties: [:]) else { return false }
    do {
      try png.write(to: url, options: .atomic)
      return true
    } catch {
      return false
    }
  }
}

private struct ClayReminderFloatingView: View {
  let spec: ReminderCardSpec
  let state: AccessoryBadgeState
  let theme: ThemeController
  let isBeacon: Bool
  let started: Date
  let onSelect: (String) -> Void
  @State private var isDismissHovered = false

  var body: some View {
    content
      .shadow(
        color: ThemeColorParser.color(hex: theme.activeTheme.bubbleShadowHex, alpha: theme.activeTheme.bubbleShadowAlpha),
        radius: 6, y: 3
      )
      .padding(6)
      .environment(\.colorScheme, theme.isDark ? .dark : .light)
  }

  @ViewBuilder private var content: some View {
    if isBeacon {
      Button { onSelect("expand") } label: {
        HStack(spacing: ClayMetrics.itemSpacing) {
          TimelineView(.animation(minimumInterval: 1.0 / 30)) { timeline in
            let phase = timeline.date.timeIntervalSince(started)
            Circle()
              .fill(theme.accentPrimary)
              .opacity(0.72 + 0.28 * cos(phase * 2))
              .frame(width: 7, height: 7)
          }
          Text("提醒 · \(spec.title)")
            .font(ClayMetrics.fontTooltip)
            .lineLimit(1)
          queueBadge
        }
        .foregroundStyle(theme.bubbleText)
        .padding(.horizontal, ClayMetrics.itemPadding)
        .padding(.vertical, ClayMetrics.itemSpacing)
        .background(theme.bubbleBg, in: Capsule())
        .overlay(Capsule().strokeBorder(theme.bubbleBorder, lineWidth: 1))
      }
      .buttonStyle(.clayPlain)
      .focusEffectDisabled()
      .frame(maxWidth: 280)
    } else {
      VStack(alignment: .leading, spacing: ClayMetrics.itemSpacing) {
        HStack(spacing: ClayMetrics.itemSpacing) {
          Text(spec.title)
            .font(ClayMetrics.fontSettingTitle.weight(.semibold))
            .lineLimit(1)
          if spec.isStrict {
            Text("强提醒")
              .font(ClayMetrics.fontTag)
              .foregroundStyle(theme.accentPrimary)
              .fixedSize()
          }
          Spacer(minLength: 0)
          queueBadge
        }
        Text(spec.message)
          .font(ClayMetrics.fontReminderMessage)
          .lineLimit(3)
          .fixedSize(horizontal: false, vertical: true)
        HStack(spacing: ClayMetrics.itemSpacing) {
          ClayActionChip(title: spec.primaryLabel, theme: theme, primary: true) { onSelect("done") }
          ClayActionChip(title: "5分钟后", theme: theme) { onSelect("snooze_5") }
          Button { onSelect("dismiss") } label: {
            Text("先忙")
              .font(ClayMetrics.fontSegment)
              .foregroundStyle(theme.inkMuted)
              .padding(.horizontal, 8)
              .padding(.vertical, 5)
              .background(isDismissHovered ? theme.controlTrackSurface : .clear,
                          in: RoundedRectangle(cornerRadius: ClayMetrics.radiusSurface, style: .continuous))
              .contentShape(Rectangle())
          }
          .buttonStyle(.clayPlain)
          .focusEffectDisabled()
          .onHover { isDismissHovered = $0 }
        }
        TimelineView(.periodic(from: started, by: 0.1)) { timeline in
          GeometryReader { proxy in
            let ratio = max(0, min(1, 1 - timeline.date.timeIntervalSince(started) / 45))
            Capsule().fill(theme.controlTrackSurface)
            Capsule().fill(theme.accentPrimary).frame(width: proxy.size.width * ratio)
          }
          .frame(height: 2.5)
        }
      }
      .foregroundStyle(theme.bubbleText)
      .padding(ClayMetrics.itemPadding)
      .frame(width: 306)
      .background(theme.bubbleBg, in: RoundedRectangle(cornerRadius: ClayMetrics.radiusWindow, style: .continuous))
      .overlay(RoundedRectangle(cornerRadius: ClayMetrics.radiusWindow, style: .continuous)
        .strokeBorder(theme.bubbleBorder, lineWidth: 1))
    }
  }

  @ViewBuilder private var queueBadge: some View {
    if state.queueCount > 0 {
      Text("+\(state.queueCount)")
        .font(ClayMetrics.fontTag)
        .foregroundStyle(theme.onAccentText)
        .fixedSize()
        .accessibilityLabel("\(state.queueCount) 条待递送")
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
        .background(theme.accentPrimary, in: Capsule())
    }
  }
}
