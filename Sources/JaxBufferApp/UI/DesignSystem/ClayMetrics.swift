import SwiftUI

/// Single source of truth for all geometry, radii, spacing, and typography constants
/// mandated by `docs/design/ui-kit-standard.md`.
/// Business views MUST reference `ClayMetrics` instead of magic numbers.
public enum ClayMetrics {
  // Window & chrome (generous macOS desktop readability)
  public static let windowDefaultSize = CGSize(width: 520, height: 680)
  public static let windowMinSize = CGSize(width: 480, height: 560)
  public static let windowMaxSize = CGSize(width: 780, height: 1400)
  public static let topBarHeight: CGFloat = 52

  // Restrained 4-tier radii (all `.continuous` curvature; never >10pt bubble corners)
  public static let radiusWindow: CGFloat = 10
  public static let radiusSurface: CGFloat = 6
  public static let radiusSegment: CGFloat = 4
  public static let radiusPill: CGFloat = 999

  // Generous 4pt spacing grid
  public static let horizontalPadding: CGFloat = 20
  public static let itemPadding: CGFloat = 14
  public static let itemSpacing: CGFloat = 8
  public static let sectionSpacing: CGFloat = 22
  public static let settingRowSpacing: CGFloat = 16

  // Comfortable control sizes aligned to 14pt body typography
  public static let toggleWidth: CGFloat = 38
  public static let toggleHeight: CGFloat = 22
  public static let toggleKnobSize: CGFloat = 18
  public static let navButtonHeight: CGFloat = 32
  public static let rowActionButtonSize: CGFloat = 28

  // Comfortable desktop typography scale
  public static let fontTopTitle = Font.system(size: 16.5, weight: .bold)
  public static let fontSubTitle = Font.system(size: 15, weight: .semibold)
  public static let fontReminderCountdown = Font.system(size: 28, weight: .bold, design: .rounded).monospacedDigit()
  public static let fontReminderMessage = Font.system(size: 13)
  public static let fontBody = Font.system(size: 14, weight: .regular)
  public static let fontSettingTitle = Font.system(size: 14, weight: .medium)
  public static let fontSettingCaption = Font.system(size: 12, weight: .regular)
  public static let fontSectionHeader = Font.system(size: 12.5, weight: .semibold)
  public static let fontSegment = Font.system(size: 12.5, weight: .medium)
  public static let fontMonoCount = Font.system(size: 12.5, weight: .semibold).monospacedDigit()
  public static let fontMonoMeta = Font.system(size: 12, weight: .regular).monospacedDigit()
  public static let fontTooltip = Font.system(size: 11.5, weight: .medium)
  public static let fontTag = Font.system(size: 11.5, weight: .medium)
}
