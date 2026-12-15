import Foundation

public enum ThemeAppearanceMode: String, Sendable, Codable, Equatable {
  case dark
  case light
}

/// Declarative JSON skin/theme contract driving both the native Clay UI Kit window
/// (`docs/design/ui-kit-standard.md`) and pet stage overlays (bubbles, quick-add button,
/// empty state) with 0ms hot-swapping and 100% backwards-compatible `Codable` decoding.
public struct UIThemeManifest: Sendable, Codable, Equatable {
  public let themeId: String
  public let displayName: String
  public let appearanceMode: ThemeAppearanceMode

  // Window & surface material layers
  public let windowBackgroundHex: String
  public let windowBackgroundAlpha: Double
  public let inputFillHex: String
  public let inputFillAlpha: Double
  public let inputFocusFillHex: String
  public let inputFocusFillAlpha: Double
  public let surfaceFillHex: String
  public let surfaceFillAlpha: Double
  public let surfaceElevatedHex: String
  public let surfaceElevatedAlpha: Double
  public let controlTrackHex: String
  public let controlTrackAlpha: Double
  public let activeWashHex: String
  public let activeWashAlpha: Double
  public let switchOffHex: String
  public let switchOffAlpha: Double
  public let borderHex: String
  public let borderAlpha: Double
  public let windowCornerRadius: Double
  public let surfaceCornerRadius: Double

  // Brand, single hero accent & clay illustration palette
  public let accentPrimaryHex: String
  public let accentSecondaryHex: String
  public let onAccentTextHex: String
  public let stampMutedHex: String
  public let clayBodyHex: String
  public let clayBellyHex: String
  public let clayPawHex: String
  public let brandWordmarkStartHex: String
  public let brandWordmarkEndHex: String
  public let brandEyeBgHex: String
  public let brandEyeIrisHex: String
  public let brandEyePupilHex: String

  // Typography & semantic status
  public let inkPrimaryHex: String
  public let inkSecondaryHex: String
  public let inkMutedHex: String
  public let inkFaintHex: String
  public let successHex: String
  public let warningHex: String

  // Tooltips & pet stage overlays (bubbles & desktop quick-add)
  public let tooltipBackgroundHex: String
  public let tooltipTextHex: String
  public let bubbleBackgroundHex: String
  public let bubbleShadowHex: String
  public let bubbleShadowAlpha: Double
  public let bubbleBackgroundAlpha: Double
  public let bubbleBorderHex: String
  public let bubbleBorderAlpha: Double
  public let bubbleTextHex: String
  public let quickAddFillHex: String
  public let quickAddFillAlpha: Double
  public let quickAddHoverHex: String
  public let quickAddIconHex: String
  public let quickAddHoverIconHex: String

  // Empty state customization
  public let emptyStateAsset: String?
  public let emptyStateTitle: String
  public let emptyStateSubtitle: String

  public init(
    themeId: String,
    displayName: String,
    appearanceMode: ThemeAppearanceMode = .dark,
    windowBackgroundHex: String = "#1D1C19",
    windowBackgroundAlpha: Double = 0.97,
    inputFillHex: String = "#F6F2E8",
    inputFillAlpha: Double = 0.068,
    inputFocusFillHex: String = "#F6F2E8",
    inputFocusFillAlpha: Double = 0.105,
    surfaceFillHex: String = "#F6F2E8",
    surfaceFillAlpha: Double = 0.042,
    surfaceElevatedHex: String = "#F6F2E8",
    surfaceElevatedAlpha: Double = 0.078,
    controlTrackHex: String = "#F6F2E8",
    controlTrackAlpha: Double = 0.062,
    activeWashHex: String = "#F0C64A",
    activeWashAlpha: Double = 0.14,
    switchOffHex: String = "#F6F2E8",
    switchOffAlpha: Double = 0.16,
    borderHex: String = "#F6F2E8",
    borderAlpha: Double = 0.08,
    windowCornerRadius: Double = 10.0,
    surfaceCornerRadius: Double = 6.0,
    accentPrimaryHex: String = "#F0C64A",
    accentSecondaryHex: String = "#B89E59",
    onAccentTextHex: String = "#1A1814",
    stampMutedHex: String = "#B89E59",
    clayBodyHex: String = "#F0C64A",
    clayBellyHex: String = "#EDE4CC",
    clayPawHex: String = "#86846B",
    brandWordmarkStartHex: String = "#F0ECE2",
    brandWordmarkEndHex: String = "#F0ECE2",
    brandEyeBgHex: String = "#F2C84B",
    brandEyeIrisHex: String = "#B8C48B",
    brandEyePupilHex: String = "#1A1814",
    inkPrimaryHex: String = "#F0ECE2",
    inkSecondaryHex: String = "#ABA496",
    inkMutedHex: String = "#756F64",
    inkFaintHex: String = "#524E46",
    successHex: String = "#F0C64A",
    warningHex: String = "#DE7C67",
    tooltipBackgroundHex: String = "#F0ECE2",
    tooltipTextHex: String = "#1D1C19",
    bubbleBackgroundHex: String = "#2B2823",
    bubbleBackgroundAlpha: Double = 0.96,
    bubbleBorderHex: String = "#F6F2E8",
    bubbleBorderAlpha: Double = 0.10,
    bubbleTextHex: String = "#F0ECE2",
    quickAddFillHex: String = "#25231F",
    quickAddFillAlpha: Double = 0.94,
    quickAddHoverHex: String = "#F0C64A",
    quickAddIconHex: String = "#F0C64A",
    quickAddHoverIconHex: String = "#1A1814",
    emptyStateAsset: String? = nil,
    emptyStateTitle: String = "能量满格 · 摸鱼中",
    emptyStateSubtitle: String = "写下一条灵感或提示词，给奶蛙充能"
  ) {
    self.themeId = themeId
    self.displayName = displayName
    self.appearanceMode = appearanceMode
    self.windowBackgroundHex = windowBackgroundHex
    self.windowBackgroundAlpha = windowBackgroundAlpha
    self.inputFillHex = inputFillHex
    self.inputFillAlpha = inputFillAlpha
    self.inputFocusFillHex = inputFocusFillHex
    self.inputFocusFillAlpha = inputFocusFillAlpha
    self.surfaceFillHex = surfaceFillHex
    self.surfaceFillAlpha = surfaceFillAlpha
    self.surfaceElevatedHex = surfaceElevatedHex
    self.surfaceElevatedAlpha = surfaceElevatedAlpha
    self.controlTrackHex = controlTrackHex
    self.controlTrackAlpha = controlTrackAlpha
    self.activeWashHex = activeWashHex
    self.activeWashAlpha = activeWashAlpha
    self.switchOffHex = switchOffHex
    self.switchOffAlpha = switchOffAlpha
    self.borderHex = borderHex
    self.borderAlpha = borderAlpha
    self.windowCornerRadius = windowCornerRadius
    self.surfaceCornerRadius = surfaceCornerRadius
    self.accentPrimaryHex = accentPrimaryHex
    self.accentSecondaryHex = accentSecondaryHex
    self.onAccentTextHex = onAccentTextHex
    self.stampMutedHex = stampMutedHex
    self.clayBodyHex = clayBodyHex
    self.clayBellyHex = clayBellyHex
    self.clayPawHex = clayPawHex
    self.brandWordmarkStartHex = brandWordmarkStartHex
    self.brandWordmarkEndHex = brandWordmarkEndHex
    self.brandEyeBgHex = brandEyeBgHex
    self.brandEyeIrisHex = brandEyeIrisHex
    self.brandEyePupilHex = brandEyePupilHex
    self.inkPrimaryHex = inkPrimaryHex
    self.inkSecondaryHex = inkSecondaryHex
    self.inkMutedHex = inkMutedHex
    self.inkFaintHex = inkFaintHex
    self.successHex = successHex
    self.warningHex = warningHex
    self.tooltipBackgroundHex = tooltipBackgroundHex
    self.tooltipTextHex = tooltipTextHex
    self.bubbleBackgroundHex = bubbleBackgroundHex
    self.bubbleShadowHex = windowBackgroundHex
    self.bubbleShadowAlpha = borderAlpha
    self.bubbleBackgroundAlpha = bubbleBackgroundAlpha
    self.bubbleBorderHex = bubbleBorderHex
    self.bubbleBorderAlpha = bubbleBorderAlpha
    self.bubbleTextHex = bubbleTextHex
    self.quickAddFillHex = quickAddFillHex
    self.quickAddFillAlpha = quickAddFillAlpha
    self.quickAddHoverHex = quickAddHoverHex
    self.quickAddIconHex = quickAddIconHex
    self.quickAddHoverIconHex = quickAddHoverIconHex
    self.emptyStateAsset = emptyStateAsset
    self.emptyStateTitle = emptyStateTitle
    self.emptyStateSubtitle = emptyStateSubtitle
  }

  private enum CodingKeys: String, CodingKey {
    case themeId, displayName, appearanceMode
    case windowBackgroundHex, windowBackgroundAlpha
    case inputFillHex, inputFillAlpha, inputFocusFillHex, inputFocusFillAlpha
    case surfaceFillHex, surfaceFillAlpha, surfaceElevatedHex, surfaceElevatedAlpha
    case controlTrackHex, controlTrackAlpha, activeWashHex, activeWashAlpha
    case switchOffHex, switchOffAlpha, borderHex, borderAlpha
    case windowCornerRadius, surfaceCornerRadius
    case accentPrimaryHex, accentSecondaryHex, onAccentTextHex, stampMutedHex
    case clayBodyHex, clayBellyHex, clayPawHex
    case brandWordmarkStartHex, brandWordmarkEndHex
    case brandEyeBgHex, brandEyeIrisHex, brandEyePupilHex
    case inkPrimaryHex, inkSecondaryHex, inkMutedHex, inkFaintHex, successHex, warningHex
    case tooltipBackgroundHex, tooltipTextHex
    case bubbleBackgroundHex, bubbleBackgroundAlpha, bubbleBorderHex, bubbleBorderAlpha, bubbleTextHex
    case bubbleShadowHex, bubbleShadowAlpha
    case quickAddFillHex, quickAddFillAlpha, quickAddHoverHex, quickAddIconHex, quickAddHoverIconHex
    case emptyStateAsset, emptyStateTitle, emptyStateSubtitle
  }

  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    let mode = try c.decodeIfPresent(ThemeAppearanceMode.self, forKey: .appearanceMode) ?? .dark
    let isDark = (mode == .dark)

    self.themeId = try c.decode(String.self, forKey: .themeId)
    self.displayName = try c.decode(String.self, forKey: .displayName)
    self.appearanceMode = mode

    self.windowBackgroundHex = try c.decodeIfPresent(String.self, forKey: .windowBackgroundHex)
      ?? (isDark ? "#1D1C19" : "#F6F2E8")
    self.windowBackgroundAlpha = try c.decodeIfPresent(Double.self, forKey: .windowBackgroundAlpha)
      ?? (isDark ? 0.97 : 0.98)

    self.surfaceFillHex = try c.decodeIfPresent(String.self, forKey: .surfaceFillHex)
      ?? (isDark ? "#F6F2E8" : "#3E3422")
    self.surfaceFillAlpha = try c.decodeIfPresent(Double.self, forKey: .surfaceFillAlpha)
      ?? (isDark ? 0.042 : 0.038)

    self.surfaceElevatedHex = try c.decodeIfPresent(String.self, forKey: .surfaceElevatedHex)
      ?? (isDark ? "#F6F2E8" : "#3E3422")
    self.surfaceElevatedAlpha = try c.decodeIfPresent(Double.self, forKey: .surfaceElevatedAlpha)
      ?? (isDark ? 0.078 : 0.072)

    self.inputFillHex = try c.decodeIfPresent(String.self, forKey: .inputFillHex)
      ?? (isDark ? "#F6F2E8" : "#FFFFFF")
    self.inputFillAlpha = try c.decodeIfPresent(Double.self, forKey: .inputFillAlpha)
      ?? (isDark ? 0.068 : 0.56)

    self.inputFocusFillHex = try c.decodeIfPresent(String.self, forKey: .inputFocusFillHex)
      ?? (isDark ? "#F6F2E8" : "#FFFFFF")
    self.inputFocusFillAlpha = try c.decodeIfPresent(Double.self, forKey: .inputFocusFillAlpha)
      ?? (isDark ? 0.105 : 0.88)

    self.controlTrackHex = try c.decodeIfPresent(String.self, forKey: .controlTrackHex)
      ?? (isDark ? "#F6F2E8" : "#3E3422")
    self.controlTrackAlpha = try c.decodeIfPresent(Double.self, forKey: .controlTrackAlpha)
      ?? (isDark ? 0.062 : 0.055)

    let accent = try c.decodeIfPresent(String.self, forKey: .accentPrimaryHex)
      ?? (isDark ? "#F0C64A" : "#D89A16")
    self.accentPrimaryHex = accent

    self.activeWashHex = try c.decodeIfPresent(String.self, forKey: .activeWashHex) ?? accent
    self.activeWashAlpha = try c.decodeIfPresent(Double.self, forKey: .activeWashAlpha) ?? 0.14

    self.switchOffHex = try c.decodeIfPresent(String.self, forKey: .switchOffHex)
      ?? (isDark ? "#F6F2E8" : "#3E3422")
    self.switchOffAlpha = try c.decodeIfPresent(Double.self, forKey: .switchOffAlpha)
      ?? (isDark ? 0.16 : 0.17)

    self.borderHex = try c.decodeIfPresent(String.self, forKey: .borderHex)
      ?? (isDark ? "#F6F2E8" : "#3E3422")
    self.borderAlpha = try c.decodeIfPresent(Double.self, forKey: .borderAlpha) ?? 0.08
    self.windowCornerRadius = try c.decodeIfPresent(Double.self, forKey: .windowCornerRadius) ?? 10.0
    self.surfaceCornerRadius = try c.decodeIfPresent(Double.self, forKey: .surfaceCornerRadius) ?? 6.0

    self.accentSecondaryHex = try c.decodeIfPresent(String.self, forKey: .accentSecondaryHex)
      ?? (isDark ? "#B89E59" : "#9E8547")
    self.onAccentTextHex = try c.decodeIfPresent(String.self, forKey: .onAccentTextHex)
      ?? (isDark ? "#1A1814" : "#FFFDF8")
    self.stampMutedHex = try c.decodeIfPresent(String.self, forKey: .stampMutedHex)
      ?? (isDark ? "#B89E59" : "#9E8547")
    self.clayBodyHex = try c.decodeIfPresent(String.self, forKey: .clayBodyHex)
      ?? (isDark ? "#F0C64A" : "#F2C84B")
    self.clayBellyHex = try c.decodeIfPresent(String.self, forKey: .clayBellyHex)
      ?? (isDark ? "#EDE4CC" : "#F7F0DC")
    self.clayPawHex = try c.decodeIfPresent(String.self, forKey: .clayPawHex)
      ?? (isDark ? "#86846B" : "#6D6D57")

    let inkPri = try c.decodeIfPresent(String.self, forKey: .inkPrimaryHex)
      ?? (isDark ? "#F0ECE2" : "#2A251D")
    self.inkPrimaryHex = inkPri
    self.brandWordmarkStartHex = try c.decodeIfPresent(String.self, forKey: .brandWordmarkStartHex) ?? inkPri
    self.brandWordmarkEndHex = try c.decodeIfPresent(String.self, forKey: .brandWordmarkEndHex) ?? inkPri
    self.brandEyeBgHex = try c.decodeIfPresent(String.self, forKey: .brandEyeBgHex) ?? "#F2C84B"
    self.brandEyeIrisHex = try c.decodeIfPresent(String.self, forKey: .brandEyeIrisHex) ?? "#B8C48B"
    self.brandEyePupilHex = try c.decodeIfPresent(String.self, forKey: .brandEyePupilHex) ?? "#1A1814"

    self.inkSecondaryHex = try c.decodeIfPresent(String.self, forKey: .inkSecondaryHex)
      ?? (isDark ? "#ABA496" : "#686052")
    self.inkMutedHex = try c.decodeIfPresent(String.self, forKey: .inkMutedHex)
      ?? (isDark ? "#756F64" : "#998F7F")
    self.inkFaintHex = try c.decodeIfPresent(String.self, forKey: .inkFaintHex)
      ?? (isDark ? "#524E46" : "#B7AD9D")
    self.successHex = try c.decodeIfPresent(String.self, forKey: .successHex) ?? accent
    self.warningHex = try c.decodeIfPresent(String.self, forKey: .warningHex)
      ?? (isDark ? "#DE7C67" : "#C45B49")

    self.tooltipBackgroundHex = try c.decodeIfPresent(String.self, forKey: .tooltipBackgroundHex)
      ?? (isDark ? "#F0ECE2" : "#2A251D")
    self.tooltipTextHex = try c.decodeIfPresent(String.self, forKey: .tooltipTextHex)
      ?? (isDark ? "#1D1C19" : "#F6F2E8")

    self.bubbleBackgroundHex = try c.decodeIfPresent(String.self, forKey: .bubbleBackgroundHex)
      ?? (isDark ? "#2B2823" : "#FFFDF8")
    self.bubbleBackgroundAlpha = try c.decodeIfPresent(Double.self, forKey: .bubbleBackgroundAlpha) ?? 0.96
    self.bubbleShadowHex = try c.decodeIfPresent(String.self, forKey: .bubbleShadowHex) ?? windowBackgroundHex
    self.bubbleShadowAlpha = try c.decodeIfPresent(Double.self, forKey: .bubbleShadowAlpha) ?? borderAlpha
    self.bubbleBorderHex = try c.decodeIfPresent(String.self, forKey: .bubbleBorderHex)
      ?? (isDark ? "#F6F2E8" : "#3E3422")
    self.bubbleBorderAlpha = try c.decodeIfPresent(Double.self, forKey: .bubbleBorderAlpha) ?? 0.10
    self.bubbleTextHex = try c.decodeIfPresent(String.self, forKey: .bubbleTextHex)
      ?? (isDark ? "#F0ECE2" : "#2A251D")

    self.quickAddFillHex = try c.decodeIfPresent(String.self, forKey: .quickAddFillHex)
      ?? (isDark ? "#25231F" : "#FFFDF8")
    self.quickAddFillAlpha = try c.decodeIfPresent(Double.self, forKey: .quickAddFillAlpha) ?? 0.94
    self.quickAddHoverHex = try c.decodeIfPresent(String.self, forKey: .quickAddHoverHex) ?? accent
    self.quickAddIconHex = try c.decodeIfPresent(String.self, forKey: .quickAddIconHex) ?? accent
    self.quickAddHoverIconHex = try c.decodeIfPresent(String.self, forKey: .quickAddHoverIconHex)
      ?? (isDark ? "#1A1814" : "#FFFDF8")

    self.emptyStateAsset = try c.decodeIfPresent(String.self, forKey: .emptyStateAsset)
    self.emptyStateTitle = try c.decodeIfPresent(String.self, forKey: .emptyStateTitle)
      ?? (isDark ? "能量满格 · 摸鱼中" : "能量满格 · 晒太阳中")
    self.emptyStateSubtitle = try c.decodeIfPresent(String.self, forKey: .emptyStateSubtitle)
      ?? "写下一条灵感或提示词，给奶蛙充能"
  }

  public static let fallbackMidnight = UIThemeManifest(
    themeId: "midnight_frog",
    displayName: "柔雾夜炭"
  )
}
