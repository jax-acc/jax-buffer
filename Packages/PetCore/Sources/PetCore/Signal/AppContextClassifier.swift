import Foundation

/// High-level semantic category of the user's current foreground application context.
public enum AppContextCategory: String, Sendable, Codable, Equatable, CaseIterable {
  case coding
  case meeting
  case gaming
  case writing
  case general
}

/// Pure-Swift snapshot of the active desktop application context.
public struct AppContextSnapshot: Sendable, Equatable {
  public let bundleId: String
  public let appName: String
  public let category: AppContextCategory
  public let isFullscreenMediaOrMeeting: Bool
  public let isFullscreenWindow: Bool

  public init(
    bundleId: String,
    appName: String,
    category: AppContextCategory,
    isFullscreenMediaOrMeeting: Bool,
    isFullscreenWindow: Bool = false
  ) {
    self.bundleId = bundleId
    self.appName = appName
    self.category = category
    self.isFullscreenMediaOrMeeting = isFullscreenMediaOrMeeting
    self.isFullscreenWindow = isFullscreenWindow
  }
}

/// Pure-Swift, deterministic frontmost-app context classifier (zero AppKit dependency)
/// feeding L1 `ContextBlackboard`, L2 `PolicyGate.focusState`, and L4 ambient accompaniment tracks.
public enum AppContextClassifier {
  private static let codingBundleKeywords: [String] = [
    "com.apple.dt.xcode",
    "com.microsoft.vscode",
    "com.todesktop.230313mzl4w4u92", // Cursor
    "com.exafunction.windsurf",
    "dev.zed.zed",
    "com.jetbrains.",
    "com.apple.terminal",
    "com.googlecode.iterm2",
    "dev.warp.warp-stable",
    "com.mitchellh.ghostty",
    "com.sublimetext.",
    "com.google.antigravity",
  ]

  private static let codingNameKeywords: [String] = [
    "xcode", "visual studio code", "cursor", "windsurf", "zed", "antigravity",
    "terminal", "iterm", "warp", "ghostty", "intellij", "pycharm", "webstorm", "goland", "android studio",
  ]

  private static let meetingOrMediaBundleKeywords: [String] = [
    "us.zoom.xos",
    "com.microsoft.teams",
    "com.tencent.meeting",
    "com.tencent.wemeet",
    "com.apple.facetime",
    "com.cisco.webex",
    "com.obsproject.obs-studio",
    "com.apple.iwork.keynote",
    "com.colliderli.iina",
    "org.videolan.vlc",
    "com.apple.quicktimeplayerx",
  ]

  private static let meetingOrMediaNameKeywords: [String] = [
    "zoom", "teams", "腾讯会议", "voov", "facetime", "webex", "keynote", "iina", "vlc", "obs studio", "obs",
  ]

  private static let gamingBundleKeywords = [
    "com.valvesoftware.steam", "com.blizzard.", "com.epicgames.", "com.riotgames.",
    "com.mihoyo.", "com.hoyoverse.", "com.mojang.", "com.roblox.", "com.ea.",
  ]

  private static let gamingNameKeywords = [
    "steam", "genshin", "原神", "星穹铁道", "minecraft", "roblox", "league of legends",
    "英雄联盟", "dota", "counter-strike", "world of warcraft", "hearthstone", "baldur",
    "cyberpunk", "stardew", "hades", "hollow knight",
  ]

  private static let writingBundleKeywords: [String] = [
    "notion.id",
    "md.obsidian",
    "com.apple.notes",
    "com.apple.iwork.pages",
    "net.shinyfrog.bear",
    "abnerworks.typora",
    "com.microsoft.word",
  ]

  private static let writingNameKeywords: [String] = [
    "notion", "obsidian", "备忘录", "notes", "pages", "bear", "typora", "word",
  ]

  public static func classify(
    bundleId: String?,
    appName: String?,
    isFullscreenWindow: Bool = false
  ) -> AppContextSnapshot {
    let bid = (bundleId ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    let name = (appName ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    let bidLower = bid.lowercased()
    let nameLower = name.lowercased()

    let category: AppContextCategory
    if matchesBundle(bidLower, keywords: gamingBundleKeywords) || matchesAppName(nameLower, keywords: gamingNameKeywords) {
      category = .gaming
    } else if matchesBundle(bidLower, keywords: meetingOrMediaBundleKeywords) || matchesAppName(nameLower, keywords: meetingOrMediaNameKeywords) {
      category = .meeting
    } else if matchesBundle(bidLower, keywords: codingBundleKeywords) || matchesAppName(nameLower, keywords: codingNameKeywords) {
      category = .coding
    } else if matchesBundle(bidLower, keywords: writingBundleKeywords) || matchesAppName(nameLower, keywords: writingNameKeywords) {
      category = .writing
    } else {
      category = .general
    }

    // Keep autonomous companionship quiet in meetings, games and non-coding fullscreen apps.
    let focusProtected = (category == .meeting) || (category == .gaming) || (isFullscreenWindow && category != .coding)

    return AppContextSnapshot(
      bundleId: bid,
      appName: name,
      category: category,
      isFullscreenMediaOrMeeting: focusProtected,
      isFullscreenWindow: isFullscreenWindow
    )
  }

  private static func matchesBundle(_ bundleId: String, keywords: [String]) -> Bool {
    guard !bundleId.isEmpty else { return false }
    return keywords.contains { kw in
      if kw.hasSuffix(".") { return bundleId.hasPrefix(kw) }
      return bundleId == kw || bundleId.hasPrefix("\(kw).")
    }
  }

  private static func matchesAppName(_ name: String, keywords: [String]) -> Bool {
    guard !name.isEmpty else { return false }
    let tokens = Set(name.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init))
    return keywords.contains { kw in
      if kw.contains(" ") || kw.contains("-") || kw.unicodeScalars.contains(where: { $0.value > 127 }) {
        return name.contains(kw)
      }
      return name == kw || tokens.contains(kw)
    }
  }
}
