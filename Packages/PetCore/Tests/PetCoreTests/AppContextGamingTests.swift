import XCTest
@testable import PetCore

final class AppContextGamingTests: XCTestCase {
  func testGamingNamesAndBundlePrefixesProtectFocusEvenInWindowedMode() {
    for bundle in ["com.valvesoftware.steam", "com.blizzard.wow", "com.epicgames.launcher",
                   "com.riotgames.client", "com.mihoyo.game", "com.hoyoverse.launcher",
                   "com.mojang.minecraft", "com.roblox.player", "com.ea.launcher"] {
      let result = AppContextClassifier.classify(bundleId: bundle, appName: nil)
      XCTAssertEqual(result.category, .gaming, bundle)
      XCTAssertTrue(result.isFullscreenMediaOrMeeting, bundle)
    }
    for name in ["原神", "崩坏：星穹铁道", "Minecraft Launcher", "Counter-Strike 2", "League of Legends",
                 "World of Warcraft", "Hollow Knight", "Baldur’s Gate 3", "Hades II"] {
      let result = AppContextClassifier.classify(bundleId: nil, appName: name)
      XCTAssertEqual(result.category, .gaming, name)
      XCTAssertTrue(result.isFullscreenMediaOrMeeting, name)
    }
    XCTAssertFalse(AppContextClassifier.classify(bundleId: nil, appName: "Steamship").isFullscreenMediaOrMeeting)
    let editing = AppContextClassifier.classify(bundleId: "com.apple.dt.Xcode", appName: "Xcode", isFullscreenWindow: true)
    XCTAssertEqual(editing.category, .coding)
    XCTAssertFalse(editing.isFullscreenMediaOrMeeting)
    XCTAssertTrue(editing.isFullscreenWindow)
  }
}
