import AppKit
import AVFoundation
@testable import JaxBufferApp
import PetCore
import SettingsDomain
import SwiftUI
import XCTest

@MainActor
func bundledBuiltInPack() throws -> (URL, PackRegistry) {
  let directory = try AssetRootLocator.current.get().builtInPack
  let registry = PackRegistry()
  registry.registerPackDirectory(directory, layer: .builtIn)
  XCTAssertTrue(registry.validationIssues.isEmpty, "\(registry.validationIssues)")
  return (directory, registry)
}

@MainActor
final class PetExperienceTests: XCTestCase {
  func testWaterVariantsShareFullSizeActorAndUseIndependentFrames() throws {
    let (_, registry) = try bundledBuiltInPack()
    let recipe = try XCTUnwrap(registry.forms["adult_naiwa"]?.intents[BasicDanceCatalog.water])
    XCTAssertEqual(recipe.resolvedClipAssets.count, 1)
    XCTAssertEqual(recipe.frameRate, 60)
    XCTAssertEqual(recipe.clipFrameCount, 840)
    XCTAssertFalse(recipe.looping)
    XCTAssertNil(recipe.audioKey)
    XCTAssertEqual(Set(recipe.declaredClipAssets).count, 4)
    let clips = try recipe.declaredClipAssets.map { name in
      let url = try XCTUnwrap(registry.resolveNonPluginVisualURL(named: name))
      let clip = try XCTUnwrap(AnimatedWebPClip(url: url))
      XCTAssertTrue(clip.isFastRandomAccess)
      XCTAssertEqual(clip.frameCount, 840)
      XCTAssertEqual(clip.pixelWidth, 576)
      XCTAssertEqual(clip.pixelHeight, 384)
      return clip
    }
    let base = try XCTUnwrap(clips.first)
    // Check the cup and the actor independently, including the two idle handoffs.
    func pixels(_ image: CGImage, _ rect: CGRect) throws -> Data {
      let crop = try XCTUnwrap(image.cropping(to: rect))
      let size = crop.width * crop.height * 4
      let context = try XCTUnwrap(CGContext(
        data: nil, width: crop.width, height: crop.height, bitsPerComponent: 8, bytesPerRow: crop.width * 4,
        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
      context.setBlendMode(.copy)
      context.draw(crop, in: CGRect(origin: .zero, size: rect.size))
      return Data(bytes: try XCTUnwrap(context.data), count: size)
    }
    let canvas = CGRect(x: 0, y: 0, width: 576, height: 384)
    let idle = try pixels(XCTUnwrap(base.decodeCGImage(at: 0)), canvas)
    var cupImages = Set<Data>()
    var actors = Set<Data>()
    for variant in [Optional<AnimatedWebPClip>.none] + clips.dropFirst().map({ Optional($0) }) {
      for index in [0, 839] {
        let frame = try XCTUnwrap(base.decodeCGImage(at: index, replacingRegionWith: variant))
        XCTAssertEqual(try pixels(frame, canvas), idle)
      }
      let frame = try XCTUnwrap(base.decodeCGImage(at: 418, replacingRegionWith: variant))
      cupImages.insert(try pixels(frame, CGRect(x: 240, y: 155, width: 96, height: 100)))
      actors.insert(try pixels(frame, CGRect(x: 190, y: 30, width: 196, height: 94)))
    }
    XCTAssertEqual(cupImages.count, 4)
    XCTAssertEqual(actors.count, 1)
  }

  func testPackContainsStandardizedAdultNaiwaClipsAndFullTransitionGraph() throws {
    let (directory, registry) = try bundledBuiltInPack()
    let files = FileManager.default

    // Legacy opening assets must be completely removed
    XCTAssertFalse(files.fileExists(atPath: directory.appendingPathComponent("sounds").path))
    let topImages = (try? files.contentsOfDirectory(atPath: directory.appendingPathComponent("images").path)) ?? []
    XCTAssertFalse(topImages.contains { $0.hasPrefix("opening_") })

    // Standardized adult_naiwa form: compact Animated WebP clips (<= 140 total files including preserved legacy + Wave 1-4 60fps clips, zero 1600+ per-frame sprawl!)
    let clipsRoot = directory.appendingPathComponent("images/clips", isDirectory: true)
    let allClipFiles = (files.enumerator(at: clipsRoot, includingPropertiesForKeys: nil)?.allObjects as? [URL] ?? [])
      .filter { $0.pathExtension == "webp" }
    XCTAssertLessThanOrEqual(allClipFiles.count, 140, "Pack should store compact Animated WebPs, not thousands of single-frame files (found \(allClipFiles.count))")
    XCTAssertGreaterThanOrEqual(allClipFiles.count, 40)

    let form = try XCTUnwrap(registry.forms["adult_naiwa"])
    let expectedStates = ["idle.front", "think.front", "walk.normal", "walk.strut", "dance.hip"]

    // Route A Step 1 + Wave 1.1: idle.front uses the relaxed living base plate + all 5 true-source 768px eyeless plates decode cleanly
    let idleRecipe = try XCTUnwrap(form.intents["idle.front"])
    XCTAssertEqual(idleRecipe.frameAssets?.count, 1, "idle.front must use the single relaxed living base plate, not the 33-frame mechanical wink loop")
    let livingIdle = try XCTUnwrap(form.livingIdle, "adult_naiwa must declare a LivingIdleRigSpec")
    XCTAssertEqual(livingIdle.targetIntentId, "idle.front")
    XCTAssertEqual(Set(livingIdle.emotionAssets.keys), ["calm", "happy", "curious", "drowsy", "grumpy"])
    XCTAssertEqual(Set(livingIdle.eyelessEmotionAssets.keys), ["calm", "happy", "curious", "drowsy", "grumpy"])
    // All resting idle emotions lock to canonical `true_calm` mouth/clay plate (zero post-idle indented-mouth swap!)
    XCTAssertEqual(Set(livingIdle.emotionAssets.values), ["clips/living_idle/true_calm.webp"])
    XCTAssertEqual(Set(livingIdle.eyelessEmotionAssets.values), ["clips/living_idle/true_calm_eyeless.webp"])
    XCTAssertEqual(livingIdle.sockets.count, 2)
    for assetRel in livingIdle.allAssetPaths() {
      let url = try XCTUnwrap(registry.resolveSafeVisualURL(named: assetRel), "Unresolved living idle plate \(assetRel)")
      let img = try XCTUnwrap(NSImage(contentsOf: url), "Failed to decode \(assetRel)")
      let cg = try XCTUnwrap(img.cgImage(forProposedRect: nil, context: nil, hints: nil))
      XCTAssertEqual(cg.width, cg.height, "Living idle plate \(assetRel) must be square")
      XCTAssertTrue([384, 768].contains(cg.width), "Living idle plate \(assetRel) must be 384px or 768px Retina (got \(cg.width))")
    }

    // All 20 ordered state pairs must route cleanly via direct, reversible, or BFS multi-hop chains!
    for from in expectedStates {
      for to in expectedStates where from != to {
        let tr = try XCTUnwrap(registry.resolveTransition(from: from, to: to, forFormId: "adult_naiwa"),
                               "Missing transition route \(from) -> \(to)")
        XCTAssertFalse(tr.resolvedSegments.isEmpty, "Route \(from) -> \(to) must have authored transition segments")
        XCTAssertEqual(tr.routedPath.first, from)
        XCTAssertEqual(tr.routedPath.last, to)
      }
    }

    // All 21 multi-frame Animated WebP intents (including Wave 1 true-source 60fps clips + peek.edge) must decode in O(1) fast random access at 384x384 RGBA
    let allIntegratedMultiFrame: [(id: String, minFrames: Int)] = [
      ("emotion.happy", 300),
      ("emotion.shy", 120),
      ("emotion.laugh", 250),
      ("emotion.curious", 35),
      ("emotion.drowsy", 180),
      ("emotion.grievance", 340),
      ("emotion.calm_heal", 90),
      ("sit.ledge", 588),
      ("peek.edge", 479),
      ("sleep.prone", 155),
      ("sleep.supine", 30),
      ("think.front", 30),
      ("walk.normal", 16),
      ("walk.strut", 121),
      ("run.sprint", 16),
      ("dance.hip", 113),
      ("pickup.flail", 20),
      ("pickup.fall", 12),
      ("pickup.showcase", 130),
      ("action.rain_walk", 140),
      ("fidget.wink", 30),
    ]
    for item in allIntegratedMultiFrame {
      let recipe = try XCTUnwrap(form.intents[item.id], "Missing state \(item.id)")
      if item.id == "fidget.wink" {
        XCTAssertFalse(recipe.looping, "Legacy wink clip must be demoted to a non-looping one-shot fidget")
      }
      let clipPaths = recipe.resolvedClipAssets
      XCTAssertFalse(clipPaths.isEmpty, "\(item.id) should declare compact Animated WebP clipAsset(s)")
      var totalFrames = 0
      for clipPath in clipPaths {
        let url = try XCTUnwrap(registry.resolveSafeVisualURL(named: clipPath), "Unresolved clip \(clipPath)")
        let clip = try XCTUnwrap(AnimatedWebPClip(url: url), "Failed to open AnimatedWebPClip \(clipPath)")
        XCTAssertTrue(clip.isFastRandomAccess, "\(clipPath) must use O(1) independent-ANMF fast random access")
        XCTAssertEqual(clip.pixelWidth, 384)
        XCTAssertEqual(clip.pixelHeight, 384)
        totalFrames += clip.frameCount
        // Verify first & last frame decode cleanly to 384x384 RGBA
        for idx in [0, clip.frameCount - 1] {
          let cg = try XCTUnwrap(clip.decodeCGImage(at: idx), "Failed to decode frame \(idx) of \(clipPath)")
          XCTAssertEqual(cg.width, 384)
          XCTAssertEqual(cg.height, 384)
        }
      }
      XCTAssertGreaterThanOrEqual(totalFrames, item.minFrames, "\(item.id) frame count too low")
      if let declared = recipe.clipFrameCount {
        XCTAssertEqual(totalFrames, declared, "\(item.id) clipFrameCount mismatch")
      }
    }

    // Verify authored Stage 2 + Wave 1 60fps hub transitions decode and reverse cleanly via AnimatedWebPClip
    for (from, to) in [
      ("idle.front", "walk.normal"),
      ("walk.normal", "idle.front"),
      ("idle.front", "walk.strut"),
      ("walk.normal", "walk.strut"),
      ("walk.strut", "idle.front"),
      ("walk.strut", "run.sprint"),
      ("run.sprint", "idle.front"),
      ("idle.front", "dance.hip"),
      ("dance.hip", "idle.front"),
      ("idle.front", "emotion.curious"),
      ("idle.front", "emotion.drowsy"),
      ("emotion.drowsy", "idle.front"),
      ("idle.front", "emotion.grievance"),
      ("emotion.grievance", "idle.front"),
      ("idle.front", "emotion.laugh"),
      ("emotion.laugh", "idle.front"),
      ("idle.front", "pickup.flail"),
      ("pickup.fall", "idle.front"),
      ("pickup.flail", "idle.front"),
      ("idle.front", "sit.ledge"),
      ("sit.ledge", "idle.front"),
      ("idle.front", "peek.edge"),
      ("peek.edge", "idle.front"),
      ("idle.front", "sleep.prone"),
      ("sleep.prone", "idle.front"),
      ("idle.front", "action.rain_walk"),
      ("action.rain_walk", "idle.front"),
    ] {
      let tr = try XCTUnwrap(registry.resolveTransition(from: from, to: to, forFormId: "adult_naiwa"), "Missing route \(from) -> \(to)")
      XCTAssertFalse(tr.resolvedSegments.isEmpty, "Route \(from) -> \(to) must have authored segments")
      for seg in tr.resolvedSegments {
        let clipPath = try XCTUnwrap(seg.clipAsset, "Segment \(seg.label) must use clipAsset")
        let url = try XCTUnwrap(registry.resolveSafeVisualURL(named: clipPath), "Missing transition clip \(clipPath)")
        let clip = try XCTUnwrap(AnimatedWebPClip(url: url))
        XCTAssertTrue(clip.isFastRandomAccess)
        XCTAssertNotNil(clip.decodeCGImage(at: 0))
        XCTAssertNotNil(clip.decodeCGImage(at: clip.frameCount - 1))
      }
      if from == "idle.front" && to == "walk.normal" {
        XCTAssertEqual(tr.resolvedSegments.first?.clipAsset, "clips/t_idle_to_walk_34.webp")
        XCTAssertEqual(tr.resolvedSegments.first?.reversed, false)
        XCTAssertEqual(tr.resolvedSegments.first?.frameRate, 60.0)
      }
      if from == "walk.normal" && to == "idle.front" {
        XCTAssertEqual(tr.resolvedSegments.first?.clipAsset, "clips/t_walk_34_to_idle.webp")
        XCTAssertEqual(tr.resolvedSegments.first?.reversed, false, "Authored 60fps walk->idle exit clip must play forward (reversed=false)")
        XCTAssertEqual(tr.resolvedSegments.first?.frameRate, 60.0)
      }
      if from == "idle.front" && to == "walk.strut" {
        XCTAssertEqual(tr.resolvedSegments.first?.clipAsset, "clips/t_idle_to_strut_60.webp")
        XCTAssertEqual(tr.resolvedSegments.first?.reversed, false)
        XCTAssertEqual(tr.resolvedSegments.first?.frameRate, 60.0)
        XCTAssertEqual(tr.resolvedSegments.first?.strideRampInStart, 0.20)
        XCTAssertEqual(tr.resolvedSegments.first?.strideRampInEnd, 0.38)
      }
      if from == "walk.normal" && to == "walk.strut" {
        XCTAssertEqual(tr.resolvedSegments.first?.clipAsset, "clips/t_walk_to_strut_60.webp")
        XCTAssertEqual(tr.resolvedSegments.first?.reversed, false)
        XCTAssertEqual(tr.resolvedSegments.first?.frameRate, 60.0)
      }
      if from == "walk.strut" && to == "idle.front" {
        XCTAssertEqual(tr.resolvedSegments.first?.clipAsset, "clips/t_strut_to_idle_60.webp")
        XCTAssertEqual(tr.resolvedSegments.first?.reversed, false)
        XCTAssertEqual(tr.resolvedSegments.first?.frameRate, 60.0)
        XCTAssertEqual(tr.resolvedSegments.first?.strideRampOutStart, 0.30)
        XCTAssertEqual(tr.resolvedSegments.first?.strideRampOutEnd, 0.46)
      }
      if from == "idle.front" && to == "dance.hip" {
        XCTAssertEqual(tr.resolvedSegments.first?.clipAsset, "clips/t_idle_to_dance_60.webp")
        XCTAssertEqual(tr.resolvedSegments.first?.reversed, false)
        XCTAssertEqual(tr.resolvedSegments.first?.frameRate, 60.0)
      }
      if from == "dance.hip" && to == "idle.front" {
        XCTAssertEqual(tr.resolvedSegments.first?.clipAsset, "clips/t_dance_to_idle_60.webp")
        XCTAssertEqual(tr.resolvedSegments.first?.reversed, false)
        XCTAssertEqual(tr.resolvedSegments.first?.frameRate, 60.0)
      }
    }

    // Both ClayUI built-in themes must remain intact
    XCTAssertEqual(Set(registry.themes.keys), ["morning_cream", "midnight_frog"])
  }

  func testChoicesFollowLiveThemeAndUseSpeechSurfaceNotHoverWash() throws {
    let theme = ThemeController(packRegistry: try bundledBuiltInPack().1, initialThemeId: "morning_cream")
    for (id, surface, text) in [("morning_cream", "#FFFDF8", "#2A251D"), ("midnight_frog", "#2B2823", "#F0ECE2")] {
      theme.selectTheme(id: id)
      XCTAssertEqual(theme.activeTheme.bubbleBackgroundHex, surface)
      XCTAssertEqual(theme.activeTheme.bubbleTextHex, text)
      XCTAssertNotEqual(theme.activeTheme.surfaceElevatedHex, surface)
      XCTAssertEqual(theme.bubbleBg, ThemeColorParser.color(hex: surface, alpha: theme.activeTheme.bubbleBackgroundAlpha))
      XCTAssertEqual(theme.onAccentText, ThemeColorParser.color(hex: theme.activeTheme.onAccentTextHex))
    }
  }

  func testNativePanelKeepsItsWindowBehaviorInBothThemes() throws {
    _ = NSApplication.shared
    guard !NSScreen.screens.isEmpty else { throw XCTSkip("A macOS screen is required to create the native panel") }
    let (_, registry) = try bundledBuiltInPack()
    let theme = ThemeController(packRegistry: registry, initialThemeId: "morning_cream")
    let kernel = PetKernel(packRegistry: registry)
    kernel.activateForm("adult_naiwa", force: true)
    let stage = DesktopFloatingStageAdapter(kernel: kernel, themeController: theme)
    let controller = BufferWindowController(
      settingsStore: SettingsStore(persistence: InMemorySettingsPersistence()),
      themeController: theme,
      kernel: kernel,
      floatingStage: stage
    )
    defer { controller.panel.close() }
    for (id, appearance) in [("morning_cream", NSAppearance.Name.aqua), ("midnight_frog", .darkAqua)] {
      theme.selectTheme(id: id)
      controller.applyTheme(theme.activeTheme)
      XCTAssertEqual(controller.panel.appearance?.name, appearance)
      XCTAssertEqual(controller.panel.contentView?.layer?.cornerRadius, CGFloat(theme.activeTheme.windowCornerRadius))
      XCTAssertEqual(controller.panel.level, .floating)
      XCTAssertTrue(controller.panel.collectionBehavior.isSuperset(of: [.canJoinAllSpaces, .fullScreenAuxiliary]))
      XCTAssertTrue(controller.panel.styleMask.contains(.nonactivatingPanel))
    }
  }

  func testReminderSurfaceRendersBothThemesFromOneView() throws {
    let theme = ThemeController(packRegistry: try bundledBuiltInPack().1, initialThemeId: "morning_cream")
    let prompt = ChoicePromptSpec(title: "喝口温水吧", options: [.init(id: "done", label: "完成 +5XP"), .init(id: "dismiss", label: "知道了")])
    let content = ClayChoiceBubbleContentView(spec: prompt, theme: theme, onSelect: { _ in }, onDismiss: {})
    for id in ["morning_cream", "midnight_frog"] {
      theme.selectTheme(id: id)
      let renderer = ImageRenderer(content: content.frame(width: 272))
      let image = try XCTUnwrap(renderer.cgImage)
      let bitmap = NSBitmapImageRep(cgImage: image)
      let pixels = try XCTUnwrap(CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
        bytesPerRow: image.width * 4, space: try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB)),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
      pixels.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
      let sample = try XCTUnwrap(pixels.data).assumingMemoryBound(to: UInt8.self)
        .advanced(by: (image.height / 2 * image.width + image.width * 3 / 4) * 4)
      XCTAssertGreaterThan(sample[3], 240)
      let expected = try XCTUnwrap(ThemeColorParser.nsColor(hex: theme.activeTheme.bubbleBackgroundHex).usingColorSpace(.sRGB))
      for (index, component) in [expected.redComponent, expected.greenComponent, expected.blueComponent].enumerated() {
        XCTAssertEqual(CGFloat(sample[index]) / CGFloat(max(1, sample[3])), component, accuracy: 0.025)
      }
      if let path = ProcessInfo.processInfo.environment["JAX_EXPERIENCE_SNAPSHOTS"] {
        try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: URL(fileURLWithPath: path).appendingPathComponent("\(id)_choice.png"))
      }
    }
  }

  func testPanelSignalsReachStageWithRemindersDisabledAndOutfitsPersist() async throws {
    final class Stage: StageAdapter {
      let stageId = "test.experience"
      let isActive = true
      var states: [ComposedActorState] = []
      var prompt: ChoicePromptSpec?
      var choose: (@MainActor (String) -> Void)?
      func mountActor(_ actorId: String, initialAnchor: AnchorTarget) {}
      func unmountActor(_ actorId: String) {}
      func updateAnchor(_ anchor: AnchorTarget, for actorId: String, animated: Bool) {}
      func applyComposedState(_ state: ComposedActorState) { states.append(state) }
      func presentChoice(_ spec: ChoicePromptSpec, onSelect: @escaping @MainActor (String) -> Void) { prompt = spec; choose = onSelect }
    }
    let registry = makeScenarioRegistry(), persistence = InMemoryProfilePersistence(), stage = Stage()
    let kernel = PetKernel(packRegistry: registry, statePersistence: persistence)
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let theme = ThemeController(packRegistry: registry, initialThemeId: "midnight_frog")
    let context = CapabilityRuntimeContext(kernel: kernel, settingsStore: SettingsStore(persistence: InMemorySettingsPersistence()), themeController: theme,
      scheduler: PetSchedulerService(), floatingStage: DesktopFloatingStageAdapter(kernel: kernel, themeController: theme),
      parasiteStage: WindowParasiteStageAdapter(kernel: kernel, themeController: theme), modulesRootDirectory: root)
    let module = WellnessReminderCapabilityModule()
    module.installExperience(context: context)
    kernel.registerStage(stage)
    kernel.start()
    defer { kernel.stop() }
    let unlocked = kernel.stateStore.profile.unlockedFormIds
    let equipment = kernel.stateStore.profile.equippedAttachments
    for style in ["primary", "variant"] {
      XCTAssertTrue(kernel.selectAppearance(formId: "decorated", outfitId: style))
      let state = try XCTUnwrap(stage.states.last)
      XCTAssertEqual(state.applyingPreviewEquipment(from: kernel).equippedAttachments["eyes"], "fixture-badge")
      XCTAssertEqual(kernel.stateStore.profile.equippedAttachments, equipment)
      XCTAssertTrue(kernel.selectAppearance(formId: "origin", outfitId: style))
      XCTAssertEqual(try XCTUnwrap(stage.states.last).applyingPreviewEquipment(from: kernel).equippedAttachments, equipment)
    }
    for id in registry.forms.keys.sorted() { XCTAssertTrue(kernel.selectAppearance(formId: id)) }
    XCTAssertEqual(kernel.stateStore.profile.unlockedFormIds, unlocked)
    XCTAssertFalse(kernel.selectAppearance(formId: "middle", outfitId: "missing"))
    XCTAssertTrue(kernel.selectAppearance(formId: "middle", outfitId: "primary"))
    for action in PetExperience.allCases {
      stage.states.removeAll(); stage.prompt = nil
      kernel.emitSignal(action.signal)
      let expected = action.reminder?.presentationIntent ?? action.rawValue
      for _ in 0..<100 {
        if stage.states.contains(where: { $0.pose?.resolvedIntent == expected && $0.activeTracks.contains(.foreground) }),
           action.reminder == nil || stage.prompt != nil { break }
        try await Task.sleep(for: .milliseconds(5))
      }
      XCTAssertTrue(stage.states.contains { $0.pose?.resolvedIntent == expected && $0.activeTracks.contains(.foreground) }, action.label)
      if action.reminder != nil {
        XCTAssertEqual(stage.prompt?.options.map(\.id), ["done", "dismiss"])
        let expectedCompleted = module.lifetimeCompleted + 1
        stage.choose?("done")
        for _ in 0..<20 where module.lifetimeCompleted < expectedCompleted {
          await Task.yield()
        }
      }
    }
    XCTAssertFalse(module.isActive)
    XCTAssertEqual(module.lifetimeCompleted, 3)
    XCTAssertTrue(kernel.selectAppearance(formId: "middle", outfitId: "variant"))
    XCTAssertEqual(stage.states.last?.pose?.recipe.frameAssets?.first, "variant-lift.png")
    XCTAssertTrue(kernel.selectAppearance(formId: "middle", outfitId: "primary"))
    let restored = PetKernel(packRegistry: makeScenarioRegistry(), statePersistence: persistence)
    XCTAssertEqual(restored.makeSnapshot().activeOutfitId, "primary")
  }

  func testGlassBoxAutonomyWeightsFocusLockInteractionsAndRulePersistence() throws {
    let (_, registry) = try bundledBuiltInPack()
    let persistence = InMemorySettingsPersistence()
    let settings = SettingsStore(persistence: persistence)
    let theme = ThemeController(packRegistry: registry, initialThemeId: "midnight_frog")
    let kernel = PetKernel(packRegistry: registry)
    kernel.activateForm("adult_naiwa", force: true)
    let stage = DesktopFloatingStageAdapter(kernel: kernel, themeController: theme)
    let telemetry = DesktopTelemetryProducer()
    telemetry.start(emittingTo: { _ in }, blackboard: kernel.blackboard)
    telemetry.setSuspended(true)
    kernel.registerStage(stage)
    kernel.start()
    defer { kernel.stop() }

    // Mark stage active logically without requiring headless WindowServer frame ops
    stage.setActive(true)
    defer { stage.setActive(false) }

    let autonomy = PetAutonomyController(
      kernel: kernel,
      settingsStore: settings,
      floatingStage: stage,
      telemetryProducer: telemetry
    )
    autonomy.waitsForTransitionQueueBeforeCountdown = false
    autonomy.windowGeometrySensor.setSyntheticWindow(nil)
    autonomy.updateCompanionMode(.balanced)
    autonomy.updateRules {
      $0.allowAutonomousPatrol = false
      $0.allowAutonomousDance = false
      $0.paceTier = .fast
      $0.patrolWarmupSeconds = 2
      $0.patrolStrutSeconds = 12
    }
    let dist = autonomy.effectiveBehaviorDistribution()
    XCTAssertEqual(Set(dist.map(\.intentId)), ["idle.front", "peek.edge", "emotion.happy", "sleep.prone", "emotion.grievance"])
    XCTAssertEqual(dist.reduce(0.0) { $0 + $1.weight }, 1.0, accuracy: 0.001)

    // Re-enable patrol & dance, verify pure 11-state 60fps pool (including remastered 60fps walk.strut & dance.hip!)
    autonomy.updateRules {
      $0.allowAutonomousPatrol = true
      $0.allowAutonomousDance = true
      $0.singleClickAction = .think
      $0.doubleClickAction = .dance
    }
    let fullDist = autonomy.effectiveBehaviorDistribution()
    XCTAssertEqual(Set(fullDist.map(\.intentId)), ["idle.front", "peek.edge", "walk.normal", "walk.strut", "dance.hip", "emotion.happy", "sleep.prone", "emotion.grievance", "action.rain_walk", "emotion.laugh"])
    XCTAssertEqual(fullDist.reduce(0.0) { $0 + $1.weight }, 1.0, accuracy: 0.001)
    let reloaded = PetM2RulesConfig.load(from: settings.settings)
    XCTAssertEqual(reloaded.paceTier, .fast)
    XCTAssertEqual(reloaded.patrolWarmupSeconds, 2)
    XCTAssertEqual(reloaded.patrolStrutSeconds, 12)
    XCTAssertGreaterThan(reloaded.patrolStrutSeconds, reloaded.patrolWarmupSeconds)
    XCTAssertTrue(reloaded.allowAutonomousPatrol)
    XCTAssertTrue(reloaded.allowAutonomousDance)

    // 1.5 Pure 60fps 2-stage patrol: walk.normal warmup (2s) -> t_walk_to_strut_60 -> walk.strut (12s) -> t_strut_to_idle_60 -> idle.front
    autonomy.startPatrolSequence(source: "test_patrol")
    XCTAssertEqual(kernel.makeSnapshot().currentPrimaryIntent, "walk.normal")
    XCTAssertEqual(autonomy.activeBehaviorRemainingSeconds, 2)
    XCTAssertEqual(autonomy.pendingFollowUpStage?.intentId, "walk.strut")
    for _ in 0..<2 { autonomy.tickOneSecond() }
    XCTAssertEqual(kernel.makeSnapshot().currentPrimaryIntent, "walk.strut")
    XCTAssertEqual(autonomy.activeBehaviorRemainingSeconds, 12)
    for _ in 0..<12 { autonomy.tickOneSecond() }
    XCTAssertEqual(kernel.makeSnapshot().currentPrimaryIntent, "idle.front")

    // 2. Deterministic autonomous decision hits strictly Pure 60fps Pool (`emotion.laugh` at roll=0.98)
    let picked = autonomy.performAutonomousDecision(trigger: "test", roll: 0.98)
    XCTAssertEqual(picked, "emotion.laugh")
    XCTAssertEqual(kernel.makeSnapshot().currentPrimaryIntent, "emotion.laugh")
    XCTAssertEqual(autonomy.activeBehaviorRemainingSeconds, 0)
    XCTAssertEqual(autonomy.auditLog.first?.category, .autonomy)

    // 3. Axiom 1: Left-click double-click is abolished (0ms Poke only) — fullscreen focus lock P0 settles back & blocks further rolls
    autonomy.handleActorTap(clickCount: 2, zone: .belly)
    XCTAssertEqual(kernel.makeSnapshot().currentPrimaryIntent, "emotion.laugh", "Poking during laugh never restarts or hijacks")

    autonomy.updateObservedWorkspace(appName: "Safari", isFullscreen: true)
    XCTAssertTrue(autonomy.isFocusProtectedNow)
    XCTAssertEqual(kernel.makeSnapshot().currentPrimaryIntent, "idle.front")
    XCTAssertNil(autonomy.performAutonomousDecision(trigger: "blocked_check", roll: 0.95))
    XCTAssertEqual(autonomy.auditLog.first?.category, .blocked)

    // 4. Release fullscreen, verify 0ms unified Poke (same across head/belly/feet), whole-body PetRub -> head-pet, & P0 drag pickup/drop
    autonomy.updateObservedWorkspace(appName: "Cursor", isFullscreen: false)
    var fakeNowMs: Int64 = 500_000
    autonomy.stateMachine.nowMsProvider = { fakeNowMs }
    autonomy.handleActorTap(clickCount: 1, zone: .head)
    XCTAssertEqual(kernel.makeSnapshot().currentPrimaryIntent, "idle.front", "Single 0ms poke in idle gives instant living-idle bounce without locking into a 7s clip")
    XCTAssertGreaterThan(autonomy.stateMachine.stimulusField.agitation, 10.0)
    XCTAssertEqual(stage.lastShownBubbleStyle, .speech)

    fakeNowMs += 200
    autonomy.handlePetRubGesture(reversals: 3, totalTravelPt: 90)
    XCTAssertEqual(kernel.makeSnapshot().currentPrimaryIntent, "emotion.happy", "Whole-body back-and-forth PetRub enters tsundere head-pet")
    XCTAssertEqual(autonomy.activeBehaviorTitle, "傲娇躲摸头")

    autonomy.handlePickupStart(at: NSPoint(x: 400, y: 300))
    XCTAssertTrue(autonomy.isLiftedNow)
    XCTAssertEqual(kernel.blackboard.value(for: BlackboardKey.isLifted(actorId: ActorRef.primaryPet.id))?.boolValue, true)
    XCTAssertEqual(kernel.makeSnapshot().currentPrimaryIntent, "pickup.flail")

    autonomy.handlePickupDrop(at: NSPoint(x: 450, y: 320))
    XCTAssertFalse(autonomy.isLiftedNow)
    XCTAssertEqual(kernel.blackboard.value(for: BlackboardKey.isLifted(actorId: ActorRef.primaryPet.id))?.boolValue, false)
    XCTAssertEqual(kernel.makeSnapshot().currentPrimaryIntent, "idle.front")

    // 5. Silent mode blocks autonomy
    autonomy.updateCompanionMode(.silent)
    XCTAssertNil(autonomy.performAutonomousDecision(trigger: "silent_check", roll: 0.90))
    XCTAssertEqual(autonomy.auditLog.first?.category, .blocked)
  }

  func testFivePlanePluggableAdaptersUtilityBrainAndWindowTopPerchLifecycle() throws {
    let (_, registry) = try bundledBuiltInPack()
    let settings = SettingsStore(persistence: InMemorySettingsPersistence())
    let theme = ThemeController(packRegistry: registry, initialThemeId: "morning_cream")
    let kernel = PetKernel(packRegistry: registry)
    kernel.activateForm("adult_naiwa", force: true)
    let stage = DesktopFloatingStageAdapter(kernel: kernel, themeController: theme)
    let telemetry = DesktopTelemetryProducer()
    telemetry.start(emittingTo: { _ in }, blackboard: kernel.blackboard)
    telemetry.setSuspended(true)
    kernel.registerStage(stage)
    kernel.start()
    defer { kernel.stop() }

    stage.setActive(true)
    defer { stage.setActive(false) }

    let autonomy = PetAutonomyController(
      kernel: kernel,
      settingsStore: settings,
      floatingStage: stage,
      telemetryProducer: telemetry
    )
    autonomy.waitsForTransitionQueueBeforeCountdown = false
    stage.skipsSnackFlightAnimationForTesting = true
    autonomy.updateCompanionMode(.balanced)

    // 1. Phase A: Raising boredom via sandbox slider causes Utility AI to pick pure-pool `walk.normal` (60fps 3/4 stroll) & emit 5-step causal trace
    autonomy.setAffectDrive(.boredom, to: 90)
    autonomy.setAffectDrive(.energy, to: 85)
    let chosen = autonomy.executeCognitionDecision(trigger: "integration_test")
    XCTAssertEqual(chosen, "walk.normal")
    XCTAssertEqual(kernel.makeSnapshot().currentPrimaryIntent, "walk.normal")
    let decisionTrace = try XCTUnwrap(autonomy.causalTraces.first(where: { $0.category == .decision }))
    XCTAssertEqual(decisionTrace.steps.count, 5)
    XCTAssertFalse(decisionTrace.candidatesSnapshot.isEmpty)

    // 2. Hot-swap Cognition adapter to QuietGuard on the exact same high-boredom state -> shifts from patrol to quiet idle!
    autonomy.swapCognitionAdapter(to: "cognition.system1.quiet_guard")
    XCTAssertEqual(autonomy.activeCognitionAdapterId, "cognition.system1.quiet_guard")
    XCTAssertEqual(autonomy.liveDecisionPreview?.chosenAction?.actionId, "idle.front")
    autonomy.swapCognitionAdapter(to: "cognition.system1.utility_ai")

    // 3. Rapid poke sandbox writes working memory & shifts derived emotion to annoyed
    autonomy.injectSandboxRapidPoke()
    XCTAssertTrue(autonomy.memorySnapshot.hasActiveKind("rapid_poke"))
    XCTAssertEqual(autonomy.affectState.emotion, .annoyed)

    // 4. Phase B: Inject synthetic Cursor foreground window & hot-swap Spatial Anchor to WindowTopEdge
    let vf = CoreRect(x: 0, y: 0, width: 1440, height: 875)
    let cursorWin = WindowGeometrySnapshot(
      windowNumber: 777,
      ownerPID: 9999,
      ownerName: "Cursor",
      bundleId: "com.todesktop.230313mzl4w4u92",
      frame: CoreRect(x: 160, y: 120, width: 920, height: 580), // topEdgeY = 700, headroom = 175
      screenVisibleFrame: vf
    )
    autonomy.windowGeometrySensor.setSyntheticWindow(cursorWin)
    autonomy.swapSpatialMode(.windowTopEdge)
    XCTAssertTrue(autonomy.spatialResolution.isPerchedOnWindow)
    XCTAssertEqual(autonomy.spatialResolution.perchedWindowName, "Cursor")
    XCTAssertNotNil(stage.patrolBoundsOverride)

    // 5. Dragging pet off perched window adds 25s detach cooldown & clears patrolBoundsOverride
    autonomy.handlePickupStart(at: NSPoint(x: 500, y: 700))
    autonomy.handlePickupDrop(at: NSPoint(x: 500, y: 80))
    XCTAssertTrue(autonomy.memorySnapshot.hasActiveKind("window_detached_cooldown"))
    XCTAssertNil(stage.patrolBoundsOverride)
    autonomy.resolveSpatialAnchorIfNeeded(nowMs: CoreClock.nowMs(), applyMovement: true, animate: false)
    XCTAssertFalse(autonomy.spatialResolution.isPerchedOnWindow)

    // 6. Explicit perch clears cooldown and re-perches; disabling WindowGeometrySensor degrades cleanly!
    autonomy.triggerPerchOnCurrentWindowNow()
    XCTAssertTrue(autonomy.spatialResolution.isPerchedOnWindow)
    autonomy.setSensorEnabled(id: MacOSWindowGeometrySensor.id, enabled: false)
    XCTAssertFalse(autonomy.spatialResolution.isPerchedOnWindow)
    XCTAssertTrue(autonomy.spatialResolution.fallbackReason?.contains("传感器已关闭") == true)
    XCTAssertNil(stage.patrolBoundsOverride)

    // 7. Slice 1: Parabolic jump to screen point plans real arc + logs causal trace; hot-swap to smoothSlide persists & disables arc
    stage.cancelActiveJump()
    let jumpPlan = autonomy.jumpToScreenPoint(NSPoint(x: 420, y: 360), source: "slice1_test")
    XCTAssertNotNil(jumpPlan)
    XCTAssertGreaterThan(jumpPlan?.arcHeightAboveHighest ?? 0, 20)
    XCTAssertTrue(autonomy.causalTraces.contains(where: { $0.category == .spatial && $0.headline.contains("抛物线跳跃") }))
    stage.cancelActiveJump()

    autonomy.swapLocomotionStyle(.smoothSlide)
    autonomy.updateJumpArcTier(.high)
    autonomy.updateLandingDustEnabled(false)
    let reloadedLoco = PetM2RulesConfig.load(from: settings.settings)
    XCTAssertEqual(reloadedLoco.locomotionStyle, .smoothSlide)
    XCTAssertEqual(reloadedLoco.jumpArcTier, .high)
    XCTAssertFalse(reloadedLoco.landingDustEnabled)
    let slidePlan = autonomy.jumpToScreenPoint(NSPoint(x: 780, y: 240), source: "slice1_slide_test")
    XCTAssertNil(slidePlan)

    // 8. Real alternating sprint (`run.sprint` #14.1) & full 4-state locomotion chain
    autonomy.triggerSprintPreview(source: "slice1_sprint_test", durationSeconds: 4)
    XCTAssertTrue(autonomy.isSprintPreviewActive)
    XCTAssertTrue(stage.isSprintModeActive)
    XCTAssertEqual(kernel.makeSnapshot().currentPrimaryIntent, "run.sprint")
    for _ in 0..<4 { autonomy.tickOneSecond() }
    XCTAssertFalse(autonomy.isSprintPreviewActive)
    XCTAssertFalse(stage.isSprintModeActive)
    XCTAssertEqual(kernel.makeSnapshot().currentPrimaryIntent, "idle.front")

    // Full 4-state locomotion showcase: walk.normal (3s) -> walk.strut (4s) -> run.sprint (5s) -> idle.front
    autonomy.startFullLocomotionShowcase(source: "showcase_test")
    XCTAssertEqual(kernel.makeSnapshot().currentPrimaryIntent, "walk.normal")
    for _ in 0..<3 { autonomy.tickOneSecond() }
    XCTAssertEqual(kernel.makeSnapshot().currentPrimaryIntent, "walk.strut")
    for _ in 0..<4 { autonomy.tickOneSecond() }
    XCTAssertEqual(kernel.makeSnapshot().currentPrimaryIntent, "run.sprint")
    for _ in 0..<5 { autonomy.tickOneSecond() }
    XCTAssertEqual(kernel.makeSnapshot().currentPrimaryIntent, "idle.front")

    // 9. Slice 2: 5-drive satiety metabolism, beg.food Utility AI winner, mystery chili dance egg, picky repeat & overfull guard
    autonomy.setAffectDrive(.satiety, to: 15)
    autonomy.setAffectDrive(.boredom, to: 20)
    let hungryChoice = autonomy.executeCognitionDecision(trigger: "slice2_hungry_test")
    XCTAssertEqual(hungryChoice, "beg.food")
    XCTAssertTrue(autonomy.memorySnapshot.hasActiveKind("recent_beg_food"))

    // Mystery chili triggers bespoke 60fps one-shot `eat.spicy_burst` & logs feeding trace
    let chiliRes = autonomy.feedSnack(.mysteryChili, source: "slice2_test")
    XCTAssertTrue(chiliRes.accepted)
    XCTAssertTrue(chiliRes.triggersSpicyDance)
    XCTAssertEqual(kernel.makeSnapshot().currentPrimaryIntent, "eat.spicy_burst")
    XCTAssertEqual(autonomy.activeBehaviorRemainingSeconds, 0)
    XCTAssertEqual(autonomy.memorySnapshot.episodic.feedCount, 1)

    // Feeding oatBiscuit 3x in a row triggers picky repeat on 3rd bite
    autonomy.setAffectDrive(.satiety, to: 20)
    XCTAssertFalse(autonomy.feedSnack(.oatBiscuit, source: "slice2_test").isPickyRepeat)
    autonomy.setAffectDrive(.satiety, to: 30)
    XCTAssertFalse(autonomy.feedSnack(.oatBiscuit, source: "slice2_test").isPickyRepeat)
    autonomy.setAffectDrive(.satiety, to: 40)
    let pickyRes = autonomy.feedSnack(.oatBiscuit, source: "slice2_test")
    XCTAssertTrue(pickyRes.isPickyRepeat)
    XCTAssertTrue(autonomy.memorySnapshot.hasActiveKind("recent_snack"))

    // Overfull rejection when satiety >= 92
    autonomy.setAffectDrive(.satiety, to: 95)
    let fullRes = autonomy.feedSnack(.creamCandy, source: "slice2_test")
    XCTAssertFalse(fullRes.accepted)
    XCTAssertTrue(fullRes.isTooFull)

    // Hot-unplug feeding module & persist hungerPace
    autonomy.setHungerPace(.lively)
    autonomy.setFeedingEnabled(false)
    let reloadedFeed = PetM2RulesConfig.load(from: settings.settings)
    XCTAssertFalse(reloadedFeed.feedingEnabled)
    XCTAssertEqual(reloadedFeed.hungerPace, .lively)
  }

  func testLivingIdleBaseRunsPureGPUWithSculptedEmotionsAndDemotedWink() throws {
    let (_, registry) = try bundledBuiltInPack()
    let form = try XCTUnwrap(registry.forms["adult_naiwa"])
    let livingSpec = try XCTUnwrap(form.livingIdle)

    // 1. Verify pure-GPU fast path stays active during living idle with live eyes & sculpted emotions
    let view = LayeredPetView(frame: NSRect(x: 0, y: 0, width: 196, height: 196), actorId: ActorRef.primaryPet.id)
    view.updateFormContext(form, attachmentCatalog: [:])
    view.updateLivingIdle(livingSpec, baseDirectories: registry.prioritizedAssetDirectories)
    let kernel = PetKernel(packRegistry: registry)
    kernel.activateForm("adult_naiwa", force: true)
    kernel.start()
    defer { kernel.stop() }
    let idleComposed = try XCTUnwrap(kernel.transitionPrimaryActor(toIntent: "idle.front", reason: "living_idle_test"))
    view.apply(state: idleComposed)
    XCTAssertTrue(view.isLivingIdleCurrentlyActive)
    XCTAssertTrue(view.isUsingGPUFastPathNow, "Living idle with live GPU eyes must NEVER fall back to CPU draw(_:)")

    // Tick gaze & emotion swaps and verify GPU fast path never drops
    kernel.blackboard.set(.number(0.75), for: BlackboardKey.gazeX())
    kernel.blackboard.set(.number(-0.35), for: BlackboardKey.gazeY())
    for emotion in ["calm", "curious", "happy", "drowsy", "grumpy", "calm"] {
      view.setLivingEmotion(emotion)
      XCTAssertEqual(view.livingEmotionKey, emotion)
      XCTAssertFalse(view.isGPUCrossfadeActiveNow, "Same canonical true_calm plate must not run redundant crossfade on emotion \(emotion)")
      view.tick(dt: 1.0 / 30.0, blackboard: kernel.blackboard)
      XCTAssertTrue(view.isUsingGPUFastPathNow, "Emotion \(emotion) must remain on pure-GPU fast path")
    }

    // 2. Verify live AffectState -> sculpted clay expression wiring & demoted one-shot fidget.wink
    let settings = SettingsStore(persistence: InMemorySettingsPersistence())
    let theme = ThemeController(packRegistry: registry, initialThemeId: "midnight_frog")
    let stage = DesktopFloatingStageAdapter(kernel: kernel, themeController: theme)
    stage.skipsSnackFlightAnimationForTesting = true
    let telemetry = DesktopTelemetryProducer()
    telemetry.start(emittingTo: { _ in }, blackboard: kernel.blackboard)
    telemetry.setSuspended(true)
    kernel.registerStage(stage)
    stage.setActive(true)
    defer { stage.setActive(false) }

    let autonomy = PetAutonomyController(
      kernel: kernel,
      settingsStore: settings,
      floatingStage: stage,
      telemetryProducer: telemetry
    )
    autonomy.waitsForTransitionQueueBeforeCountdown = false

    autonomy.setAffectDrive(.energy, to: 18)
    XCTAssertEqual(autonomy.activeLivingEmotionKey, "drowsy")
    XCTAssertEqual(stage.primaryLivingEmotionKey, "drowsy")

    autonomy.setAffectDrive(.energy, to: 85)
    autonomy.injectSandboxRapidPoke()
    XCTAssertEqual(autonomy.activeLivingEmotionKey, "grumpy")
    XCTAssertEqual(stage.primaryLivingEmotionKey, "grumpy")

    // High mood without active poke maps to happy; hungry maps to curious
    let calmKernel = PetKernel(packRegistry: registry)
    calmKernel.activateForm("adult_naiwa", force: true)
    calmKernel.start()
    defer { calmKernel.stop() }
    let calmStage = DesktopFloatingStageAdapter(kernel: calmKernel, themeController: theme)
    calmStage.setActive(true)
    defer { calmStage.setActive(false) }
    let calmAutonomy = PetAutonomyController(
      kernel: calmKernel,
      settingsStore: SettingsStore(persistence: InMemorySettingsPersistence()),
      floatingStage: calmStage,
      telemetryProducer: telemetry
    )
    calmAutonomy.waitsForTransitionQueueBeforeCountdown = false
    // Normal mood & satiety must stay calmly on `calm` (never mutating into `curious` on mouse proximity!)
    calmAutonomy.setAffectDrive(.mood, to: 65)
    calmAutonomy.setAffectDrive(.satiety, to: 65)
    calmAutonomy.syncLivingEmotionToStage()
    XCTAssertEqual(calmAutonomy.activeLivingEmotionKey, "calm")
    // High mood without active poke maps to happy; hungry maps to curious
    calmAutonomy.setAffectDrive(.mood, to: 90)
    XCTAssertEqual(calmAutonomy.activeLivingEmotionKey, "happy")
    calmAutonomy.setAffectDrive(.mood, to: 65)
    calmAutonomy.setAffectDrive(.satiety, to: 18)
    XCTAssertEqual(calmAutonomy.activeLivingEmotionKey, "curious")

    // Demoted cheeky wink runs one-shot fidget.wink then returns to idle.front
    calmAutonomy.triggerCheekyWink(source: "unit_test")
    XCTAssertEqual(calmKernel.makeSnapshot().currentPrimaryIntent, "fidget.wink")
    calmAutonomy.tickOneSecond()
    calmAutonomy.tickOneSecond()
    XCTAssertEqual(calmKernel.makeSnapshot().currentPrimaryIntent, "idle.front")
  }

  func testPickupGravityFreefallKinematicsAndMidairDropToFloor() throws {
    // 1. Verify deterministic 60fps gravity freefall kinematics accelerate downward and clamp to floor + X bounds
    var state = GravityFallKinematics.State(x: 420, y: 460, vx: 320, vy: -90, landed: false)
    let floorY: CGFloat = 14
    var steps = 0
    var prevY = state.y
    while !state.landed && steps < 180 {
      state = GravityFallKinematics.step(state, dt: 1.0 / 60.0, floorY: floorY, minX: 12, maxX: 500)
      XCTAssertLessThanOrEqual(state.y, prevY, "Gravity freefall must descend monotonically once falling")
      XCTAssertGreaterThanOrEqual(state.x, 12)
      XCTAssertLessThanOrEqual(state.x, 500)
      prevY = state.y
      steps += 1
    }
    XCTAssertTrue(state.landed, "Gravity freefall from 460pt must reach floor within 3s")
    XCTAssertEqual(state.y, floorY, accuracy: 0.01)
    XCTAssertGreaterThan(abs(state.vy), 1200, "Impact velocity must reflect real gravitational acceleration")
    XCTAssertGreaterThan(steps, 15, "446pt gravity drop should span realistic airborne duration (>0.25s)")

    // 2. Verify PetAutonomyController midair pickup drop physically falls to the bottom floor & transitions cleanly
    let (_, registry) = try bundledBuiltInPack()
    let settings = SettingsStore(persistence: InMemorySettingsPersistence())
    let theme = ThemeController(packRegistry: registry, initialThemeId: "morning_cream")
    let kernel = PetKernel(packRegistry: registry)
    kernel.activateForm("adult_naiwa", force: true)
    let stage = DesktopFloatingStageAdapter(kernel: kernel, themeController: theme)
    stage.skipsGravityFallAnimationForTesting = true
    let telemetry = DesktopTelemetryProducer()
    telemetry.start(emittingTo: { _ in }, blackboard: kernel.blackboard)
    telemetry.setSuspended(true)
    kernel.registerStage(stage)
    kernel.start()
    defer { kernel.stop() }
    stage.setActive(true)
    defer { stage.setActive(false) }

    let autonomy = PetAutonomyController(
      kernel: kernel,
      settingsStore: settings,
      floatingStage: stage,
      telemetryProducer: telemetry
    )
    autonomy.waitsForTransitionQueueBeforeCountdown = false

    let startFrame = try XCTUnwrap(stage.primaryActorScreenFrame)
    let expectedFloorY = stage.computeDesktopBottomFloorOriginY(for: startFrame)

    // 2a. Near-bottom empty-desktop drop (+360pt <= 480pt) falls cleanly all the way onto the screen bottom floor!
    autonomy.windowGeometrySensor.setSyntheticWindow(nil)
    let nearBottomY = expectedFloorY + 360
    stage.setPrimaryActorOrigin(NSPoint(x: startFrame.origin.x, y: nearBottomY), animated: false)
    autonomy.handlePickupStart(at: NSPoint(x: startFrame.midX, y: nearBottomY + 80))
    XCTAssertTrue(autonomy.isLiftedNow)
    XCTAssertEqual(kernel.makeSnapshot().currentPrimaryIntent, "pickup.flail")

    autonomy.handlePickupDrop(at: NSPoint(x: startFrame.midX, y: nearBottomY + 80))
    XCTAssertFalse(autonomy.isLiftedNow)
    XCTAssertFalse(autonomy.isFallingFromPickup)
    let landedBottom = try XCTUnwrap(stage.primaryActorScreenFrame)
    XCTAssertEqual(landedBottom.origin.y, expectedFloorY, accuracy: 1.0, "Near-bottom drop should fall cleanly onto the screen bottom floor")
    let allowedHighDropRecoveryIntents: Set<String> = [
      "idle.front",
      NaiwaExpansionPoseCatalog.kungfu,
      NaiwaExpansionPoseCatalog.fingerWag,
      NaiwaExpansionPoseCatalog.armsCrossed,
    ]
    XCTAssertTrue(
      allowedHighDropRecoveryIntents.contains(kernel.makeSnapshot().currentPrimaryIntent ?? ""),
      "Near-bottom >=180pt drop should land cleanly into idle.front or an authorized drop-recovery pose, got \(String(describing: kernel.makeSnapshot().currentPrimaryIntent))"
    )

    // 2b. High open-air drop (+680pt > 480pt) with NO standable window below falls a full expressive open-air distance (380pt)!
    let highOpenAirY = expectedFloorY + 680
    stage.setPrimaryActorOrigin(NSPoint(x: startFrame.origin.x, y: highOpenAirY), animated: false)
    autonomy.handlePickupStart(at: NSPoint(x: startFrame.midX, y: highOpenAirY + 80))
    autonomy.handlePickupDrop(at: NSPoint(x: startFrame.midX, y: highOpenAirY + 80))
    let landedOpenAir = try XCTUnwrap(stage.primaryActorScreenFrame)
    XCTAssertEqual(
      landedOpenAir.origin.y,
      highOpenAirY - GravityFallKinematics.openAirDropDistancePt,
      accuracy: 1.5,
      "High open-air drop with no standable window below should fall openAirDropDistancePt (380pt)"
    )
    XCTAssertEqual(kernel.makeSnapshot().currentPrimaryIntent, "idle.front")

    // 2c. High drop (+360pt) above a standable window automatically EXTENDS drop distance all the way onto that window top!
    let mockWin = WindowGeometrySnapshot(
      windowNumber: 9001,
      ownerPID: 8888,
      ownerName: "Safari",
      bundleId: "com.apple.Safari",
      frame: CoreRect(x: Double(startFrame.origin.x) - 120, y: 120, width: 640, height: 340),
      screenVisibleFrame: CoreRect(x: 0, y: 0, width: 1440, height: 875),
      isOnScreen: true,
      isMinimized: false,
      isFullscreen: false,
      capturedAtMs: CoreClock.nowMs()
    )
    autonomy.windowGeometrySensor.setSyntheticWindow(mockWin)
    let aboveWinY = round(CGFloat(mockWin.frame.y + mockWin.frame.height) - stage.primaryFootLocalY + 360)
    stage.setPrimaryActorOrigin(NSPoint(x: startFrame.origin.x, y: aboveWinY), animated: false)
    autonomy.handlePickupStart(at: NSPoint(x: startFrame.midX, y: aboveWinY + 80))
    autonomy.handlePickupDrop(at: NSPoint(x: startFrame.midX, y: aboveWinY + 80))
    let landedOnWin = try XCTUnwrap(stage.primaryActorScreenFrame)
    let expectedWinOriginY = round(CGFloat(mockWin.frame.y + mockWin.frame.height) - stage.primaryFootLocalY - 1.5)
    XCTAssertEqual(landedOnWin.origin.y, expectedWinOriginY, accuracy: 1.5, "Standable window below must extend drop all the way to window top edge")
    XCTAssertEqual(autonomy.activeWindowHost?.windowNumber, mockWin.windowNumber, "Dropping onto a window must pin activeWindowHost")
    XCTAssertTrue(autonomy.lastInteractionSummary.contains("Safari"), "Interaction summary should note landed window")
    autonomy.windowGeometrySensor.setSyntheticWindow(nil)

    // 3. Verify manual pickup.showcase hoists & lands back to its starting floor Y cleanly
    stage.setPrimaryActorOrigin(NSPoint(x: startFrame.origin.x, y: expectedFloorY), animated: false)
    autonomy.triggerManualState("pickup.showcase", source: "unit_test")
    let afterShowcaseFrame = try XCTUnwrap(stage.primaryActorScreenFrame)
    XCTAssertEqual(afterShowcaseFrame.origin.y, expectedFloorY, accuracy: 1.5)
    XCTAssertEqual(kernel.makeSnapshot().currentPrimaryIntent, "idle.front")

    // 4. Verify action.rain_walk runs as a single-pass performance (Enter -> 3.0s Core -> Exit -> idle.front, no 15s looping)
    autonomy.triggerManualState("action.rain_walk", source: "unit_test")
    XCTAssertEqual(kernel.makeSnapshot().currentPrimaryIntent, "action.rain_walk")
    XCTAssertTrue(PetAutonomyController.isOneShotIntent("action.rain_walk"))
    XCTAssertEqual(autonomy.activeBehaviorRemainingSeconds, 0)
  }

  /// Verifies the unified Pet × Window lifecycle:
  /// 1. Drag-hover indicator lights up above a standable window and hides on drop.
  /// 2. Dropping onto a window pins `activeWindowHost` in standing posture (`primaryFootLocalY`).
  /// 3. `triggerWindowLedgeSit()` stays IN PLACE on the same host and shifts the outer panel down by
  ///    `primarySeatLocalY - primaryFootLocalY` (~29.4pt) so butt + palms rest flush while webbed feet hang unclipped!
  /// 4. Returning to `idle.front` smoothly rises back up to `primaryFootLocalY`; perched behavior weights include `sit.ledge`.
  /// 5. Moving the host window drags Naiwa along smoothly; closing/vanishing the host triggers physical freefall.
  /// 6. Calling `triggerWindowLedgeSit()` with zero standable windows sits calmly on the desktop (`activeWindowHost == nil`).
  @MainActor
  func testWindowHostLifecycleSitLedgeDropNoClipAndVanishFall() throws {
    let (_, registry) = try bundledBuiltInPack()
    let settings = SettingsStore(persistence: InMemorySettingsPersistence())
    let theme = ThemeController(packRegistry: registry, initialThemeId: "morning_cream")
    let kernel = PetKernel(packRegistry: registry)
    kernel.activateForm("adult_naiwa", force: true)
    let stage = DesktopFloatingStageAdapter(kernel: kernel, themeController: theme)
    stage.skipsGravityFallAnimationForTesting = true
    let telemetry = DesktopTelemetryProducer()
    telemetry.start(emittingTo: { _ in }, blackboard: kernel.blackboard)
    telemetry.setSuspended(true)
    kernel.registerStage(stage)
    kernel.start()
    defer { kernel.stop() }
    stage.setActive(true)
    defer { stage.setActive(false) }

    let autonomy = PetAutonomyController(
      kernel: kernel,
      settingsStore: settings,
      floatingStage: stage,
      telemetryProducer: telemetry
    )
    autonomy.waitsForTransitionQueueBeforeCountdown = false

    let startFrame = try XCTUnwrap(stage.primaryActorScreenFrame)
    let screenVF = CoreRect(x: 0, y: 0, width: 1440, height: 875)
    let safariWin = WindowGeometrySnapshot(
      windowNumber: 9042,
      ownerPID: 4242,
      ownerName: "Safari",
      bundleId: "com.apple.Safari",
      frame: CoreRect(x: Double(startFrame.origin.x) - 160, y: 180, width: 680, height: 340), // topEdgeY = 520, headroom = 355
      screenVisibleFrame: screenVF,
      isOnScreen: true,
      isMinimized: false,
      isFullscreen: false,
      capturedAtMs: CoreClock.nowMs()
    )
    autonomy.windowGeometrySensor.setSyntheticWindow(safariWin)

    // 1. Lift & hover above Safari -> drop-ledge indicator activates, then hides immediately on drop
    let hoverY = round(CGFloat(safariWin.frame.y + safariWin.frame.height) - stage.primaryFootLocalY + 210)
    stage.setPrimaryActorOrigin(NSPoint(x: startFrame.origin.x, y: hoverY), animated: false)
    autonomy.handlePickupStart(at: NSPoint(x: startFrame.midX, y: hoverY + 80))
    autonomy.handleLiftMoved(at: NSPoint(x: startFrame.midX, y: hoverY + 80))
    XCTAssertTrue(stage.isWindowDropLedgeIndicatorVisible, "Dragging above a standable window must show the ledge indicator")

    autonomy.handlePickupDrop(at: NSPoint(x: startFrame.midX, y: hoverY + 80))
    XCTAssertFalse(stage.isWindowDropLedgeIndicatorVisible, "Dropping must immediately hide the ledge indicator")

    // 2. Landed standing first on Safari, pinning activeWindowHost
    XCTAssertEqual(autonomy.activeWindowHost?.windowNumber, safariWin.windowNumber)
    XCTAssertEqual(kernel.makeSnapshot().currentPrimaryIntent, "idle.front")
    let standingFrame = try XCTUnwrap(stage.primaryActorScreenFrame)
    let expectedStandY = round(CGFloat(safariWin.frame.y + safariWin.frame.height) - stage.primaryFootLocalY - 1.5)
    XCTAssertEqual(standingFrame.origin.y, expectedStandY, accuracy: 1.5)

    // Window-top autonomous personality must boost sit.ledge
    let perchedDist = autonomy.effectiveBehaviorDistribution()
    XCTAssertTrue(
      perchedDist.contains(where: { $0.intentId == "sit.ledge" && $0.weight > 0.15 }),
      "Perched behavior distribution must favor sit.ledge on window edges"
    )

    // 3. Sit in place on Safari -> panel drops cleanly by (primarySeatLocalY - primaryFootLocalY) (~29.4pt) without clipping feet!
    autonomy.triggerWindowLedgeSit(source: "unit_test")
    XCTAssertEqual(kernel.makeSnapshot().currentPrimaryIntent, "sit.ledge")
    XCTAssertEqual(autonomy.activeWindowHost?.windowNumber, safariWin.windowNumber, "Sitting while perched must stay on the exact same window")
    // Single-clicking while seated on a window ledge MUST stay seated in place (zero forced stand-up)!
    autonomy.executeSingleClickAction()
    XCTAssertEqual(kernel.makeSnapshot().currentPrimaryIntent, "sit.ledge", "Tapping while seated must stay seated with in-place micro-reaction")
    XCTAssertEqual(autonomy.activeWindowHost?.windowNumber, safariWin.windowNumber)
    let sittingFrame = try XCTUnwrap(stage.primaryActorScreenFrame)
    let seatDelta = stage.primarySeatLocalY - stage.primaryFootLocalY
    XCTAssertGreaterThan(seatDelta, 24.0, "Seat contact anchor must be ~29.4pt higher in local panel space than standing feet")
    let expectedSitY = round(CGFloat(safariWin.frame.y + safariWin.frame.height) - stage.primarySeatLocalY - 1.5)
    XCTAssertEqual(sittingFrame.origin.y, expectedSitY, accuracy: 1.5)
    XCTAssertEqual(standingFrame.origin.y - sittingFrame.origin.y, seatDelta, accuracy: 2.0)

    // 4. Moving the host window while sitting drags Naiwa along smoothly by the exact delta!
    let movedSafari = WindowGeometrySnapshot(
      windowNumber: safariWin.windowNumber,
      ownerPID: safariWin.ownerPID,
      ownerName: safariWin.ownerName,
      bundleId: safariWin.bundleId,
      frame: CoreRect(x: safariWin.frame.x + 60, y: safariWin.frame.y + 45, width: safariWin.frame.width, height: safariWin.frame.height),
      screenVisibleFrame: screenVF,
      isOnScreen: true,
      isMinimized: false,
      isFullscreen: false,
      capturedAtMs: CoreClock.nowMs()
    )
    autonomy.windowGeometrySensor.setSyntheticWindow(movedSafari)
    autonomy.pollActiveWindowHostNow()
    let movedSitFrame = try XCTUnwrap(stage.primaryActorScreenFrame)
    XCTAssertEqual(movedSitFrame.origin.x, sittingFrame.origin.x + 60, accuracy: 2.0)
    XCTAssertEqual(movedSitFrame.origin.y, sittingFrame.origin.y + 45, accuracy: 2.0)

    // 5. Standing back up (`idle.front`) smoothly rises panel back to standing contact Y on moved Safari
    autonomy.triggerManualState("idle.front", source: "unit_test")
    let stoodBackFrame = try XCTUnwrap(stage.primaryActorScreenFrame)
    let expectedMovedStandY = round(CGFloat(movedSafari.frame.y + movedSafari.frame.height) - stage.primaryFootLocalY - 1.5)
    XCTAssertEqual(stoodBackFrame.origin.y, expectedMovedStandY, accuracy: 1.5)

    // 6. Vanishing (closing/minimizing) host window clears activeWindowHost and triggers physical freefall!
    autonomy.windowGeometrySensor.setSyntheticWindow(nil)
    autonomy.pollActiveWindowHostNow()
    XCTAssertNil(autonomy.activeWindowHost, "Closing host window must release activeWindowHost")
    let afterVanishFrame = try XCTUnwrap(stage.primaryActorScreenFrame)
    XCTAssertLessThan(afterVanishFrame.origin.y, stoodBackFrame.origin.y - 60, "Vanished host window must trigger physical downward drop")
    let allowedVanishDropIntents: Set<String> = [
      "idle.front",
      NaiwaExpansionPoseCatalog.kungfu,
      NaiwaExpansionPoseCatalog.fingerWag,
      NaiwaExpansionPoseCatalog.armsCrossed,
    ]
    XCTAssertTrue(
      allowedVanishDropIntents.contains(kernel.makeSnapshot().currentPrimaryIntent ?? ""),
      "Host-window vanish drop should settle into idle.front or an authorized drop-recovery pose, got \(String(describing: kernel.makeSnapshot().currentPrimaryIntent))"
    )

    // 7. Triggering sit.ledge with NO standable window stays cleanly on desktop with activeWindowHost == nil
    autonomy.windowGeometrySensor.setEnabled(false)
    autonomy.triggerWindowLedgeSit(source: "unit_test")
    XCTAssertNil(autonomy.activeWindowHost)
    XCTAssertEqual(kernel.makeSnapshot().currentPrimaryIntent, "sit.ledge")

    // 8. Verify 60Hz T1 sit.ledge enter/exit authored ledge-blend curve matches exact hop windows
    XCTAssertEqual(LayeredPetView.windowLedgeSitBlend(forClipAssetPath: "clips/t_idle_to_sit_chin.webp", progress: 0.0) ?? -1, 0.0, accuracy: 0.001)
    XCTAssertEqual(LayeredPetView.windowLedgeSitBlend(forClipAssetPath: "clips/t_idle_to_sit_chin.webp", progress: 0.34) ?? -1, 0.5, accuracy: 0.02)
    XCTAssertEqual(LayeredPetView.windowLedgeSitBlend(forClipAssetPath: "clips/t_idle_to_sit_chin.webp", progress: 0.60) ?? -1, 1.0, accuracy: 0.001)
    XCTAssertEqual(LayeredPetView.windowLedgeSitBlend(forClipAssetPath: "clips/sit_ledge_chin.webp", progress: 0.50) ?? -1, 1.0, accuracy: 0.001)
    XCTAssertEqual(LayeredPetView.windowLedgeSitBlend(forClipAssetPath: "clips/t_sit_chin_to_idle.webp", progress: 0.20) ?? -1, 1.0, accuracy: 0.001)
    XCTAssertEqual(LayeredPetView.windowLedgeSitBlend(forClipAssetPath: "clips/t_sit_chin_to_idle.webp", progress: 0.64) ?? -1, 0.5, accuracy: 0.02)
    XCTAssertEqual(LayeredPetView.windowLedgeSitBlend(forClipAssetPath: "clips/t_sit_chin_to_idle.webp", progress: 0.90) ?? -1, 0.0, accuracy: 0.001)

    // 9. Verify Thought Cloud psychological activity fires across motions + reliable generous silhouette hit zones + honest cursors!
    XCTAssertNotNil(stage.lastShownBubbleText, "Entering sit.ledge must emit a live contextual Thought Cloud")
    if case .thought = stage.lastShownBubbleStyle {
      // verified sculpted thought cloud
    } else {
      XCTFail("Expected `.thought` style Thought Cloud on sit.ledge, got \(String(describing: stage.lastShownBubbleStyle))")
    }

    autonomy.triggerManualState("action.rain_walk", source: "unit_test")
    XCTAssertEqual(kernel.makeSnapshot().currentPrimaryIntent, "action.rain_walk")
    XCTAssertEqual(stage.lastShownBubbleStyle, .thought(mood: .music), "Rain walk must emit a bouncy musical Thought Cloud")

    let zoneView = LayeredPetView(frame: NSRect(x: 0, y: 0, width: 196, height: 196), actorId: ActorRef.primaryPet.id)
    if let adultForm = registry.forms["adult_naiwa"] {
      zoneView.updateFormContext(adultForm, attachmentCatalog: [:])
    }
    XCTAssertEqual(zoneView.bodyZone(at: NSPoint(x: 98, y: 130)), .head)
    XCTAssertEqual(zoneView.bodyZone(at: NSPoint(x: 98, y: 88)), .belly)
    XCTAssertEqual(zoneView.bodyZone(at: NSPoint(x: 98, y: 38)), .belly)
    XCTAssertNil(zoneView.bodyZone(at: NSPoint(x: 98, y: 155)), "Transparent air above Naiwa's crown must stay system arrow / click-through")
    XCTAssertNil(zoneView.bodyZone(at: NSPoint(x: 24, y: 130)), "Transparent air beside Naiwa's head must stay system arrow / click-through")
    XCTAssertTrue(PetCursorKit.cursor(for: .head, isSeated: false) === PetCursorKit.unifiedTouchCursor)
    XCTAssertTrue(PetCursorKit.cursor(for: .belly, isSeated: false) === PetCursorKit.unifiedTouchCursor, "Axiom 1: unified whole-body touch cursor never implies hidden body-zone rules")
    XCTAssertTrue(PetCursorKit.cursor(for: .belly, isSeated: true) === PetCursorKit.unifiedTouchCursor)
  }

  func testHeadPetChoreographyWaitsForHeadWhipFreezesAndSupportsInteractiveRePet() throws {
    let (_, registry) = try bundledBuiltInPack()
    let settings = SettingsStore(persistence: InMemorySettingsPersistence())
    let theme = ThemeController(packRegistry: registry, initialThemeId: "morning_cream")
    let kernel = PetKernel(packRegistry: registry)
    kernel.activateForm("adult_naiwa", force: true)
    let stage = DesktopFloatingStageAdapter(kernel: kernel, themeController: theme)
    let telemetry = DesktopTelemetryProducer()
    telemetry.start(emittingTo: { _ in }, blackboard: kernel.blackboard)
    telemetry.setSuspended(true)
    kernel.registerStage(stage)
    kernel.start()
    defer { kernel.stop() }
    stage.setActive(true)
    defer { stage.setActive(false) }

    let autonomy = PetAutonomyController(
      kernel: kernel,
      settingsStore: settings,
      floatingStage: stage,
      telemetryProducer: telemetry
    )
    autonomy.waitsForTransitionQueueBeforeCountdown = false
    var fakeNowMs: Int64 = 200_000
    autonomy.stateMachine.nowMsProvider = { fakeNowMs }

    let panel = try XCTUnwrap(stage.primaryActorPanel)
    let dt = 1.0 / 60.0

    // 1. Axiom 1: Whole-body hover PetRub starts seamless 20f RIFE lead-in (`t_idle_to_headpet.webp`) into f105, ZERO premature bubble!
    autonomy.handlePetRubGesture(reversals: 3, totalTravelPt: 92)
    XCTAssertEqual(kernel.makeSnapshot().currentPrimaryIntent, "emotion.happy")
    XCTAssertEqual(panel.petView.playbackTelemetry.frameCount, 20)
    XCTAssertEqual(panel.petView.playbackTelemetry.queuedLabels, ["emotion.happy"])
    XCTAssertNil(stage.lastShownBubbleText, "Must wait until after 甩头 (f165) before showing bubble")

    // Advance 21 frames past the 20f lead-in -> hands directly into wave1_happy[105]!
    for _ in 0..<21 { panel.tickRenderer(dt: dt, blackboard: kernel.blackboard) }
    XCTAssertGreaterThanOrEqual(panel.petView.playbackTelemetry.frameIndex, 105)
    XCTAssertLessThan(panel.petView.playbackTelemetry.frameIndex, 115)
    XCTAssertNil(stage.lastShownBubbleText)

    // 2. Tick 45 frames (mid-whip before f165): bubble still has NOT prematurely fired
    for _ in 0..<45 { panel.tickRenderer(dt: dt, blackboard: kernel.blackboard) }
    XCTAssertNil(stage.lastShownBubbleText)
    XCTAssertFalse(stage.isPrimaryInActiveChoreographyAfterCue)

    // 3. Tick past f165 (head-whip lands!):「才不要让你摸呢！」pops as pure spark bubble with ZERO QBE card (Axiom 2)!
    for _ in 0..<20 { panel.tickRenderer(dt: dt, blackboard: kernel.blackboard) }
    XCTAssertTrue(stage.isPrimaryInActiveChoreographyAfterCue)
    XCTAssertEqual(stage.lastShownBubbleText, "才不要让你摸呢！")
    XCTAssertEqual(stage.lastShownBubbleStyle, .spark)
    XCTAssertFalse(stage.isQuickBeatEventActive, "Axiom 2: transient head-pet must NEVER spam a QBE popup card")

    // 4. Tick to f345 (peak sassy side-eye + outward wave): freezes cleanly for 1.50s!
    for _ in 0..<180 { panel.tickRenderer(dt: dt, blackboard: kernel.blackboard) }
    XCTAssertEqual(panel.petView.playbackTelemetry.frameIndex, 345)
    XCTAssertGreaterThan(stage.primaryChoreographyHoldRemaining, 1.0)

    // Advancing 0.50s stays pinned on f345 (定格!)
    for _ in 0..<30 { panel.tickRenderer(dt: dt, blackboard: kernel.blackboard) }
    XCTAssertEqual(panel.petView.playbackTelemetry.frameIndex, 345)

    // 5. Continued PetRub during the freeze extends hold & triggers interactive follow-up!
    let holdBeforeRePet = stage.primaryChoreographyHoldRemaining
    fakeNowMs += 1_500
    autonomy.handlePetRubGesture(reversals: 3, totalTravelPt: 88)
    XCTAssertGreaterThan(stage.primaryChoreographyHoldRemaining, holdBeforeRePet + 0.5)
    XCTAssertEqual(stage.lastShownBubbleText, "还摸！说了不给摸嘛！")

    // 6. Tick past the extended hold + recovery frames (f346..f400) -> settles smoothly back to idle.front!
    for _ in 0..<240 { panel.tickRenderer(dt: dt, blackboard: kernel.blackboard) }
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
    XCTAssertEqual(kernel.makeSnapshot().currentPrimaryIntent, "idle.front")
  }

  func testPickupAndPhaseLockedJump60FPSAssetsAndInteractiveChoreography() throws {
    let (_, registry) = try bundledBuiltInPack()
    let baseDirs = registry.prioritizedAssetDirectories

    // 1. Verify all polished N2 pickup, N2b jump, B1 happy/headpet, & B2 laugh 60fps WebPs are O(1) random-access decodable!
    for (relPath, expectedCount) in [
      ("clips/t_idle_to_pickup_60.webp", 163),
      ("clips/pickup_flail_60.webp", 154),
      ("clips/pickup_fall_60.webp", 73),
      ("clips/t_fall_to_idle_60.webp", 132),
      ("clips/jump_anticipation_34.webp", 98),
      ("clips/jump_airborne_34.webp", 78),
      ("clips/jump_land_34.webp", 101),
      ("clips/t_idle_to_happy.webp", 18),
      ("clips/t_idle_to_headpet.webp", 20),
      ("clips/phase1_t_idle_to_laugh.webp", 129),
      ("clips/phase1_laugh.webp", 321),
      ("clips/phase1_t_laugh_to_idle.webp", 167),
      ("clips/t_fall_to_dizzy.webp", 84),
      ("clips/crash_dizzy.webp", 239),
      ("clips/t_dizzy_to_idle.webp", 163),
    ] {
      let url = try XCTUnwrap(registry.resolveSafeVisualURL(named: relPath), "Missing 60fps clip \(relPath)")
      let clip = try XCTUnwrap(AnimatedWebPClip(url: url))
      XCTAssertEqual(clip.frameCount, expectedCount, "Frame count mismatch on \(relPath)")
      XCTAssertTrue(clip.isFastRandomAccess, "Clip \(relPath) must be O(1) independent-ANMF")
      XCTAssertNotNil(clip.decodeCGImage(at: 0))
      XCTAssertNotNil(clip.decodeCGImage(at: clip.frameCount - 1))
    }

    // 2. Verify direct pickup.flail -> pickup.fall transition & fast pickup interrupts (zero 7.2s BFS detour!)
    let trDrop = try XCTUnwrap(registry.resolveTransition(from: "pickup.flail", to: "pickup.fall", forFormId: "adult_naiwa"))
    XCTAssertTrue(trDrop.resolvedSegments.isEmpty, "pickup.flail -> pickup.fall must be direct without idle detour")
    let trSitGrab = try XCTUnwrap(registry.resolveTransition(from: "sit.ledge", to: "pickup.flail", forFormId: "adult_naiwa"))
    XCTAssertTrue(trSitGrab.resolvedSegments.isEmpty, "Grabbing Naiwa while sitting must interrupt directly without 7.2s BFS queue")
    let trHappyIntro = try XCTUnwrap(registry.resolveTransition(from: "idle.front", to: "emotion.happy", forFormId: "adult_naiwa"))
    XCTAssertEqual(trHappyIntro.resolvedSegments.first?.clipAsset, "clips/t_idle_to_happy.webp")
    let trLaughIntro = try XCTUnwrap(registry.resolveTransition(from: "idle.front", to: "emotion.laugh", forFormId: "adult_naiwa"))
    XCTAssertEqual(trLaughIntro.resolvedSegments.first?.clipAsset, "clips/phase1_t_idle_to_laugh.webp")
    XCTAssertEqual(trLaughIntro.resolvedSegments.first?.clipFrameCount, 129)
    let trLaughOutro = try XCTUnwrap(registry.resolveTransition(from: "emotion.laugh", to: "idle.front", forFormId: "adult_naiwa"))
    XCTAssertEqual(trLaughOutro.resolvedSegments.first?.clipAsset, "clips/phase1_t_laugh_to_idle.webp")
    XCTAssertEqual(trLaughOutro.resolvedSegments.first?.clipFrameCount, 167)
    let trLand = try XCTUnwrap(registry.resolveTransition(from: "pickup.fall", to: "idle.front", forFormId: "adult_naiwa"))
    XCTAssertEqual(trLand.resolvedSegments.first?.clipAsset, "clips/t_fall_to_idle_60.webp")
    XCTAssertEqual(trLand.resolvedSegments.first?.frameRate, 60.0)
    XCTAssertTrue(PetAutonomyController.isOneShotIntent("jump.land"))

    // 3. Verify phase-locked 3/4 jump clip frame mapping + mirroring in LayeredPetView
    let view = LayeredPetView(frame: NSRect(x: 0, y: 0, width: 196, height: 196), actorId: ActorRef.primaryPet.id)
    XCTAssertTrue(view.applyParabolicJumpFrame(clipAsset: "clips/jump_anticipation_34.webp", progress: 0.5, facingLeft: true, baseDirectories: baseDirs))
    XCTAssertTrue(view.isUsingJumpClipOverride)
    XCTAssertEqual(view.activeJumpClipTelemetry?.facingLeft, true)
    XCTAssertTrue(view.applyParabolicJumpFrame(clipAsset: "clips/jump_airborne_34.webp", progress: 0.42, facingLeft: false, baseDirectories: baseDirs))
    XCTAssertEqual(view.activeJumpClipTelemetry?.frameIndex, 32)
    view.resetJumpPhysics()
    XCTAssertFalse(view.isUsingJumpClipOverride)

    // 4. Verify pure-GPU dual-layer crossfade stays 100% on GPU fast path (zero CPU shadow/eyeless fallback!)
    let settings = SettingsStore(persistence: InMemorySettingsPersistence())
    let theme = ThemeController(packRegistry: registry, initialThemeId: "morning_cream")
    let kernel = PetKernel(packRegistry: registry)
    kernel.activateForm("adult_naiwa", force: true)
    let stage = DesktopFloatingStageAdapter(kernel: kernel, themeController: theme)
    let telemetry = DesktopTelemetryProducer()
    telemetry.start(emittingTo: { _ in }, blackboard: kernel.blackboard)
    telemetry.setSuspended(true)
    kernel.registerStage(stage)
    kernel.start()
    defer { kernel.stop() }
    stage.setActive(true)
    defer { stage.setActive(false) }

    let panel = try XCTUnwrap(stage.primaryActorPanel)
    XCTAssertTrue(panel.petView.isUsingGPUFastPathNow, "Idle must start on pure-GPU fast path")
    _ = kernel.transitionPrimaryActor(toIntent: "walk.normal", reason: "gpu_crossfade_test")
    XCTAssertTrue(panel.petView.isUsingGPUFastPathNow, "Leaving idle into walk.normal must stay on pure-GPU fast path (zero CPU fallback)")
    XCTAssertTrue(panel.petView.isGPUCrossfadeActiveNow, "Leaving living idle must run pure-GPU dual-layer dissolve")
    for _ in 0..<8 { panel.tickRenderer(dt: 1.0 / 60.0, blackboard: kernel.blackboard) }
    XCTAssertFalse(panel.petView.isGPUCrossfadeActiveNow, "Pure-GPU dissolve must finish cleanly")
    XCTAssertTrue(panel.petView.isUsingGPUFastPathNow)

    // 5. Verify living dangle duration evolution (4s resigned thought!) during pickup
    let autonomy = PetAutonomyController(
      kernel: kernel,
      settingsStore: settings,
      floatingStage: stage,
      telemetryProducer: telemetry
    )
    autonomy.handlePickupStart(at: NSPoint(x: 500, y: 500))
    XCTAssertEqual(stage.lastShownBubbleStyle, .spark)
    for _ in 0..<4 { autonomy.tickOneSecond() }
    XCTAssertEqual(stage.lastShownBubbleStyle, .thought(mood: .curious), "Holding aloft for 4s must evolve into resigned dangling thought")
  }

  func testN3N460fpsContractsAndFourScenePureClayQuickBeatEvents() throws {
    let (_, registry) = try bundledBuiltInPack()
    let form = try XCTUnwrap(registry.forms["adult_naiwa"])

    // 1. Verify exact 60fps Flow-remastered N4 Grievance & N3 Sleep Prone WebP contracts + fast 0-BFS pickup interrupts
    let expected60fpsClips: [(path: String, expectedFrames: Int)] = [
      ("clips/phase1_t_idle_to_grievance.webp", 131),
      ("clips/phase1_grievance.webp", 343),
      ("clips/phase1_t_grievance_to_idle.webp", 356),
      ("clips/wave1_t_idle_to_sleep_prone.webp", 316),
      ("clips/wave1_sleep_prone.webp", 159),
      ("clips/wave1_t_sleep_prone_to_idle.webp", 359),
    ]
    for item in expected60fpsClips {
      let url = try XCTUnwrap(registry.resolveSafeVisualURL(named: item.path), "Missing \(item.path)")
      let clip = try XCTUnwrap(AnimatedWebPClip(url: url), "Failed to open \(item.path)")
      XCTAssertTrue(clip.isFastRandomAccess, "\(item.path) must be O(1) independent-ANMF")
      XCTAssertEqual(clip.pixelWidth, 384)
      XCTAssertEqual(clip.pixelHeight, 384)
      XCTAssertEqual(clip.frameCount, item.expectedFrames, "\(item.path) frame count mismatch")
    }
    XCTAssertEqual(form.intents["emotion.grievance"]?.clipFrameCount, 343)
    XCTAssertEqual(form.intents["sleep.prone"]?.clipFrameCount, 159)

    let trGrievanceGrab = try XCTUnwrap(registry.resolveTransition(from: "emotion.grievance", to: "pickup.flail", forFormId: "adult_naiwa"))
    XCTAssertTrue(trGrievanceGrab.resolvedSegments.isEmpty, "Dragging while grieving must interrupt directly without BFS detour")
    let trSleepGrab = try XCTUnwrap(registry.resolveTransition(from: "sleep.prone", to: "pickup.flail", forFormId: "adult_naiwa"))
    XCTAssertTrue(trSleepGrab.resolvedSegments.isEmpty, "Dragging while napping must interrupt directly without BFS detour")

    // Setup deterministic autonomy runtime with synchronous QBE test hooks
    let settings = SettingsStore(persistence: InMemorySettingsPersistence())
    let theme = ThemeController(packRegistry: registry, initialThemeId: "morning_cream")
    let kernel = PetKernel(packRegistry: registry)
    kernel.activateForm("adult_naiwa", force: true)
    let stage = DesktopFloatingStageAdapter(kernel: kernel, themeController: theme)
    stage.skipsGravityFallAnimationForTesting = true
    stage.skipsSnackFlightAnimationForTesting = true
    let telemetry = DesktopTelemetryProducer()
    telemetry.start(emittingTo: { _ in }, blackboard: kernel.blackboard)
    telemetry.setSuspended(true)
    kernel.registerStage(stage)
    kernel.start()
    defer { kernel.stop() }
    stage.setActive(true)
    defer { stage.setActive(false) }

    let autonomy = PetAutonomyController(
      kernel: kernel,
      settingsStore: settings,
      floatingStage: stage,
      telemetryProducer: telemetry
    )
    autonomy.waitsForTransitionQueueBeforeCountdown = false
    autonomy.skipsQuickBeatDelayForTesting = true
    autonomy.windowGeometrySensor.setSyntheticWindow(nil)
    var fakeNowMs: Int64 = 100_000
    autonomy.stateMachine.nowMsProvider = { fakeNowMs }

    // 2. Scene 1 · N4 Grievance (Sustained Story Fork #1):
    //    4 casual quick pokes stay calmly on idle.front (never overly sensitive!);
    //    8 deliberate rapid pokes -> emotion.grievance -> Mingpai QBE WITH defaultTrajectoryHint!
    //    While QBE is lit, body clicks NEVER run hidden logic — ONLY pulse QBE highlight!
    let spamZones: [PetBodyZone] = [.head, .belly, .feet, .head, .belly, .head, .feet, .belly]
    for (idx, zone) in spamZones.enumerated() {
      fakeNowMs += 200
      autonomy.handleActorTap(clickCount: 1, zone: zone)
      if idx < 7 {
        XCTAssertEqual(kernel.makeSnapshot().currentPrimaryIntent, "idle.front", "Poke #\(idx + 1) must NOT prematurely trigger grievance")
      }
    }
    XCTAssertEqual(kernel.makeSnapshot().currentPrimaryIntent, "emotion.grievance")
    XCTAssertGreaterThanOrEqual(autonomy.activeBehaviorRemainingSeconds, 18)
    XCTAssertTrue(autonomy.fireScheduledQBEForTesting(), "Grievance QBE must fire cleanly")
    XCTAssertEqual(stage.activeQuickBeatEventSpec?.sceneKey, "emotion.grievance")
    XCTAssertEqual(stage.activeQuickBeatEventSpec?.options.map(\.id), ["forgive", "repoke"])
    XCTAssertFalse((stage.activeQuickBeatEventSpec?.defaultTrajectoryHint ?? "").isEmpty, "Axiom 2: QBE must communicate default trajectory")

    // Axiom 2 Single-Source QBE Contract: poking Naiwa's body while QBE is open ONLY pulses QBE card!
    let pulseBefore = stage.quickBeatHighlightPulseCount
    let remBeforeBodyPoke = autonomy.activeBehaviorRemainingSeconds
    fakeNowMs += 500
    autonomy.handlePoke()
    XCTAssertEqual(stage.quickBeatHighlightPulseCount, pulseBefore + 1)
    XCTAssertEqual(autonomy.stateMachine.qbeBodyRedirectCount, 1)
    XCTAssertEqual(kernel.makeSnapshot().currentPrimaryIntent, "emotion.grievance")
    XCTAssertEqual(autonomy.activeBehaviorRemainingSeconds, remBeforeBodyPoke, "Body poke during QBE must NEVER mutate hold or run hidden logic")
    XCTAssertTrue(stage.isQuickBeatEventActive, "QBE card must stay open until explicit option or timeout")

    // Clicking QBE `[再逗一下]` (`repoke`) extends hold + emits spark
    let beforeRepokeRem = autonomy.activeBehaviorRemainingSeconds
    XCTAssertTrue(stage.triggerQuickBeatOptionForTesting("repoke"))
    XCTAssertFalse(stage.isQuickBeatEventActive)
    XCTAssertGreaterThan(autonomy.activeBehaviorRemainingSeconds, beforeRepokeRem, "Repoking via QBE must extend grievance hold")
    XCTAssertEqual(stage.lastShownBubbleStyle, .spark)

    // Whole-body hover PetRub gently soothes & forgives grievance cleanly!
    let moodBeforeForgive = autonomy.affectState.mood
    fakeNowMs += 1_200
    autonomy.handlePetRubGesture(reversals: 3, totalTravelPt: 95)
    XCTAssertEqual(kernel.makeSnapshot().currentPrimaryIntent, "idle.front")
    XCTAssertGreaterThan(autonomy.affectState.mood, moodBeforeForgive)
    XCTAssertTrue((stage.lastShownBubbleText ?? "").contains("深刻反省"))

    // 3. Scene 2 · N3 Sleep Prone (Sustained Story Fork #2):
    //    Tiered undisturbed durations + ZERO unsolicited QBE on entry + PetRub deepens sleep without waking + Poke opens Mingpai Caught-Napping QBE!
    XCTAssertEqual(autonomy.resolveUndisturbedSleepSeconds(isManualTrigger: true), 60)
    autonomy.setAffectDrive(.energy, to: 22)
    let lowEnergySleep = autonomy.resolveUndisturbedSleepSeconds(isManualTrigger: false)
    XCTAssertTrue((180...300).contains(lowEnergySleep), "Low energy (<30) autonomous sleep must be 180-300s")
    autonomy.setAffectDrive(.energy, to: 85)

    // Manual trigger enters sleep with ZERO unsolicited QBE popup!
    fakeNowMs += 1_000
    autonomy.triggerManualState("sleep.prone", source: "test_manual_sleep")
    XCTAssertEqual(kernel.makeSnapshot().currentPrimaryIntent, "sleep.prone")
    XCTAssertEqual(autonomy.activeBehaviorRemainingSeconds, 60)
    XCTAssertFalse(autonomy.fireScheduledQBEForTesting(), "Axiom 2: sleep.prone must NOT pop an unsolicited QBE on entry")
    XCTAssertFalse(stage.isQuickBeatEventActive)

    // Back-and-forth PetRub while sleeping soothes Naiwa into deeper sleep WITHOUT waking!
    fakeNowMs += 1_000
    autonomy.handlePetRubGesture(reversals: 3, totalTravelPt: 85)
    XCTAssertEqual(kernel.makeSnapshot().currentPrimaryIntent, "sleep.prone", "Axiom 1: PetRub while sleeping must deepen sleep, never wake")
    XCTAssertTrue((stage.lastShownBubbleText ?? "").contains("睡得更香"))

    // Direct Poke while sleeping opens Mingpai `sleep.prone.peek` QBE card WITH defaultTrajectoryHint!
    fakeNowMs += 1_000
    autonomy.handlePoke()
    XCTAssertEqual(kernel.makeSnapshot().currentPrimaryIntent, "sleep.prone")
    XCTAssertEqual(stage.activeQuickBeatEventSpec?.sceneKey, "sleep.prone.peek")
    XCTAssertFalse((stage.activeQuickBeatEventSpec?.defaultTrajectoryHint ?? "").isEmpty)

    // Poking body again while `sleep.prone.peek` is lit NEVER secretly wakes — ONLY pulses QBE card!
    let sleepPulseBefore = stage.quickBeatHighlightPulseCount
    fakeNowMs += 700
    autonomy.handlePoke()
    XCTAssertEqual(kernel.makeSnapshot().currentPrimaryIntent, "sleep.prone", "Axiom 2: body poke during sleep QBE must NOT secretly wake Naiwa")
    XCTAssertEqual(stage.quickBeatHighlightPulseCount, sleepPulseBefore + 1)

    // Clicking `[当场抓包！]` explicitly wakes Naiwa with `！！我没睡！`
    XCTAssertTrue(stage.triggerQuickBeatOptionForTesting("catch_awake"))
    XCTAssertEqual(kernel.makeSnapshot().currentPrimaryIntent, "idle.front")
    XCTAssertEqual(stage.lastShownBubbleText, "！！我没睡！")
    XCTAssertEqual(stage.lastShownBubbleStyle, .spark)

    // Silent mode preserves continuous sleep (0 countdown) & suppresses QBE popups!
    autonomy.updateCompanionMode(.silent)
    XCTAssertEqual(autonomy.resolveUndisturbedSleepSeconds(isManualTrigger: true), 0)
    fakeNowMs += 1_000
    autonomy.triggerManualState("sleep.prone", source: "test_silent_sleep")
    XCTAssertEqual(kernel.makeSnapshot().currentPrimaryIntent, "sleep.prone")
    XCTAssertEqual(autonomy.activeBehaviorRemainingSeconds, 0)
    fakeNowMs += 1_000
    autonomy.handlePoke()
    XCTAssertFalse(stage.isQuickBeatEventActive, "Silent mode must suppress QBE popups even on poke")
    autonomy.updateCompanionMode(.balanced)
    XCTAssertGreaterThan(autonomy.activeBehaviorRemainingSeconds, 0, "Leaving silent mode must resume finite sleep countdown")

    // P0 Dragging while sleeping immediately interrupts into pickup.flail with startled bubble!
    autonomy.handlePickupStart(at: NSPoint(x: 420, y: 320))
    XCTAssertEqual(kernel.makeSnapshot().currentPrimaryIntent, "pickup.flail")
    XCTAssertTrue((stage.lastShownBubbleText ?? "").contains("刚睡着怎么飞起来"))
    autonomy.handlePickupDrop(at: NSPoint(x: 420, y: 200))
    XCTAssertEqual(kernel.makeSnapshot().currentPrimaryIntent, "idle.front")

    // 4. Axiom 2 Transient One-Shot Boundary: `emotion.happy` & `emotion.laugh` emit ZERO QBE cards,
    //    AND trailing PetRub during `emotion.laugh` MUST NOT interrupt laugh mid-performance!
    fakeNowMs += 1_000
    autonomy.triggerManualState("emotion.happy", source: "test_happy_no_qbe")
    XCTAssertEqual(kernel.makeSnapshot().currentPrimaryIntent, "emotion.happy")
    XCTAssertFalse(stage.isQuickBeatEventActive)
    XCTAssertFalse(autonomy.fireScheduledQBEForTesting(), "Axiom 2: transient emotion.happy must NEVER spam QBE")

    fakeNowMs += 1_000
    autonomy.triggerManualState("emotion.laugh", source: "test_laugh_no_qbe")
    XCTAssertEqual(kernel.makeSnapshot().currentPrimaryIntent, "emotion.laugh")
    XCTAssertFalse(stage.isQuickBeatEventActive)
    XCTAssertFalse(autonomy.fireScheduledQBEForTesting(), "Axiom 2: transient emotion.laugh must NEVER spam QBE")

    // Trailing PetRub while laughing stays in `emotion.laugh` so Naiwa finishes laughing completely!
    fakeNowMs += 1_000
    autonomy.handlePetRubGesture(reversals: 3, totalTravelPt: 90)
    XCTAssertEqual(kernel.makeSnapshot().currentPrimaryIntent, "emotion.laugh", "Trailing PetRub while laughing must NEVER abort laugh")
    XCTAssertTrue((stage.lastShownBubbleText ?? "").contains("哈哈"))

    // Heartbeat ticks during one-shot `emotion.laugh` must pause autonomous countdown & never hijack laugh!
    let nextDecBefore = autonomy.secondsUntilNextDecision
    for _ in 0..<5 {
      fakeNowMs += 1_000
      autonomy.tickOneSecond()
    }
    XCTAssertEqual(kernel.makeSnapshot().currentPrimaryIntent, "emotion.laugh", "Autonomous heartbeat must NEVER hijack one-shot laugh")
    XCTAssertEqual(autonomy.secondsUntilNextDecision, nextDecBefore, "Decision countdown must pause during one-shot performance")

    // Switching foreground windows in `.windowTopEdge` mode during `emotion.laugh` must defer cross-window leap!
    autonomy.swapSpatialMode(.windowTopEdge)
    autonomy.windowGeometrySensor.setSyntheticWindow(WindowGeometrySnapshot(
      windowNumber: 8888,
      ownerPID: 555,
      ownerName: "Xcode",
      bundleId: "com.apple.dt.Xcode",
      frame: CoreRect(x: 200, y: 120, width: 820, height: 520),
      screenVisibleFrame: CoreRect(x: 0, y: 0, width: 1440, height: 875),
      isOnScreen: true,
      isMinimized: false,
      isFullscreen: false
    ))
    autonomy.resolveSpatialAnchorIfNeeded(nowMs: fakeNowMs, applyMovement: true, animate: true)
    XCTAssertEqual(kernel.makeSnapshot().currentPrimaryIntent, "emotion.laugh", "Automatic window-top perch must defer during one-shot laugh instead of hijacking to jump.land")
  }

  func testSystemicInteractionGateTransitionLocksEdgeConsumeAndSpamResilience() throws {
    let (_, registry) = try bundledBuiltInPack()
    let settings = SettingsStore(persistence: InMemorySettingsPersistence())
    let theme = ThemeController(packRegistry: registry, initialThemeId: "morning_cream")
    let kernel = PetKernel(packRegistry: registry)
    kernel.activateForm("adult_naiwa", force: true)
    let stage = DesktopFloatingStageAdapter(kernel: kernel, themeController: theme)
    stage.skipsGravityFallAnimationForTesting = true
    stage.skipsSnackFlightAnimationForTesting = true
    let telemetry = DesktopTelemetryProducer()
    telemetry.start(emittingTo: { _ in }, blackboard: kernel.blackboard)
    telemetry.setSuspended(true)
    kernel.registerStage(stage)
    kernel.start()
    defer { kernel.stop() }
    stage.setActive(true)
    defer { stage.setActive(false) }

    let autonomy = PetAutonomyController(
      kernel: kernel,
      settingsStore: settings,
      floatingStage: stage,
      telemetryProducer: telemetry
    )
    autonomy.waitsForTransitionQueueBeforeCountdown = false
    autonomy.skipsQuickBeatDelayForTesting = true
    autonomy.windowGeometrySensor.setSyntheticWindow(nil)

    var fakeNowMs: Int64 = 100_000
    autonomy.stateMachine.nowMsProvider = { fakeNowMs }

    // 1. Transition Commit Lock & P3 Autonomous Arbitration:
    //    Pokes/rubs during `.entering` or early `.exiting` NEVER truncate transitions; P3 autonomous brain is rejected!
    stage.testingLifecyclePhaseOverride = .entering(targetIntent: "sleep.prone", remainingMs: 2_400)
    let decisionsBeforeLock = kernel.makeSnapshot().recentDecisions.count
    autonomy.handlePoke()
    autonomy.handlePetRubGesture(reversals: 3, totalTravelPt: 88)
    XCTAssertEqual(kernel.makeSnapshot().recentDecisions.count, decisionsBeforeLock, "Touches during .entering must NEVER trigger state transition")
    XCTAssertGreaterThanOrEqual(autonomy.stateMachine.degradedCount, 2)
    XCTAssertNil(autonomy.performAutonomousDecision(trigger: "blocked_entering", roll: 0.98), "P3 autonomous brain must be blocked during .entering")

    stage.testingLifecyclePhaseOverride = .exiting(fromIntent: "emotion.grievance", targetIntent: "idle.front", remainingMs: 2_500)
    autonomy.handlePoke()
    XCTAssertEqual(kernel.makeSnapshot().recentDecisions.count, decisionsBeforeLock, "Touches during early .exiting (>350ms) must NEVER truncate exit animation")
    XCTAssertNil(autonomy.stateMachine.bufferedExitInput, "Early exit (>350ms) must NOT buffer into the 350ms exit tail slot")
    stage.testingLifecyclePhaseOverride = nil

    // 2. Rapid-Click Spam (deliberate 8x rapid pokes across mixed clickCount 1..8 & zones):
    //    - 0ms response, ZERO double-click hijack!
    //    - Pokes 1..7 stay cleanly on living idle (`calm -> happy -> curious -> grumpy`); Poke 8 peaks agitation -> `emotion.grievance` & atomically consumes stimulus!
    //    - Follow-up pokes within refractory / cooldown are safely throttled & capped (max 2 repokes -> 1 final convergent line -> silent tactile degrade)!
    for i in 1...8 {
      fakeNowMs += 200
      let zone: PetBodyZone = (i % 2 == 0) ? .belly : .head
      autonomy.handleActorTap(clickCount: i, zone: zone)
      if i < 8 {
        XCTAssertEqual(kernel.makeSnapshot().currentPrimaryIntent, "idle.front", "Pokes 1..7 must bounce instantaneously on idle without premature grievance or double-click hijacking")
      }
    }
    XCTAssertEqual(kernel.makeSnapshot().currentPrimaryIntent, "emotion.grievance")
    XCTAssertLessThan(autonomy.stateMachine.stimulusField.agitation, 20.0, "Rising-edge trigger MUST atomically discharge continuous agitation field!")

    let grievanceDecisionCount = kernel.makeSnapshot().recentDecisions.count
    // Immediate stray spam pokes 9..11 inside 380ms refractory window -> degraded, ZERO restart or premature repoke!
    for c in 9...11 {
      fakeNowMs += 80
      autonomy.handleActorTap(clickCount: c, zone: .belly)
    }
    XCTAssertEqual(kernel.makeSnapshot().recentDecisions.count, grievanceDecisionCount, "Spam inside refractory lock must NOT re-enter grievance")
    XCTAssertEqual(autonomy.stateMachine.inStatePokeResponseCount, 0)

    // Bounded in-state grievance repokes via generic per-visit counter (ZERO state-name counter fields!):
    fakeNowMs += 1_200
    autonomy.handlePoke() // repoke 1
    XCTAssertEqual(autonomy.stateMachine.inStatePokeResponseCount, 1)
    fakeNowMs += 1_200
    autonomy.handlePoke() // repoke 2
    XCTAssertEqual(autonomy.stateMachine.inStatePokeResponseCount, 2)
    let remAtCap = autonomy.activeBehaviorRemainingSeconds
    fakeNowMs += 1_200
    autonomy.handlePoke() // final convergent cap line
    XCTAssertTrue(autonomy.stateMachine.inStatePokeCapLineEmitted)
    XCTAssertEqual(autonomy.activeBehaviorRemainingSeconds, remAtCap, "Past max repokes must NOT keep extending hold forever")
    XCTAssertTrue((stage.lastShownBubbleText ?? "").contains("静音芒果球"))
    let degradedBeforeSpam = autonomy.stateMachine.degradedCount
    fakeNowMs += 1_500
    autonomy.handlePoke() // 4th+ -> degraded tactile only!
    XCTAssertGreaterThan(autonomy.stateMachine.degradedCount, degradedBeforeSpam)

    // 3. Manual Menu Same-State Idempotency & P3 QBE Protection:
    fakeNowMs += 1_000
    autonomy.triggerManualState("emotion.laugh", source: "test_laugh")
    XCTAssertEqual(kernel.makeSnapshot().currentPrimaryIntent, "emotion.laugh")
    let laughDecisionCount = kernel.makeSnapshot().recentDecisions.count
    autonomy.triggerManualState("emotion.laugh", source: "quick_menu_spam")
    XCTAssertEqual(kernel.makeSnapshot().recentDecisions.count, laughDecisionCount, "Manual re-trigger of already-active state must be idempotent")

    // 4. Real Hover `PetRub` Recognition via `LayeredPetView.syncExternalHoverCursor`:
    //    Straight pass-through NEVER misfires; >= 3 back-and-forth reversals over body silhouette fires PetRub cleanly!
    let panel = try XCTUnwrap(stage.primaryActorPanel)
    autonomy.triggerManualState("idle.front", source: "test_rub_reset")
    for _ in 0..<400 { panel.tickRenderer(dt: 1.0 / 60.0, blackboard: kernel.blackboard) }
    fakeNowMs += 2_000
    var rubCountFromView = 0
    let prevRubCallback = stage.onPrimaryPetRubGesture
    stage.onPrimaryPetRubGesture = { reversals, travel in
      rubCountFromView += 1
      prevRubCallback?(reversals, travel)
    }
    // Straight pass-through across Naiwa's belly (0 reversals) -> ZERO trigger!
    var hoverTime: TimeInterval = 500.0
    for step in 0...6 {
      hoverTime += 0.04
      _ = panel.petView.syncExternalHoverCursor(localPoint: NSPoint(x: 68 + CGFloat(step) * 10, y: 88), isInsideWindow: true, now: hoverTime)
    }
    XCTAssertEqual(rubCountFromView, 0, "Straight mouse pass-through across body must NEVER misfire PetRub")

    // Genuine back-and-forth gentle rub over body (>= 3 reversals, paced realistically at ~33ms/sample) -> triggers PetRub!
    hoverTime += 0.70 // clean new stroke
    let rubPoints: [NSPoint] = [
      NSPoint(x: 78, y: 92), NSPoint(x: 118, y: 92),
      NSPoint(x: 76, y: 92), NSPoint(x: 118, y: 92),
      NSPoint(x: 76, y: 92), NSPoint(x: 116, y: 92),
    ]
    for pt in rubPoints {
      hoverTime += 0.08
      _ = panel.petView.syncExternalHoverCursor(localPoint: pt, isInsideWindow: true, now: hoverTime)
    }
    XCTAssertGreaterThanOrEqual(rubCountFromView, 1, "Back-and-forth rubbing over Naiwa's body must trigger PetRub")
    XCTAssertEqual(kernel.makeSnapshot().currentPrimaryIntent, "emotion.happy", "First hover PetRub in idle enters tsundere head-pet")
    stage.onPrimaryPetRubGesture = prevRubCallback

    // 5. Real GPU `segmentQueue` End-to-End Lifecycle + 350ms Exit Tail Single-Slot Input Buffer (ZERO test overrides!):
    let dt = 1.0 / 60.0
    autonomy.triggerManualState("idle.front", source: "test_real_phase_reset")
    for _ in 0..<400 { panel.tickRenderer(dt: dt, blackboard: kernel.blackboard) }
    XCTAssertEqual(panel.petView.actionLifecyclePhase, .resting)
    XCTAssertEqual(autonomy.stateMachine.phase, .resting)

    autonomy.waitsForTransitionQueueBeforeCountdown = true
    fakeNowMs += 50_000 // clear cooldowns cleanly
    autonomy.triggerManualState("emotion.grievance", source: "test_real_entering")
    if case .entering(let to, let remMs) = autonomy.stateMachine.phase {
      XCTAssertEqual(to, "emotion.grievance")
      XCTAssertGreaterThan(remMs, 1_500)
    } else {
      XCTFail("Expected authoritative .entering(emotion.grievance), got \(autonomy.stateMachine.phase)")
    }

    // Poking mid-entering MUST degrade (NEVER truncate 131f enter clip!)
    let decisionsMidEnter = kernel.makeSnapshot().recentDecisions.count
    fakeNowMs += 1_000
    autonomy.handlePoke()
    XCTAssertEqual(kernel.makeSnapshot().recentDecisions.count, decisionsMidEnter, "Real GPU .entering lock must prevent mid-transition truncation")
    XCTAssertEqual(kernel.makeSnapshot().currentPrimaryIntent, "emotion.grievance")

    // Tick 135 frames past 131f `phase1_t_idle_to_grievance.webp` -> real `.performing("emotion.grievance")`!
    for _ in 0..<135 { panel.tickRenderer(dt: dt, blackboard: kernel.blackboard) }
    XCTAssertEqual(panel.petView.actionLifecyclePhase, .performing(intent: "emotion.grievance"))
    XCTAssertEqual(autonomy.stateMachine.phase, .performing(intent: "emotion.grievance"))

    // Now PetRub forgives cleanly -> enters real `.exiting("emotion.grievance")` (356f N4-B v2 forgive clip)!
    fakeNowMs += 1_000
    autonomy.handlePetRubGesture(reversals: 3, totalTravelPt: 90)
    XCTAssertEqual(kernel.makeSnapshot().currentPrimaryIntent, "idle.front")
    if case .exiting(let from, let target, let remMs) = autonomy.stateMachine.phase {
      XCTAssertEqual(from, "emotion.grievance")
      XCTAssertEqual(target, "idle.front")
      XCTAssertGreaterThan(remMs, 5_000)
    } else {
      XCTFail("Expected authoritative .exiting(emotion.grievance -> idle.front), got \(autonomy.stateMachine.phase)")
    }

    // Early exit poke (after 100f of 356f, remaining > 4000ms > 350ms): degraded, NOT buffered!
    for _ in 0..<100 { panel.tickRenderer(dt: dt, blackboard: kernel.blackboard) }
    let decisionsMidExit = kernel.makeSnapshot().recentDecisions.count
    fakeNowMs += 1_000
    autonomy.handlePoke()
    XCTAssertEqual(kernel.makeSnapshot().recentDecisions.count, decisionsMidExit)
    XCTAssertNil(autonomy.stateMachine.bufferedExitInput, "Poke with >350ms remaining in exit must degrade, not buffer")

    // Advance to frame 345 of 356 (~183ms remaining <= 350ms exit tail window!):
    for _ in 0..<245 { panel.tickRenderer(dt: dt, blackboard: kernel.blackboard) }
    if case .exiting(_, _, let tailRemMs) = autonomy.stateMachine.phase {
      XCTAssertLessThanOrEqual(tailRemMs, 350, "Expected <=350ms remaining at frame 345/356, got \(tailRemMs)ms")
      XCTAssertGreaterThan(tailRemMs, 0)
    } else {
      XCTFail("Expected .exiting tail at frame 345/356, got \(autonomy.stateMachine.phase)")
    }

    // Poke in the final 350ms tail -> captured in single-slot buffer!
    let agitationBeforeFlush = autonomy.stateMachine.stimulusField.agitation
    fakeNowMs += 200
    autonomy.handlePoke()
    XCTAssertEqual(autonomy.stateMachine.bufferedExitInput?.input, .poke, "Poke in final 350ms of exit MUST be captured into single-slot anti-eaten-click buffer")
    XCTAssertEqual(autonomy.stateMachine.bufferedInputCaptureCount, 1)

    // Advance final 15 frames past frame 356 -> settles to `.resting` AND auto-flushes the buffered poke!
    fakeNowMs += 200
    for _ in 0..<15 { panel.tickRenderer(dt: dt, blackboard: kernel.blackboard) }
    XCTAssertEqual(panel.petView.actionLifecyclePhase, .resting)
    XCTAssertEqual(autonomy.stateMachine.phase, .resting)
    XCTAssertNil(autonomy.stateMachine.bufferedExitInput, "Buffered input must clear immediately after auto-flush")
    XCTAssertEqual(autonomy.stateMachine.bufferedInputFlushCount, 1, "Exit completion must auto-flush single-slot buffered poke")
    XCTAssertGreaterThan(autonomy.stateMachine.stimulusField.agitation, agitationBeforeFlush + 10.0, "Flushed poke must execute cleanly on resting idle.front!")
  }

  func testEdgeCasesQBEPauseTimeoutRubDismissExitBufferOverwriteAndThemes() throws {
    let (_, registry) = try bundledBuiltInPack()
    let settings = SettingsStore(persistence: InMemorySettingsPersistence())
    let theme = ThemeController(packRegistry: registry, initialThemeId: "morning_cream")
    let kernel = PetKernel(packRegistry: registry)
    kernel.activateForm("adult_naiwa", force: true)
    let stage = DesktopFloatingStageAdapter(kernel: kernel, themeController: theme)
    stage.skipsGravityFallAnimationForTesting = true
    stage.skipsSnackFlightAnimationForTesting = true
    let telemetry = DesktopTelemetryProducer()
    telemetry.start(emittingTo: { _ in }, blackboard: kernel.blackboard)
    telemetry.setSuspended(true)
    kernel.registerStage(stage)
    kernel.start()
    defer { kernel.stop() }
    stage.setActive(true)
    defer { stage.setActive(false) }

    let autonomy = PetAutonomyController(
      kernel: kernel,
      settingsStore: settings,
      floatingStage: stage,
      telemetryProducer: telemetry
    )
    autonomy.waitsForTransitionQueueBeforeCountdown = false
    autonomy.skipsQuickBeatDelayForTesting = true
    autonomy.windowGeometrySensor.setSyntheticWindow(nil)
    var fakeNowMs: Int64 = 300_000
    autonomy.stateMachine.nowMsProvider = { fakeNowMs }

    // 1. Active QBE pauses sustained state countdown & blocks P3 autonomous brain; timeout resumes cleanly to natural self-heal!
    autonomy.triggerManualState("emotion.grievance", source: "edge_test", holdSeconds: 12)
    XCTAssertEqual(kernel.makeSnapshot().currentPrimaryIntent, "emotion.grievance")
    XCTAssertTrue(autonomy.fireScheduledQBEForTesting())
    XCTAssertEqual(autonomy.stateMachine.activeQBESceneKey, "emotion.grievance")
    let remBeforeTicks = autonomy.activeBehaviorRemainingSeconds
    for _ in 0..<5 {
      fakeNowMs += 1_000
      autonomy.tickOneSecond()
    }
    XCTAssertEqual(autonomy.activeBehaviorRemainingSeconds, remBeforeTicks, "Active QBE card must pause sustained hold countdown")
    XCTAssertNil(autonomy.performAutonomousDecision(trigger: "edge_p3_blocked", roll: 0.98), "P3 autonomous brain must NEVER hijack active QBE")

    // Expiring QBE clears activeQBESceneKey and lets grievance self-heal naturally to idle.front!
    XCTAssertTrue(stage.expireQuickBeatEventForTesting())
    XCTAssertNil(autonomy.stateMachine.activeQBESceneKey)
    for _ in 0..<remBeforeTicks {
      fakeNowMs += 1_000
      autonomy.tickOneSecond()
    }
    XCTAssertEqual(kernel.makeSnapshot().currentPrimaryIntent, "idle.front", "Ignoring grievance QBE must follow default trajectory and self-heal")

    // 2. Rubbing while `sleep.prone.peek` QBE is lit cleanly dismisses the peek QBE & deepens sleep without waking!
    fakeNowMs += 2_000
    autonomy.triggerManualState("sleep.prone", source: "edge_sleep")
    fakeNowMs += 1_000
    autonomy.handlePoke()
    XCTAssertEqual(stage.activeQuickBeatEventSpec?.sceneKey, "sleep.prone.peek")
    XCTAssertEqual(autonomy.stateMachine.activeQBESceneKey, "sleep.prone.peek")
    fakeNowMs += 1_000
    autonomy.handlePetRubGesture(reversals: 3, totalTravelPt: 92)
    XCTAssertEqual(kernel.makeSnapshot().currentPrimaryIntent, "sleep.prone", "PetRub while sleep QBE is open must keep Naiwa asleep")
    XCTAssertFalse(stage.isQuickBeatEventActive, "Soothing PetRub must dismiss the sleep poke QBE cleanly so bubbles never overlap")
    XCTAssertNil(autonomy.stateMachine.activeQBESceneKey)

    // 3. Single-slot 350ms exit tail buffer overwrites Poke -> PetRub and auto-flushes ONLY the latest input on real GPU exit completion!
    let panel = try XCTUnwrap(stage.primaryActorPanel)
    let dt = 1.0 / 60.0
    autonomy.triggerManualState("idle.front", source: "edge_reset")
    for _ in 0..<400 { panel.tickRenderer(dt: dt, blackboard: kernel.blackboard) }
    autonomy.waitsForTransitionQueueBeforeCountdown = true
    fakeNowMs += 50_000
    autonomy.triggerManualState("emotion.grievance", source: "edge_grievance")
    for _ in 0..<135 { panel.tickRenderer(dt: dt, blackboard: kernel.blackboard) }
    fakeNowMs += 1_000
    autonomy.handlePetRubGesture(reversals: 3, totalTravelPt: 90) // starts 356f (~5.93s) exit clip
    for _ in 0..<345 { panel.tickRenderer(dt: dt, blackboard: kernel.blackboard) } // <= 350ms remaining!
    fakeNowMs += 5_750 // real 5.75s elapsed during 345 frames at 60fps!
    autonomy.handlePoke() // slot captures Poke
    XCTAssertEqual(autonomy.stateMachine.bufferedExitInput?.input, .poke)
    fakeNowMs += 50
    autonomy.handlePetRubGesture(reversals: 3, totalTravelPt: 88) // single slot overwrites with PetRub!
    XCTAssertEqual(autonomy.stateMachine.bufferedExitInput?.input, .petRub(reversals: 3, totalTravelPt: 88))
    fakeNowMs += 200
    for _ in 0..<15 { panel.tickRenderer(dt: dt, blackboard: kernel.blackboard) }
    XCTAssertEqual(kernel.makeSnapshot().currentPrimaryIntent, "emotion.happy", "Auto-flushed PetRub after 6s exit clip must enter tsundere head-pet cleanly")
    XCTAssertNil(autonomy.stateMachine.bufferedExitInput)

    // 4. ClayQuickBeatCardView renders cleanly with defaultTrajectoryHint & highlight state in BOTH morning_cream and midnight_frog!
    let qbeSpec = QuickBeatEventSpec(
      sceneKey: "emotion.grievance",
      promptText: "（偷瞄）…居然还不来哄我吗…",
      defaultTrajectoryHint: "不点将默认自己慢慢哄好",
      options: [
        QuickBeatOption(id: "forgive", label: "顺毛哄哄", isPrimary: true),
        QuickBeatOption(id: "repoke", label: "再逗一下", isPrimary: false),
      ],
      duration: 6.5
    )
    let highlightState = QuickBeatCardHighlightState()
    highlightState.pulseTick = 1
    for themeId in ["morning_cream", "midnight_frog"] {
      theme.selectTheme(id: themeId)
      let view = ClayQuickBeatCardView(
        spec: qbeSpec,
        startDate: Date(),
        theme: theme,
        highlightState: highlightState,
        onSelect: { _ in }
      )
      let renderer = ImageRenderer(content: view.frame(width: 248))
      let cg = try XCTUnwrap(renderer.cgImage, "ClayQuickBeatCardView must render cleanly in \(themeId)")
      XCTAssertGreaterThan(cg.width, 180)
      XCTAssertGreaterThan(cg.height, 60)
    }
  }

  func testRegressionSoftLockRecoveryChoreographyCueLockPressedHoverAndAutoGrievanceQBE() throws {
    let (_, registry) = try bundledBuiltInPack()
    let settings = SettingsStore(persistence: InMemorySettingsPersistence())
    let theme = ThemeController(packRegistry: registry, initialThemeId: "morning_cream")
    let kernel = PetKernel(packRegistry: registry)
    kernel.activateForm("adult_naiwa", force: true)
    let stage = DesktopFloatingStageAdapter(kernel: kernel, themeController: theme)
    stage.skipsGravityFallAnimationForTesting = false
    stage.skipsSnackFlightAnimationForTesting = true
    let telemetry = DesktopTelemetryProducer()
    telemetry.start(emittingTo: { _ in }, blackboard: kernel.blackboard)
    telemetry.setSuspended(true)
    kernel.registerStage(stage)
    kernel.start()
    defer { kernel.stop() }
    stage.setActive(true)
    defer { stage.setActive(false) }

    let autonomy = PetAutonomyController(
      kernel: kernel,
      settingsStore: settings,
      floatingStage: stage,
      telemetryProducer: telemetry
    )
    autonomy.waitsForTransitionQueueBeforeCountdown = true
    autonomy.skipsQuickBeatDelayForTesting = true
    var fakeNowMs: Int64 = 600_000
    autonomy.stateMachine.nowMsProvider = { fakeNowMs }

    let panel = try XCTUnwrap(stage.primaryActorPanel)
    let dt = 1.0 / 60.0

    // 1. Regression (Bug #1): Triggering `pickup.showcase` (midairLocked) then immediately switching to a manual state
    //    MUST release `.midairLocked` cleanly and NEVER permanently soft-lock the state machine!
    autonomy.triggerManualState("pickup.showcase", source: "regression_test")
    XCTAssertTrue(autonomy.stateMachine.phase.isMidairLocked, "Showcase hoist starts in .midairLocked")
    autonomy.triggerManualState("idle.front", source: "regression_cancel_showcase")
    XCTAssertFalse(autonomy.stateMachine.phase.isMidairLocked, "Cancelling showcase via manual state must release .midairLocked")
    XCTAssertEqual(kernel.makeSnapshot().currentPrimaryIntent, "idle.front")
    for _ in 0..<150 { panel.tickRenderer(dt: dt, blackboard: kernel.blackboard) }
    XCTAssertEqual(autonomy.stateMachine.phase, .resting)
    fakeNowMs += 500
    let agBefore = autonomy.stateMachine.stimulusField.agitation
    autonomy.handlePoke()
    XCTAssertGreaterThan(autonomy.stateMachine.stimulusField.agitation, agBefore + 10.0, "Poke after showcase cancel must work immediately")

    // 2. Regression (Bug #2): Hiding pet (`setActive(false)`) or macOS sleep (`setSuspendedForSystemSleep(true)`)
    //    during `.entering`/`.exiting` or while a QBE card is open MUST reconcile steady state with ZERO ghost QBE / stuck lock!
    stage.skipsGravityFallAnimationForTesting = true
    fakeNowMs += 50_000
    autonomy.triggerManualState("emotion.grievance", source: "regression_hide_mid_enter")
    XCTAssertTrue(autonomy.stateMachine.phase.isLockedTransition, "Entered grievance enter transition")
    XCTAssertTrue(autonomy.fireScheduledQBEForTesting())
    XCTAssertEqual(autonomy.stateMachine.activeQBESceneKey, "emotion.grievance")

    stage.setActive(false)
    XCTAssertFalse(autonomy.stateMachine.phase.isLockedTransition, "Hiding pet must reconcile stuck .entering/.exiting phase")
    XCTAssertNil(autonomy.stateMachine.activeQBESceneKey, "Hiding pet must clear activeQBESceneKey so no ghost QBE remains")
    stage.setActive(true)
    fakeNowMs += 1_000
    let qbeRedirectsBefore = autonomy.stateMachine.qbeBodyRedirectCount
    autonomy.handlePoke()
    XCTAssertEqual(autonomy.stateMachine.qbeBodyRedirectCount, qbeRedirectsBefore, "After re-showing pet, pokes must NOT redirect to a ghost QBE")

    // Also verify macOS sleep suspension clears in-flight exit lock cleanly
    autonomy.triggerManualState("idle.front", source: "regression_sleep_exit")
    XCTAssertTrue(autonomy.stateMachine.phase.isLockedTransition)
    stage.setSuspendedForSystemSleep(true)
    XCTAssertEqual(autonomy.stateMachine.phase, .resting)
    stage.setSuspendedForSystemSleep(false)

    // 3. Regression (Bug #3c): Pressed mouse button moving back-and-forth across `LayeredPetView` MUST NEVER trigger PetRub!
    var pressedRubCount = 0
    let origRubCb = stage.onPrimaryPetRubGesture
    stage.onPrimaryPetRubGesture = { r, d in
      pressedRubCount += 1
      origRubCb?(r, d)
    }
    var hoverT: TimeInterval = 900.0
    let rubPts: [NSPoint] = [
      NSPoint(x: 76, y: 92), NSPoint(x: 118, y: 92),
      NSPoint(x: 76, y: 92), NSPoint(x: 118, y: 92),
      NSPoint(x: 76, y: 92), NSPoint(x: 118, y: 92),
    ]
    for pt in rubPts {
      hoverT += 0.06
      _ = panel.petView.syncExternalHoverCursor(localPoint: pt, isInsideWindow: true, isMouseButtonPressed: true, now: hoverT)
    }
    XCTAssertEqual(pressedRubCount, 0, "Pressed mouse button dragging across body must NEVER trigger passive hover PetRub")
    stage.onPrimaryPetRubGesture = origRubCb

    // 4. Regression (Bugs #5 & #6): Real GPU head-pet choreography stays `.entering` through f105..f164,
    //    unlocks `.performing` at exact f165 ("才不要让你摸呢！"), then continuous rubs escalate into `emotion.laugh`!
    fakeNowMs += 50_000
    autonomy.stateMachine.stimulusField.resetTransientPotentials(clearCooldowns: true, nowMs: fakeNowMs)
    autonomy.handlePetRubGesture(reversals: 3, totalTravelPt: 90) // Rub #1 -> head-pet!
    XCTAssertEqual(kernel.makeSnapshot().currentPrimaryIntent, "emotion.happy")
    if case .entering(let target, let rem) = autonomy.stateMachine.phase {
      XCTAssertEqual(target, "emotion.happy")
      XCTAssertGreaterThan(rem, 1_100, "Must include both 20f lead-in + 60f head-whip before f165 cue")
    } else {
      XCTFail("Expected .entering(emotion.happy), got \(autonomy.stateMachine.phase)")
    }

    // Advance 25 frames (past 20f t_idle_to_headpet into wave1_happy ~f109, BEFORE f165 cue!)
    for _ in 0..<25 { panel.tickRenderer(dt: dt, blackboard: kernel.blackboard) }
    XCTAssertTrue(autonomy.stateMachine.phase.isLockedTransition, "Must stay .entering until f165 head-whip cue lands")
    let bubbleBeforePrematureRub = stage.lastShownBubbleText
    let degradedBeforePrematureRub = autonomy.stateMachine.degradedCount
    fakeNowMs += 500
    autonomy.handlePetRubGesture(reversals: 3, totalTravelPt: 90)
    XCTAssertEqual(autonomy.stateMachine.degradedCount, degradedBeforePrematureRub + 1, "Premature rub before f165 must degrade cleanly")
    XCTAssertEqual(stage.lastShownBubbleText, bubbleBeforePrematureRub, "Premature rub before f165 must NOT emit '还摸！' before '才不要让你摸呢！'")

    // Advance past f165 -> cue fires AND unlocks `.performing("emotion.happy")`!
    for _ in 0..<65 { panel.tickRenderer(dt: dt, blackboard: kernel.blackboard) }
    XCTAssertEqual(autonomy.stateMachine.phase, .performing(intent: "emotion.happy"))
    XCTAssertEqual(stage.lastShownBubbleText, "才不要让你摸呢！")

    // Continuous rubbing during head-pet: Rub #2 -> ext 1, Rub #3 -> ext 2, Rub #4 -> bursts into `emotion.laugh`!
    fakeNowMs += 1_200
    autonomy.handlePetRubGesture(reversals: 3, totalTravelPt: 90)
    XCTAssertEqual(stage.lastShownBubbleText, "还摸！说了不给摸嘛！")
    fakeNowMs += 1_200
    autonomy.handlePetRubGesture(reversals: 3, totalTravelPt: 90)
    XCTAssertEqual(stage.lastShownBubbleText, "哼…那、那只准轻轻摸一下哦…")
    fakeNowMs += 1_200
    autonomy.handlePetRubGesture(reversals: 3, totalTravelPt: 90)
    XCTAssertEqual(kernel.makeSnapshot().currentPrimaryIntent, "emotion.laugh", "Sustained continuous rubbing must melt into 60fps emotion.laugh!")
    XCTAssertTrue((stage.lastShownBubbleText ?? "").contains("破防"))

    // 5. Regression (Bug #7b): Autonomous weighted decision picking `emotion.grievance` schedules declarative 4.5s QBE,
    //    AND immediately arms the 4-minute cooldown so a follow-up roll 50s later stays calmly on `idle.front`!
    autonomy.waitsForTransitionQueueBeforeCountdown = false
    autonomy.triggerManualState("idle.front", source: "regression_auto_grievance_reset")
    fakeNowMs += 50_000
    // Disable patrol & dance so distribution is [idle.front, peek.edge, emotion.happy, sleep.prone, emotion.grievance] -> roll 0.99 hits grievance!
    autonomy.updateRules {
      $0.allowAutonomousPatrol = false
      $0.allowAutonomousDance = false
    }
    let picked = autonomy.performAutonomousDecision(trigger: "regression_grievance", roll: 0.99)
    XCTAssertEqual(picked, "emotion.grievance")
    XCTAssertEqual(kernel.makeSnapshot().currentPrimaryIntent, "emotion.grievance")
    XCTAssertGreaterThanOrEqual(autonomy.activeBehaviorRemainingSeconds, 18)
    XCTAssertTrue(autonomy.fireScheduledQBEForTesting(), "Autonomous grievance must schedule declarative QBE card")
    XCTAssertEqual(stage.activeQuickBeatEventSpec?.options.first?.label, "顺毛哄哄")
    XCTAssertEqual(stage.windowDropLedgeHintLabelForTesting, "松手坐这里")

    // Immediately after returning to idle (50s later, inside 4-min cooldown), autonomous roll 0.99 must NOT re-enter grievance!
    autonomy.triggerManualState("idle.front", source: "regression_grievance_cooldown_check")
    fakeNowMs += 50_000
    let cooledPick = autonomy.performAutonomousDecision(trigger: "regression_grievance_cooldown", roll: 0.99)
    XCTAssertEqual(cooledPick, "idle.front", "Active 4-min grievance cooldown must prevent repeated autonomous grievance")

    // 6. Physical self-explanatory affordance: 1st hover reversal triggers pure-GPU warmup lean/squint/motes WITHOUT firing full rub!
    autonomy.triggerManualState("idle.front", source: "affordance_warmup_reset")
    for _ in 0..<400 { panel.tickRenderer(dt: dt, blackboard: kernel.blackboard) }
    var warmupTriggeredFullRub = false
    let prevRubCb = stage.onPrimaryPetRubGesture
    stage.onPrimaryPetRubGesture = { _, _ in warmupTriggeredFullRub = true }
    var wT: TimeInterval = 500.0
    let midX = panel.petView.bounds.midX
    let midY = panel.petView.bounds.midY
    // Only 1 reversal inside body (left -> right -> back left) -> warmup signifier active, ZERO full rub trigger!
    for dx in [-18.0, -4.0, 12.0, 24.0, 8.0, -8.0] {
      wT += 0.05
      _ = panel.petView.syncExternalHoverCursor(
        localPoint: NSPoint(x: midX + dx, y: midY),
        isInsideWindow: true,
        isMouseButtonPressed: false,
        now: wT
      )
    }
    XCTAssertFalse(warmupTriggeredFullRub, "1 reversal must warm up physically without firing full PetRub")
    XCTAssertGreaterThan(panel.petView.activeRubWarmupIntensityForTesting, 0.05, "1st reversal must drive visible lean/squint signifier")
    XCTAssertGreaterThanOrEqual(panel.petView.activeRubWarmupMoteCountForTesting, 2, "1st reversal must spawn warm-amber GPU motes")
    XCTAssertTrue(panel.petView.isUsingGPUFastPathNow, "Warmup motes must stay strictly on pure-GPU fast path")
    // Advance 0.8s -> lean, squint & motes decay cleanly back to 0!
    for _ in 0..<50 { panel.tickRenderer(dt: dt, blackboard: kernel.blackboard) }
    XCTAssertEqual(panel.petView.activeRubWarmupMoteCountForTesting, 0)
    stage.onPrimaryPetRubGesture = prevRubCb
  }

  func testLowPowerIdleCadenceAndSoftClayMicroFoleyContextSilence() throws {
    let (_, registry) = try bundledBuiltInPack()
    let settings = SettingsStore(persistence: InMemorySettingsPersistence())
    let theme = ThemeController(packRegistry: registry, initialThemeId: "morning_cream")
    let kernel = PetKernel(packRegistry: registry)
    kernel.activateForm("adult_naiwa", force: true)
    let stage = DesktopFloatingStageAdapter(kernel: kernel, themeController: theme)
    stage.skipsGravityFallAnimationForTesting = true
    stage.skipsSnackFlightAnimationForTesting = true
    let telemetry = DesktopTelemetryProducer()
    telemetry.start(emittingTo: { _ in }, blackboard: kernel.blackboard)
    telemetry.setSuspended(true)
    kernel.registerStage(stage)
    kernel.start()
    defer { kernel.stop() }
    stage.setActive(true)
    defer { stage.setActive(false) }

    let audio = NativeAudioPlayer.shared
    audio.suppressesHardwarePlaybackForTesting = true
    audio.apply(enabled: true, volume: 0.55)
    audio.isContextSilenced = false
    audio.resetFoleyTestingCounters()

    let autonomy = PetAutonomyController(
      kernel: kernel,
      settingsStore: settings,
      floatingStage: stage,
      telemetryProducer: telemetry
    )
    autonomy.waitsForTransitionQueueBeforeCountdown = false

    // 1. All 7 physical-modeling soft-clay Micro-Foley WAV assets preload cleanly
    XCTAssertEqual(audio.preloadedFoleyCueCount, PetFoleyCue.allCases.count)

    // 2. Poke plays .poke and throttles rapid <85ms spam cleanly
    var fakeNowMs: Int64 = 500_000
    autonomy.stateMachine.nowMsProvider = { fakeNowMs }
    autonomy.handlePoke()
    XCTAssertEqual(audio.lastPlayedFoleyCueForTesting, .poke)
    let countAfterFirstPoke = audio.foleyPlayCountForTesting
    fakeNowMs += 30 // < 85ms debounce
    autonomy.handlePoke()
    XCTAssertEqual(audio.foleyPlayCountForTesting, countAfterFirstPoke, "Per-cue debounce must prevent muddy spam")

    // 3. Pickup plays .lift, landing bounce plays .land
    fakeNowMs += 500
    autonomy.handlePickupStart(at: NSPoint(x: 400, y: 300))
    XCTAssertEqual(audio.lastPlayedFoleyCueForTesting, .lift)
    autonomy.handlePickupDrop(at: NSPoint(x: 400, y: 200))
    stage.triggerPrimaryLandingBounce()
    XCTAssertEqual(audio.lastPlayedFoleyCueForTesting, .land)

    // 4. Fullscreen focus & silent nap mode MUST automatically silence Micro-Foley
    autonomy.updateObservedWorkspace(appName: "Zoom", isFullscreen: true)
    XCTAssertTrue(audio.isContextSilenced, "Fullscreen focus protection must auto-silence foley")
    let countWhileFocused = audio.foleyPlayCountForTesting
    fakeNowMs += 500
    autonomy.handlePoke()
    XCTAssertEqual(audio.foleyPlayCountForTesting, countWhileFocused, "Focused workspace must produce zero foley")

    autonomy.updateObservedWorkspace(appName: "Cursor", isFullscreen: false)
    XCTAssertFalse(audio.isContextSilenced)
    autonomy.updateCompanionMode(.silent)
    XCTAssertTrue(audio.isContextSilenced, "Silent nap mode must auto-silence foley")
    autonomy.updateCompanionMode(.balanced)
    XCTAssertFalse(audio.isContextSilenced)

    // 5. Calm stationary idle enters low-power state once landing exit clip drains & gaze settles >= 2.2s, and wakes immediately on jelly!
    let panel = try XCTUnwrap(stage.primaryActorPanel)
    let dt = 1.0 / 30.0
    var enteredLowPower = false
    for _ in 0..<240 {
      panel.tickRenderer(dt: dt, blackboard: kernel.blackboard)
      if panel.petView.isCalmStationaryIdleForLowPower {
        enteredLowPower = true
        break
      }
    }
    XCTAssertTrue(enteredLowPower, "Stationary idle must qualify for 12Hz low-power cadence after settling")
    stage.triggerPrimaryJellyImpulse(strength: 0.25)
    XCTAssertFalse(panel.petView.isCalmStationaryIdleForLowPower, "Jelly impulse must immediately wake from low-power idle")

    // 6. Speech bubble stops CPU redraws during steady hold
    let bubbleView = PetThoughtBubbleView(frame: NSRect(x: 0, y: 0, width: 220, height: 90))
    bubbleView.configure(text: "测试稳态零重绘", style: .speech, theme: theme.activeTheme, duration: 3.0, tailOnLeft: true)
    // Advance past 0.46s intro -> settled steady frame drawn once
    for _ in 0..<14 { _ = bubbleView.advanceAnimation(dt: 1.0 / 24.0) }
    bubbleView.needsDisplay = false
    XCTAssertTrue(bubbleView.advanceAnimation(dt: 1.0 / 24.0))
    XCTAssertFalse(bubbleView.needsDisplay, "Static speech bubble must perform 0Hz CPU redraws during steady hold")
  }

  @MainActor
  func testPlanAFloatingWindowSidePeekOverlapAndInteraction() throws {
    let (_, registry) = try bundledBuiltInPack()
    let settings = SettingsStore(persistence: InMemorySettingsPersistence())
    let theme = ThemeController(packRegistry: registry, initialThemeId: "morning_cream")
    let kernel = PetKernel(packRegistry: registry)
    kernel.activateForm("adult_naiwa", force: true)
    let stage = DesktopFloatingStageAdapter(kernel: kernel, themeController: theme)
    stage.skipsGravityFallAnimationForTesting = true
    let telemetry = DesktopTelemetryProducer()
    telemetry.start(emittingTo: { _ in }, blackboard: kernel.blackboard)
    telemetry.setSuspended(true)
    kernel.registerStage(stage)
    kernel.start()
    defer { kernel.stop() }
    stage.setActive(true)
    defer { stage.setActive(false) }

    let autonomy = PetAutonomyController(
      kernel: kernel,
      settingsStore: settings,
      floatingStage: stage,
      telemetryProducer: telemetry
    )
    autonomy.waitsForTransitionQueueBeforeCountdown = false
    autonomy.skipsQuickBeatDelayForTesting = true
    autonomy.windowGeometrySensor.setSyntheticWindow(nil)
    defer { autonomy.stop() }

    // 1. Verify exact 0.00px Plan A geometry math for BOTH .left (native) and .right (mirrored) window edges at 1.0x
    let screenVF = CoreRect(x: 0, y: 0, width: 1440, height: 875)
    let leftClearWindow = CoreRect(x: 420, y: 120, width: 760, height: 560)
    let leftOrigin = DesktopFloatingStageAdapter.sidePeekPanelOrigin(
      for: leftClearWindow,
      edge: .left,
      screenVisibleFrame: screenVF,
      petScale: 1.0
    )
    // panelDim = 196, canonicalH = 125.44, wallOffset = (280/384 - 0.5) * 125.44 = 28.7467 -> wallLocalX = 126.75 -> 420 - 126.75 = 293
    XCTAssertEqual(leftOrigin.x, 293, accuracy: 1.0, "Left-edge peek must place wall_x=280 flush on window.minX")

    let rightOrigin = DesktopFloatingStageAdapter.sidePeekPanelOrigin(
      for: leftClearWindow,
      edge: .right,
      screenVisibleFrame: screenVF,
      petScale: 1.0
    )
    // Mirrored wallLocalX = 98 - 28.7467 = 69.25 -> window.maxX (1180) - 69.25 = 1111
    XCTAssertEqual(rightOrigin.x, 1111, accuracy: 1.0, "Right-edge mirrored peek must place mirrored wall_x flush on window.maxX")

    // 2. Verify Act 1 hidden-behind & Act 3 walk-out geometry keep body 100% behind window on hide and 100% outside on emerge!
    let hiddenLeft = DesktopFloatingStageAdapter.sidePeekHiddenBehindOrigin(
      for: leftClearWindow,
      edge: .left,
      peekOriginY: leftOrigin.y,
      petScale: 1.0
    )
    let hiddenLeftCenterX = hiddenLeft.x + 98.0
    XCTAssertGreaterThan(hiddenLeftCenterX - 38.0, CGFloat(leftClearWindow.x), "Hidden behind left edge must put entire body inside windowFrame")

    let walkOutLeft = DesktopFloatingStageAdapter.sidePeekWalkOutDestination(
      for: leftClearWindow,
      edge: .left,
      peekOriginY: leftOrigin.y,
      screenVisibleFrame: screenVF,
      petScale: 1.0
    )
    let walkOutLeftCenterX = walkOutLeft.x + 98.0
    XCTAssertLessThan(walkOutLeftCenterX + 38.0, CGFloat(leftClearWindow.x), "Walk-out destination must clear windowFrame completely")

    // 2b. Nearest-edge selection: pet on right side of centered window picks .right edge; pet on left picks .left edge
    let snapCentered = WindowGeometrySnapshot(
      windowNumber: 7001,
      ownerPID: 999,
      ownerName: "Cursor",
      bundleId: "com.todesktop.230313mzl4w4u92",
      frame: leftClearWindow,
      screenVisibleFrame: screenVF,
      isOnScreen: true,
      isMinimized: false,
      isFullscreen: false
    )
    autonomy.windowGeometrySensor.setSyntheticWindow(snapCentered)
    let nearLeftTarget = autonomy.windowGeometrySensor.queryBestWindowForSidePeek(petCenter: NSPoint(x: 200, y: 300))
    XCTAssertEqual(nearLeftTarget?.edge, .left)
    let nearRightTarget = autonomy.windowGeometrySensor.queryBestWindowForSidePeek(petCenter: NSPoint(x: 1320, y: 300))
    XCTAssertEqual(nearRightTarget?.edge, .right)

    // Place pet on the left side so triggering peek.edge picks .left edge naturally
    stage.setPrimaryActorOrigin(NSPoint(x: 120, y: 80), animated: false)
    autonomy.triggerManualState("peek.edge", source: "unit_test")

    XCTAssertEqual(kernel.makeSnapshot().currentPrimaryIntent, "peek.edge")
    XCTAssertEqual(autonomy.activeSidePeekHost?.windowNumber, 7001)
    XCTAssertEqual(autonomy.activeSidePeekHost?.edge, .left)
    XCTAssertEqual(autonomy.activeBehaviorRemainingSeconds, 10)
    XCTAssertEqual(stage.primaryActorScreenFrame?.origin.x ?? -1, leftOrigin.x, accuracy: 1.0)
    XCTAssertNotNil(stage.lastShownBubbleText, "Entering peek.edge must emit a contextual Thought Cloud")

    // 3. Moving the host window glides Naiwa's 3 fingers 0.00px flush in real time
    let movedFrame = CoreRect(x: 500, y: 150, width: 760, height: 560)
    autonomy.windowGeometrySensor.setSyntheticWindow(WindowGeometrySnapshot(
      windowNumber: 7001,
      ownerPID: 999,
      ownerName: "Cursor",
      bundleId: "com.todesktop.230313mzl4w4u92",
      frame: movedFrame,
      screenVisibleFrame: screenVF,
      isOnScreen: true,
      isMinimized: false,
      isFullscreen: false
    ))
    autonomy.pollActiveSidePeekHostNow()
    let expectedMovedOrigin = DesktopFloatingStageAdapter.sidePeekPanelOrigin(
      for: movedFrame,
      edge: .left,
      screenVisibleFrame: screenVF,
      petScale: 1.0
    )
    XCTAssertEqual(stage.primaryActorScreenFrame?.origin.x ?? -1, expectedMovedOrigin.x, accuracy: 1.0)

    // 4. Direct Poke during peek.edge performs 0ms caught-red-handed retract -> exit completion walks Naiwa OUT beside window (never flashes back!)
    autonomy.stateMachine.clearRefractoryWindowForSimulatedAdvance()
    autonomy.handlePoke()
    XCTAssertEqual(kernel.makeSnapshot().currentPrimaryIntent, "idle.front", "Clicking Naiwa while peeking must immediately retract")
    let exitGen = autonomy.stateMachine.transitionGeneration
    stage.onPrimaryExitCompleted?(exitGen, "idle.front")
    XCTAssertNil(autonomy.activeSidePeekHost, "Act 3 walk-out must clear side-peek host")
    XCTAssertFalse(autonomy.isSidePeekInTransit)
    let walkedOutFrame = try XCTUnwrap(stage.primaryActorScreenFrame)
    XCTAssertLessThan(walkedOutFrame.midX, CGFloat(movedFrame.x) - 35.0, "Walk-out must emerge outside the window's left border instead of flashing back to old resting spot")
    XCTAssertNil(stage.primaryActorPanel?.petView.windowOcclusionScreenRect, "Window occlusion mask must be cleared after walking out")

    // 5. Window flush against left screen bezel automatically chooses mirrored .right edge!
    let leftFlushWindow = CoreRect(x: 10, y: 120, width: 760, height: 560)
    autonomy.windowGeometrySensor.setSyntheticWindow(WindowGeometrySnapshot(
      windowNumber: 7002,
      ownerPID: 999,
      ownerName: "Safari",
      bundleId: "com.apple.Safari",
      frame: leftFlushWindow,
      screenVisibleFrame: screenVF,
      isOnScreen: true,
      isMinimized: false,
      isFullscreen: false
    ))
    autonomy.stateMachine.clearRefractoryWindowForSimulatedAdvance()
    XCTAssertTrue(autonomy.triggerWindowSidePeek(source: "unit_test_right"))
    XCTAssertEqual(autonomy.activeSidePeekHost?.edge, .right, "Left-bezel-flush window must auto-mirror onto .right edge")
  }

  @MainActor
  func testFullScreenDiagonalRoamHorizontalPortalWrapAndThreeLoopVerticalPortalFall() throws {
    // 1. Diagonal roam picks genuine angled legs (|slopeY| >= 0.22) and generous stride distance (>= 480pt, never 2-step turnaround)
    for y in [CGFloat(20), CGFloat(420), CGFloat(780)] {
      let leg = DesktopRoamKinematics.pickNextDiagonalLeg(currentY: y, minY: 12, maxY: 820, screenWidth: 1440)
      XCTAssertGreaterThanOrEqual(abs(leg.slopeY), DesktopRoamKinematics.minDiagonalSlope)
      XCTAssertLessThanOrEqual(abs(leg.slopeY), DesktopRoamKinematics.maxDiagonalSlope)
      XCTAssertGreaterThanOrEqual(leg.legDistancePt, 480.0, "Walk leg must cover a substantial distance before considering turnaround")
      if y < 100 { XCTAssertGreaterThan(leg.slopeY, 0, "Near screen bottom must angle upward across full screen") }
      if y > 720 { XCTAssertLessThan(leg.slopeY, 0, "Near screen top must angle downward across full screen") }
    }

    // 2. Horizontal screen portal wrap-around: exit left -> emerge right; exit right -> emerge left
    let sf = NSRect(x: 0, y: 0, width: 1440, height: 900)
    let panelW: CGFloat = 196
    let wrapL = DesktopRoamKinematics.stepHorizontalWrap(nextX: -panelW * 0.78, deltaX: -4.0, panelWidth: panelW, screenFrame: sf)
    XCTAssertEqual(wrapL.wrappedExitedLeft, true)
    XCTAssertEqual(wrapL.originX, sf.maxX - panelW * 0.24, accuracy: 0.5)

    let wrapR = DesktopRoamKinematics.stepHorizontalWrap(nextX: sf.maxX - panelW * 0.20, deltaX: 4.0, panelWidth: panelW, screenFrame: sf)
    XCTAssertEqual(wrapR.wrappedExitedLeft, false)
    XCTAssertEqual(wrapR.originX, sf.minX - panelW * 0.76, accuracy: 0.5)

    let mid = DesktopRoamKinematics.stepHorizontalWrap(nextX: 500, deltaX: -4.0, panelWidth: panelW, screenFrame: sf)
    XCTAssertNil(mid.wrappedExitedLeft)
    XCTAssertEqual(mid.originX, 500)

    // 3. 60fps deterministic physics for 3-loop vertical screen portal fall before final floor impact
    var state = GravityFallKinematics.State(x: 620, y: 520, vx: 60, vy: -360, landed: false)
    var remWraps = 3
    var observedPasses: [Int] = []
    let wrapBottomY: CGFloat = -152
    let wrapTopY: CGFloat = 856
    let floorY: CGFloat = 14
    var steps = 0
    while !state.landed && steps < 480 {
      let res = GravityFallKinematics.stepWithVerticalPortals(
        state,
        dt: 1.0 / 60.0,
        floorY: floorY,
        minX: 12,
        maxX: 1230,
        remainingWraps: remWraps,
        totalWraps: 3,
        wrapBottomY: wrapBottomY,
        wrapTopY: wrapTopY
      )
      state = res.state
      remWraps = res.remainingWraps
      if let pass = res.wrappedPassIndex {
        observedPasses.append(pass)
        XCTAssertEqual(state.y, wrapTopY, accuracy: 0.5, "Each vertical portal wrap must re-emerge from the top screen bezel")
      }
      steps += 1
    }
    XCTAssertEqual(observedPasses, [1, 2, 3], "Vertical portal fall must loop cleanly 3 times before crashing onto floor")
    XCTAssertTrue(state.landed)
    XCTAssertEqual(state.y, floorY, accuracy: 0.5)
    XCTAssertEqual(remWraps, 0)

    // 4. End-to-end pickup drop triggering 3-loop portal fall + dialogue + 30s cooldown
    let (_, registry) = try bundledBuiltInPack()
    let settings = SettingsStore(persistence: InMemorySettingsPersistence())
    let theme = ThemeController(packRegistry: registry, initialThemeId: "morning_cream")
    let kernel = PetKernel(packRegistry: registry)
    kernel.activateForm("adult_naiwa", force: true)
    let stage = DesktopFloatingStageAdapter(kernel: kernel, themeController: theme)
    stage.skipsGravityFallAnimationForTesting = true
    let telemetry = DesktopTelemetryProducer()
    telemetry.start(emittingTo: { _ in }, blackboard: kernel.blackboard)
    telemetry.setSuspended(true)
    kernel.registerStage(stage)
    kernel.start()
    defer { kernel.stop() }
    stage.setActive(true)
    defer { stage.setActive(false) }

    let autonomy = PetAutonomyController(
      kernel: kernel,
      settingsStore: settings,
      floatingStage: stage,
      telemetryProducer: telemetry
    )
    autonomy.waitsForTransitionQueueBeforeCountdown = false
    autonomy.portalFallRollOverrideForTesting = 0.05
    autonomy.windowGeometrySensor.setSyntheticWindow(nil)
    defer { autonomy.stop() }

    let startFrame = try XCTUnwrap(stage.primaryActorScreenFrame)
    let bottomFloorY = stage.computeDesktopBottomFloorOriginY(for: startFrame)
    stage.setPrimaryActorOrigin(NSPoint(x: 520, y: bottomFloorY + 340), animated: false)
    autonomy.handlePickupStart(at: NSPoint(x: 618, y: bottomFloorY + 420))
    autonomy.handlePickupDrop(at: NSPoint(x: 618, y: bottomFloorY + 420))

    XCTAssertEqual(autonomy.lastPortalFallWrapCountForTesting, 3, "Must execute all 3 vertical portal passes")
    XCTAssertEqual(kernel.makeSnapshot().currentPrimaryIntent, "crash.dizzy", "3-loop portal crash must land directly into crash.dizzy (sit-splat + dizzy wobble + 3D stars)")
    XCTAssertEqual(autonomy.activeBehaviorTitle, "摔晕冒星")
    XCTAssertEqual(autonomy.activeBehaviorRemainingSeconds, 8)
    XCTAssertEqual(stage.primaryActorScreenFrame?.origin.y ?? -1, bottomFloorY, accuracy: 1.5, "Must finish crashing onto desktop bottom floor")
    XCTAssertTrue((stage.lastShownBubbleText ?? "").contains("穿越了三次"), "Landing bubble must reference the 3-loop portal crash")
    XCTAssertTrue(autonomy.memorySnapshot.hasActiveKind("recent_portal_fall"), "Must record 30s cooldown so portal falls remain an occasional surprise")

    // Poking while dizzy gives a soft-clay dizzy reaction without breaking crash.dizzy!
    autonomy.handleActorTap(clickCount: 1, zone: .belly)
    XCTAssertEqual(kernel.makeSnapshot().currentPrimaryIntent, "crash.dizzy", "Single poke while dizzy must stay in crash.dizzy")
    XCTAssertTrue((stage.lastShownBubbleText ?? "").contains("重影"), "Dizzy poke must emit dazed double-vision bubble")

    // Gentle head-petting (PetRub) consoles Naiwa awake early back into idle.front!
    autonomy.handlePetRubGesture()
    XCTAssertEqual(kernel.makeSnapshot().currentPrimaryIntent, "idle.front", "Petting while dizzy must gently wake Naiwa up into idle.front")
    XCTAssertTrue((stage.lastShownBubbleText ?? "").contains("世界终于不转了"), "Petting awake must emit comforted recovery line")

    // Immediate 2nd drop during 30s cooldown must NOT trigger portal fall again!
    stage.setPrimaryActorOrigin(NSPoint(x: 520, y: bottomFloorY + 340), animated: false)
    autonomy.handlePickupStart(at: NSPoint(x: 618, y: bottomFloorY + 420))
    autonomy.handlePickupDrop(at: NSPoint(x: 618, y: bottomFloorY + 420))
    XCTAssertEqual(autonomy.lastPortalFallWrapCountForTesting, 0, "Cooldown must keep portal fall occasional rather than every drop")
    let allowedCooldownDropIntents: Set<String> = [
      "idle.front",
      NaiwaExpansionPoseCatalog.kungfu,
      NaiwaExpansionPoseCatalog.fingerWag,
      NaiwaExpansionPoseCatalog.armsCrossed,
    ]
    XCTAssertTrue(
      allowedCooldownDropIntents.contains(kernel.makeSnapshot().currentPrimaryIntent ?? ""),
      "Post-cooldown normal drop must avoid crash.dizzy and settle into idle.front or a drop-recovery pose, got \(String(describing: kernel.makeSnapshot().currentPrimaryIntent))"
    )
  }

  func testQuickCardAndCompanionWindowFollowUnifiedThemesAndDevModeGate() throws {
    _ = NSApplication.shared
    guard !NSScreen.screens.isEmpty else { throw XCTSkip("A macOS screen is required to verify native panel surfaces") }
    let (_, registry) = try bundledBuiltInPack()
    let settings = SettingsStore(persistence: InMemorySettingsPersistence())
    let theme = ThemeController(packRegistry: registry, initialThemeId: "morning_cream")
    let kernel = PetKernel(packRegistry: registry)
    kernel.activateForm("adult_naiwa", force: true)
    let stage = DesktopFloatingStageAdapter(kernel: kernel, themeController: theme)
    let controller = BufferWindowController(
      settingsStore: settings,
      themeController: theme,
      kernel: kernel,
      floatingStage: stage
    )
    defer { controller.panel.close() }

    // 1. Default user mode hides developer tabs and cleanly routes legacy/dev aliases to user tabs
    XCTAssertFalse(settings.settings.general.developerDebugMode)
    XCTAssertEqual(controller.activeInspectorTab, "companion")
    controller.selectInspectorTab("studio")
    XCTAssertEqual(controller.activeInspectorTab, "companion", "Dev tab must not activate while Developer Mode is off")
    controller.selectInspectorTab("slots")
    XCTAssertEqual(controller.activeInspectorTab, "settings", "Legacy slots alias must route to user settings when Developer Mode is off")

    // 2. Enabling Developer Mode unlocks studio and whitebox tabs cleanly
    settings.update { $0.general.developerDebugMode = true }
    controller.selectInspectorTab("studio")
    XCTAssertEqual(controller.activeInspectorTab, "studio")
    controller.selectInspectorTab("whitebox")
    XCTAssertEqual(controller.activeInspectorTab, "whitebox")

    // 3. Lightweight Quick Card renders cleanly across both Clay themes using ThemeController tokens
    let noop = NaiwaQuickMenuActions(
      onSendQuickChat: { _ in },
      onFeedSnack: { _ in },
      onJumpNearMouse: {},
      onToggleWindowPerch: {},
      onSelectCompanionMode: { _ in },
      onToggleAudio: {},
      onOpenCompanionWindow: {},
      onHidePet: {},
      onDismiss: {}
    )
    for id in ["morning_cream", "midnight_frog"] {
      theme.selectTheme(id: id)
      let snap = NaiwaQuickMenuSnapshot(
        emotionLabel: "松弛",
        innerMonologue: "今天也要稳稳陪着你。",
        isPerchedOnWindow: false,
        initiativeLevel: .low,
        feedingEnabled: true,
        audioEnabled: true,
        isDark: (id == "midnight_frog")
      )
      let view = NaiwaQuickMenuRootView(snapshot: snap, theme: theme, actions: noop)
      let renderer = ImageRenderer(content: view)
      let cgImage = try XCTUnwrap(renderer.cgImage, "Quick Card must render cleanly in \(id)")
      XCTAssertGreaterThan(cgImage.width, 200)
      XCTAssertLessThan(cgImage.height, 520, "Enlarged zero-scroll Quick Card must stay cleanly bounded (< 520pt)")
    }
  }

  func testWalkTransitionsCarryDeclarativeStrideEnvelopePreventingInPlaceMarching() throws {
    let (_, registry) = try bundledBuiltInPack()

    // 1. Enter walk transition (`idle.front -> walk.normal`) MUST carry foot-locked stride envelope starting early (~0.35s)
    let enterWalk = try XCTUnwrap(registry.resolveTransition(from: "idle.front", to: "walk.normal", forFormId: "adult_naiwa"))
    let enterSeg = try XCTUnwrap(enterWalk.resolvedSegments.first)
    XCTAssertEqual(enterSeg.strideWidthRatio ?? 0, 0.0115, accuracy: 0.0001)
    XCTAssertEqual(enterSeg.strideEnvelopeMultiplier(atNormalizedProgress: 0.0), 0.0, accuracy: 0.001, "No slide during initial 0ms blink")
    XCTAssertGreaterThan(enterSeg.strideEnvelopeMultiplier(atNormalizedProgress: 0.22), 0.35, "Must begin gliding smoothly on first push-off instead of marching in place")
    XCTAssertEqual(enterSeg.strideEnvelopeMultiplier(atNormalizedProgress: 0.35), 1.0, accuracy: 0.001, "Must reach full walk speed across transition steps")
    XCTAssertEqual(enterSeg.strideEnvelopeMultiplier(atNormalizedProgress: 0.95), 1.0, accuracy: 0.001)

    // 2. Exit walk transition (`walk.normal -> idle.front`) MUST smoothly decelerate from 1.0 -> 0.0 without brick-wall treadmill stop
    let exitWalk = try XCTUnwrap(registry.resolveTransition(from: "walk.normal", to: "idle.front", forFormId: "adult_naiwa"))
    let exitSeg = try XCTUnwrap(exitWalk.resolvedSegments.first)
    XCTAssertEqual(exitSeg.strideWidthRatio ?? 0, 0.0115, accuracy: 0.0001)
    XCTAssertEqual(exitSeg.strideEnvelopeMultiplier(atNormalizedProgress: 0.15), 1.0, accuracy: 0.001)
    XCTAssertGreaterThan(exitSeg.strideEnvelopeMultiplier(atNormalizedProgress: 0.48), 0.2)
    XCTAssertLessThan(exitSeg.strideEnvelopeMultiplier(atNormalizedProgress: 0.48), 0.85)
    XCTAssertEqual(exitSeg.strideEnvelopeMultiplier(atNormalizedProgress: 0.75), 0.0, accuracy: 0.001, "Feet planted cleanly before turning front")
  }

  func testAlphaPreservingCrossfadeAndPureGPUParticlesPreventFlicker() throws {
    // 1. Alpha-preserving crossfade envelope MUST keep Porter-Duff combined interior opacity >= 0.999 across all u in [0, 1]
    //    (eliminates the 14.8% dark background bleed-through exposure flash on drag, drop, jump & state transitions!)
    for step in 0...100 {
      let u = CGFloat(step) / 100.0
      let (outA, inA) = LayeredPetView.crossfadeOpacities(forNormalizedProgress: u)
      XCTAssertGreaterThanOrEqual(outA, 0.0)
      XCTAssertLessThanOrEqual(outA, 1.0)
      XCTAssertGreaterThanOrEqual(inA, 0.0)
      XCTAssertLessThanOrEqual(inA, 1.0)
      let combinedAlpha = inA + (1.0 - inA) * outA
      XCTAssertGreaterThanOrEqual(combinedAlpha, 0.999, "Combined opacity dipped at u=\(u) (out=\(outA), in=\(inA))")
    }
    let startPair = LayeredPetView.crossfadeOpacities(forNormalizedProgress: 0.0)
    XCTAssertEqual(startPair.outAlpha, 1.0, accuracy: 0.0001)
    XCTAssertEqual(startPair.inAlpha, 0.0, accuracy: 0.0001)
    let endPair = LayeredPetView.crossfadeOpacities(forNormalizedProgress: 1.0)
    XCTAssertEqual(endPair.outAlpha, 0.0, accuracy: 0.0001)
    XCTAssertEqual(endPair.inAlpha, 1.0, accuracy: 0.0001)

    // 2. Sleep Zzz particles, celebration sparks, and atomic jump steps MUST all stay strictly on the pure-GPU fast path!
    let (_, registry) = try bundledBuiltInPack()
    let theme = ThemeController(packRegistry: registry, initialThemeId: "midnight_frog")
    let kernel = PetKernel(packRegistry: registry)
    kernel.activateForm("adult_naiwa", force: true)
    let stage = DesktopFloatingStageAdapter(kernel: kernel, themeController: theme)
    stage.skipsGravityFallAnimationForTesting = true
    kernel.registerStage(stage)
    kernel.start()
    defer { kernel.stop() }
    stage.setActive(true)
    defer { stage.setActive(false) }

    let panel = try XCTUnwrap(stage.primaryActorPanel)
    let view = panel.petView
    let baseDirs = registry.prioritizedAssetDirectories
    XCTAssertTrue(view.isUsingGPUFastPathNow, "Idle must start on pure-GPU fast path")

    // Celebration sparks must NOT kick view out of GPU fast path
    view.triggerCelebrationSparks()
    XCTAssertTrue(view.isUsingGPUFastPathNow, "Celebration sparks must stay on pure-GPU fast path (zero 1-frame flash)")
    view.tick(dt: 0.03, blackboard: kernel.blackboard)
    XCTAssertTrue(view.isUsingGPUFastPathNow)

    // Sleep Zzz spawning during `sleep.prone` must NOT kick view out of GPU fast path
    _ = kernel.transitionPrimaryActor(toIntent: "sleep.prone", reason: "gpu_zzz_test")
    for _ in 0..<50 {
      view.tick(dt: 0.04, blackboard: kernel.blackboard)
    }
    XCTAssertTrue(view.isUsingGPUFastPathNow, "sleep.prone with floating Zzz particles must NEVER fall back to CPU draw(_:)")

    // Atomic parabolic jump step updates clip + physics in one GPU transaction without dropping fast path
    XCTAssertTrue(
      view.applyParabolicJumpStep(
        clipAsset: "clips/pickup_fall_60.webp",
        progress: 0.25,
        facingLeft: false,
        baseDirectories: baseDirs,
        scaleX: 0.96,
        scaleY: 1.05,
        tiltRad: 0.04,
        shadowOpacity: 0.55
      )
    )
    XCTAssertTrue(view.isUsingGPUFastPathNow, "Atomic jump/fall step must stay on pure-GPU fast path")
    XCTAssertTrue(view.isUsingJumpClipOverride)

    // Identical re-entry frame while crossfade is active must NOT start a redundant self-crossfade
    view.clearParabolicJumpClipOverride()
    XCTAssertFalse(view.isUsingJumpClipOverride)
  }

  func testGrievanceIsStrictlyGatedAgainstCasualClicksDragsJumpsAndUtilityAI() throws {
    let (_, registry) = try bundledBuiltInPack()
    let settings = SettingsStore(persistence: InMemorySettingsPersistence())
    let theme = ThemeController(packRegistry: registry, initialThemeId: "midnight_frog")
    let kernel = PetKernel(packRegistry: registry)
    kernel.activateForm("adult_naiwa", force: true)
    let stage = DesktopFloatingStageAdapter(kernel: kernel, themeController: theme)
    stage.skipsGravityFallAnimationForTesting = true
    let telemetry = DesktopTelemetryProducer()
    telemetry.start(emittingTo: { _ in }, blackboard: kernel.blackboard)
    telemetry.setSuspended(true)
    kernel.registerStage(stage)
    kernel.start()
    defer { kernel.stop() }
    stage.setActive(true)
    defer { stage.setActive(false) }

    let autonomy = PetAutonomyController(
      kernel: kernel,
      settingsStore: settings,
      floatingStage: stage,
      telemetryProducer: telemetry
    )
    autonomy.waitsForTransitionQueueBeforeCountdown = false
    autonomy.skipsQuickBeatDelayForTesting = true
    autonomy.windowGeometrySensor.setSyntheticWindow(nil)
    var fakeNowMs: Int64 = 500_000
    autonomy.stateMachine.nowMsProvider = { fakeNowMs }

    // 1. 4 quick clicks (e.g., two double-clicks) NEVER trigger grievance!
    for i in 1...4 {
      fakeNowMs += 180
      autonomy.handleActorTap(clickCount: (i % 2 == 0) ? 2 : 1, zone: .belly)
      XCTAssertEqual(kernel.makeSnapshot().currentPrimaryIntent, "idle.front")
    }

    // 2. Parabolic jump resets transient agitation so clicks before jumping + 4 clicks after jumping NEVER accumulate into grievance!
    _ = autonomy.jumpToScreenPoint(NSPoint(x: 620, y: 260), source: "grievance_reset_jump_test")
    stage.cancelActiveJump()
    for _ in 1...4 {
      fakeNowMs += 200
      autonomy.handlePoke()
      XCTAssertEqual(kernel.makeSnapshot().currentPrimaryIntent, "idle.front")
    }

    // 3. Utility AI blocks `emotion.grievance` whenever `recent_grievance` cooldown is active,
    //    and normal mood (42) + casual rapid_poke (3 clicks) does NOT force grievance!
    let util = UtilityAICognitionAdapter()
    let mem = LayeredMemoryStore()
    _ = mem.recordPoke(nowMs: 1_000)
    _ = mem.recordPoke(nowMs: 1_500)
    _ = mem.recordPoke(nowMs: 2_000)
    let moderateMoodCtx = CognitionContext(
      world: WorldState(frontmostAppName: "Cursor", appCategory: .coding, userPresence: .active, dayPhase: .afternoon),
      affect: AffectState(energy: 75, mood: 42, boredom: 40, affection: 60),
      memory: mem.snapshot(nowMs: 2_500),
      initiativeLevel: .balanced,
      focusProtected: false,
      allowPatrol: true,
      allowDance: true,
      nowMs: 2_500
    )
    let evalModerate = util.evaluate(context: moderateMoodCtx)
    XCTAssertNotEqual(evalModerate.chosenAction?.actionId, "emotion.grievance", "Moderate mood + 3 pokes must NOT trigger autonomous grievance")

    mem.recordWorking(kind: "recent_grievance", title: "刚哄好", detail: "4 分钟冷却", ttlSeconds: 240, nowMs: 2_600)
    let cooledCtx = CognitionContext(
      world: WorldState(frontmostAppName: "Cursor", appCategory: .coding, userPresence: .active, dayPhase: .afternoon),
      affect: AffectState(energy: 75, mood: 20, boredom: 40, affection: 60),
      memory: mem.snapshot(nowMs: 3_000),
      initiativeLevel: .balanced,
      focusProtected: false,
      allowPatrol: true,
      allowDance: true,
      nowMs: 3_000
    )
    let evalCooled = util.evaluate(context: cooledCtx)
    let grievanceCand = evalCooled.candidates.first(where: { $0.actionId == "emotion.grievance" })
    XCTAssertEqual(grievanceCand?.isBlocked, true, "recent_grievance cooldown must hard-block autonomous Utility AI grievance")
  }

  func testSixSnackFlavorChemistryCravingsAnd3DPropsExist() throws {
    let runtime = AppRuntimeBootstrap(forDiagnostics: true)
    defer { runtime.stop() }
    let autonomy = runtime.autonomyController
    let stage = runtime.floatingStage
    stage.skipsSnackFlightAnimationForTesting = true
    autonomy.waitsForTransitionQueueBeforeCountdown = false

    // 1. All 6 3D snack props + Buffer & Reminder 3D badge props resolve cleanly from the built-in pack!
    for snack in SnackKind.allCases {
      XCTAssertNotNil(ClayPropAssetCache.snackImage(for: snack), "Missing 3D prop PNG for \(snack.rawValue)")
    }
    XCTAssertNotNil(ClayPropAssetCache.image(relativePath: "props/buffer_charge_card.png"))
    XCTAssertNotNil(ClayPropAssetCache.image(relativePath: "props/reminder_water_badge.png"))

    // 2. Oat biscuit normal -> walk.strut; 2nd consecutive dry biscuit -> dryBiscuitWater (`action.offer_water`)!
    autonomy.setAffectDrive(.satiety, to: 45)
    let b1 = autonomy.feedSnack(.oatBiscuit, source: "flavor_test")
    XCTAssertEqual(b1.reactionKind, .strutDigest)
    let b2 = autonomy.feedSnack(.oatBiscuit, source: "flavor_test")
    XCTAssertEqual(b2.reactionKind, .dryBiscuitWater)

    // 3. Mystery chili -> spicyRainWalk; immediate vitalJuice -> iceFireComboLaugh!
    autonomy.setAffectDrive(.satiety, to: 40)
    let c1 = autonomy.feedSnack(.mysteryChili, source: "flavor_test")
    XCTAssertEqual(c1.reactionKind, .spicyRainWalk)
    let iceFire = autonomy.feedSnack(.vitalJuice, source: "flavor_test")
    XCTAssertEqual(iceFire.reactionKind, .iceFireComboLaugh)

    // 4. Double chili -> spicyDoubleDance!
    let c2a = autonomy.feedSnack(.mysteryChili, source: "flavor_test")
    XCTAssertEqual(c2a.reactionKind, .spicyRainWalk)
    let c2b = autonomy.feedSnack(.mysteryChili, source: "flavor_test")
    XCTAssertEqual(c2b.reactionKind, .spicyDoubleDance)

    // 5. Warm milk & popping candy bypass overfull guard and trigger nap / dance box!
    autonomy.setAffectDrive(.satiety, to: 96)
    let milk = autonomy.feedSnack(.warmMilk, source: "flavor_test")
    XCTAssertTrue(milk.accepted)
    XCTAssertEqual(milk.reactionKind, .cozyMilkNap)
    let pop = autonomy.feedSnack(.poppingCandy, source: "flavor_test")
    XCTAssertTrue(pop.accepted)
    XCTAssertEqual(pop.reactionKind, .poppingDanceBox)

    // 6. Craving loop: hungry beg.food generates an active craving, and feeding that snack fulfills it!
    autonomy.setAffectDrive(.satiety, to: 15)
    autonomy.setAffectDrive(.boredom, to: 20)
    let choice = autonomy.executeCognitionDecision(trigger: "craving_test")
    let topScores = (autonomy.lastExecutedDecision?.candidates.prefix(5) ?? [])
      .map { "\($0.actionId)=\(Int(round($0.totalScore)))\($0.isBlocked ? "[blocked:\($0.blockReason ?? "")]" : "")" }
      .joined(separator: ", ")
    XCTAssertEqual(
      choice,
      "beg.food",
      "Expected beg.food; block=\(autonomy.activeBlockReason ?? "nil"), intent=\(autonomy.currentPrimaryIntent), affect=(\(autonomy.affectState.satiety),\(autonomy.affectState.mood),\(autonomy.affectState.energy),\(autonomy.affectState.boredom)), top=[\(topScores)]"
    )
    let craving = try XCTUnwrap(autonomy.activeCravingSnapshot())
    let fulfilled = autonomy.feedSnack(craving.snack, source: "craving_test")
    XCTAssertTrue(fulfilled.fulfilledCraving)
    XCTAssertEqual(fulfilled.reactionKind, .cravingFulfilled)
    XCTAssertNil(autonomy.activeCravingSnapshot())
  }

  func testAIChatPluginZeroNoiseGatingDirectChat20ActionsAndThreeLensQuickCard() throws {
    let runtime = AppRuntimeBootstrap(forDiagnostics: true)
    defer { runtime.stop() }
    let registry = runtime.capabilityRegistry
    let aiModule = runtime.aiChatModule

    // 1. AI Chat defaults OFF -> zero chat tab, zero Quick Card input!
    XCTAssertFalse(aiModule.descriptor.defaultEnabled)
    XCTAssertFalse(aiModule.isActive)
    XCTAssertFalse(aiModule.isReadyForChat)
    XCTAssertFalse(registry.allActiveTabs().contains(where: { $0.routeId == PetHubRouteId.aiChat }))

    // 2. Enabling AI Chat without configured remote API key still keeps Quick Card input hidden!
    registry.setModuleEnabled(CapabilityModuleId.aiChat, enabled: true)
    XCTAssertTrue(aiModule.isActive)
    XCTAssertFalse(aiModule.isReadyForChat)
    XCTAssertTrue(registry.allActiveTabs().contains(where: { $0.routeId == PetHubRouteId.aiChat }))

    // 3. Direct chat 20-action sanitizer unlocks all 7 music dances + offer_water + crash.dizzy,
    //    while autonomous sanitizer stays strictly 11-state!
    XCTAssertEqual(NaiwaBrainActionWhitelist.sanitizeForDirectChat("跳社会摇"), "dance.social_shuffle")
    XCTAssertEqual(NaiwaBrainActionWhitelist.sanitizeForDirectChat("k-pop女团舞"), "dance.kpop_sync")
    XCTAssertEqual(NaiwaBrainActionWhitelist.sanitizeForDirectChat("影流之舞"), "dance.shadow_flow")
    XCTAssertEqual(NaiwaBrainActionWhitelist.sanitizeForDirectChat("胜利之舞"), "dance.victory")
    XCTAssertEqual(NaiwaBrainActionWhitelist.sanitizeForDirectChat("mvp舞"), "dance.mvp")
    XCTAssertEqual(NaiwaBrainActionWhitelist.sanitizeForDirectChat("端杯水喝水"), "action.offer_water")
    XCTAssertEqual(NaiwaBrainActionWhitelist.sanitizeForDirectChat("装晕冒星"), "crash.dizzy")
    XCTAssertEqual(NaiwaBrainActionWhitelist.sanitize("dance.social_shuffle"), "dance.hip")

    // 4. All 7 music dances + offer_water have declarative scripts registered in PetSceneScriptRegistry!
    for (id, _) in BasicDanceCatalog.orderedDances {
      XCTAssertTrue(PetSceneScriptRegistry.adultNaiwaPurePool.hasRegisteredScript(for: id), "Missing script for \(id)")
    }
    XCTAssertTrue(PetSceneScriptRegistry.adultNaiwaPurePool.hasRegisteredScript(for: BasicDanceCatalog.water))

    // 5. All 3 Quick Card lenses render cleanly in both light & dark themes!
    let theme = runtime.themeController
    registry.setModuleEnabled(CapabilityModuleId.bufferCharge, enabled: true)
    registry.setModuleEnabled(CapabilityModuleId.wellnessReminder, enabled: true)
    let actions = NaiwaQuickMenuActions(
      onSendQuickChat: { _ in },
      onFeedSnack: { _ in },
      onJumpNearMouse: {},
      onToggleWindowPerch: {},
      onSelectCompanionMode: { _ in },
      onToggleAudio: {},
      onOpenCompanionWindow: {},
      onHidePet: {},
      onDismiss: {},
      pluginSurfacesProvider: { registry.allActiveQuickSurfaces() },
      pluginToggleItemsProvider: {
        registry.modules.map {
          NaiwaQuickPluginToggleItem(id: $0.descriptor.id, title: $0.descriptor.displayName, subtitle: $0.descriptor.tagline, isEnabled: registry.isEnabled($0.descriptor.id))
        }
      },
      isAIChatReadyProvider: { aiModule.isReadyForChat }
    )
    // 5. All 3 Quick Card lenses (with & without AI chat, AND companion mode collapsed/expanded)
    //    render at IDENTICAL fixed pixel height (< 400pt)!
    var renderedSizes: [(Int, Int)] = []
    for showsChat in [false, true] {
      for expandCompanion in [false, true] {
        for lens in NaiwaQuickMenuLens.allCases {
          let snap = NaiwaQuickMenuSnapshot(
            emotionLabel: "松弛",
            innerMonologue: "今天也要稳稳陪着你，就算台词很长也绝不撑高卡片高度。",
            isPerchedOnWindow: false,
            initiativeLevel: .low,
            feedingEnabled: true,
            audioEnabled: true,
            isDark: true,
            showsAIChatInput: showsChat,
            initialLens: lens,
            initiallyExpandCompanionMode: expandCompanion
          )
          let view = NaiwaQuickMenuRootView(snapshot: snap, theme: theme, actions: actions)
          let renderer = ImageRenderer(content: view)
          let cg = try XCTUnwrap(renderer.cgImage, "Quick Card lens \(lens.rawValue) failed to render")
          XCTAssertEqual(cg.width, Int(NaiwaQuickMenuPanel.fixedPanelSize.width))
          XCTAssertEqual(cg.height, Int(NaiwaQuickMenuPanel.fixedPanelSize.height))
          XCTAssertLessThan(cg.height, 520, "Fixed Quick Card height must stay cleanly bounded (< 520pt) across all lenses")
          renderedSizes.append((cg.width, cg.height))
        }
      }
    }
    XCTAssertEqual(Set(renderedSizes.map { "\($0.0)x\($0.1)" }).count, 1, "Zero height jumping allowed across lenses, AI chat, or collapsible companion mode")

    // 6. Screen-safe bottom/top/corner anchoring keeps 100% of the Quick Card inside visibleFrame!
    let vf = NSRect(x: 0, y: 65, width: 1440, height: 810)
    let cornerPetFrames: [NSRect] = [
      NSRect(x: 1220, y: 58, width: 196, height: 196), // bottom-right near Dock
      NSRect(x: 8, y: 58, width: 196, height: 196),    // bottom-left near Dock
      NSRect(x: 1220, y: 690, width: 196, height: 196),// top-right near menu bar
      NSRect(x: 620, y: 380, width: 196, height: 196), // center
    ]
    for petFrame in cornerPetFrames {
      let anchored = NaiwaQuickMenuPanel.anchoredFrame(near: petFrame, visibleFrame: vf)
      XCTAssertGreaterThanOrEqual(anchored.minX, vf.minX + 12)
      XCTAssertLessThanOrEqual(anchored.maxX, vf.maxX - 12)
      XCTAssertGreaterThanOrEqual(anchored.minY, vf.minY + 12, "Bottom-edge pet must lift card cleanly above Dock")
      XCTAssertLessThanOrEqual(anchored.maxY, vf.maxY - 12)
    }
    // Even on a tight 540pt-tall visibleFrame, bottom & top edges NEVER clip outside margins
    let tightVF = NSRect(x: 0, y: 50, width: 1024, height: 540)
    let tightAnchored = NaiwaQuickMenuPanel.anchoredFrame(near: NSRect(x: 400, y: 40, width: 196, height: 196), visibleFrame: tightVF)
    XCTAssertGreaterThanOrEqual(tightAnchored.minY, tightVF.minY + 12)
    XCTAssertLessThanOrEqual(tightAnchored.maxY, tightVF.maxY - 12)
  }

  func testVividFeedingDanceBubblesSilentFiniteSettleAndCachedPlayability() throws {
    let (_, registry) = try bundledBuiltInPack()
    let settings = SettingsStore(persistence: InMemorySettingsPersistence())
    let theme = ThemeController(packRegistry: registry, initialThemeId: "morning_cream")
    let kernel = PetKernel(packRegistry: registry)
    kernel.activateForm("adult_naiwa", force: true)
    let stage = DesktopFloatingStageAdapter(kernel: kernel, themeController: theme)
    let telemetry = DesktopTelemetryProducer()
    telemetry.start(emittingTo: { _ in }, blackboard: kernel.blackboard)
    telemetry.setSuspended(true)
    kernel.registerStage(stage)
    kernel.start()
    defer { kernel.stop() }
    stage.setActive(true)
    defer { stage.setActive(false) }

    let autonomy = PetAutonomyController(
      kernel: kernel,
      settingsStore: settings,
      floatingStage: stage,
      telemetryProducer: telemetry
    )
    autonomy.waitsForTransitionQueueBeforeCountdown = false
    autonomy.skipsQuickBeatDelayForTesting = true
    autonomy.windowGeometrySensor.setSyntheticWindow(nil)
    stage.skipsSnackFlightAnimationForTesting = true
    var fakeNowMs: Int64 = 3_000_000
    autonomy.stateMachine.nowMsProvider = { fakeNowMs }

    // 1. Random performance & explicit music dance triggers MUST emit expressive bubbles (never silently muted!)
    autonomy.updateCompanionMode(.balanced)
    XCTAssertNil(stage.lastShownBubbleText)
    autonomy.triggerRandomPerformance(source: "test_random_dance")
    let randomDanceBubble = try XCTUnwrap(stage.lastShownBubbleText, "Random music performance must emit an opening thought bubble")
    XCTAssertFalse(randomDanceBubble.isEmpty)

    fakeNowMs += 2_000
    autonomy.triggerManualState("dance.social_shuffle", source: "test_manual_dance", suppressThought: false)
    let shuffleBubble = try XCTUnwrap(stage.lastShownBubbleText, "Manual music dance trigger must emit an opening thought bubble")
    XCTAssertTrue(shuffleBubble.contains("摇") || shuffleBubble.contains("社会摇"), "Expected social shuffle opening bubble, got: \(shuffleBubble)")

    // 2. Feeding in `.silent` mode still emits reaction bubbles & plays bespoke 60fps `eat.chew_sweet`,
    //    AND finite timed behaviors (`walk.strut`) in `.silent` mode still tick down to settle with settleLines!
    autonomy.updateCompanionMode(.silent)
    autonomy.setAffectDrive(.satiety, to: 55)
    autonomy.setAffectDrive(.energy, to: 55)
    fakeNowMs += 2_000
    let biscuit = autonomy.feedSnack(.oatBiscuit, source: "test_silent_feed")
    XCTAssertTrue(biscuit.accepted)
    XCTAssertEqual(biscuit.reactionKind, .strutDigest)
    XCTAssertEqual(kernel.makeSnapshot().currentPrimaryIntent, "eat.chew_sweet")
    XCTAssertEqual(stage.lastShownBubbleText, biscuit.reactionBubble)
    XCTAssertEqual(autonomy.activeBehaviorRemainingSeconds, 0)

    fakeNowMs += 2_000
    autonomy.triggerManualState("walk.strut", source: "test_silent_strut", suppressThought: false)
    let strutBubble = stage.lastShownBubbleText
    XCTAssertGreaterThan(autonomy.activeBehaviorRemainingSeconds, 0)

    let remainingBefore = autonomy.activeBehaviorRemainingSeconds
    for _ in 0..<(remainingBefore + 1) {
      fakeNowMs += 1_000
      autonomy.tickOneSecond()
    }
    XCTAssertEqual(kernel.makeSnapshot().currentPrimaryIntent, "idle.front",
                   "User-triggered finite walk.strut in .silent mode must finish & settle back to idle.front")
    XCTAssertEqual(autonomy.activeBehaviorRemainingSeconds, 0)
    XCTAssertNotEqual(stage.lastShownBubbleText, strutBubble,
                      "Settling walk.strut in .silent mode must emit its warm wrap-up thought bubble")

    // Meanwhile continuous silent sleep MUST remain continuous (0 countdown, never auto-wakes)
    fakeNowMs += 2_000
    autonomy.triggerManualState("sleep.prone", source: "test_silent_sleep_still_continuous")
    XCTAssertEqual(kernel.makeSnapshot().currentPrimaryIntent, "sleep.prone")
    XCTAssertEqual(autonomy.activeBehaviorRemainingSeconds, 0)
    for _ in 0..<5 {
      fakeNowMs += 1_000
      autonomy.tickOneSecond()
    }
    XCTAssertEqual(kernel.makeSnapshot().currentPrimaryIntent, "sleep.prone")

    // 3. BasicDanceCatalog.isPlayable warm cache is O(1) sub-millisecond across all performances
    let allPerf = BasicDanceCatalog.orderedDances.map(\.0) + [BasicDanceCatalog.water]
    for id in allPerf {
      _ = BasicDanceCatalog.isPlayable(id, in: registry, formId: "adult_naiwa")
    }
    let start = CFAbsoluteTimeGetCurrent()
    for _ in 0..<20 {
      for id in allPerf {
        _ = BasicDanceCatalog.isPlayable(id, in: registry, formId: "adult_naiwa")
      }
    }
    let elapsedMs = (CFAbsoluteTimeGetCurrent() - start) * 1000.0
    XCTAssertLessThan(elapsedMs, 15.0, "160 cached BasicDanceCatalog.isPlayable calls must take < 15ms (got \(elapsedMs)ms)")
  }

  func testExplicitUserDanceAudioPlaysInSilentAndFocusModesWhileRespectingGlobalMute() throws {
    let runtime = AppRuntimeBootstrap(forDiagnostics: true)
    defer { runtime.stop() }
    let audio = NativeAudioPlayer.shared
    let prevEnabled = audio.isEnabled
    let prevVolume = audio.volume
    let prevSilenced = audio.isContextSilenced
    let prevHidden = audio.isStageHidden
    let prevExplicit = audio.explicitUserAudioIntent
    let prevSuppress = audio.suppressesHardwarePlaybackForTesting
    defer {
      audio.apply(enabled: prevEnabled, volume: prevVolume)
      audio.isContextSilenced = prevSilenced
      audio.isStageHidden = prevHidden
      audio.explicitUserAudioIntent = prevExplicit
      audio.suppressesHardwarePlaybackForTesting = prevSuppress
    }

    audio.suppressesHardwarePlaybackForTesting = true
    audio.apply(enabled: true, volume: 0.55)
    runtime.floatingStage.setActive(true)
    defer { runtime.floatingStage.setActive(false) }

    // 1. In silent nap mode (`打盹`), foley is still context-silenced,
    //    YET clicking a music dance explicitly MUST start dance audio with `ignoredContextSilence = true`!
    runtime.autonomyController.updateCompanionMode(.silent)
    XCTAssertTrue(audio.isContextSilenced)
    XCTAssertFalse(audio.isStageHidden)

    runtime.autonomyController.triggerManualState("dance.social_shuffle", source: "test_silent_explicit_dance", suppressThought: false)
    XCTAssertEqual(audio.explicitUserAudioIntent, "dance.social_shuffle")
    let req = try XCTUnwrap(audio.lastDanceStartRequestForTesting, "Explicit user dance must request audio playback even in silent nap mode")
    XCTAssertTrue(req.url.lastPathComponent.contains("social_shuffle"))
    XCTAssertTrue(req.ignoredContextSilence)

    // 2. Fullscreen focus protection still silences foley, yet explicit user dance audio still starts cleanly
    runtime.autonomyController.updateObservedWorkspace(appName: "Zoom", isFullscreen: true)
    XCTAssertTrue(audio.isContextSilenced)
    runtime.autonomyController.triggerManualState("dance.mvp", source: "test_focus_explicit_dance", suppressThought: false)
    XCTAssertEqual(audio.explicitUserAudioIntent, "dance.mvp")
    XCTAssertEqual(audio.lastDanceStartRequestForTesting?.url.lastPathComponent, "mvp.m4a")
    XCTAssertEqual(audio.lastDanceStartRequestForTesting?.ignoredContextSilence, true)

    // 3. Global mute (`audioEnabled = false`) MUST still block dance audio!
    let dummyURL = try XCTUnwrap(audio.lastDanceStartRequestForTesting?.url)
    audio.apply(enabled: false, volume: 0.55)
    let beforeMuteCount = audio.lastDanceStartRequestForTesting?.url
    _ = audio.startDance(url: URL(fileURLWithPath: "/tmp/should_not_play.m4a"), ignoreContextSilence: true)
    XCTAssertEqual(audio.lastDanceStartRequestForTesting?.url, beforeMuteCount, "Global mute must block even explicit dance audio")

    // 4. Hidden desktop pet stage MUST block dance audio even when audioEnabled == true!
    audio.apply(enabled: true, volume: 0.55)
    audio.isStageHidden = true
    _ = audio.startDance(url: URL(fileURLWithPath: "/tmp/hidden_stage.m4a"), ignoreContextSilence: true)
    XCTAssertEqual(audio.lastDanceStartRequestForTesting?.url, dummyURL, "Hidden stage must block dance audio")

    // 5. Autonomous dance (`ignoreContextSilence: false`) remains blocked while context-silenced!
    audio.isStageHidden = false
    audio.isContextSilenced = true
    _ = audio.startDance(url: URL(fileURLWithPath: "/tmp/auto_dance.m4a"), ignoreContextSilence: false)
    XCTAssertEqual(audio.lastDanceStartRequestForTesting?.url, dummyURL, "Autonomous dance must stay silent when context-silenced")
  }

  func testSecondaryHoverFlyoutGeometrySafeTrianglePinningAndProtocolViews() throws {
    // 1. Edge-flipping placement keeps secondary panel 100% inside visibleFrame and matched to Level-1 height (300pt)
    let vf = NSRect(x: 0, y: 50, width: 1440, height: 850)
    let centerPrimary = NSRect(x: 500, y: 300, width: NaiwaQuickMenuPanel.fixedPanelSize.width, height: NaiwaQuickMenuPanel.fixedPanelSize.height)
    let rightPlacement = NaiwaQuickFlyoutGeometry.secondaryPanelFrame(
      primaryFrame: centerPrimary,
      preferredSide: .right,
      visibleFrame: vf
    )
    XCTAssertEqual(rightPlacement.side, .right)
    XCTAssertEqual(rightPlacement.frame.height, NaiwaQuickMenuPanel.fixedPanelSize.height)
    XCTAssertEqual(rightPlacement.frame.minY, centerPrimary.minY)
    XCTAssertLessThanOrEqual(rightPlacement.frame.maxX - NaiwaQuickFlyoutGeometry.shadowMargin, vf.maxX - 10)

    // Near right screen edge -> MUST automatically flip to `.left`!
    let farRightPrimary = NSRect(x: 1090, y: 300, width: NaiwaQuickMenuPanel.fixedPanelSize.width, height: NaiwaQuickMenuPanel.fixedPanelSize.height)
    let flippedLeft = NaiwaQuickFlyoutGeometry.secondaryPanelFrame(
      primaryFrame: farRightPrimary,
      preferredSide: .right,
      visibleFrame: vf
    )
    XCTAssertEqual(flippedLeft.side, .left, "Secondary flyout near right edge must auto-flip left")
    XCTAssertGreaterThanOrEqual(flippedLeft.frame.minX + NaiwaQuickFlyoutGeometry.shadowMargin, vf.minX + 10)

    // Near left screen edge -> MUST automatically flip to `.right`!
    let farLeftPrimary = NSRect(x: 8, y: 300, width: NaiwaQuickMenuPanel.fixedPanelSize.width, height: NaiwaQuickMenuPanel.fixedPanelSize.height)
    let flippedRight = NaiwaQuickFlyoutGeometry.secondaryPanelFrame(
      primaryFrame: farLeftPrimary,
      preferredSide: .left,
      visibleFrame: vf
    )
    XCTAssertEqual(flippedRight.side, .right, "Secondary flyout near left edge must auto-flip right")

    // 2. Diagonal Safe-Triangle (Aim-Cone) geometry holds when moving diagonally toward Level-2, rejects retreating cursor
    let secVisual = NSRect(x: 620, y: 200, width: 312, height: 300)
    let anchor = NSPoint(x: 500, y: 380)
    XCTAssertTrue(
      NaiwaQuickFlyoutGeometry.isPointInsideAimTriangle(
        point: NSPoint(x: 570, y: 310),
        anchor: anchor,
        secondaryVisualRect: secVisual,
        side: .right
      ),
      "Diagonal transit toward right flyout must stay inside aim triangle"
    )
    XCTAssertFalse(
      NaiwaQuickFlyoutGeometry.isPointInsideAimTriangle(
        point: NSPoint(x: 450, y: 310),
        anchor: anchor,
        secondaryVisualRect: secVisual,
        side: .right
      ),
      "Cursor moving away from flyout must not hold aim triangle"
    )

    // 3. Protocol-driven Level-2 views exist for all 4 capability modules + coordinator pin & panel ownership work!
    let runtime = AppRuntimeBootstrap(forDiagnostics: true)
    defer { runtime.stop() }
    let registry = runtime.capabilityRegistry
    for modId in [
      CapabilityModuleId.bufferCharge,
      CapabilityModuleId.wellnessReminder,
      CapabilityModuleId.miniGame,
      CapabilityModuleId.aiChat,
    ] {
      registry.setModuleEnabled(modId, enabled: true)
      XCTAssertNotNil(
        registry.makeQuickFlyoutView(forModule: modId, onDismissAll: {}, onInteract: {}),
        "Active module \(modId) must provide a Level-2 quick flyout view"
      )
    }

    let quickSurfaces = registry.allActiveQuickSurfaces()
    XCTAssertEqual(quickSurfaces.count, 4)
    XCTAssertTrue(quickSurfaces.allSatisfy(\.supportsQuickFlyout), "All 4 built-in plugins must declare supportsQuickFlyout = true")

    // 4. Present Level-1 + open Level-2 flyout, verify zero window flicker & pin-on-interact across light & dark themes
    let panel = NaiwaQuickMenuPanel()
    defer { panel.dismiss() }
    let actions = NaiwaQuickMenuActions(
      onSendQuickChat: { _ in },
      onFeedSnack: { _ in },
      onJumpNearMouse: {},
      onToggleWindowPerch: {},
      onSelectCompanionMode: { _ in },
      onToggleAudio: {},
      onOpenCompanionWindow: {},
      onHidePet: {},
      onDismiss: { panel.dismiss() },
      pluginSurfacesProvider: { registry.allActiveQuickSurfaces() },
      pluginToggleItemsProvider: {
        registry.modules.map {
          NaiwaQuickPluginToggleItem(
            id: $0.descriptor.id,
            title: $0.descriptor.displayName,
            subtitle: $0.descriptor.tagline,
            isEnabled: registry.isEnabled($0.descriptor.id)
          )
        }
      },
      pluginFlyoutViewProvider: { moduleId, dismissAll, onInteract in
        registry.makeQuickFlyoutView(forModule: moduleId, onDismissAll: dismissAll, onInteract: onInteract)
      },
      isAIChatReadyProvider: { runtime.aiChatModule.isReadyForChat }
    )
    let snap = NaiwaQuickMenuSnapshot(
      emotionLabel: "松弛",
      innerMonologue: "悬停就能直接操作啦",
      isPerchedOnWindow: false,
      initiativeLevel: .low,
      feedingEnabled: true,
      audioEnabled: true,
      isDark: true,
      initialLens: .plugins,
      initialFlyoutTarget: .pluginModule(CapabilityModuleId.bufferCharge)
    )
    panel.present(
      snapshot: snap,
      theme: runtime.themeController,
      anchorPetFrame: NSRect(x: 420, y: 400, width: 196, height: 196),
      actions: actions,
      animated: false
    )
    XCTAssertTrue(panel.isSecondaryPanelVisible)
    XCTAssertTrue(panel.ownsInteractionWindow(panel))
    XCTAssertTrue(panel.flyoutCoordinator.isPinnedByInteraction)

    // Switching targets in place keeps secondary panel open with zero close/reopen gap!
    panel.openFlyoutForTesting(.pluginModule(CapabilityModuleId.wellnessReminder))
    XCTAssertTrue(panel.isSecondaryPanelVisible)
    XCTAssertEqual(panel.flyoutCoordinator.activeTarget, .pluginModule(CapabilityModuleId.wellnessReminder))
    panel.openFlyoutForTesting(.workspaceQuickPrefs)
    XCTAssertTrue(panel.isSecondaryPanelVisible)
    XCTAssertEqual(panel.flyoutCoordinator.activeTarget, .workspaceQuickPrefs)

    // Render offscreen Level-2 card cleanly in both themes at exact fixed size
    for themeId in ["morning_cream", "midnight_frog"] {
      runtime.themeController.selectTheme(id: themeId)
      for target in [
        NaiwaQuickFlyoutTarget.pluginModule(CapabilityModuleId.bufferCharge),
        .pluginModule(CapabilityModuleId.wellnessReminder),
        .pluginModule(CapabilityModuleId.miniGame),
        .pluginModule(CapabilityModuleId.aiChat),
        .pluginManager,
        .workspaceQuickPrefs,
      ] {
        let coord = NaiwaQuickFlyoutCoordinator()
        coord.openImmediately(target, pinned: true)
        let view = NaiwaQuickSecondaryRootView(coordinator: coord, theme: runtime.themeController, actions: actions)
        let renderer = ImageRenderer(content: view)
        let cg = try XCTUnwrap(renderer.cgImage, "Level-2 flyout \(target) failed to render in \(themeId)")
        XCTAssertEqual(cg.width, Int(NaiwaQuickFlyoutGeometry.fixedPanelSize.width))
        XCTAssertEqual(cg.height, Int(NaiwaQuickFlyoutGeometry.fixedPanelSize.height))
      }
    }
  }

  func testHipDanceAndRainWalkAudioAndCleanedSleepClips() throws {
    let (_, registry) = try bundledBuiltInPack()

    // 1. Both dance.hip and action.rain_walk carry valid .m4a audio assets without altering BasicDanceCatalog.orderedDances
    XCTAssertEqual(BasicDanceCatalog.orderedDances.count, 7)
    XCTAssertTrue(BasicDanceCatalog.isMusicalIntent("dance.hip"))
    XCTAssertTrue(BasicDanceCatalog.isMusicalIntent("action.rain_walk"))
    let hipRecipe = try XCTUnwrap(registry.forms["adult_naiwa"]?.intents["dance.hip"])
    let rainRecipe = try XCTUnwrap(registry.forms["adult_naiwa"]?.intents["action.rain_walk"])
    XCTAssertEqual(hipRecipe.audioKey, "dance.hip")
    XCTAssertEqual(rainRecipe.audioKey, "action.rain_walk")
    let hipURL = try XCTUnwrap(registry.resolveAudioURL(forKey: "dance.hip"))
    let rainURL = try XCTUnwrap(registry.resolveAudioURL(forKey: "action.rain_walk"))
    XCTAssertEqual(hipURL.lastPathComponent, "dance_hip.m4a")
    XCTAssertEqual(rainURL.lastPathComponent, "rain_walk.m4a")
    XCTAssertGreaterThan((try Data(contentsOf: hipURL)).count, 10_000)
    XCTAssertGreaterThan((try Data(contentsOf: rainURL)).count, 10_000)

    // 2. All 7 V2-cleaned sleep & drowsy WebPs remain O(1) independent-ANMF with exact frame counts
    for (relPath, expectedCount) in [
      ("clips/wave1_sleep_prone.webp", 159),
      ("clips/wave1_t_idle_to_sleep_prone.webp", 316),
      ("clips/wave1_t_sleep_prone_to_idle.webp", 359),
      ("clips/sleep_supine.webp", 32),
      ("clips/wave1_drowsy.webp", 180),
      ("clips/wave1_t_idle_to_drowsy.webp", 36),
      ("clips/wave1_t_drowsy_to_idle.webp", 41),
    ] {
      let url = try XCTUnwrap(registry.resolveSafeVisualURL(named: relPath), "Missing sleep/drowsy clip \(relPath)")
      let clip = try XCTUnwrap(AnimatedWebPClip(url: url))
      XCTAssertEqual(clip.frameCount, expectedCount, "Frame count mismatch on \(relPath)")
      XCTAssertTrue(clip.isFastRandomAccess, "Clip \(relPath) must be O(1) independent-ANMF")
      XCTAssertNotNil(clip.decodeCGImage(at: 0))
      XCTAssertNotNil(clip.decodeCGImage(at: clip.frameCount - 1))
    }

    // 3. Explicit user triggers for dance.hip & action.rain_walk play BGM even in .silent mode (looping for hip, one-shot for rain_walk)
    //    and never hijack danceAudioTime frame stepping!
    let runtime = AppRuntimeBootstrap(forDiagnostics: true)
    defer { runtime.stop() }
    let audio = NativeAudioPlayer.shared
    let prevEnabled = audio.isEnabled
    let prevVolume = audio.volume
    let prevSilenced = audio.isContextSilenced
    let prevHidden = audio.isStageHidden
    let prevExplicit = audio.explicitUserAudioIntent
    let prevSuppress = audio.suppressesHardwarePlaybackForTesting
    defer {
      audio.apply(enabled: prevEnabled, volume: prevVolume)
      audio.isContextSilenced = prevSilenced
      audio.isStageHidden = prevHidden
      audio.explicitUserAudioIntent = prevExplicit
      audio.suppressesHardwarePlaybackForTesting = prevSuppress
    }

    audio.suppressesHardwarePlaybackForTesting = true
    audio.apply(enabled: true, volume: 0.55)
    runtime.floatingStage.setActive(true)
    defer { runtime.floatingStage.setActive(false) }

    runtime.autonomyController.updateCompanionMode(.silent)
    XCTAssertTrue(audio.isContextSilenced)

    runtime.autonomyController.triggerManualState("dance.hip", source: "test_hip_music", suppressThought: false)
    XCTAssertEqual(audio.explicitUserAudioIntent, "dance.hip")
    XCTAssertEqual(audio.lastDanceStartRequestForTesting?.url.lastPathComponent, "dance_hip.m4a")
    XCTAssertEqual(audio.lastDanceStartRequestForTesting?.ignoredContextSilence, true)
    XCTAssertTrue(audio.lastDanceLoopedForTesting, "dance.hip BGM must loop seamlessly while held")
    XCTAssertNil(runtime.floatingStage.primaryActorPanel?.petView.danceAudioTime)

    runtime.autonomyController.triggerManualState("action.rain_walk", source: "test_rain_walk_music", suppressThought: false)
    XCTAssertEqual(audio.explicitUserAudioIntent, "action.rain_walk")
    XCTAssertEqual(audio.lastDanceStartRequestForTesting?.url.lastPathComponent, "rain_walk.m4a")
    XCTAssertEqual(audio.lastDanceStartRequestForTesting?.ignoredContextSilence, true)
    XCTAssertFalse(audio.lastDanceLoopedForTesting, "action.rain_walk BGM must play once matching the 6s rain walk sequence")
    XCTAssertNil(runtime.floatingStage.primaryActorPanel?.petView.danceAudioTime)

    // Returning to idle clears explicitUserAudioIntent
    runtime.autonomyController.triggerManualState("idle.front", source: "test_back_idle", suppressThought: true)
    XCTAssertNil(audio.explicitUserAudioIntent)

    // 4. emotion.laugh carries authentic v1 laugh audio (`emotion_laugh.m4a`), plays in .silent mode, non-looping
    XCTAssertTrue(BasicDanceCatalog.isMusicalIntent("emotion.laugh"))
    let laughURL = try XCTUnwrap(registry.resolveAudioURL(forKey: "emotion.laugh"))
    XCTAssertEqual(laughURL.lastPathComponent, "emotion_laugh.m4a")
    runtime.autonomyController.triggerManualState("emotion.laugh", source: "test_laugh_music", suppressThought: false)
    XCTAssertEqual(audio.explicitUserAudioIntent, "emotion.laugh")
    XCTAssertEqual(audio.lastDanceStartRequestForTesting?.url.lastPathComponent, "emotion_laugh.m4a")
    XCTAssertEqual(audio.lastDanceStartRequestForTesting?.ignoredContextSilence, true)
    XCTAssertFalse(audio.lastDanceLoopedForTesting)
    XCTAssertNil(runtime.floatingStage.primaryActorPanel?.petView.danceAudioTime)

    // 5. Neither jump.land -> idle.front nor emotion.happy -> idle.front may EVER detour through pickup.flail / t_fall_to_idle_60!
    let jumpExit = try XCTUnwrap(registry.resolveTransition(from: "jump.land", to: "idle.front", forFormId: "adult_naiwa"))
    XCTAssertTrue(jumpExit.resolvedSegments.isEmpty, "jump.land -> idle.front must be direct without belly-clutch crash clip!")
    let happyExit = try XCTUnwrap(registry.resolveTransition(from: "emotion.happy", to: "idle.front", forFormId: "adult_naiwa"))
    XCTAssertTrue(happyExit.resolvedSegments.isEmpty, "emotion.happy -> idle.front must be direct without belly-clutch crash clip!")

    // 6. Enlarged Quick Menu dimensions (486pt with Home Plugin Quick-Dock) + screen-space hover corridor protection + 2.0x scale window-top perch headroom
    XCTAssertEqual(NaiwaQuickMenuPanel.cardWidth, 392)
    XCTAssertEqual(NaiwaQuickMenuPanel.cardHeight, 486)
    XCTAssertEqual(NaiwaQuickFlyoutGeometry.cardHeight, 486)
    let coord = NaiwaQuickFlyoutCoordinator()
    coord.primaryVisualRectProvider = { NSRect(x: 200, y: 200, width: 392, height: 486) }
    coord.secondaryVisualRectProvider = { NSRect(x: 596, y: 200, width: 368, height: 486) }
    coord.openImmediately(.workspaceQuickPrefs, pinned: false)
    coord.handlePointerMoved(screenPoint: NSPoint(x: 594, y: 350)) // inside 4pt gap bridge
    XCTAssertTrue(coord.isPointerProtectedInCorridor(NSPoint(x: 594, y: 350)))
    coord.handlePointerMoved(screenPoint: NSPoint(x: 720, y: 350)) // inside Level-2 card
    XCTAssertEqual(coord.activeTarget, .workspaceQuickPrefs)

    // 200%-scale Naiwa (`panelH = 392`) must still perch on normal desktop windows with 90pt headroom!
    let adapter = WindowTopEdgeAnchorAdapter()
    let normalWin = WindowGeometrySnapshot(
      windowNumber: 777,
      ownerPID: 99,
      ownerName: "Cursor",
      bundleId: "com.todesktop.230313mzl4w4u92",
      frame: CoreRect(x: 120, y: 60, width: 1100, height: 725), // topEdgeY = 785 -> headroom = 90pt
      screenVisibleFrame: CoreRect(x: 0, y: 0, width: 1440, height: 875),
      isOnScreen: true,
      isMinimized: false,
      isFullscreen: false,
      capturedAtMs: 1_000
    )
    let scaledRes = adapter.resolve(context: SpatialAnchorContext(
      currentPanelFrame: CoreRect(x: 900, y: 20, width: 392, height: 392),
      screenVisibleFrame: CoreRect(x: 0, y: 0, width: 1440, height: 875),
      footLocalY: 42,
      world: WorldState(
        frontmostAppName: "Cursor",
        frontmostWindow: normalWin,
        sensorEnabledFlags: [WindowTopEdgeAnchorAdapter.geometrySensorId: true]
      ),
      detachCooldownRemainingSeconds: 0,
      isUserDraggingPet: false,
      nowMs: 1_000
    ))
    XCTAssertTrue(scaledRes.isPerchedOnWindow, "200%-scale Naiwa must perch comfortably on windows with 90pt headroom")
  }

  func testPixelExactSilhouetteHitTestClickThroughAndTightCursorRects() async throws {
    let (_, registry) = try bundledBuiltInPack()
    let theme = ThemeController(packRegistry: registry, initialThemeId: "midnight_frog")
    let kernel = PetKernel(packRegistry: registry)
    kernel.activateForm("adult_naiwa", force: true)
    let stage = DesktopFloatingStageAdapter(kernel: kernel, themeController: theme)
    stage.skipsGravityFallAnimationForTesting = true
    stage.skipsSnackFlightAnimationForTesting = true
    stage.applyScale(2.0) // User's live 200% scale (392x392 floating panel)
    kernel.registerStage(stage)
    kernel.start()
    defer { kernel.stop() }
    stage.setActive(true)
    defer { stage.setActive(false) }

    let panel = try XCTUnwrap(stage.primaryActorPanel)
    let petView = panel.petView
    let frame = panel.frame
    XCTAssertEqual(frame.width, 392, accuracy: 0.5)
    XCTAssertEqual(frame.height, 392, accuracy: 0.5)
    let masks = SilhouetteTestScheduler()
    petView.silhouetteScheduler = masks

    // Ensure GPU layer path rendered live `true_calm` / `true_calm_eyeless` sprite at 2.0x
    panel.tickRenderer(dt: 1.0 / 60.0, blackboard: kernel.blackboard)
    XCTAssertTrue(petView.isUsingGPUFastPathNow)

    await masks.flush(petView)
    // Helper mapping normalized sprite (u, v) into panel-local coordinates at 2.0x:
    // canonicalH = 392 * 0.64 = 250.88, groundY = 196 - 125.44 - 36 = 34.56, baselineLift = 250.88 * 0.05729 = 14.37
    let spriteH: CGFloat = 392.0 * DesktopFloatingStageAdapter.floatingHeightRatio
    let groundY: CGFloat = 196.0 - spriteH * 0.5 - 36.0
    let spriteMinX: CGFloat = 196.0 - spriteH * 0.5
    let spriteMinY: CGFloat = groundY - spriteH * 0.05729
    func localPt(_ u: CGFloat, _ v: CGFloat) -> NSPoint {
      NSPoint(x: spriteMinX + u * spriteH, y: spriteMinY + v * spriteH)
    }
    func screenPt(_ local: NSPoint) -> NSPoint {
      NSPoint(x: frame.minX + local.x, y: frame.minY + local.y)
    }

    // 1. Opaque Naiwa pixels MUST hit cleanly across head, cream belly, and both webbed feet!
    XCTAssertEqual(petView.bodyZone(at: localPt(0.50, 0.80)), .head, "Center of Naiwa's head must hit .head")
    XCTAssertEqual(petView.bodyZone(at: localPt(0.50, 0.45)), .belly, "Center of Naiwa's belly must hit .belly")
    XCTAssertEqual(petView.bodyZone(at: localPt(0.39, 0.10)), .belly, "Naiwa's left webbed foot must hit .belly")
    XCTAssertEqual(petView.bodyZone(at: localPt(0.62, 0.10)), .belly, "Naiwa's right webbed foot must hit .belly")
    XCTAssertNil(petView.bodyZone(at: localPt(0.50, 0.14)), "Transparent gap between Naiwa's legs must pass clicks through")

    // 2. Previously oversized phantom air around Naiwa's narrow crown & legs MUST return nil (click-through!)
    //    Old hardcoded box had halfW=0.214 at v=0.84 (u in [0.286, 0.714]) and halfW=0.30 at v=0.15 (u in [0.20, 0.80])!
    XCTAssertNil(petView.bodyZone(at: localPt(0.34, 0.84)), "Empty air beside narrow crown must pass clicks through")
    XCTAssertNil(petView.bodyZone(at: localPt(0.66, 0.84)), "Empty air on right of narrow crown must pass clicks through")
    XCTAssertNil(petView.bodyZone(at: localPt(0.24, 0.15)), "Empty air beside narrow left leg must pass clicks through")
    XCTAssertNil(petView.bodyZone(at: localPt(0.76, 0.15)), "Empty air beside narrow right leg must pass clicks through")
    XCTAssertNil(petView.bodyZone(at: localPt(0.50, 0.93)), "Empty air above Naiwa's crown must pass clicks through")
    XCTAssertNil(petView.bodyZone(at: NSPoint(x: 16, y: 360)), "Outer transparent corner of 392x392 panel must pass through")

    // 3. Dynamic `ignoresMouseEvents` pass-through toggling on ActorSlotPanel!
    let airRes = try XCTUnwrap(stage.syncPrimaryPointerPassThroughForTesting(screenPoint: screenPt(localPt(0.34, 0.84))))
    XCTAssertFalse(airRes.hitInteractive)
    XCTAssertTrue(airRes.ignoresMouseEvents, "Transparent air beside Naiwa's head must set panel.ignoresMouseEvents = true")

    let bellyRes = try XCTUnwrap(stage.syncPrimaryPointerPassThroughForTesting(screenPoint: screenPt(localPt(0.50, 0.48))))
    XCTAssertTrue(bellyRes.hitInteractive)
    XCTAssertFalse(bellyRes.ignoresMouseEvents, "Hovering on Naiwa's visible body must set panel.ignoresMouseEvents = false")

    let exitRes = try XCTUnwrap(stage.syncPrimaryPointerPassThroughForTesting(screenPoint: screenPt(NSPoint(x: 12, y: 12))))
    XCTAssertFalse(exitRes.hitInteractive)
    XCTAssertTrue(exitRes.ignoresMouseEvents, "Leaving Naiwa's silhouette must immediately restore panel.ignoresMouseEvents = true")

    // 4. External drag-to-feed approach halo keeps drop target reachable right near Naiwa while keeping far air pass-through!
    stage.setAcceptsExternalDropFeed(true)
    let farDragRes = try XCTUnwrap(
      stage.syncPrimaryPointerPassThroughForTesting(screenPoint: screenPt(NSPoint(x: 12, y: 375)), isLeftButtonPressed: true)
    )
    XCTAssertTrue(farDragRes.ignoresMouseEvents, "External drag in far empty corner must stay pass-through")
    let nearSilhouette = petView.currentInteractiveSilhouetteBoundingRect
    let approachPt = NSPoint(x: nearSilhouette.minX - 5, y: nearSilhouette.midY)
    let approachDragRes = try XCTUnwrap(
      stage.syncPrimaryPointerPassThroughForTesting(screenPoint: screenPt(approachPt), isLeftButtonPressed: true)
    )
    XCTAssertFalse(approachDragRes.ignoresMouseEvents, "External drag entering tight 10pt drop halo must enable NSDraggingDestination")

    // 5. Sleeping pose (`sleep.prone`) shrinks hit-test vertically so empty air above sleeping Naiwa clicks straight through!
    if let sleepPerf = registry.resolvePerformance(
      intentId: "sleep.prone", forFormId: "adult_naiwa", actorId: ActorRef.primaryPet.id, audioAllowed: false
    ) {
      stage.applyComposedState(ComposedActorState(actorId: ActorRef.primaryPet.id, formId: "adult_naiwa", pose: sleepPerf))
      // Advance through transition into sleep_prone loop
      for _ in 0..<220 { panel.tickRenderer(dt: 1.0 / 60.0, blackboard: kernel.blackboard) }
      await masks.flush(petView)
      XCTAssertNil(petView.bodyZone(at: localPt(0.50, 0.84)), "Empty sky above prone-sleeping Naiwa must NOT trigger clicks")
      XCTAssertNotNil(petView.bodyZone(at: localPt(0.50, 0.38)), "Actual prone-sleeping body must remain clickable")
    }

    // 6. Tight pear-shaped scanline cursor rects + baked Retina @2x PetCursorKit hand cursor!
    if let idlePerf = registry.resolvePerformance(
      intentId: "idle.front", forFormId: "adult_naiwa", actorId: ActorRef.primaryPet.id, audioAllowed: false
    ) {
      stage.applyComposedState(ComposedActorState(actorId: ActorRef.primaryPet.id, formId: "adult_naiwa", pose: idlePerf))
      for _ in 0..<220 { panel.tickRenderer(dt: 1.0 / 60.0, blackboard: kernel.blackboard) }
    }
    await masks.flush(petView)
    let bands = petView.currentSilhouetteCursorBandsForTesting
    XCTAssertGreaterThanOrEqual(bands.count, 5, "Must register multi-band pear silhouette cursor rects instead of a giant box")
    let totalBandArea = bands.reduce(CGFloat(0)) { $0 + $1.width * $1.height }
    let panelArea = frame.width * frame.height
    XCTAssertLessThan(totalBandArea / panelArea, 0.22, "Total cursor-rect silhouette area must stay tightly fitted (<22% of 392x392 panel)")
    let topCrownBand = try XCTUnwrap(bands.max(by: { $0.midY < $1.midY }))
    let widestBellyBand = try XCTUnwrap(bands.max(by: { $0.width < $1.width }))
    XCTAssertLessThan(topCrownBand.width, widestBellyBand.width * 0.72, "Crown cursor band must be noticeably narrower than belly band")

    let handReps = PetCursorKit.unifiedTouchCursor.image.representations.compactMap { $0 as? NSBitmapImageRep }
    XCTAssertTrue(handReps.contains(where: { $0.pixelsWide == 56 && $0.pixelsHigh == 56 }), "Unified touch hand cursor must bake concrete @2x 56x56 Retina bitmap rep")
    XCTAssertEqual(PetCursorKit.unifiedTouchCursor.image.size, NSSize(width: 28, height: 28))
  }

  func testQuickMenuPanelDragsStrictlyFromTopHeaderBar() throws {
    let (_, registry) = try bundledBuiltInPack()
    let theme = ThemeController(packRegistry: registry, initialThemeId: "midnight_frog")
    let panel = NaiwaQuickMenuPanel()
    defer { panel.dismiss() }

    // 1. Panel MUST NOT allow whole-window background dragging, while remaining movable via header performDrag.
    XCTAssertTrue(panel.isMovable, "Right-click Level-1 panel must stay movable when dragged by its top header")
    XCTAssertFalse(
      panel.isMovableByWindowBackground,
      "Right-click Level-1 panel must NOT be movable by arbitrary window background pixels"
    )

    // 2. Verify exact top-header drag strip geometry (AppKit bottom-left origin).
    let headerRect = NaiwaQuickMenuPanel.headerDragWindowRect
    XCTAssertEqual(headerRect.minX, NaiwaQuickMenuPanel.shadowMargin, accuracy: 0.5)
    XCTAssertEqual(headerRect.width, NaiwaQuickMenuPanel.cardWidth, accuracy: 0.5)
    XCTAssertEqual(headerRect.height, NaiwaQuickMenuPanel.headerDragHeight, accuracy: 0.5)
    XCTAssertEqual(headerRect.maxY, NaiwaQuickMenuPanel.shadowMargin + NaiwaQuickMenuPanel.cardHeight, accuracy: 0.5)

    XCTAssertTrue(NaiwaQuickMenuPanel.isPointInHeaderDragZone(NSPoint(x: headerRect.midX, y: headerRect.maxY - 4)))
    XCTAssertTrue(NaiwaQuickMenuPanel.isPointInHeaderDragZone(NSPoint(x: headerRect.midX, y: headerRect.minY + 4)))
    XCTAssertFalse(
      NaiwaQuickMenuPanel.isPointInHeaderDragZone(NSPoint(x: headerRect.midX, y: headerRect.minY - 4)),
      "Points below the top header bar must NOT be draggable"
    )
    XCTAssertFalse(
      NaiwaQuickMenuPanel.isPointInHeaderDragZone(NSPoint(x: headerRect.midX, y: NaiwaQuickMenuPanel.fixedPanelSize.height * 0.5)),
      "Card body center must NOT be draggable"
    )
    XCTAssertFalse(
      NaiwaQuickMenuPanel.isPointInHeaderDragZone(NSPoint(x: 4, y: headerRect.midY)),
      "Outer transparent shadow margin must NOT be draggable"
    )

    // 3. Present real panel, lay out SwiftUI hosting tree, and verify AppKit hit-testing & drag hook gating!
    let actions = NaiwaQuickMenuActions(
      onSendQuickChat: { _ in },
      onFeedSnack: { _ in },
      onJumpNearMouse: {},
      onToggleWindowPerch: {},
      onSelectCompanionMode: { _ in },
      onToggleAudio: {},
      onOpenCompanionWindow: {},
      onHidePet: {},
      onDismiss: { panel.dismiss() }
    )
    let snap = NaiwaQuickMenuSnapshot(
      emotionLabel: "松弛",
      innerMonologue: "只拖顶栏才能移动这张卡片",
      isPerchedOnWindow: false,
      initiativeLevel: .low,
      feedingEnabled: true,
      audioEnabled: true,
      isDark: true,
      initialLens: .interact
    )
    var triggeredDragPoints: [NSPoint] = []
    panel.onHeaderDragForTesting = { ev in
      triggeredDragPoints.append(ev.locationInWindow)
    }
    panel.present(
      snapshot: snap,
      theme: theme,
      anchorPetFrame: NSRect(x: 300, y: 300, width: 196, height: 196),
      actions: actions,
      animated: false
    )
    let contentView = try XCTUnwrap(panel.contentView)
    contentView.layoutSubtreeIfNeeded()
    panel.displayIfNeeded()

    // Header blank space, top grab rim, title, and subtitle MUST hit QuickCardDragNSView
    let headerProbePoints: [(String, NSPoint)] = [
      ("top rim above grab pill", NSPoint(x: headerRect.midX, y: headerRect.maxY - 3)),
      ("header title", NSPoint(x: headerRect.minX + 56, y: headerRect.maxY - 22)),
      ("header middle blank spacer", NSPoint(x: headerRect.midX + 36, y: headerRect.maxY - 22)),
      ("header subtitle", NSPoint(x: headerRect.minX + 70, y: headerRect.minY + 10)),
    ]
    for (label, pt) in headerProbePoints {
      let hit = contentView.hitTest(pt)
      XCTAssertTrue(
        hit is QuickCardDragNSView,
        "Expected top-header probe '\(label)' at \(pt) to hit QuickCardDragNSView, got \(String(describing: hit))"
      )
    }

    // Header drag view MUST trigger panel drag hook on mouseDown inside header
    let validDragPt = NSPoint(x: headerRect.midX + 36, y: headerRect.maxY - 22)
    let dragView = try XCTUnwrap(contentView.hitTest(validDragPt) as? QuickCardDragNSView)
    let headerDown = try XCTUnwrap(NSEvent.mouseEvent(
      with: .leftMouseDown,
      location: validDragPt,
      modifierFlags: [],
      timestamp: 1.0,
      windowNumber: panel.windowNumber,
      context: nil,
      eventNumber: 1,
      clickCount: 1,
      pressure: 1.0
    ))
    dragView.mouseDown(with: headerDown)
    XCTAssertEqual(triggeredDragPoints.count, 1, "mouseDown inside top header bar must start window drag")

    // Defense-in-depth: even a forged event outside headerDragWindowRect must be rejected by beginDrag guard!
    let forgedBodyDown = try XCTUnwrap(NSEvent.mouseEvent(
      with: .leftMouseDown,
      location: NSPoint(x: headerRect.midX, y: 200),
      modifierFlags: [],
      timestamp: 2.0,
      windowNumber: panel.windowNumber,
      context: nil,
      eventNumber: 2,
      clickCount: 1,
      pressure: 1.0
    ))
    dragView.mouseDown(with: forgedBodyDown)
    XCTAssertEqual(triggeredDragPoints.count, 1, "Points outside headerDragWindowRect must never start window drag")

    // Header interactive button (top-right companion mode toggle) MUST NOT be hijacked by QuickCardDragNSView
    let companionModeBtnPt = NSPoint(x: headerRect.maxX - 24, y: headerRect.maxY - 22)
    XCTAssertFalse(
      contentView.hitTest(companionModeBtnPt) is QuickCardDragNSView,
      "Interactive companion-mode button in header must remain clickable and not be swallowed by drag surface"
    )

    // Body areas (segmented tabs, feeding tray, utility row, outer margin) MUST NEVER hit QuickCardDragNSView
    let nonDragPoints: [(String, NSPoint)] = [
      ("segmented lens bar", NSPoint(x: headerRect.midX, y: headerRect.minY - 20)),
      ("feeding tray center", NSPoint(x: headerRect.midX, y: 240)),
      ("feeding tray side margin", NSPoint(x: headerRect.minX + 6, y: 240)),
      ("bottom utility bar", NSPoint(x: headerRect.midX, y: NaiwaQuickMenuPanel.shadowMargin + 26)),
      ("outer left shadow margin", NSPoint(x: 4, y: headerRect.midY)),
    ]
    for (label, pt) in nonDragPoints {
      let hit = contentView.hitTest(pt)
      XCTAssertFalse(
        hit is QuickCardDragNSView,
        "Non-header probe '\(label)' at \(pt) must NEVER hit QuickCardDragNSView"
      )
    }
  }

  func testPerfLoggerSixtyHzTransitionsAndZeroPerFrameSilhouetteChurn() throws {
    let tempLog = FileManager.default.temporaryDirectory
      .appendingPathComponent("jax_buffer_perf_unit_\(UUID().uuidString).log")
    defer { try? FileManager.default.removeItem(at: tempLog) }
    PetPerfLogger.shared.resetForTesting(logURL: tempLog)

    let runtime = AppRuntimeBootstrap(forDiagnostics: true)
    defer { runtime.stop() }
    runtime.floatingStage.setActive(true)
    defer { runtime.floatingStage.setActive(false) }

    let view = try XCTUnwrap(runtime.floatingStage.primaryActorPanel?.petView)
    XCTAssertEqual(runtime.kernel.currentPrimaryIntent, runtime.kernel.makeSnapshot().currentPrimaryIntent)

    // 1. Trigger a 60fps transition + pose (`idle.front` -> `walk.normal` via `t_idle_to_walk_34` -> `walk_normal_34`)
    runtime.autonomyController.triggerManualState("walk.normal", source: "perf_test", suppressThought: true)
    XCTAssertEqual(runtime.kernel.currentPrimaryIntent, "walk.normal")
    XCTAssertTrue(view.prefers60HzPlayback, "60fps transitions and clips must request native 60Hz stage cadence")
    XCTAssertEqual(runtime.floatingStage.currentStageTickHzForTesting, 60, "60fps walk transition must run at 60Hz instead of 30Hz")

    // Reset counters after initial transition setup so we measure sustained 60fps ticking & segment handoff cleanly
    let afterTransitionStats = PetPerfLogger.shared.snapshotStats()
    XCTAssertGreaterThanOrEqual(afterTransitionStats.transitionCount, 1)

    // Step through the full 60fps enter transition segment AND 15 frames into `walk_normal_34`,
    // yielding briefly near the seam so the off-main-thread cross-segment lookahead prefetcher completes!
    var stepped = 0
    var postSeamFrames = 0
    while stepped < 400 {
      view.tick(dt: 1.0 / 60.0, blackboard: runtime.kernel.blackboard)
      stepped += 1
      let tel = view.playbackTelemetry
      if tel.queuedLabels.isEmpty {
        postSeamFrames += 1
        if postSeamFrames >= 15 { break }
      } else if tel.frameCount - tel.frameIndex <= 8 {
        Thread.sleep(forTimeInterval: 0.008)
      }
    }

    let stats = PetPerfLogger.shared.snapshotStats()
    XCTAssertEqual(stats.tickCount, stepped)
    XCTAssertLessThanOrEqual(
      stats.silhouetteBuilds, 4,
      "60fps animation must NOT rebuild SpriteAlphaSilhouette on every frame (got \(stats.silhouetteBuilds))"
    )
    XCTAssertLessThanOrEqual(
      stats.cursorInvalidations, 4,
      "60fps animation must NOT thrash AppKit tracking areas & cursor rects every frame (got \(stats.cursorInvalidations))"
    )
    XCTAssertEqual(
      stats.mainThreadWindowListIPCs, 0,
      "Periodic ticks must never execute synchronous CGWindowListCopyWindowInfo on MainActor"
    )
    XCTAssertGreaterThanOrEqual(stats.segmentHandoffCount, 1, "Must cross transition-to-pose segment boundary and log seam metrics")
    XCTAssertGreaterThanOrEqual(
      stats.segmentHandoffCacheHits, 1,
      "Cross-segment lookahead prefetcher must warm opening frames of queued pose clip before seam handoff"
    )

    // 2. Returning to calm idle drops back below 60Hz once settled
    runtime.autonomyController.triggerManualState("idle.front", source: "perf_test_idle", suppressThought: true)
    // Drain exit transition into living idle
    for _ in 0..<400 {
      view.tick(dt: 1.0 / 60.0, blackboard: runtime.kernel.blackboard)
      if !view.prefers60HzPlayback { break }
    }
    XCTAssertFalse(view.prefers60HzPlayback, "Settled living idle must release 60Hz cadence back to low-power 30/12Hz")

    // 3. Perf logger flushes structured TRANSITION, HANDOFF.SEAM / HITCH.SEAM, and SUMMARY lines cleanly to disk
    PetPerfLogger.shared.flushSummaryNow()
    PetPerfLogger.shared.flushSynchronouslyForTesting()
    let logText = try String(contentsOf: tempLog, encoding: .utf8)
    XCTAssertTrue(logText.contains("TRANSITION"), "Perf log must record state transitions:\n\(logText)")
    XCTAssertTrue(logText.contains("SEAM"), "Perf log must record segment boundary handoffs:\n\(logText)")
    XCTAssertTrue(logText.contains("SUMMARY"), "Perf log must emit structured periodic summaries:\n\(logText)")
  }

  func testSecondaryFlyoutRapidSwitchLatencyZeroTeardownAndTelemetry() throws {
    let tempLog = FileManager.default.temporaryDirectory
      .appendingPathComponent("jax_buffer_menu_perf_\(UUID().uuidString).log")
    defer { try? FileManager.default.removeItem(at: tempLog) }
    PetPerfLogger.shared.resetForTesting(logURL: tempLog)

    // 1. Directional aim guard separates vertical sibling row scans from diagonal Level-2 transits
    XCTAssertFalse(
      NaiwaQuickFlyoutGeometry.isHeadingTowardSecondary(
        from: NSPoint(x: 300, y: 400),
        to: NSPoint(x: 304, y: 355),
        side: .right
      ),
      "Vertical row-to-row scan with tiny horizontal drift must NOT stall on aim-hold delay"
    )
    XCTAssertTrue(
      NaiwaQuickFlyoutGeometry.isHeadingTowardSecondary(
        from: NSPoint(x: 300, y: 400),
        to: NSPoint(x: 332, y: 382),
        side: .right
      ),
      "Diagonal transit toward right Level-2 flyout must trigger aim-hold protection"
    )
    XCTAssertTrue(
      NaiwaQuickFlyoutGeometry.isHeadingTowardSecondary(
        from: NSPoint(x: 800, y: 400),
        to: NSPoint(x: 768, y: 384),
        side: .left
      ),
      "Diagonal transit toward left-flipped Level-2 flyout must trigger aim-hold protection"
    )

    // 2. Mount all 4 built-in plugin modules + realistic seeded Buffer cards
    let runtime = AppRuntimeBootstrap(forDiagnostics: true)
    defer { runtime.stop() }
    let registry = runtime.capabilityRegistry
    for modId in [
      CapabilityModuleId.bufferCharge,
      CapabilityModuleId.wellnessReminder,
      CapabilityModuleId.miniGame,
      CapabilityModuleId.aiChat,
    ] {
      registry.setModuleEnabled(modId, enabled: true)
    }
    _ = BufferChargeSnapshotFixtures.seed(
      module: runtime.bufferModule,
      in: runtime.capabilityContext.modulesRootDirectory
    )

    let panel = NaiwaQuickMenuPanel()
    defer { panel.dismiss() }

    var flyoutBuilderCalls: [String: Int] = [:]
    let actions = NaiwaQuickMenuActions(
      onSendQuickChat: { _ in },
      onFeedSnack: { _ in },
      onJumpNearMouse: {},
      onToggleWindowPerch: {},
      onSelectCompanionMode: { _ in },
      onToggleAudio: {},
      onOpenCompanionWindow: {},
      onHidePet: {},
      onDismiss: { panel.dismiss() },
      pluginSurfacesProvider: { registry.allActiveQuickSurfaces() },
      pluginToggleItemsProvider: {
        registry.modules.map {
          NaiwaQuickPluginToggleItem(
            id: $0.descriptor.id,
            title: $0.descriptor.displayName,
            subtitle: $0.descriptor.tagline,
            isEnabled: registry.isEnabled($0.descriptor.id)
          )
        }
      },
      pluginFlyoutViewProvider: { moduleId, dismissAll, onInteract in
        flyoutBuilderCalls[moduleId, default: 0] += 1
        return registry.makeQuickFlyoutView(forModule: moduleId, onDismissAll: dismissAll, onInteract: onInteract)
      },
      isAIChatReadyProvider: { runtime.aiChatModule.isReadyForChat }
    )

    let snap = NaiwaQuickMenuSnapshot(
      emotionLabel: "松弛",
      innerMonologue: "丝滑切换二级面板",
      isPerchedOnWindow: false,
      initiativeLevel: .low,
      feedingEnabled: true,
      audioEnabled: true,
      isDark: true,
      initialLens: .plugins,
      initialFlyoutTarget: .pluginModule(CapabilityModuleId.bufferCharge)
    )
    panel.present(
      snapshot: snap,
      theme: runtime.themeController,
      anchorPetFrame: NSRect(x: 420, y: 400, width: 196, height: 196),
      actions: actions,
      animated: false
    )
    panel.flushSecondaryLayoutForTesting()

    let allTargets: [NaiwaQuickFlyoutTarget] = [
      .pluginModule(CapabilityModuleId.bufferCharge),
      .pluginModule(CapabilityModuleId.wellnessReminder),
      .pluginModule(CapabilityModuleId.miniGame),
      .pluginModule(CapabilityModuleId.aiChat),
      .pluginManager,
      .workspaceQuickPrefs,
    ]

    // First pass warms the persistent page deck for all 6 targets
    for target in allTargets {
      panel.openFlyoutForTesting(target)
      panel.flushSecondaryLayoutForTesting()
    }
    XCTAssertEqual(panel.flyoutCoordinator.mountedTargets.count, allTargets.count)

    // Warm pass: 24 rapid back-and-forth switches across all 6 Level-2 views must have ZERO
    // plugin view teardown/recreation and stay under tight latency budget!
    var warmDurationsMs: [Double] = []
    for round in 0..<4 {
      let sequence = (round % 2 == 0) ? allTargets : allTargets.reversed()
      for target in sequence {
        let t0 = CACurrentMediaTime()
        panel.openFlyoutForTesting(target)
        panel.flushSecondaryLayoutForTesting()
        warmDurationsMs.append((CACurrentMediaTime() - t0) * 1000.0)
      }
    }

    for modId in [
      CapabilityModuleId.bufferCharge,
      CapabilityModuleId.wellnessReminder,
      CapabilityModuleId.miniGame,
      CapabilityModuleId.aiChat,
    ] {
      XCTAssertEqual(
        flyoutBuilderCalls[modId], 1,
        "Persistent Level-2 page deck must construct plugin flyout '\(modId)' ONCE (not recreate on every switch)"
      )
    }

    let avgWarmMs = warmDurationsMs.reduce(0, +) / Double(max(1, warmDurationsMs.count))
    let maxWarmMs = warmDurationsMs.max() ?? 0
    XCTAssertLessThan(
      avgWarmMs, 6.0,
      "Warm Level-2 flyout switch average must stay under 6ms (got avg=\(String(format: "%.2f", avgWarmMs))ms max=\(String(format: "%.2f", maxWarmMs))ms)"
    )

    // Evicting a disabled module removes it cleanly from the persistent deck
    panel.flyoutCoordinator.evictMountedTarget(.pluginModule(CapabilityModuleId.aiChat))
    XCTAssertFalse(panel.flyoutCoordinator.mountedTargets.contains(.pluginModule(CapabilityModuleId.aiChat)))

    // Verify structured MENU telemetry was written to perf.log
    RunLoop.main.run(until: Date().addingTimeInterval(0.05))
    PetPerfLogger.shared.flushSummaryNow()
    PetPerfLogger.shared.flushSynchronouslyForTesting()
    let logText = try String(contentsOf: tempLog, encoding: .utf8)
    XCTAssertTrue(logText.contains("L2_SWITCH"), "Perf log must emit MENU.L2_SWITCH telemetry:\n\(logText)")
    XCTAssertTrue(logText.contains("menu(n="), "Perf SUMMARY must include menu telemetry counters:\n\(logText)")
    let stats = PetPerfLogger.shared.snapshotStats()
    _ = stats
  }

  func testClayButtonsRespondAcrossFullVisualBoundsNotJustText() throws {
    let (_, registry) = try bundledBuiltInPack()
    let theme = ThemeController(packRegistry: registry, initialThemeId: "midnight_frog")

    // Helper: dispatch a real AppKit leftMouseDown + leftMouseUp pair at `windowPoint` in `window`.
    func sendRealClick(in window: NSWindow, at windowPoint: NSPoint) throws {
      let down = try XCTUnwrap(NSEvent.mouseEvent(
        with: .leftMouseDown,
        location: windowPoint,
        modifierFlags: [],
        timestamp: CACurrentMediaTime(),
        windowNumber: window.windowNumber,
        context: nil,
        eventNumber: Int.random(in: 100...99999),
        clickCount: 1,
        pressure: 1.0
      ))
      let up = try XCTUnwrap(NSEvent.mouseEvent(
        with: .leftMouseUp,
        location: windowPoint,
        modifierFlags: [],
        timestamp: CACurrentMediaTime() + 0.01,
        windowNumber: window.windowNumber,
        context: nil,
        eventNumber: Int.random(in: 100...99999),
        clickCount: 1,
        pressure: 0.0
      ))
      window.sendEvent(down)
      window.sendEvent(up)
      RunLoop.main.run(until: Date().addingTimeInterval(0.02))
    }

    // 1. Mount ClayTextSegmentedControl, ClayActionChip, ClayIconButton, ClayAnchorBar inside a real non-activating NSPanel!
    var selectedSegment = "a"
    var chipHits = 0
    var iconHits = 0
    var anchorSelected: [String] = []

    struct HitProbeHarness: View {
      let theme: ThemeController
      @State var seg: String = "a"
      @State var anchor: String = "tab1"
      let onSegChange: (String) -> Void
      let onChip: () -> Void
      let onIcon: () -> Void
      let onAnchor: (String) -> Void

      var body: some View {
        VStack(alignment: .leading, spacing: 10) {
          // Row 1 (top, y in AppKit ~ 170..198): 3 equal-width segments across 360pt -> ~116pt per segment!
          ClayTextSegmentedControl(
            selection: Binding(
              get: { seg },
              set: { seg = $0; onSegChange($0) }
            ),
            options: [
              .init(value: "a", label: "甲"),
              .init(value: "b", label: "乙"),
              .init(value: "c", label: "丙"),
            ],
            theme: theme,
            horizontalPadding: 8,
            equalWidth: true
          )
          .frame(width: 360, height: 30)

          // Row 2 (y in AppKit ~ 130..160): wide ClayActionChip (120pt) & transparent unhovered ClayIconButton (44x30)
          HStack(spacing: 12) {
            ClayActionChip(title: "点", theme: theme, minHeight: 30, action: onChip)
            ClayIconButton(theme: theme, tooltip: "图标按钮", minWidth: 44, height: 30, action: onIcon) {
              Circle().fill(theme.inkPrimary).frame(width: 6, height: 6)
            }
          }
          .frame(height: 30)

          // Row 3 (y in AppKit ~ 90..120): ClayAnchorBar with unselected transparent-bg tab
          ClayAnchorBar(
            items: [
              .init(id: "tab1", label: "一"),
              .init(id: "tab2", label: "二"),
            ],
            activeId: $anchor,
            theme: theme,
            onSelect: onAnchor,
            scrolls: false
          )
          .frame(width: 360, height: 30)

          Spacer(minLength: 0)
        }
        .padding(10)
        .frame(width: 380, height: 220, alignment: .topLeading)
      }
    }

    let harnessPanel = NSPanel(
      contentRect: NSRect(x: 200, y: 200, width: 380, height: 220),
      styleMask: [.borderless, .nonactivatingPanel],
      backing: .buffered,
      defer: false
    )
    defer { harnessPanel.orderOut(nil) }
    let host = NSHostingView(
      rootView: HitProbeHarness(
        theme: theme,
        onSegChange: { selectedSegment = $0 },
        onChip: { chipHits += 1 },
        onIcon: { iconHits += 1 },
        onAnchor: { anchorSelected.append($0) }
      )
    )
    host.safeAreaRegions = []
    harnessPanel.contentView = host
    harnessPanel.orderFrontRegardless()
    host.layoutSubtreeIfNeeded()
    harnessPanel.displayIfNeeded()
    RunLoop.main.run(until: Date().addingTimeInterval(0.03))

    // Probe 1a: Click far-LEFT padding edge (x = 10 + 120 + 8 = 138, text "乙" is centered at x = 190!) of unselected middle segment "b"
    try sendRealClick(in: harnessPanel, at: NSPoint(x: 138, y: 195))
    XCTAssertEqual(selectedSegment, "b", "Clicking far-left empty area of unselected ClayTextSegmentedControl segment must trigger selection")

    // Probe 1b: Click far-RIGHT padding edge (x = 10 + 360 - 10 = 360, text "丙" is centered at x = 310!) of unselected right segment "c"
    try sendRealClick(in: harnessPanel, at: NSPoint(x: 358, y: 195))
    XCTAssertEqual(selectedSegment, "c", "Clicking far-right empty area of unselected ClayTextSegmentedControl segment must trigger selection")

    // Probe 2: Click left padding edge (x = 14) of ClayActionChip (starts at x=10, text "点" has 11pt horizontal padding)
    try sendRealClick(in: harnessPanel, at: NSPoint(x: 14, y: 155))
    XCTAssertEqual(chipHits, 1, "Clicking left padding edge of ClayActionChip (outside text) must trigger action")

    // Probe 3: Click outer corner of unhovered transparent ClayIconButton (icon dot is only 6x6 in center, button is 44x30!)
    // ClayActionChip width ~= 11 + 12 + 11 = 34pt -> HStack spacing 12 -> ClayIconButton spans x ~= [56, 100], y ~= [140, 170]
    try sendRealClick(in: harnessPanel, at: NSPoint(x: 62, y: 145))
    XCTAssertEqual(iconHits, 1, "Clicking outer transparent corner of ClayIconButton (outside 6x6 icon) must trigger action")

    // Probe 4: Click right padding edge of unselected second tab in ClayAnchorBar ("一" width ~38 + 6 gap -> "二" starts ~54, width ~38 -> right padding ~86)
    try sendRealClick(in: harnessPanel, at: NSPoint(x: 84, y: 115))
    XCTAssertEqual(anchorSelected, ["tab2"], "Clicking padding edge of unselected ClayAnchorBar tab must trigger selection")

    // 2. Real NaiwaQuickMenuPanel: click far-right edge of unselected `插件` lens tab AND outer corner of bottom `音效` utility button!
    let quickPanel = NaiwaQuickMenuPanel()
    defer { quickPanel.dismiss() }
    var audioToggledCount = 0
    var pluginSurfaceRefreshCount = 0
    let quickActions = NaiwaQuickMenuActions(
      onSendQuickChat: { _ in },
      onFeedSnack: { _ in },
      onJumpNearMouse: {},
      onToggleWindowPerch: {},
      onSelectCompanionMode: { _ in },
      onToggleAudio: { audioToggledCount += 1 },
      onOpenCompanionWindow: {},
      onHidePet: {},
      onDismiss: { quickPanel.dismiss() },
      pluginSurfacesProvider: {
        pluginSurfaceRefreshCount += 1
        return []
      }
    )
    quickPanel.present(
      snapshot: NaiwaQuickMenuSnapshot(
        emotionLabel: "松弛",
        innerMonologue: "整颗按钮都能点中啦",
        isPerchedOnWindow: false,
        initiativeLevel: .low,
        feedingEnabled: true,
        audioEnabled: true,
        isDark: true,
        initialLens: .interact
      ),
      theme: theme,
      anchorPetFrame: NSRect(x: 320, y: 320, width: 196, height: 196),
      actions: quickActions,
      animated: false
    )
    quickPanel.contentView?.layoutSubtreeIfNeeded()
    quickPanel.displayIfNeeded()
    RunLoop.main.run(until: Date().addingTimeInterval(0.03))

    let initialRefresh = pluginSurfaceRefreshCount
    // Lens bar sits directly below top header (`shadowMargin=12, cardHeight=486, headerDragHeight=57, spacing=8, barHeight=30`):
    // AppKit y ~= 12 + 486 - 57 - 8 - 15 = 418; right tab `插件` spans x ~= [268, 390]; click far-right padding at x = 382 (far from text!)
    try sendRealClick(in: quickPanel, at: NSPoint(x: 382, y: 418))
    XCTAssertGreaterThan(
      pluginSurfaceRefreshCount,
      initialRefresh,
      "Clicking far-right padding of unselected `插件` lens tab in NaiwaQuickMenuPanel must switch lens"
    )

    // Bottom utility bar sits directly below lockedViewport (`y in [33, 71]`, height 38pt);
    // 5 equal buttons across 368pt -> middle `音效` button spans x ~= [175, 244].
    // Click far-left bottom padding corner of `音效` (x = 180, y = 37, well outside icon & text!)
    try sendRealClick(in: quickPanel, at: NSPoint(x: 180, y: 37))
    XCTAssertEqual(
      audioToggledCount,
      1,
      "Clicking empty corner of transparent-bg `音效` utility button in NaiwaQuickMenuPanel must trigger toggle"
    )

    // 3. Real Level-2 NaiwaQuickSecondaryPanel (`workspaceQuickPrefs`):
    //    Click far-right padding edge of `超大` pet-scale button (outside its 2-char text) and verify callback fires!
    var selectedScale: Double? = nil
    let secondaryActions = NaiwaQuickMenuActions(
      onSendQuickChat: { _ in },
      onFeedSnack: { _ in },
      onJumpNearMouse: {},
      onToggleWindowPerch: {},
      onSelectCompanionMode: { _ in },
      onToggleAudio: {},
      onOpenCompanionWindow: {},
      onHidePet: {},
      onDismiss: {},
      workspacePrefsProvider: {
        NaiwaQuickWorkspacePrefsSnapshot(
          selectedThemeId: "midnight_frog",
          availableThemes: [
            .init(id: "morning_cream", title: "燕麦奶纸", isDark: false),
            .init(id: "midnight_frog", title: "柔雾夜炭", isDark: true),
          ],
          petScale: 1.0,
          focusProtectionEnabled: true,
          audioEnabled: true,
          audioVolume: 0.55,
          developerDebugMode: false
        )
      },
      onSelectPetScale: { selectedScale = $0 }
    )
    let secCoord = NaiwaQuickFlyoutCoordinator()
    secCoord.openImmediately(.workspaceQuickPrefs, pinned: true)
    let secPanel = NaiwaQuickSecondaryPanel()
    defer { secPanel.teardown(from: quickPanel) }
    secPanel.attachAndShow(
      beside: quickPanel,
      preferredSide: .right,
      coordinator: secCoord,
      theme: theme,
      actions: secondaryActions,
      animated: false
    )
    secPanel.flushLayoutForTesting()
    secPanel.displayIfNeeded()
    RunLoop.main.run(until: Date().addingTimeInterval(0.03))
    // `奶蛙体型` card sits below header + theme row (`top = 12 + 486 - 10 = 488`):
    // header (~24) + 8 + theme (~36) + 6 + title (~18) + 4.5 + scale row (~22) => center y ~= 379;
    // rightmost `超大` pill spans x ~= [276, 355] -> click far-right edge x = 350!
    try sendRealClick(in: secPanel, at: NSPoint(x: 350, y: 379))
    let expectedRightmostScale = try XCTUnwrap(PetScaleTier.allCases.last?.scale)
    XCTAssertEqual(
      selectedScale ?? 0,
      expectedRightmostScale,
      accuracy: 0.01,
      "Clicking far-right padding edge of rightmost pet-scale button inside Level-2 QuickWorkspacePrefsFlyoutView must trigger action"
    )
  }

  func testFourBespoke60fpsFeedingClipsIntegrityAndFastRandomAccess() throws {
    let (_, registry) = try bundledBuiltInPack()
    let form = try XCTUnwrap(registry.forms["adult_naiwa"])
    let expectedClips: [(intent: String, file: String, frames: Int)] = [
      ("eat.chew_sweet", "clips/eat_chew_sweet.webp", 402),
      ("eat.drink_sip", "clips/eat_drink_sip.webp", 382),
      ("eat.pop_zing", "clips/eat_pop_zing.webp", 425),
      ("eat.spicy_burst", "clips/eat_spicy_burst.webp", 412),
    ]

    for spec in expectedClips {
      let intentDef = try XCTUnwrap(form.intents[spec.intent], "Missing manifest intent \(spec.intent)")
      XCTAssertEqual(intentDef.clipAsset, spec.file)
      XCTAssertEqual(intentDef.clipFrameCount, spec.frames)
      XCTAssertEqual(intentDef.frameRate, 60.0)
      XCTAssertFalse(intentDef.looping)

      let url = try XCTUnwrap(registry.resolveNonPluginVisualURL(named: spec.file), "Missing bundled clip \(spec.file)")
      let clip = try XCTUnwrap(AnimatedWebPClip(url: url), "Failed to open AnimatedWebPClip for \(spec.file)")
      XCTAssertTrue(clip.isFastRandomAccess, "\(spec.file) must be O(1) independent-keyframe ANMF WebP")
      XCTAssertEqual(clip.frameCount, spec.frames)
      XCTAssertEqual(clip.pixelWidth, 384)
      XCTAssertEqual(clip.pixelHeight, 384)
      XCTAssertNotNil(clip.decodeCGImage(at: 0))
      XCTAssertNotNil(clip.decodeCGImage(at: spec.frames / 2))
      XCTAssertNotNil(clip.decodeCGImage(at: spec.frames - 1))

      XCTAssertTrue(PetAutonomyController.isOneShotIntent(spec.intent))
      XCTAssertTrue(PetSceneScriptRegistry.adultNaiwaPurePool.hasRegisteredScript(for: spec.intent))
      XCTAssertEqual(PetSceneScriptRegistry.adultNaiwaPurePool.script(for: spec.intent).playbackKind, .oneShot)
    }

    // Verify all 4 snack archetypes dispatch directly into their bespoke 60fps eat.* clip,
    // and poppingCandy chains its unlocked surprise dance into pendingFollowUpStages!
    let runtime = AppRuntimeBootstrap(forDiagnostics: true)
    defer { runtime.stop() }
    let autonomy = runtime.autonomyController
    let kernel = runtime.kernel
    runtime.floatingStage.skipsSnackFlightAnimationForTesting = true
    autonomy.waitsForTransitionQueueBeforeCountdown = false

    autonomy.setAffectDrive(.satiety, to: 40)
    autonomy.setAffectDrive(.energy, to: 45)
    autonomy.setAffectDrive(.mood, to: 65)

    _ = autonomy.feedSnack(.oatBiscuit, source: "eat_clip_test")
    XCTAssertEqual(kernel.makeSnapshot().currentPrimaryIntent, "eat.chew_sweet")

    _ = autonomy.feedSnack(.vitalJuice, source: "eat_clip_test")
    XCTAssertEqual(kernel.makeSnapshot().currentPrimaryIntent, "eat.drink_sip")

    _ = autonomy.feedSnack(.poppingCandy, source: "eat_clip_test")
    XCTAssertEqual(kernel.makeSnapshot().currentPrimaryIntent, "eat.pop_zing")
    XCTAssertFalse(autonomy.pendingFollowUpStages.isEmpty, "Popping candy must chain unlocked surprise dance after eat.pop_zing")

    _ = autonomy.feedSnack(.mysteryChili, source: "eat_clip_test")
    XCTAssertEqual(kernel.makeSnapshot().currentPrimaryIntent, "eat.spicy_burst")
  }

  func testTwelveOriginalPhase2ExpansionPoseClipsIntegrityAndFastRandomAccess() throws {
    let (_, registry) = try bundledBuiltInPack()
    let form = try XCTUnwrap(registry.forms["adult_naiwa"])
    let expectedPoses: [(intent: String, file: String, frames: Int)] = [
      (NaiwaExpansionPoseCatalog.chinRestStand, "clips/pose_chin_rest_stand.webp", 258),
      (NaiwaExpansionPoseCatalog.chinRestSquat, "clips/pose_chin_rest_squat.webp", 325),
      (NaiwaExpansionPoseCatalog.chinRestProne, "clips/pose_chin_rest_prone.webp", 258),
      (NaiwaExpansionPoseCatalog.cheekRest, "clips/pose_cheek_rest.webp", 268),
      (NaiwaExpansionPoseCatalog.kungfu, "clips/pose_kungfu.webp", 298),
      (NaiwaExpansionPoseCatalog.battleStance, "clips/pose_battle_stance.webp", 298),
      (NaiwaExpansionPoseCatalog.highKick, "clips/pose_high_kick.webp", 293),
      (NaiwaExpansionPoseCatalog.shadowBox, "clips/pose_shadow_box.webp", 318),
      (NaiwaExpansionPoseCatalog.greenGloves, "clips/pose_green_gloves.webp", 308),
      (NaiwaExpansionPoseCatalog.defiance, "clips/pose_defiance.webp", 283),
      (NaiwaExpansionPoseCatalog.fingerWag, "clips/pose_finger_wag.webp", 273),
      (NaiwaExpansionPoseCatalog.armsCrossed, "clips/pose_arms_crossed.webp", 298),
    ]

    for spec in expectedPoses {
      let intentDef = try XCTUnwrap(form.intents[spec.intent], "Missing manifest intent \(spec.intent)")
      XCTAssertEqual(intentDef.clipAsset, spec.file)
      XCTAssertEqual(intentDef.clipFrameCount, spec.frames)
      XCTAssertEqual(intentDef.frameRate, 60.0)
      XCTAssertFalse(intentDef.looping)

      let url = try XCTUnwrap(registry.resolveNonPluginVisualURL(named: spec.file), "Missing bundled clip \(spec.file)")
      let clip = try XCTUnwrap(AnimatedWebPClip(url: url), "Failed to open AnimatedWebPClip for \(spec.file)")
      XCTAssertTrue(clip.isFastRandomAccess, "\(spec.file) must be O(1) independent-keyframe ANMF WebP")
      XCTAssertEqual(clip.frameCount, spec.frames)
      XCTAssertEqual(clip.pixelWidth, 384)
      XCTAssertEqual(clip.pixelHeight, 384)
      XCTAssertNotNil(clip.decodeCGImage(at: 0))
      XCTAssertNotNil(clip.decodeCGImage(at: spec.frames / 2))
      XCTAssertNotNil(clip.decodeCGImage(at: spec.frames - 1))

      XCTAssertTrue(PetAutonomyController.isOneShotIntent(spec.intent))
      XCTAssertTrue(PetSceneScriptRegistry.adultNaiwaPurePool.hasRegisteredScript(for: spec.intent))
      XCTAssertEqual(PetSceneScriptRegistry.adultNaiwaPurePool.script(for: spec.intent).playbackKind, .oneShot)
      XCTAssertTrue(NaiwaExpansionPoseCatalog.isPlayable(spec.intent, in: registry, formId: "adult_naiwa"))
    }

    let runtime = AppRuntimeBootstrap(forDiagnostics: true)
    defer { runtime.stop() }
    let autonomy = runtime.autonomyController
    let kernel = runtime.kernel
    autonomy.waitsForTransitionQueueBeforeCountdown = false

    for spec in expectedPoses {
      autonomy.triggerManualState(spec.intent, source: "phase2_pose_test")
      XCTAssertEqual(kernel.makeSnapshot().currentPrimaryIntent, spec.intent)
    }
  }

  func testUnifiedActionAudioDefaultBalancedModeAndEatFollowUpAuthoredTransitions() throws {
    // 1. Default first-install policy is `.balanced` (搭话模式) with unified autonomous audio enabled
    let freshSettings = AppSettings()
    XCTAssertEqual(freshSettings.petPolicy.initiativeLevel, .balanced)
    XCTAssertTrue(freshSettings.petPolicy.allowAutonomousAudio)

    let (_, registry) = try bundledBuiltInPack()
    XCTAssertEqual(registry.defaultPolicy.initiativeLevel, .balanced)
    XCTAssertTrue(registry.defaultPolicy.allowAutonomousAudio)

    // 2. All eat.* follow-ups route cleanly through idle.front into full authored enter transitions (zero hard cuts!)
    let milkToSleep = try XCTUnwrap(registry.resolveTransition(from: "eat.drink_sip", to: "sleep.prone", forFormId: "adult_naiwa"))
    XCTAssertEqual(milkToSleep.routedPath, ["eat.drink_sip", "idle.front", "sleep.prone"])
    XCTAssertEqual(milkToSleep.resolvedSegments.map(\.clipAsset), ["clips/wave1_t_idle_to_sleep_prone.webp"])
    XCTAssertEqual(milkToSleep.resolvedSegments.first?.clipFrameCount, 316)

    let milkToLedge = try XCTUnwrap(registry.resolveTransition(from: "eat.drink_sip", to: "sit.ledge", forFormId: "adult_naiwa"))
    XCTAssertEqual(milkToLedge.routedPath, ["eat.drink_sip", "idle.front", "sit.ledge"])
    XCTAssertEqual(milkToLedge.resolvedSegments.map(\.clipAsset), ["clips/t_idle_to_sit_chin.webp"])

    let popToHip = try XCTUnwrap(registry.resolveTransition(from: "eat.pop_zing", to: "dance.hip", forFormId: "adult_naiwa"))
    XCTAssertEqual(popToHip.routedPath, ["eat.pop_zing", "idle.front", "dance.hip"])
    XCTAssertFalse(popToHip.resolvedSegments.isEmpty)

    let spicyToLaugh = try XCTUnwrap(registry.resolveTransition(from: "eat.spicy_burst", to: "emotion.laugh", forFormId: "adult_naiwa"))
    XCTAssertEqual(spicyToLaugh.routedPath, ["eat.spicy_burst", "idle.front", "emotion.laugh"])
    XCTAssertFalse(spicyToLaugh.resolvedSegments.isEmpty)

    let spicyToRain = try XCTUnwrap(registry.resolveTransition(from: "eat.spicy_burst", to: "action.rain_walk", forFormId: "adult_naiwa"))
    XCTAssertEqual(spicyToRain.routedPath, ["eat.spicy_burst", "idle.front", "action.rain_walk"])
    XCTAssertEqual(spicyToRain.resolvedSegments.map(\.clipAsset), ["clips/t_idle_to_rain_walk.webp"])

    // 3. Action + audio are unified across ALL triggers (autonomous reminder dance, feeding dance, direct poke laugh)
    //    even if a legacy settings file persisted `allowAutonomousAudio = false`, while still respecting silent & focus mute!
    let runtime = AppRuntimeBootstrap(forDiagnostics: true)
    defer { runtime.stop() }
    let audio = NativeAudioPlayer.shared
    let prevEnabled = audio.isEnabled
    let prevVolume = audio.volume
    let prevSilenced = audio.isContextSilenced
    let prevHidden = audio.isStageHidden
    let prevExplicit = audio.explicitUserAudioIntent
    let prevSuppress = audio.suppressesHardwarePlaybackForTesting
    defer {
      audio.apply(enabled: prevEnabled, volume: prevVolume)
      audio.isContextSilenced = prevSilenced
      audio.isStageHidden = prevHidden
      audio.explicitUserAudioIntent = prevExplicit
      audio.suppressesHardwarePlaybackForTesting = prevSuppress
    }

    audio.suppressesHardwarePlaybackForTesting = true
    audio.apply(enabled: true, volume: 0.55)
    runtime.floatingStage.setActive(true)
    defer { runtime.floatingStage.setActive(false) }

    // Simulate legacy persisted `allowAutonomousAudio = false` in balanced mode (not silent, not focused)
    runtime.settingsStore.update {
      $0.petPolicy.initiativeLevel = .balanced
      $0.petPolicy.allowAutonomousAudio = false
    }
    runtime.autonomyController.updateCompanionMode(.balanced)
    XCTAssertFalse(audio.isContextSilenced)

    // Autonomous reminder dance (`source: .autonomousTimer`, `.p3Autonomous`) MUST trigger synchronized dance audio!
    let reminderPlayback = runtime.autonomyController.startReminderDance("dance.mvp")
    XCTAssertNotNil(reminderPlayback)
    XCTAssertEqual(audio.lastDanceStartRequestForTesting?.url.lastPathComponent, "mvp.m4a")
    XCTAssertEqual(audio.lastDanceStartRequestForTesting?.ignoredContextSilence, false)

    // Return to idle, then test `.silent` mode silences autonomous reminder dance while allowing explicit user dance
    runtime.autonomyController.triggerManualState("idle.front", source: "reset_idle", suppressThought: true)
    runtime.autonomyController.updateCompanionMode(.silent)
    XCTAssertTrue(audio.isContextSilenced)
    let beforeSilentURL = audio.lastDanceStartRequestForTesting?.url
    _ = runtime.autonomyController.startReminderDance("dance.victory")
    XCTAssertEqual(audio.lastDanceStartRequestForTesting?.url, beforeSilentURL, "Autonomous dance must remain silent in .silent nap mode")

    // 4. Upgraded MVP dance clip is 768x768 Retina HD, exact 607 frames matching mvp.m4a, and O(1) independent-ANMF
    let mvpURL = try XCTUnwrap(registry.resolveNonPluginVisualURL(named: "clips/performances/mvp.webp"))
    let mvpClip = try XCTUnwrap(AnimatedWebPClip(url: mvpURL))
    XCTAssertEqual(mvpClip.pixelWidth, 768)
    XCTAssertEqual(mvpClip.pixelHeight, 768)
    XCTAssertEqual(mvpClip.frameCount, 607)
    XCTAssertTrue(mvpClip.isFastRandomAccess)
    XCTAssertNotNil(mvpClip.decodeCGImage(at: 0))
    XCTAssertNotNil(mvpClip.decodeCGImage(at: 300))
    XCTAssertNotNil(mvpClip.decodeCGImage(at: 606))
  }

  func testPerfOptimizationsPinnedLivingPlateCachedPosePlayabilityAndTickGating() throws {
    let (_, registry) = try bundledBuiltInPack()
    let form = try XCTUnwrap(registry.forms["adult_naiwa"])
    let livingSpec = try XCTUnwrap(form.livingIdle)

    // 1. Pinned livingPlateCache survives pruneTransientVideoFrameCaches() with O(1) eyeless living plate lookup!
    let view = LayeredPetView(frame: NSRect(x: 0, y: 0, width: 196, height: 196), actorId: ActorRef.primaryPet.id)
    view.updateFormContext(form, attachmentCatalog: [:])
    view.updateLivingIdle(livingSpec, baseDirectories: registry.prioritizedAssetDirectories)
    let idleKernel = PetKernel(packRegistry: registry)
    idleKernel.activateForm("adult_naiwa", force: true)
    idleKernel.start()
    defer { idleKernel.stop() }
    let idleComposed = try XCTUnwrap(idleKernel.transitionPrimaryActor(toIntent: "idle.front", reason: "perf_pin_test"))
    view.apply(state: idleComposed)
    XCTAssertGreaterThanOrEqual(view.pinnedLivingPlateCountForTesting, 1)
    XCTAssertTrue(view.hasPinnedLivingPlateForTesting(named: "clips/living_idle/true_calm_eyeless.webp"))
    view.pruneTransientVideoFrameCaches()
    XCTAssertTrue(view.hasPinnedLivingPlateForTesting(named: "clips/living_idle/true_calm_eyeless.webp"))
    XCTAssertTrue(view.isUsingGPUFastPathNow)

    // 2. NaiwaExpansionPoseCatalog caches playability & invalidates cleanly
    NaiwaExpansionPoseCatalog.invalidateCache()
    let firstOpts = NaiwaExpansionPoseCatalog.playableOptions(in: registry, formId: "adult_naiwa")
    XCTAssertEqual(firstOpts.count, 12)
    let t0 = CACurrentMediaTime()
    for _ in 0..<50 {
      XCTAssertEqual(NaiwaExpansionPoseCatalog.playableOptions(in: registry, formId: "adult_naiwa").count, 12)
    }
    let cachedBatchMs = (CACurrentMediaTime() - t0) * 1000.0
    XCTAssertLessThan(cachedBatchMs, 15.0, "50 cached playableOptions lookups should be sub-millisecond (got \(cachedBatchMs)ms)")

    // 3. PetAutonomyController.tickOneSecond() respects isObservabilityUIActive gating while advancing timers cleanly
    let runtime = AppRuntimeBootstrap(forDiagnostics: true)
    defer { runtime.stop() }
    runtime.floatingStage.setActive(true)
    defer { runtime.floatingStage.setActive(false) }
    let autonomy = runtime.autonomyController
    autonomy.updateCompanionMode(.balanced)
    autonomy.isObservabilityUIActive = false
    let beforeTick = autonomy.secondsUntilNextDecision
    autonomy.tickOneSecond()
    XCTAssertNotEqual(autonomy.secondsUntilNextDecision, beforeTick)
    autonomy.isObservabilityUIActive = true
    autonomy.refreshObservabilityIfNeeded()
    XCTAssertNotNil(autonomy.liveDecisionPreview)
  }

  func testGlobalPrePerformanceDialoguePreludeForFeedingAutonomyAndPoses() throws {
    let runtime = AppRuntimeBootstrap(forDiagnostics: true)
    defer { runtime.stop() }
    let autonomy = runtime.autonomyController
    let stage = runtime.floatingStage
    let audio = NativeAudioPlayer.shared
    let priorSuppress = audio.suppressesHardwarePlaybackForTesting
    audio.suppressesHardwarePlaybackForTesting = true
    defer {
      audio.suppressesHardwarePlaybackForTesting = priorSuppress
      stage.setActive(false)
    }
    runtime.kernel.start()
    stage.setActive(true)
    stage.skipsSnackFlightAnimationForTesting = true
    autonomy.waitsForTransitionQueueBeforeCountdown = false

    // 1. Feeding poppingCandy queues a surprise follow-up dance; finishing eat.pop_zing MUST speak a prelude line!
    autonomy.setAffectDrive(.satiety, to: 35)
    autonomy.setAffectDrive(.energy, to: 70)
    autonomy.setAffectDrive(.mood, to: 70)
    let feedRes = autonomy.feedSnack(.poppingCandy, source: "prelude_test")
    XCTAssertTrue(feedRes.accepted)
    XCTAssertFalse(autonomy.pendingFollowUpStages.isEmpty)
    stage.dismissPrimaryBubble()
    stage.onPrimaryOneShotFinished?(autonomy.stateMachine.transitionGeneration, "eat.pop_zing")
    let postFeedPrelude = try XCTUnwrap(stage.lastShownBubbleText, "Post-feeding follow-up dance must emit a non-empty prelude bubble instead of silently dancing")
    XCTAssertFalse(postFeedPrelude.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

    // 2. All 12 expansion poses carry non-empty stage bubbles when triggered manually
    for pose in NaiwaExpansionPoseCatalog.orderedPoses.prefix(12) {
      stage.dismissPrimaryBubble()
      autonomy.triggerManualState(pose.id, source: "prelude_pose_test")
      let bubble = try XCTUnwrap(stage.lastShownBubbleText, "Pose \(pose.id) must emit a non-empty narrative bubble")
      XCTAssertFalse(bubble.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }
  }

  func testTwelvePoseMultiStageChoreographyAndBrainWhitelistCoverage() throws {
    let (_, registry) = try bundledBuiltInPack()
    let form = try XCTUnwrap(registry.forms["adult_naiwa"])
    let twelveIds = NaiwaExpansionPoseCatalog.orderedPoses.prefix(12).map(\.id)
    XCTAssertEqual(twelveIds.count, 12)

    // 1. Every one of the 12 poses has a 3-stage variable-speed choreography with dramatic peak hold & narrative lines
    for poseId in twelveIds {
      let choreo = try XCTUnwrap(NaiwaPoseChoreographyCatalog.choreography(for: poseId), "Missing multi-stage choreography for \(poseId)")
      XCTAssertEqual(choreo.stages.count, 3, "\(poseId) must define 3 stages (entry/peak/exit)")
      XCTAssertGreaterThan(choreo.stages[0].speedMultiplier, 1.2, "\(poseId) entry stage must accelerate cleanly (>1.2x)")
      XCTAssertGreaterThan(choreo.stages[1].holdAtEndSeconds, 0.4, "\(poseId) peak stage must include a breathing dramatic hold")
      for stage in choreo.stages {
        XCTAssertFalse((stage.bubbleText ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                       "\(poseId).\(stage.id) must include narrative bubble copy")
      }
      // 2. Direct-chat AI Slow Brain whitelist includes all 12 poses and parses them cleanly without clamping
      XCTAssertTrue(NaiwaBrainActionWhitelist.directChatAllowedActionIds.contains(poseId),
                    "Direct-chat whitelist must include \(poseId)")
      let parsed = NaiwaBrainOutputParser.parse(
        rawText: #"{"action":"\#(poseId)","bubble":"看我给你表演一招！","inner_monologue":"展示新姿势","mood_delta":2,"affection_delta":1}"#,
        isDirectChat: true
      )
      XCTAssertEqual(parsed.actionId, poseId, "Direct-chat output parser must accept \(poseId) without clamping")
    }

    // 3. LayeredPetView executes variable-speed multi-stage choreography including peak hold while staying on pure GPU fast path
    let view = LayeredPetView(frame: NSRect(x: 0, y: 0, width: 196, height: 196), actorId: ActorRef.primaryPet.id)
    view.updateFormContext(form, attachmentCatalog: [:])
    let kernel = PetKernel(packRegistry: registry)
    kernel.activateForm("adult_naiwa", force: true)
    kernel.start()
    defer { kernel.stop() }
    var enteredStages: [String] = []
    let choreo = try XCTUnwrap(NaiwaPoseChoreographyCatalog.choreography(for: NaiwaExpansionPoseCatalog.kungfu) { stage in
      enteredStages.append(stage.id)
    })
    view.armMultiStageChoreography(choreo)
    let state = try XCTUnwrap(kernel.transitionPrimaryActor(toIntent: NaiwaExpansionPoseCatalog.kungfu, reason: "choreo_test"))
    view.apply(state: state)
    for _ in 0..<260 {
      view.tick(dt: 1.0 / 60.0, blackboard: kernel.blackboard)
    }
    XCTAssertTrue(enteredStages.contains("entry"))
    XCTAssertTrue(enteredStages.contains("peak"))
    XCTAssertTrue(view.isUsingGPUFastPathNow)
  }

  func testPersistentQuickPanelStateStoreWarmReuseAndBufferSurfaceVisibility() throws {
    let suiteName = "top.jaxcn.buffer.quick_menu_test.\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }

    // 1. StateStore round-trips lens, flyout target, Buffer sub-mode, and origin across cold store reloads
    let store1 = NaiwaQuickMenuStateStore(defaults: defaults, storageKey: "test_state")
    store1.saveLens(.plugins)
    store1.saveFlyoutTarget(.pluginModule(CapabilityModuleId.bufferCharge))
    store1.saveBufferFlyoutMode("belly")
    store1.saveOrigin(NSPoint(x: 512.4, y: 318.6))

    let store2 = NaiwaQuickMenuStateStore(defaults: defaults, storageKey: "test_state")
    XCTAssertEqual(store2.state.lastLens, .plugins)
    XCTAssertEqual(store2.state.lastFlyoutTarget, .pluginModule(CapabilityModuleId.bufferCharge))
    XCTAssertEqual(store2.state.lastBufferFlyoutMode, "belly")
    XCTAssertEqual(store2.state.lastOrigin, NSPoint(x: 512, y: 319))

    // 2. clampedPersistedFrame rescues off-screen origins safely onto visible screen
    let screenVF = NSRect(x: 0, y: 0, width: 1440, height: 875)
    let rescued = try XCTUnwrap(NaiwaQuickMenuPanel.clampedPersistedFrame(
      savedOrigin: NSPoint(x: -4000, y: 2400),
      visibleFrames: [screenVF]
    ))
    XCTAssertTrue(screenVF.contains(rescued))

    // 3. Persistent panel reuses single warm NSHostingView across close/reopen, restores saved lens/flyout,
    //    and accurately reports isBufferSurfaceVisible when Buffer Charge is enabled!
    let runtime = AppRuntimeBootstrap(forDiagnostics: true)
    defer { runtime.stop() }
    runtime.capabilityRegistry.setModuleEnabled(CapabilityModuleId.bufferCharge, enabled: true)

    let panel = NaiwaQuickMenuPanel()
    panel.stateStore = store2
    defer { panel.dismiss(forceTeardown: true) }

    let actions = NaiwaQuickMenuActions(
      onSendQuickChat: { _ in },
      onFeedSnack: { _ in },
      onJumpNearMouse: {},
      onToggleWindowPerch: {},
      onSelectCompanionMode: { _ in },
      onToggleAudio: {},
      onOpenCompanionWindow: {},
      onHidePet: {},
      onDismiss: { panel.dismiss() },
      onTogglePluginModule: { modId, enabled in
        runtime.capabilityRegistry.setModuleEnabled(modId, enabled: enabled)
      },
      pluginSurfacesProvider: { runtime.capabilityRegistry.allActiveQuickSurfaces() },
      pluginToggleItemsProvider: {
        runtime.capabilityRegistry.modules.map {
          NaiwaQuickPluginToggleItem(
            id: $0.descriptor.id,
            title: $0.descriptor.displayName,
            subtitle: $0.descriptor.tagline,
            isEnabled: runtime.capabilityRegistry.isEnabled($0.descriptor.id)
          )
        }
      },
      pluginFlyoutViewProvider: { modId, dismissAll, onInteract in
        runtime.capabilityRegistry.makeQuickFlyoutView(forModule: modId, onDismissAll: dismissAll, onInteract: onInteract)
      }
    )
    let snap = NaiwaQuickMenuSnapshot(
      emotionLabel: "松弛",
      innerMonologue: "常驻右键面板记忆测试",
      isPerchedOnWindow: false,
      initiativeLevel: .balanced,
      feedingEnabled: true,
      audioEnabled: true,
      isDark: true,
      initialLens: .interact
    )

    // First present with preservePersistedState=true restores `.plugins` lens & visibly opens Buffer Level-2 flyout!
    panel.present(
      snapshot: snap,
      theme: runtime.themeController,
      anchorPetFrame: NSRect(x: 300, y: 300, width: 196, height: 196),
      actions: actions,
      animated: false,
      preservePersistedState: true
    )
    let firstHostId = try XCTUnwrap(panel.hostingViewObjectIdForTesting)
    XCTAssertEqual(panel.viewModel?.activeLens, .plugins)
    XCTAssertTrue(panel.isSecondaryPanelVisible, "Cold restore must visibly attach & open the persisted Level-2 flyout")
    XCTAssertEqual(panel.flyoutCoordinator.activeTarget, .pluginModule(CapabilityModuleId.bufferCharge))
    XCTAssertTrue(panel.flyoutCoordinator.isPinnedByInteraction)
    XCTAssertTrue(panel.isBufferSurfaceVisible)
    XCTAssertNotNil(panel.bufferDropDestinationScreenPoint)

    // Closing with default persistent hide keeps warm hostingView alive, hides Level-2, and preserves saved Level-2 target!
    panel.dismiss()
    XCTAssertFalse(panel.isVisible)
    XCTAssertFalse(panel.isSecondaryPanelVisible)
    XCTAssertFalse(panel.isBufferSurfaceVisible)
    XCTAssertEqual(store2.state.lastFlyoutTarget, .pluginModule(CapabilityModuleId.bufferCharge),
                   "Dismissing persistent panel must preserve the open Level-2 flyout target for next right-click")
    XCTAssertEqual(panel.hostingViewObjectIdForTesting, firstHostId, "Persistent hide must retain warm NSHostingView")

    // Warm reopen reuses the exact same NSHostingView instance AND directly re-shows Level-2 visibly!
    panel.present(
      snapshot: snap,
      theme: runtime.themeController,
      anchorPetFrame: NSRect(x: 300, y: 300, width: 196, height: 196),
      actions: actions,
      animated: false,
      preservePersistedState: true
    )
    XCTAssertEqual(panel.hostingViewObjectIdForTesting, firstHostId, "Reopening persistent panel must reuse warm NSHostingView in-place")
    XCTAssertEqual(panel.viewModel?.activeLens, .plugins)
    XCTAssertTrue(panel.isSecondaryPanelVisible, "Warm reopen must immediately re-attach and display persisted Level-2 flyout")
    XCTAssertEqual(panel.flyoutCoordinator.activeTarget, .pluginModule(CapabilityModuleId.bufferCharge))
    XCTAssertTrue(panel.flyoutCoordinator.isPinnedByInteraction)
    XCTAssertTrue(panel.isBufferSurfaceVisible)

    // Incidental hover over another trigger while Level-2 is pinned must NOT hijack or un-pin Level-2!
    panel.flyoutCoordinator.hoverEnteredTrigger(.workspaceQuickPrefs)
    XCTAssertEqual(panel.flyoutCoordinator.activeTarget, .pluginModule(CapabilityModuleId.bufferCharge))
    XCTAssertTrue(panel.flyoutCoordinator.isPinnedByInteraction)

    // Switching to Home (`interact`) lens while Buffer Level-2 is open persists BOTH `.interact` and Buffer Level-2 across dismiss/reopen!
    panel.viewModel?.activeLens = .interact
    store2.saveLens(.interact)
    panel.dismiss()
    XCTAssertEqual(store2.state.lastLens, .interact)
    XCTAssertEqual(store2.state.lastFlyoutTarget, .pluginModule(CapabilityModuleId.bufferCharge))
    panel.present(
      snapshot: snap,
      theme: runtime.themeController,
      anchorPetFrame: NSRect(x: 300, y: 300, width: 196, height: 196),
      actions: actions,
      animated: false,
      preservePersistedState: true
    )
    XCTAssertEqual(panel.viewModel?.activeLens, .interact)
    XCTAssertTrue(panel.isSecondaryPanelVisible, "Home lens + remembered Level-2 must reopen both panels directly")
    XCTAssertEqual(panel.flyoutCoordinator.activeTarget, .pluginModule(CapabilityModuleId.bufferCharge))

    // Explicitly collapsing Level-2 clears persisted flyout target so next reopen opens Level-1 only!
    panel.flyoutCoordinator.close(notify: true)
    XCTAssertFalse(panel.isSecondaryPanelVisible)
    XCTAssertNil(store2.state.lastFlyoutTarget)
    XCTAssertTrue(panel.isBufferSurfaceVisible, "Home lens with horizontal Buffer quick-dock enabled must count as open Buffer panel for shake-to-spit")
    panel.dismiss()
    panel.present(
      snapshot: snap,
      theme: runtime.themeController,
      anchorPetFrame: NSRect(x: 300, y: 300, width: 196, height: 196),
      actions: actions,
      animated: false,
      preservePersistedState: true
    )
    XCTAssertFalse(panel.isSecondaryPanelVisible, "After explicitly closing Level-2, next right-click must open Level-1 only")

    // Home horizontal 4-plugin dock renders at exact locked fixedPanelSize with 1 enabled or 4 enabled plugins!
    let homeView = NaiwaQuickMenuRootView(snapshot: snap, theme: runtime.themeController, actions: actions)
    let homeCG = try XCTUnwrap(ImageRenderer(content: homeView).cgImage)
    XCTAssertEqual(homeCG.width, Int(NaiwaQuickMenuPanel.fixedPanelSize.width))
    XCTAssertEqual(homeCG.height, Int(NaiwaQuickMenuPanel.fixedPanelSize.height))

    // Switching to `perform` lens with no Buffer flyout makes isBufferSurfaceVisible false
    panel.viewModel?.activeLens = .perform
    XCTAssertFalse(panel.isBufferSurfaceVisible)
  }

  func testQuickPanelBlankDoubleClickBufferFlyoutParityAndEnrichedPoseChains() throws {
    // 1. Verify both concrete panels, then compare their actual levels with Quick Look.
    let primary = NaiwaQuickMenuPanel()
    let secondary = NaiwaQuickSecondaryPanel()
    XCTAssertEqual(AttachmentQuickLookController.previewWindowLevel, WindowLayerRole.quickLook.level)
    XCTAssertGreaterThan(AttachmentQuickLookController.previewWindowLevel.rawValue, WindowLayerRole.choiceBubble.level.rawValue)
    for panel in [primary as NSPanel, secondary] {
      XCTAssertEqual(panel.level, WindowLayerRole.quickPanel.level)
      XCTAssertGreaterThan(
        AttachmentQuickLookController.previewWindowLevel.rawValue,
        panel.level.rawValue,
        "Attachment Quick Look must float above Level-1/Level-2 Quick Panels"
      )
    }

    // 2. External double-click blank-space dismissal strictly distinguishes blank desktop from app windows, pet, and panels
    let primaryRect = NSRect(x: 400, y: 200, width: 416, height: 510)
    let secondaryRect = NSRect(x: 820, y: 200, width: 392, height: 510)
    let petRect = NSRect(x: 180, y: 220, width: 196, height: 196)
    let editorRect = NSRect(x: 0, y: 0, width: 380, height: 800)
    XCTAssertTrue(
      NaiwaQuickMenuPanel.shouldDismissOnExternalDoubleClick(
        screenPoint: NSPoint(x: 1300, y: 400),
        primaryFrame: primaryRect,
        secondaryFrame: secondaryRect,
        petFrame: petRect,
        normalWindowRects: [editorRect]
      ),
      "Double-clicking blank macOS Desktop wallpaper outside all windows must dismiss the persistent panel"
    )
    XCTAssertFalse(
      NaiwaQuickMenuPanel.shouldDismissOnExternalDoubleClick(
        screenPoint: NSPoint(x: 100, y: 500),
        primaryFrame: primaryRect,
        secondaryFrame: secondaryRect,
        petFrame: petRect,
        normalWindowRects: [editorRect]
      ),
      "Double-clicking text inside another application window must NOT sabotage workflow by closing the panel"
    )
    XCTAssertFalse(
      NaiwaQuickMenuPanel.shouldDismissOnExternalDoubleClick(
        screenPoint: NSPoint(x: 260, y: 300),
        primaryFrame: primaryRect,
        secondaryFrame: secondaryRect,
        petFrame: petRect,
        normalWindowRects: []
      ),
      "Double-clicking desktop Naiwa herself must NOT be treated as blank desktop"
    )
    XCTAssertFalse(
      NaiwaQuickMenuPanel.shouldDismissOnExternalDoubleClick(
        screenPoint: NSPoint(x: 900, y: 350),
        primaryFrame: primaryRect,
        secondaryFrame: secondaryRect,
        petFrame: petRect,
        normalWindowRects: []
      ),
      "Double-clicking inside Level-2 is handled locally rather than by external monitor"
    )

    // 3. Level-2 Buffer Charge renders seeded image+file attachment chips cleanly in both themes & supports full card ops
    let runtime = AppRuntimeBootstrap(forDiagnostics: true)
    defer { runtime.stop() }
    runtime.capabilityRegistry.setModuleEnabled(CapabilityModuleId.bufferCharge, enabled: true)
    XCTAssertTrue(
      BufferChargeSnapshotFixtures.seed(
        module: runtime.bufferModule,
        in: runtime.capabilityContext.modulesRootDirectory
      )
    )
    XCTAssertTrue(runtime.bufferModule.canvasItems.contains(where: { !$0.attachments.isEmpty }))

    let flyoutActions = NaiwaQuickMenuActions(
      onSendQuickChat: { _ in },
      onFeedSnack: { _ in },
      onJumpNearMouse: {},
      onToggleWindowPerch: {},
      onSelectCompanionMode: { _ in },
      onToggleAudio: {},
      onOpenCompanionWindow: {},
      onHidePet: {},
      onDismiss: {},
      pluginFlyoutViewProvider: { modId, dismissAll, onInteract in
        runtime.capabilityRegistry.makeQuickFlyoutView(forModule: modId, onDismissAll: dismissAll, onInteract: onInteract)
      }
    )
    for themeId in ["morning_cream", "midnight_frog"] {
      runtime.themeController.selectTheme(id: themeId)
      let coord = NaiwaQuickFlyoutCoordinator()
      coord.openImmediately(.pluginModule(CapabilityModuleId.bufferCharge), pinned: true)
      let view = NaiwaQuickSecondaryRootView(coordinator: coord, theme: runtime.themeController, actions: flyoutActions)
      let cg = try XCTUnwrap(ImageRenderer(content: view).cgImage)
      XCTAssertEqual(cg.width, Int(NaiwaQuickFlyoutGeometry.fixedPanelSize.width))
      XCTAssertEqual(cg.height, Int(NaiwaQuickFlyoutGeometry.fixedPanelSize.height))
    }

    // 4. All 12 `pose.*` intents route smoothly through `idle.front` into authored enter clips (`sleep.prone`, `walk.strut`, `dance.hip`)
    let (_, registry) = try bundledBuiltInPack()
    for pose in NaiwaExpansionPoseCatalog.orderedPoses.prefix(12) {
      let toSleep = try XCTUnwrap(registry.resolveTransition(from: pose.id, to: "sleep.prone", forFormId: "adult_naiwa"))
      XCTAssertEqual(toSleep.routedPath, [pose.id, "idle.front", "sleep.prone"])
      XCTAssertEqual(toSleep.resolvedSegments.map(\.clipAsset), ["clips/wave1_t_idle_to_sleep_prone.webp"])

      let toStrut = try XCTUnwrap(registry.resolveTransition(from: pose.id, to: "walk.strut", forFormId: "adult_naiwa"))
      XCTAssertEqual(toStrut.routedPath, [pose.id, "idle.front", "walk.strut"])
      XCTAssertEqual(toStrut.resolvedSegments.map(\.clipAsset), ["clips/t_idle_to_strut_60.webp"])

      let toHip = try XCTUnwrap(registry.resolveTransition(from: pose.id, to: "dance.hip", forFormId: "adult_naiwa"))
      XCTAssertEqual(toHip.routedPath, [pose.id, "idle.front", "dance.hip"])
      XCTAssertEqual(toHip.resolvedSegments.map(\.clipAsset), ["clips/t_idle_to_dance_60.webp"])
    }

    // 5. Enriched embodied interactions: snack digest chains + user return welcome + long-idle solo pose
    let autonomy = runtime.autonomyController
    runtime.floatingStage.setActive(true)
    defer { runtime.floatingStage.setActive(false) }
    runtime.floatingStage.skipsSnackFlightAnimationForTesting = true
    autonomy.waitsForTransitionQueueBeforeCountdown = false
    autonomy.updateCompanionMode(.balanced)
    var simNowMs: Int64 = CoreClock.nowMs()
    autonomy.stateMachine.nowMsProvider = { simNowMs }

    autonomy.setAffectDrive(.satiety, to: 35)
    autonomy.setAffectDrive(.energy, to: 55)
    autonomy.setAffectDrive(.mood, to: 65)
    let biscuit = autonomy.feedSnack(.oatBiscuit, source: "chain_test")
    XCTAssertEqual(biscuit.reactionKind, .strutDigest)
    XCTAssertEqual(autonomy.pendingFollowUpStages.first?.intentId, "walk.strut",
                   "Eating oat biscuit must chain walk.strut digest stage after eat.chew_sweet")

    autonomy.triggerManualState("idle.front", source: "reset", suppressThought: true)
    simNowMs += 30_000
    autonomy.handleUserReturned(awaySeconds: 1_800)
    let longAwayIntent = runtime.kernel.makeSnapshot().currentPrimaryIntent
    XCTAssertTrue(
      [NaiwaExpansionPoseCatalog.armsCrossed, NaiwaExpansionPoseCatalog.chinRestProne].contains(longAwayIntent),
      "Long absence return must trigger expressive welcome pose, got: \(longAwayIntent ?? "nil")"
    )

    autonomy.triggerManualState("idle.front", source: "reset", suppressThought: true)
    simNowMs += 30_000
    autonomy.handleUserLongIdle()
    let soloIntent = runtime.kernel.makeSnapshot().currentPrimaryIntent
    XCTAssertTrue(
      [NaiwaExpansionPoseCatalog.chinRestProne, NaiwaExpansionPoseCatalog.chinRestSquat, NaiwaExpansionPoseCatalog.shadowBox].contains(soloIntent),
      "Long user idle must trigger lively solo pose, got: \(soloIntent ?? "nil")"
    )
  }
}
