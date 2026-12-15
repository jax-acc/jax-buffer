import AppKit
import PetCore
import SettingsDomain
import XCTest
@testable import JaxBufferApp

final class CryingNaiwaEngineTests: XCTestCase {
  private let sizes = [CGSize(width: 480, height: 430), CGSize(width: 520, height: 430)]

  func testSeededBoardsKeepTheCryingNaiwaAndDecoysInSafeCells() {
    let expected: [(CryingNaiwaDifficulty, Int, Int, Int, Int)] = [
      (.easy, 6, 8, 0, 6), (.classic, 9, 12, 0, 10), (.devil, 12, 16, 4, 16),
      (.insane, 15, 20, 6, 22), (.hell, 18, 25, 8, 30),
      (.abyss, 21, 29, 24, 40), (.purgatory, 24, 34, 44, 52), (.eagleEye, 27, 38, 78, 70),
    ]
    XCTAssertEqual(CryingNaiwaDifficulty.allCases, expected.map { $0.0 })
    for (difficulty, rows, cols, decoyCount, xp) in expected {
      XCTAssertEqual(difficulty.rows, rows)
      XCTAssertEqual(difficulty.cols, cols)
      XCTAssertEqual(difficulty.xpReward, xp)
      var sawLeft = false
      var sawRight = false
      for seed in seeds {
        let board = CryingNaiwaEngine.generateBoard(difficulty: difficulty, seed: seed)
        let crying = board.cryingFrog
        XCTAssertEqual(board, CryingNaiwaEngine.generateBoard(difficulty: difficulty, seed: seed))
        XCTAssertEqual(board.rows, rows)
        XCTAssertEqual(board.cols, cols)
        XCTAssertEqual(board.frogs.count, rows * cols)
        XCTAssertTrue(board.frogs.allSatisfy {
          (difficulty.allowsMixedFacing || $0.facingLeft)
            && difficulty.scaleRange.contains(Double($0.scaleVariance))
            && difficulty.tiltRange.contains(Double($0.tiltRadians))
        })
        if board.frogs.contains(where: \.facingLeft) { sawLeft = true }
        if board.frogs.contains(where: { !$0.facingLeft }) { sawRight = true }
        XCTAssertEqual(board.frogs.filter { $0.kind == .crying }, [crying])
        let decoys = board.frogs.filter { $0.kind.decoyTag != nil }
        XCTAssertEqual(decoys.count, decoyCount)
        if !difficulty.usesAdvancedDecoys {
          let kinds = CryingNaiwaFrogKind.decoys
          for (index, kind) in kinds.enumerated() {
            let expectedCount = (decoyCount + kinds.count - 1 - index) / kinds.count
            XCTAssertEqual(decoys.filter { $0.kind == kind }.count, expectedCount)
          }
        } else {
          XCTAssertTrue(decoys.contains(where: { $0.kind == .decoyCheekDrop }))
          XCTAssertTrue(decoys.contains(where: { $0.kind == .decoyGlintEye }))
        }
        for frog in [crying] + decoys {
          XCTAssertTrue((1...(difficulty.rows - 2)).contains(frog.row))
          XCTAssertTrue((1...(difficulty.cols - 2)).contains(frog.col))
        }
        for frog in decoys {
          XCTAssertGreaterThanOrEqual(abs(crying.row - frog.row) + abs(crying.col - frog.col), 2)
        }
      }
      if difficulty.allowsMixedFacing {
        XCTAssertTrue(sawLeft && sawRight, "\(difficulty) must mix left/right facing directions")
      }
    }
  }

  func testExpandedCanvasProducesLargerGridSmallerFrogsAndAccurateHits() {
    let stdSize = CGSize(width: 480, height: 430)
    let largeSize = CGSize(width: 800, height: 560)
    let giantSize = CGSize(width: 1100, height: 660)
    for difficulty in [CryingNaiwaDifficulty.classic, .hell, .abyss, .eagleEye] {
      let stdBoard = CryingNaiwaEngine.generateBoard(difficulty: difficulty, canvasSize: .standard, seed: 419)
      let largeBoard = CryingNaiwaEngine.generateBoard(difficulty: difficulty, canvasSize: .large, seed: 419)
      let giantBoard = CryingNaiwaEngine.generateBoard(difficulty: difficulty, canvasSize: .giant, seed: 419)

      XCTAssertGreaterThan(largeBoard.frogs.count, stdBoard.frogs.count)
      XCTAssertGreaterThan(giantBoard.frogs.count, largeBoard.frogs.count)

      let stdHead = CryingNaiwaEngine.head(for: stdBoard.cryingFrog, in: stdBoard, size: stdSize)
      let largeHead = CryingNaiwaEngine.head(for: largeBoard.cryingFrog, in: largeBoard, size: largeSize)
      let giantHead = CryingNaiwaEngine.head(for: giantBoard.cryingFrog, in: giantBoard, size: giantSize)
      XCTAssertLessThan(largeHead.width / largeBoard.cryingFrog.scaleVariance, stdHead.width / stdBoard.cryingFrog.scaleVariance * 1.05,
                        "Expanded large canvas should keep frogs compact/smaller on \(difficulty)")
      XCTAssertLessThan(giantHead.width / giantBoard.cryingFrog.scaleVariance, stdHead.width / stdBoard.cryingFrog.scaleVariance,
                        "Giant canvas must render physically smaller frogs than standard on \(difficulty)")

      for (board, size) in [(largeBoard, largeSize), (giantBoard, giantSize)] {
        let crying = board.cryingFrog
        let head = CryingNaiwaEngine.head(for: crying, in: board, size: size)
        let eye = head.point(CryingNaiwaHead.eye)
        let tear = head.point(CryingNaiwaHead.tearCenter(size: difficulty.tearSize))
        XCTAssertEqual(hit(eye, board: board, size: size), crying)
        XCTAssertEqual(hit(tear, board: board, size: size), crying)
      }
    }
  }

  func testNextRowCrownClearsTheEyeAndTearAndBothFeaturesReceiveClicks() {
    for difficulty in CryingNaiwaDifficulty.allCases {
      for seed in seeds {
        let board = CryingNaiwaEngine.generateBoard(difficulty: difficulty, seed: seed)
        let crying = board.cryingFrog
        for size in sizes {
          let head = CryingNaiwaEngine.head(for: crying, in: board, size: size)
          let eye = head.point(CryingNaiwaHead.eye)
          let tearSize = difficulty.tearSize
          let radii = CryingNaiwaHead.eyeRadii
          let eyeBottom = head.point(CGPoint(x: CryingNaiwaHead.eye.x, y: CryingNaiwaHead.eye.y + radii.height)).y
            + abs(head.transform.b) * radii.width
          let tearBottom = CryingNaiwaHead.tearBottom(size: tearSize)
          let tearTip = head.point(tearBottom)
          let tearBottomY = tearTip.y + abs(head.transform.b) * tearSize.width
            + tearSize.width * 0.06 * max(head.width, head.height)
          for frog in board.frogs where frog.row == crying.row + 1 {
            let front = CryingNaiwaEngine.head(for: frog, in: board, size: size)
            let crownStrokeTop = front.upperCrownBound - difficulty.contourWidth / 2
            XCTAssertGreaterThan(crownStrokeTop, eyeBottom, "\(difficulty) \(seed)")
            XCTAssertGreaterThan(crownStrokeTop, tearBottomY, "\(difficulty) \(seed)")
          }
          let eyeEdge = head.point(CGPoint(x: CryingNaiwaHead.eye.x - radii.width, y: CryingNaiwaHead.eye.y))
          let tear = head.point(CryingNaiwaHead.tearCenter(size: tearSize))
          let attachment = head.point(CryingNaiwaHead.tearTop)
          for point in [eye, eyeEdge, attachment, tear, tearTip] {
            XCTAssertTrue(CGRect(origin: .zero, size: size).contains(point))
            XCTAssertEqual(hit(point, board: board, size: size), crying, "\(difficulty) \(seed)")
          }
        }
      }
    }
  }

  func testTearStaysAttachedAndStationaryDuringAnimation() {
    for difficulty in CryingNaiwaDifficulty.allCases {
      for seed in seeds {
        let board = CryingNaiwaEngine.generateBoard(difficulty: difficulty, seed: seed)
        let crying = board.cryingFrog
        let neighbor = crying.id + 1
        let state = CrowdDrawingState(phase: .playing, cursor: .zero, loupe: true,
                                      taps: [neighbor: .init(frogID: neighbor, time: 0.6, tag: "不是我")],
                                      hintStage: 0, hintTime: nil, celebrationStart: nil)
        for size in sizes {
          let localPoints = [CryingNaiwaHead.tearTop, CryingNaiwaHead.tearCenter(size: difficulty.tearSize),
                             CryingNaiwaHead.tearBottom(size: difficulty.tearSize)]
          let original = state.head(for: crying, in: board, size: size, time: 0)
          let eye = CryingNaiwaHead.eye
          let radii = CryingNaiwaHead.eyeRadii
          let anchor = CryingNaiwaHead.tearTop
          XCTAssertLessThan(hypot((anchor.x - eye.x) / radii.width, (anchor.y - eye.y) / radii.height), 1)
          for time in [0.0, 0.7, 1.4, 2.1] {
            let animated = state.head(for: crying, in: board, size: size, time: time)
            XCTAssertEqual(localPoints.map(animated.point), localPoints.map(original.point))
          }
        }
      }
    }
  }

  func testLoupeKeepsTheCursorAsTheOpticalCenterAtEveryZoom() {
    let zooms: [CGFloat] = [1.8, 1.9, 2.0, 2.2, 2.5, 2.9, 3.4, 4.0]
    for (difficulty, zoom) in zip(CryingNaiwaDifficulty.allCases, zooms) {
      for canvasSize in CryingNaiwaCanvasSize.allCases {
        let expectedZoom = zoom + canvasSize.loupeZoomBonus
        for cursor in [CGPoint.zero, CGPoint(x: 258.5, y: 164.25), CGPoint(x: 479, y: 429)] {
          let loupe = CryingNaiwaLoupe(cursor: cursor, difficulty: difficulty, canvasSize: canvasSize)
          XCTAssertEqual(loupe.center, cursor)
          XCTAssertEqual(loupe.zoom, expectedZoom, accuracy: 0.0001)
          XCTAssertEqual(loupe.sourceBounds.midX, cursor.x, accuracy: 0.0001)
          XCTAssertEqual(loupe.sourceBounds.midY, cursor.y, accuracy: 0.0001)
          XCTAssertEqual(loupe.sourceBounds.width * expectedZoom, CryingNaiwaLoupe.radius * 2, accuracy: 0.0001)
        }
      }
    }
  }

  func testOverlappingCrownsHitTheFrontRow() throws {
    let size = sizes[0]
    let board = CryingNaiwaEngine.generateBoard(difficulty: .classic, seed: 419)
    let heads = board.frogs.map { CryingNaiwaEngine.head(for: $0, in: board, size: size) }
    let overlap = board.frogs.lazy.compactMap { front -> (CGPoint, CryingNaiwaFrog)? in
      guard front.row > 0, front.col > 0, front.col < board.difficulty.cols - 1 else { return nil }
      let head = heads[front.id]
      for crownX in [-0.15, 0, 0.15] {
        let point = head.point(CGPoint(x: crownX, y: -0.43))
        if head.contains(point), board.frogs.contains(where: {
          $0.row == front.row - 1 && heads[$0.id].contains(point)
        }) {
          return (point, front)
        }
      }
      return nil
    }.first
    let (point, front) = try XCTUnwrap(overlap)
    XCTAssertEqual(hit(point, board: board, size: size), front)
  }

  func testQuadrantLabelsAndDeterministicHintRippleProximity() {
    for (point, label) in [(CGPoint(x: 0.2, y: 0.2), "左上角"), (CGPoint(x: 0.8, y: 0.2), "右上角"),
                           (CGPoint(x: 0.2, y: 0.8), "左下角"), (CGPoint(x: 0.8, y: 0.8), "右下角"),
                           (CGPoint(x: 0.5, y: 0.5), "正中间附近")] {
      XCTAssertEqual(CryingNaiwaEngine.quadrantLabel(for: point), label)
    }
    for difficulty in CryingNaiwaDifficulty.allCases {
      for seed in seeds {
        let board = CryingNaiwaEngine.generateBoard(difficulty: difficulty, seed: seed)
        let ripple = board.hintRippleCenter
        let target = board.cryingFrog.center
        XCTAssertTrue((0.14...0.86).contains(ripple.x))
        XCTAssertTrue((0.14...0.86).contains(ripple.y))
        let distance = hypot(ripple.x - target.x, ripple.y - target.y)
        XCTAssertLessThanOrEqual(distance, 0.14)
        if (0.23...0.77).contains(target.x), (0.23...0.77).contains(target.y) {
          XCTAssertTrue((0.049...0.091).contains(distance))
        }
      }
    }
  }

  private var seeds: [UInt64] { (0..<50).map { UInt64($0) &* 0xD1342543DE82EF95 } }

  private func hit(_ point: CGPoint, board: CryingNaiwaBoard, size: CGSize) -> CryingNaiwaFrog? {
    CryingNaiwaEngine.hitTest(normalizedPoint: CGPoint(x: point.x / size.width, y: point.y / size.height),
                             in: board, boardSize: size)
  }
}

@MainActor
final class MiniGameCapabilityTests: XCTestCase {
  func testMountPlayPauseRewardAndUnmount() throws {
    let runtime = AppRuntimeBootstrap(forDiagnostics: true)
    defer { runtime.stop() }
    let module = runtime.miniGameModule
    let id = module.descriptor.id
    let context = runtime.capabilityContext
    let registry = runtime.capabilityRegistry
    let packs = runtime.kernel.packRegistry
    let audio = NativeAudioPlayer.shared
    let priorAudioSuppression = audio.suppressesHardwarePlaybackForTesting
    audio.suppressesHardwarePlaybackForTesting = true
    defer { audio.suppressesHardwarePlaybackForTesting = priorAudioSuppression }
    runtime.kernel.start()

    XCTAssertFalse(AppSettings().enabledModules.contains(id))
    XCTAssertFalse(module.descriptor.defaultEnabled)
    XCTAssertFalse(registry.isEnabled(id))
    XCTAssertFalse(module.supportsDesktopQuickAdd)
    XCTAssertFalse(module.acceptsExternalDrop)
    XCTAssertTrue(module.contributedTabs().isEmpty)
    XCTAssertNil(module.board)
    XCTAssertNil(module.homeSummaryBadge())
    XCTAssertFalse(module.isClockRunning)
    XCTAssertFalse(packs.isPluginPackMounted(moduleId: id))
    XCTAssertEqual(audio.loadedPluginAudioCount(owner: id), 0)
    XCTAssertFalse(context.isMiniGameSessionActive)

    registry.setModuleEnabled(id, enabled: true)
    XCTAssertTrue(registry.isEnabled(id))
    XCTAssertTrue(packs.isPluginPackMounted(moduleId: id))
    XCTAssertEqual(packs.dialogueCatalog["game.crying_naiwa.hint_quadrant"]?.count, 2)
    XCTAssertEqual(packs.forms["adult_naiwa"]?.fallbackIntents["plugin.game.streak"], "emotion.happy")
    XCTAssertTrue(runtime.autonomyController.stateMachine.scriptRegistry.hasRegisteredScript(for: "plugin.game.found"))
    XCTAssertEqual(audio.loadedPluginAudioCount(owner: id), 3)
    XCTAssertEqual(module.contributedTabs().map(\.title), ["游戏"])
    XCTAssertEqual(registry.firstRoute(forModule: id), PetHubRouteId.miniGameHub)
    XCTAssertFalse(module.isClockRunning)
    XCTAssertNil(module.homeSummaryBadge())

    var roundEnds = 0
    context.onMiniGameRoundEnded = {
      XCTAssertFalse(context.isMiniGameSessionActive)
      roundEnds += 1
    }
    module.setViewVisible(true, now: 100)
    XCTAssertTrue(context.isMiniGameSessionActive)
    XCTAssertTrue(module.isClockRunning)
    module.advanceClock(now: 102)
    XCTAssertEqual(module.elapsedSeconds, 2)
    module.setViewVisible(false, now: 102)
    XCTAssertFalse(context.isMiniGameSessionActive)
    XCTAssertFalse(module.isClockRunning)
    XCTAssertEqual(roundEnds, 1)
    module.setViewVisible(true, now: 200)
    module.setSuspended(true, now: 201)
    XCTAssertFalse(context.isMiniGameSessionActive)
    XCTAssertFalse(module.isClockRunning)
    XCTAssertEqual(roundEnds, 2)
    module.setSuspended(false, now: 400)
    XCTAssertTrue(context.isMiniGameSessionActive)
    XCTAssertEqual(module.elapsedSeconds, 3)

    let board = try XCTUnwrap(module.board)
    let normal = try XCTUnwrap(board.frogs.first { $0.kind == .normal })
    XCTAssertFalse(module.canUseHint)
    for _ in 0..<3 { module.tap(normal, now: 400.5) }
    XCTAssertEqual(module.mistakeCount, 3)
    XCTAssertTrue(module.canUseHint)
    module.useHint(now: 400.6)
    XCTAssertEqual(module.hintStage, 1)
    XCTAssertTrue(module.canUseHint)
    module.useHint(now: 400.7)
    XCTAssertEqual(module.hintStage, 2)
    XCTAssertTrue(module.canUseHint, "Stage 2 narrows spotlight zone; Stage 3 exact lock ring remains available")
    module.useHint(now: 400.8)
    XCTAssertEqual(module.hintStage, 3)
    XCTAssertFalse(module.canUseHint)
    let startingXP = runtime.kernel.stateStore.profile.metrics["growth_xp"] ?? 0
    module.tap(board.cryingFrog, now: 401)
    module.tap(board.cryingFrog, now: 401.1)
    XCTAssertEqual(module.phase, .celebrating)
    XCTAssertEqual(module.elapsedSeconds, 4)
    XCTAssertEqual(module.stats.bestTimesMs["classic"], 4000)
    XCTAssertEqual(module.stats.bestStreak, 1)
    XCTAssertEqual(module.streakCount, 1)
    XCTAssertEqual(module.stats.totalRescued, 1)
    XCTAssertEqual(module.homeSummaryBadge(), "已救出 1 只 · 最快 4.0s")
    XCTAssertTrue(module.isNewRecordThisRound)
    XCTAssertFalse(context.isMiniGameSessionActive)
    XCTAssertEqual(roundEnds, 3)
    XCTAssertEqual(runtime.kernel.stateStore.profile.metrics["growth_xp"], startingXP + 10)
    XCTAssertEqual(runtime.kernel.stateStore.profile.metrics["minigame_crying_naiwa"], 1)
    module.advanceClock(now: 401.6)
    XCTAssertEqual(module.phase, .won)
    XCTAssertFalse(module.isClockRunning)

    module.startRound(difficulty: .devil, now: 402)
    XCTAssertTrue(context.isMiniGameSessionActive)
    let statsFile = context.modulesRootDirectory.appendingPathComponent("mini_game/crying_naiwa_stats.json")
    registry.setModuleEnabled(id, enabled: false)
    XCTAssertFalse(packs.isPluginPackMounted(moduleId: id))
    XCTAssertFalse(runtime.autonomyController.stateMachine.scriptRegistry.hasRegisteredScript(for: "plugin.game.found"))
    XCTAssertNil(packs.forms["adult_naiwa"]?.fallbackIntents["plugin.game.streak"])
    XCTAssertEqual(audio.loadedPluginAudioCount(owner: id), 0)
    XCTAssertFalse(context.isMiniGameSessionActive)
    XCTAssertEqual(roundEnds, 4)
    XCTAssertFalse(module.isClockRunning)
    XCTAssertNil(module.board)
    XCTAssertEqual(module.disabledDataHint(), "本地保留 1 次救援记录")
    let saved = try JSONDecoder().decode(CryingNaiwaStats.self, from: Data(contentsOf: statsFile))
    XCTAssertEqual(saved.bestTimesMs["classic"], 4000)
    XCTAssertEqual(saved.lastDifficulty, .devil)
    registry.setModuleEnabled(id, enabled: true)
    XCTAssertEqual(module.stats, saved)
    XCTAssertEqual(module.difficulty, .devil)
    XCTAssertEqual(module.homeSummaryBadge(), "已救出 1 只 · 最快 4.0s")
    module.setViewVisible(true, now: 500)
    module.tap(try XCTUnwrap(module.board).cryingFrog, now: 505)
    XCTAssertEqual(module.stats.bestTimesMs["devil"], 5000)
    XCTAssertEqual(module.homeSummaryBadge(), "已救出 2 只 · 最快 4.0s")

    // Verify canvas expansion requests window sizing & stores independent large-canvas record key
    var requestedSizes: [CGSize?] = []
    context.onRequestMiniGameCanvasSize = { requestedSizes.append($0) }
    module.setCanvasSize(.large, now: 510)
    XCTAssertEqual(module.canvasSize, .large)
    XCTAssertEqual(requestedSizes.last ?? nil, CryingNaiwaCanvasSize.large.preferredWindowSize)
    module.tap(try XCTUnwrap(module.board).cryingFrog, now: 516)
    XCTAssertEqual(module.stats.bestTimeMs(for: .devil, canvasSize: .large), 6000)
    XCTAssertEqual(module.stats.bestTimeMs(for: .devil, canvasSize: .standard), 5000)
    module.setViewVisible(false, now: 517)
    XCTAssertNil(requestedSizes.last ?? CGSize(width: 1, height: 1))

    // Legacy stats JSON without `lastCanvasSize` decodes safely to `.standard`
    let legacyJSON = #"{"bestTimesMs":{"classic":3200},"bestStreak":2,"totalRescued":4,"lastDifficulty":"hell"}"#.data(using: .utf8)!
    let decodedLegacy = try JSONDecoder().decode(CryingNaiwaStats.self, from: legacyJSON)
    XCTAssertEqual(decodedLegacy.lastDifficulty, .hell)
    XCTAssertEqual(decodedLegacy.lastCanvasSize, .standard)
  }

  func testOffscreenGameSnapshots() throws {
    let runtime = AppRuntimeBootstrap(forDiagnostics: true)
    defer { runtime.stop() }
    let registry = runtime.capabilityRegistry
    let module = runtime.miniGameModule
    registry.setModuleEnabled(module.descriptor.id, enabled: true)
    let window = BufferWindowController(settingsStore: runtime.settingsStore, themeController: runtime.themeController,
                                        capabilityRegistry: registry)
    defer { window.panel.close() }
    window.selectInspectorTab("game")
    XCTAssertEqual(window.activeInspectorTab, "game")

    let dir = URL(fileURLWithPath: "/tmp/jax-minigame-native", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    func seed(forTopBar top: Bool) throws -> UInt64 {
      try XCTUnwrap((1...100).map(UInt64.init).first {
        let board = CryingNaiwaEngine.generateBoard(difficulty: .classic, seed: $0)
        return top ? board.cryingFrog.center.y >= 0.73 : board.cryingFrog.center.y <= 0.46
      })
    }
    let loupeSeed = try XCTUnwrap((1...100).map(UInt64.init).first {
      let target = CryingNaiwaEngine.generateBoard(difficulty: .hell, seed: $0).cryingFrog.center
      return (0.34...0.66).contains(target.x) && (0.34...0.66).contains(target.y)
    })
    let states: [(String, CryingNaiwaDifficulty, CryingNaiwaCanvasSize, UInt64, Bool, Bool)] = [
      ("game_easy", .easy, .standard, 1, false, false), ("game", .classic, .standard, 419, false, false),
      ("game_devil", .devil, .standard, 801, false, false), ("game_insane", .insane, .standard, 801, false, false),
      ("game_hell", .hell, .standard, 801, false, false), ("game_abyss", .abyss, .standard, 801, false, false),
      ("game_purgatory", .purgatory, .standard, 801, false, false), ("game_eagleEye", .eagleEye, .standard, 801, false, false),
      ("game_loupe", .eagleEye, .standard, loupeSeed, false, false),
      ("won_top", .classic, .standard, try seed(forTopBar: true), true, false),
      ("won_bottom", .classic, .standard, try seed(forTopBar: false), true, false),
      ("tease_top", .classic, .standard, try seed(forTopBar: true), false, true),
      ("tease_bottom", .classic, .standard, try seed(forTopBar: false), false, true),
    ]
    for (themeID, prefix) in [("morning_cream", "light"), ("midnight_frog", "dark")] {
      runtime.settingsStore.update { $0.petPresentation.selectedThemeId = themeID }
      for (name, difficulty, canvasSize, seed, won, tease) in states {
        module.prepareSnapshot(difficulty: difficulty, canvasSize: canvasSize, seed: seed, forceWon: won, forceTease: tease)
        module.loupeToggled = name == "game_loupe"
        for size in [ClayMetrics.windowDefaultSize, ClayMetrics.windowMinSize] {
          let image = try XCTUnwrap(window.renderWindowSnapshot(size: size))
          XCTAssertEqual(image.width, Int(size.width * 2))
          XCTAssertEqual(image.height, Int(size.height * 2))
          let png = try XCTUnwrap(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
          try png.write(to: dir.appendingPathComponent("\(prefix)_\(name)_\(Int(size.width)).png"))
        }
      }
    }
    XCTAssertFalse(FileManager.default.fileExists(atPath: runtime.capabilityContext.modulesRootDirectory.path))
  }

  func testOffMainThreadCoreGraphicsStaticBoardRendererHandlesGiant5000FrogBoard() async throws {
    let board = CryingNaiwaEngine.generateBoard(difficulty: .eagleEye, canvasSize: .giant, seed: 801)
    XCTAssertEqual(board.frogs.count, 5000)
    let boardSize = CGSize(width: 1100, height: 660)
    let start = CFAbsoluteTimeGetCurrent()
    let rendered = await Task.detached(priority: .userInitiated) {
      CryingNaiwaStaticBoardRenderer.render(board: board, size: boardSize, isDark: true)
    }.value
    let elapsedMs = (CFAbsoluteTimeGetCurrent() - start) * 1000.0
    let image = try XCTUnwrap(rendered, "Off-main-thread CG renderer must render 5,000-frog giant board")
    XCTAssertEqual(image.width, 2200)
    XCTAssertEqual(image.height, 1320)
    XCTAssertLessThan(elapsedMs, 300.0, "Stamp-accelerated 5,000-frog @2x render took \(elapsedMs)ms")

    // Verify rendered pixels actually contain frog contours/eyes (NEVER a blank solid yellow tray!)
    let data = try XCTUnwrap(image.dataProvider?.data as Data?)
    var darkDetailPx = 0
    for idx in stride(from: 0, to: data.count, by: 16) {
      if data[idx] < 90 && data[idx + 1] < 90 && data[idx + 2] < 90 {
        darkDetailPx += 1
      }
    }
    XCTAssertGreaterThan(darkDetailPx, 5_000, "5,000-frog static board image must visibly draw frog outlines & eyes")

    let outDir = URL(fileURLWithPath: "/tmp/jax-minigame-native", isDirectory: true)
    try? FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
    if let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) {
      try? png.write(to: outDir.appendingPathComponent("cg_static_dark_eagleEye_giant_5000.png"))
    }
  }

  func testNaiwaProgressiveFourRoundTeaseOffersAndEscalatingPoses() throws {
    let runtime = AppRuntimeBootstrap(forDiagnostics: true)
    defer { runtime.stop() }
    let module = runtime.miniGameModule
    let registry = runtime.capabilityRegistry
    let audio = NativeAudioPlayer.shared
    let priorSuppress = audio.suppressesHardwarePlaybackForTesting
    audio.suppressesHardwarePlaybackForTesting = true
    defer { audio.suppressesHardwarePlaybackForTesting = priorSuppress }
    runtime.kernel.start()

    registry.setModuleEnabled(module.descriptor.id, enabled: true)
    module.setViewVisible(true, now: 100)

    // Verify escalating expansion poses across Rounds 1..4+
    XCTAssertEqual(MiniGameCapabilityModule.tauntPoseIntent(forAttempt: 1), NaiwaExpansionPoseCatalog.fingerWag)
    XCTAssertEqual(MiniGameCapabilityModule.tauntPoseIntent(forAttempt: 2), NaiwaExpansionPoseCatalog.defiance)
    XCTAssertEqual(MiniGameCapabilityModule.tauntPoseIntent(forAttempt: 3), NaiwaExpansionPoseCatalog.armsCrossed)
    XCTAssertEqual(MiniGameCapabilityModule.tauntPoseIntent(forAttempt: 4), NaiwaExpansionPoseCatalog.chinRestSquat)
    XCTAssertEqual(MiniGameCapabilityModule.tauntPoseIntent(forAttempt: 5), NaiwaExpansionPoseCatalog.chinRestSquat)

    // 1. Before 20s and < 4 mistakes: no tease offer yet
    module.advanceClock(now: 118)
    XCTAssertNil(module.teaseOffer)
    XCTAssertEqual(module.teaseOfferCount, 0)

    // 2. Reaching 20s triggers Offer 1 with tsundere teasing copy & accept/decline titles
    module.advanceClock(now: 120.2)
    let first = try XCTUnwrap(module.teaseOffer)
    XCTAssertEqual(first.attempt, 1)
    XCTAssertEqual(first.targetHintStage, 1)
    XCTAssertTrue(first.message.contains("菜"))
    XCTAssertEqual(first.acceptTitle, "帮我找找")
    XCTAssertEqual(first.declineTitle, "不用，我自己找")
    XCTAssertEqual(module.teaseOfferCount, 1)

    // 3. Declining dismisses the bar and respects 18s cooldown before Offer 2
    module.declineTeaseHelp(now: 121.0)
    XCTAssertNil(module.teaseOffer)
    XCTAssertEqual(module.hintStage, 0)
    module.advanceClock(now: 138.0)
    XCTAssertNil(module.teaseOffer, "Second tease must respect 18s cooldown after Round 1 decline")

    module.advanceClock(now: 139.5)
    let second = try XCTUnwrap(module.teaseOffer)
    XCTAssertEqual(second.attempt, 2)
    XCTAssertEqual(second.targetHintStage, 1)
    XCTAssertEqual(module.teaseOfferCount, 2)

    // 4. Accepting Offer 2 activates hint stage 1 immediately and dismisses the bar
    module.acceptTeaseHelp(now: 140.0)
    XCTAssertNil(module.teaseOffer)
    XCTAssertEqual(module.hintStage, 1)
    XCTAssertNotNil(module.hintTime)

    // 5. Offer 3 fires after 20s cooldown to escalate hintStage 1 -> 2 (warm narrowed spotlight zone)
    module.advanceClock(now: 159.0)
    XCTAssertNil(module.teaseOffer, "Third tease must respect 20s cooldown")
    module.advanceClock(now: 160.5)
    let third = try XCTUnwrap(module.teaseOffer)
    XCTAssertEqual(third.attempt, 3)
    XCTAssertEqual(third.targetHintStage, 2)
    XCTAssertEqual(module.teaseOfferCount, 3)
    module.acceptTeaseHelp(now: 161.0)
    XCTAssertEqual(module.hintStage, 2)

    // 6. Offer 4 fires after 25s recurring cooldown to escalate hintStage 2 -> 3 (exact lock ring!)
    module.advanceClock(now: 185.0)
    XCTAssertNil(module.teaseOffer, "Fourth+ recurring tease must respect 25s cooldown")
    module.advanceClock(now: 186.5)
    let fourth = try XCTUnwrap(module.teaseOffer)
    XCTAssertEqual(fourth.attempt, 4)
    XCTAssertEqual(fourth.targetHintStage, 3)
    module.acceptTeaseHelp(now: 187.0)
    XCTAssertEqual(module.hintStage, 3)
    XCTAssertFalse(module.canUseHint)

    // 7. New round resets tease state cleanly; 4 mistakes after 10s also triggers Offer 1!
    module.startRound(now: 210.0)
    XCTAssertNil(module.teaseOffer)
    XCTAssertEqual(module.teaseOfferCount, 0)
    XCTAssertEqual(module.hintStage, 0)
    let board = try XCTUnwrap(module.board)
    let normal = try XCTUnwrap(board.frogs.first { $0.kind == .normal })
    module.advanceClock(now: 221.0)
    for step in 1...4 {
      module.tap(normal, now: 221.0 + Double(step) * 0.1)
    }
    XCTAssertNotNil(module.teaseOffer, "4 mistakes after 10s should trigger Naiwa tease offer")
    // Finding the crying frog immediately clears active tease offer
    module.tap(board.cryingFrog, now: 222.0)
    XCTAssertNil(module.teaseOffer)
    XCTAssertEqual(module.phase, .celebrating)
  }

  func testMagnifierScreenSpaceTagsHUDExclusionAndNonOccludingJumpPlacement() {
    let boardSize = CGSize(width: 520, height: 430)
    let tagSize = CGSize(width: 78, height: 26)
    let loupeRadius = CryingNaiwaLoupe.radius

    // 1. Screen-space tap tags sit clearly OUTSIDE the loupe rim so "只是露水" is 100% readable while loupe is active!
    let centerCursor = CGPoint(x: 260, y: 215)
    let aboveTag = computeMiniGameScreenTagCenter(
      frogCenter: centerCursor,
      boardSize: boardSize,
      tagSize: tagSize,
      progress: 0.15,
      loupeCenter: centerCursor,
      loupeRadius: loupeRadius
    )
    XCTAssertLessThan(
      aboveTag.y + tagSize.height * 0.5,
      centerCursor.y - loupeRadius + 1.0,
      "Tag anchored above center loupe must clear the upper loupe rim completely"
    )

    // Near top edge of board, tag flips cleanly BELOW the loupe rim instead of clipping off-canvas!
    let topCursor = CGPoint(x: 260, y: 36)
    let belowTag = computeMiniGameScreenTagCenter(
      frogCenter: topCursor,
      boardSize: boardSize,
      tagSize: tagSize,
      progress: 0.15,
      loupeCenter: topCursor,
      loupeRadius: loupeRadius
    )
    XCTAssertGreaterThan(
      belowTag.y - tagSize.height * 0.5,
      topCursor.y + loupeRadius - 1.0,
      "Near board top edge, screen-space tap tag must flip below loupe rim"
    )

    // 2. Interactive HUD exclusion rects disable magnifier & restore arrow cursor over tease/result bars
    let teaseHUD = CGRect(x: 24, y: 356, width: 472, height: 56)
    XCTAssertTrue(isPointerOverMiniGameHUD(CGPoint(x: 360, y: 384), hudRects: [teaseHUD]))
    XCTAssertTrue(isPointerOverMiniGameHUD(CGPoint(x: 22, y: 354), hudRects: [teaseHUD], padding: 6))
    XCTAssertFalse(isPointerOverMiniGameHUD(CGPoint(x: 260, y: 180), hudRects: [teaseHUD]))

    // 3. Non-occluding desktop Naiwa jump placement NEVER intersects the crying frog's avoidance rect!
    let visible = NSRect(x: 0, y: 0, width: 1440, height: 875)
    let petSize = NSSize(width: 196, height: 196)
    let scenarios: [(String, NSRect, NSRect)] = [
      ("standard window, frog on left", NSRect(x: 420, y: 180, width: 520, height: 560), NSRect(x: 440, y: 360, width: 220, height: 220)),
      ("standard window, frog on right", NSRect(x: 420, y: 180, width: 520, height: 560), NSRect(x: 720, y: 360, width: 220, height: 220)),
      ("window near right edge, frog on right", NSRect(x: 890, y: 160, width: 520, height: 560), NSRect(x: 1180, y: 400, width: 220, height: 220)),
      ("window near left edge, frog on left", NSRect(x: 24, y: 160, width: 520, height: 560), NSRect(x: 40, y: 400, width: 220, height: 220)),
      ("giant canvas window, frog center-right", NSRect(x: 150, y: 80, width: 1140, height: 740), NSRect(x: 920, y: 340, width: 220, height: 220)),
      ("near-fullscreen window, frog top-left", NSRect(x: 20, y: 20, width: 1400, height: 830), NSRect(x: 100, y: 600, width: 220, height: 220)),
    ]
    for (label, winFrame, avoidRect) in scenarios {
      let placement = PetAutonomyController.computeNonOccludingMiniGameJumpOrigin(
        petSize: petSize,
        windowFrame: winFrame,
        avoidingScreenRect: avoidRect,
        visibleFrame: visible
      )
      let petRect = NSRect(origin: placement.origin, size: petSize)
      XCTAssertTrue(visible.contains(petRect), "\(label): pet must remain strictly inside visible screen")
      XCTAssertFalse(
        petRect.intersects(avoidRect),
        "\(label): pet jump rect \(petRect) MUST NEVER occlude crying frog avoidance rect \(avoidRect)"
      )
    }
  }
}
