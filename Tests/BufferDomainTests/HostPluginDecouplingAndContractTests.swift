import Cocoa
import PetCore
import SwiftUI
import XCTest
@testable import JaxBufferApp

@MainActor
final class HostPluginDecouplingAndContractTests: XCTestCase {
  private final class Lifetime {}

  @MainActor
  private final class Probe: DropReceivingCapability, LiftShakeHandlingCapability,
      WindowPresentationCapability, SystemLifecycleObservingCapability,
      NaturalCommandHandlingCapability, PetInternalDragSource {
    let descriptor = CapabilityModuleDescriptor(id: "test_probe", displayName: "Probe",
      tagline: "", detailDescription: "", categoryLabel: "", iconKind: .modulesGrid)
    var isActive = false
    var events: [String] = []
    var lifecycle: [CapabilityLifecycleEvent] = []
    var activation: UUID?
    let windowRoute = "fixture.window"
    let routeAlias = "fixture"
    let windowLayout = CapabilityWindowLayout.canvas
    let acceptsExternalDrop = true
    let internalDropType: NSPasteboard.PasteboardType? = .init("org.example.drag")
    var sourceModuleID: String { descriptor.id }

    func activate(context: CapabilityRuntimeContext) {
      isActive = true
      activation = context.playbackActivation(for: descriptor.id)
    }
    func deactivate(context: CapabilityRuntimeContext) { isActive = false }
    func contributedTabs() -> [CapabilityTabDescriptor] { [] }
    func makeTabView(routeId: String, context: CapabilityRuntimeContext) -> AnyView? { nil }
    func handleExternalDrop(text: String?, fileURLs: [URL], imageData: Data?, screenPoint: NSPoint,
                            onParasiteStage: Bool, context: CapabilityRuntimeContext) -> Bool {
      events.append(onParasiteStage ? "docked" : "desktop")
      return text == "ok"
    }
    func handleInternalDrop(_ source: any PetInternalDragSource) -> Bool { source.confirmDropOnPet() }
    func confirmDropOnPet() -> Bool { events.append("inside"); return true }
    func handleDesktopDropHoverChanged(hovering: Bool, isInternalCard: Bool) {
      if hovering && isInternalCard { events.append("hover") }
    }
    func handleDesktopDropApproachChanged(approaching: Bool, isInternalCard: Bool, directionX: CGFloat) {
      if approaching && isInternalCard && directionX < 0 { events.append("approach") }
    }
    func handleDesktopLiftShakeProgress(step: Int, nowMs: Int64) -> Bool {
      events.append("progress"); return step == 3 && nowMs == 101
    }
    func handleDesktopPetShaken(nowMs: Int64) -> Bool { events.append("shake"); return nowMs == 102 }
    func handleDesktopLiftShakeSessionEnded() { events.append("end") }
    func cancelLiftEffects(_ token: LiftSessionToken) { events.append("cancel") }
    func windowPresentationChanged(visible: Bool, frame: NSRect?) {
      events.append(visible && frame != nil ? "show" : "hide")
    }
    func workbenchPresentationChanged(visible: Bool, frame: NSRect?) {
      events.append(visible ? "open" : "close")
    }
    func handleLifecycle(_ event: CapabilityLifecycleEvent) { lifecycle.append(event) }
    func handleNaturalCommand(_ input: String) -> String? {
      events.append("command"); return input == "ping" ? "pong" : nil
    }
  }

  private func enableProbe(_ runtime: AppRuntimeBootstrap) -> Probe {
    let probe = Probe()
    runtime.capabilityRegistry.register(probe)
    runtime.capabilityRegistry.setModuleEnabled(probe.descriptor.id, enabled: true)
    return probe
  }

  func testNativeHostContainsNoConcreteCapabilityOrBusinessAssetReferences() throws {
    let app = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
      .deletingLastPathComponent().appendingPathComponent("Sources/JaxBufferApp")
    let files = try XCTUnwrap(FileManager.default.enumerator(at: app, includingPropertiesForKeys: nil))
    let forbidden = [
      #"buffer[_. -]?charge|wellness[_. -]?reminder|mini[_. -]?game|ai[_. -]?chat"#,
      #"plugin\.buffer\.|buffer_vortex|bufferblackholevortex|triggerbuffer|claybuffer|nativebuffer"#,
      #"capabilitymoduleid\s*\.|bufferdomain|deliveryengine|attachmentquicklook|bufferbelly"#,
      #"onBodyCues|onBodyPresentation|onPlaybackInvalidated"#,
      #"reminder|physical\.shake(Spit|Empty)|buffer(Attachment|Store|PetBridge|Item)|Buffer card"#,
      #"充能|寻蛙|吞卡|吞完卡|吐卡|吐回卡|黑洞漩涡"#,
    ]
    var hostFiles: Set<String> = []
    for case let file as URL in files where file.pathExtension == "swift" {
      let source = try String(contentsOf: file, encoding: .utf8)
      let relative = String(file.path.dropFirst(app.path.count + 1))
      if relative.hasPrefix("NativeHost/") {
        hostFiles.insert(file.lastPathComponent)
        for pattern in forbidden {
          if let range = source.range(of: pattern, options: [.regularExpression, .caseInsensitive]) {
            XCTFail("\(relative) imports plugin knowledge: \(source[range])")
          }
        }
      }
      if !relative.hasPrefix("Capabilities/") && relative != "Bootstrap/AppRuntimeBootstrap.swift" {
        XCTAssertNil(source.range(of: #"(BufferCharge|MiniGame|WellnessReminder|AIChat)CapabilityModule\s*\("#,
                                  options: .regularExpression), relative)
      }
    }
    for name in ["LayeredPetView", "StageAdapters", "PetAutonomyController", "BufferWindowController",
                 "PetPlaybackSessionController", "PetHitTestGeometry", "PetOverlayRenderer", "PetSpriteLayerRenderer",
                 "PetTransitionCoordinator", "PetLocomotionController", "PetInteractionController",
                 "PetBehaviorScheduler", "NaiwaThinkingTheater"] {
      XCTAssertTrue(hostFiles.contains(name + ".swift"), "Missing scanned source \(name)")
    }
  }

  func testRegistryRoutesOnlyActivatedFocusedCapabilities() throws {
    let runtime = AppRuntimeBootstrap(forDiagnostics: true)
    defer { runtime.stop() }
    let registry = runtime.capabilityRegistry
    let probe = enableProbe(runtime)
    let owner = try XCTUnwrap(probe.activation)
    let stage = runtime.floatingStage
    XCTAssertEqual(registry.liftOwner, owner)
    XCTAssertEqual(stage.internalDropTypes, [try XCTUnwrap(probe.internalDropType)])
    XCTAssertTrue(stage.onExternalDropFeed?("ok", [], nil, .zero) == true)
    XCTAssertTrue(runtime.capabilityContext.parasiteStage.requestExternalDrop?("ok", [], nil, .zero) == true)
    XCTAssertTrue(stage.onInternalDrop?(probe) == true)
    stage.onDropHoverStateChanged?(true, true)
    stage.onDropApproachChanged?(true, true, -1)
    XCTAssertTrue(registry.shakeProgress(3, nowMs: 101))
    XCTAssertTrue(registry.shakeDetected(nowMs: 102))
    registry.cancelLiftEffects(.init(sessionID: UUID(), mountGeneration: 1, ownerActivationID: UUID()))
    registry.cancelLiftEffects(.init(sessionID: UUID(), mountGeneration: 1, ownerActivationID: owner))
    registry.endShakeSession()
    XCTAssertEqual(registry.windowLayout(for: probe.windowRoute), .canvas)
    registry.presentWindow(route: "unrelated", visible: true, frame: .zero)
    registry.presentWindow(route: probe.windowRoute, visible: true, frame: .zero)
    registry.presentWindow(route: probe.windowRoute, visible: false, frame: nil)
    runtime.capabilityContext.presentWorkbench(probe, visible: true)
    runtime.capabilityContext.presentWorkbench(probe, visible: false)
    XCTAssertEqual(registry.dispatchNaturalCommand("ping"), "pong")
    let lifecycle: [CapabilityLifecycleEvent] = [.foreground, .background, .screenSaverStarted, .sleep, .wake, .screenSaverStopped]
    for event in lifecycle { registry.dispatchLifecycle(event) }
    let expected = ["desktop", "docked", "inside", "hover", "approach", "progress", "shake",
                    "cancel", "end", "show", "hide", "open", "close", "command"]
    XCTAssertEqual(probe.events, expected)
    XCTAssertEqual(probe.lifecycle, lifecycle)
    registry.setModuleEnabled(probe.descriptor.id, enabled: false)
    XCTAssertNil(registry.liftOwner)
    XCTAssertTrue(stage.internalDropTypes.isEmpty)
    XCTAssertFalse(registry.dispatchInternalDrop(probe))
    XCTAssertFalse(registry.dispatchExternalDrop(text: "ok", fileURLs: [], imageData: nil,
                                                screenPoint: .zero, onParasiteStage: false))
    XCTAssertFalse(registry.shakeDetected())
    XCTAssertNil(registry.dispatchNaturalCommand("ping"))
    registry.presentWindow(route: probe.windowRoute, visible: true, frame: .zero)
    runtime.capabilityContext.presentWorkbench(probe, visible: true)
    registry.dispatchLifecycle(.wake)
    XCTAssertEqual(probe.lifecycle, lifecycle + [.willUnload])
    XCTAssertEqual(probe.events, expected)
  }

  func testSleepAndScreenSaverReleaseIndependentlyAcrossActivation() {
    let runtime = AppRuntimeBootstrap(forDiagnostics: true)
    defer { runtime.stop() }
    let registry = runtime.capabilityRegistry
    let game = runtime.miniGameModule
    let id = game.descriptor.id
    registry.dispatchLifecycle(.screenSaverStarted)
    registry.setModuleEnabled(id, enabled: true)
    XCTAssertTrue(game.isSuspended)
    registry.dispatchLifecycle(.sleep)
    registry.dispatchLifecycle(.screenSaverStopped)
    XCTAssertTrue(game.isSuspended)
    registry.dispatchLifecycle(.wake)
    XCTAssertFalse(game.isSuspended)
    registry.dispatchLifecycle(.sleep)
    registry.dispatchLifecycle(.screenSaverStarted)
    registry.dispatchLifecycle(.wake)
    XCTAssertTrue(game.isSuspended)
    registry.setModuleEnabled(id, enabled: false)
    registry.dispatchLifecycle(.screenSaverStopped)
    registry.setModuleEnabled(id, enabled: true)
    XCTAssertFalse(game.isSuspended)
  }

  func testTimedOverlayRejectsStaleMountAndRetiresWithOwner() throws {
    _ = NSApplication.shared
    let runtime = AppRuntimeBootstrap(forDiagnostics: true)
    let stage = runtime.floatingStage
    defer { stage.setActive(false); runtime.stop() }
    runtime.kernel.start()
    let probe = enableProbe(runtime)
    stage.setActive(true)
    let view = try XCTUnwrap(stage.primaryActorPanel?.petView)
    let owner = try XCTUnwrap(probe.activation)
    let generation = view.mountGeneration
    runtime.kernel.transitionPrimaryActor(toIntent: "emotion.happy", reason: "fixture",
                                          audioAllowed: false, playsTransition: false)
    let effect = AnimatedOverlayEffectSpec(channel: .init("fixture.spark"), assetURI: "clips/emotion_curious.webp",
                                          anchor: .crown, timing: .timed(duration: 0.10), scale: 0.35)
    let lift = LiftSessionToken(sessionID: UUID(), mountGeneration: generation, ownerActivationID: owner)
    stage.playTimedOverlay(effect, token: .init(sessionID: UUID(), mountGeneration: generation + 1, ownerActivationID: owner))
    XCTAssertFalse(view.isOverlayActive)
    stage.playTimedOverlay(effect, token: lift)
    XCTAssertTrue(view.isOverlayActive)
    XCTAssertEqual(view.lastOverlayChannel, effect.channel)
    XCTAssertEqual(view.committedOverlayFrame, 0)
    for _ in 0..<7 { view.tick(dt: 1.0 / 60, blackboard: runtime.kernel.blackboard) }
    XCTAssertFalse(view.isOverlayActive)
    stage.playTimedOverlay(effect, token: lift)
    XCTAssertTrue(view.isOverlayActive)
    runtime.capabilityContext.unmountPluginAssets(moduleId: probe.descriptor.id)
    XCTAssertFalse(view.isOverlayActive)
    stage.playTimedOverlay(effect, token: lift)
    XCTAssertFalse(view.isOverlayActive)
  }

  func testSubscriptionLifetimeAcrossCancelDisableRemountAndUnload() throws {
    let runtime = AppRuntimeBootstrap(forDiagnostics: true)
    defer { runtime.stop() }
    let probe = enableProbe(runtime)
    let id = probe.descriptor.id
    let context = runtime.capabilityContext
    let registry = runtime.capabilityRegistry
    let owner = try XCTUnwrap(probe.activation)
    let performance = UUID()
    let router = runtime.floatingStage.playbackEvents
    func ticket(_ owner: UUID, _ performance: UUID) -> PlaybackIdentity {
      .init(requestID: UUID(), performanceID: performance, segmentOrdinal: 0, mountGeneration: 1,
            assetRevision: 1, dependentAssetRevision: 0, poseRevision: 1, ownerActivationID: owner,
            resolvedIntent: "fixture", segmentKind: .body)
    }
    var callbacks = 0
    func subscribe(_ owner: UUID, lifetime: Lifetime = Lifetime()) -> PlaybackSubscriptionToken? {
      context.subscribeToPlayback(moduleId: id, activationID: owner, performanceID: performance) { [lifetime] _ in
        withExtendedLifetime(lifetime) { callbacks += 1 }
      }
    }
    XCTAssertNil(subscribe(UUID()))
    XCTAssertNil(context.subscribeToPlayback(moduleId: "other", activationID: owner, performanceID: performance) { _ in })
    let manual = try XCTUnwrap(subscribe(owner))
    manual.cancel()
    manual.cancel()
    XCTAssertTrue(manual.isCancelled)
    var lifetime: Lifetime? = Lifetime()
    weak var weakLifetime: Lifetime?
    weakLifetime = lifetime
    let retained = try XCTUnwrap(subscribe(owner, lifetime: try XCTUnwrap(lifetime)))
    lifetime = nil
    XCTAssertNotNil(weakLifetime)
    router.publish(.cancelled(ticket(owner, UUID())))
    router.publish(.cancelled(ticket(UUID(), performance)))
    XCTAssertFalse(retained.isCancelled)
    registry.setModuleEnabled(id, enabled: false)
    XCTAssertTrue(retained.isCancelled)
    XCTAssertNil(weakLifetime)
    XCTAssertNil(subscribe(owner))
    registry.setModuleEnabled(id, enabled: true)
    let next = try XCTUnwrap(probe.activation)
    XCTAssertNotEqual(next, owner)
    let replacement = try XCTUnwrap(subscribe(next))
    router.publish(.cancelled(ticket(owner, performance)))
    XCTAssertEqual(callbacks, 0)
    XCTAssertFalse(replacement.isCancelled)
    context.unmountPluginAssets(moduleId: id)
    XCTAssertTrue(replacement.isCancelled)
    router.publish(.cancelled(ticket(next, performance)))
    XCTAssertEqual(callbacks, 0)
    XCTAssertTrue(context.mountPluginAssets(moduleId: id, packDirectory: nil))
    let lastOwner = try XCTUnwrap(context.playbackActivation(for: id))
    XCTAssertNotEqual(lastOwner, next)
    let completed = try XCTUnwrap(subscribe(lastOwner))
    router.finish(ticket(lastOwner, performance))
    XCTAssertTrue(completed.isCancelled)
    let cancelled = try XCTUnwrap(subscribe(lastOwner))
    let event = PlaybackEvent.cancelled(ticket(lastOwner, performance))
    router.publish(event)
    router.publish(event)
    XCTAssertEqual(callbacks, 1)
    XCTAssertTrue(cancelled.isCancelled)
    let unloading = try XCTUnwrap(subscribe(lastOwner))
    registry.deactivateAll()
    XCTAssertTrue(unloading.isCancelled)
    XCTAssertNil(context.playbackActivation(for: id))
    router.publish(event)
    XCTAssertEqual(callbacks, 1)
  }

  func testArbitraryModuleDrivesApproachAndFrameLockedOverlayOnBuiltinPose() throws {
    _ = NSApplication.shared
    let runtime = AppRuntimeBootstrap(forDiagnostics: true)
    let stage = runtime.floatingStage
    let kernel = runtime.kernel
    defer { stage.setActive(false); runtime.stop() }
    kernel.start()
    let probe = enableProbe(runtime)
    stage.setActive(true)
    let view = try XCTUnwrap(stage.primaryActorPanel?.petView)
    let context = runtime.capabilityContext
    let owner = try XCTUnwrap(probe.activation)
    XCTAssertEqual(runtime.capabilityRegistry.activeModuleIds, [probe.descriptor.id])
    let stance = ApproachStanceSpec(leanRadians: -0.07, showsAura: true)
    func ticks(_ count: Int) {
      for _ in 0..<count { view.tick(dt: 1.0 / 60, blackboard: kernel.blackboard) }
    }
    stage.setApproachStance(stance)
    ticks(36)
    XCTAssertEqual(view.activeApproachLeanForTesting, stance.leanRadians, accuracy: 0.0001)
    stage.setApproachStance(nil)
    ticks(36)
    XCTAssertEqual(view.activeApproachLeanForTesting, 0, accuracy: 0.0001)
    let intent = "emotion.happy"
    let spec = AnimatedOverlayEffectSpec(channel: .init("fixture.glow"), assetURI: "clips/emotion_curious.webp",
      anchor: .normalized(.init(x: 0.35, y: 0.65)), timing: .body(intent: intent, frames: 2..<6), scale: 0.25)
    context.installOverlay(spec, moduleId: probe.descriptor.id, activationID: owner)
    let performance = UUID()
    var presented: [Int] = []
    var committed: [Int] = []
    var cancellations: [UUID] = []
    let token = try XCTUnwrap(context.subscribeToPlayback(moduleId: probe.descriptor.id,
      activationID: owner, performanceID: performance) { event in
        switch event {
        case .presentation(let frame, _): presented.append(frame.frameIndex)
        case .cues(let frame, _):
          XCTAssertEqual(presented.last, frame.frameIndex)
          committed.append(frame.frameIndex)
        case .cancelled(let identity): cancellations.append(identity.performanceID)
        }
      })
    func play(_ performance: UUID) {
      view.preparePlayback(requestID: UUID(), ownerActivationID: owner, performanceID: performance)
      kernel.transitionPrimaryActor(toIntent: intent, reason: "fixture", audioAllowed: false, playsTransition: false)
    }
    play(performance)
    XCTAssertEqual(view.playbackIdentity?.performanceID, performance)
    for frame in 0...7 {
      if frame > 0 { ticks(1) }
      let active = (2..<6).contains(frame)
      XCTAssertEqual(view.committedBodyFrame, frame)
      XCTAssertEqual(view.isOverlayActive, active)
      XCTAssertEqual(view.committedOverlayFrame, active ? frame - 2 : nil)
      if active { XCTAssertEqual(view.lastOverlayChannel, spec.channel) }
      XCTAssertTrue(view.isUsingGPUFastPathNow)
    }
    XCTAssertEqual(presented, Array(0...7))
    XCTAssertEqual(committed, presented)
    kernel.transitionPrimaryActor(toIntent: "idle.front", reason: "fixture", audioAllowed: false, playsTransition: false)
    XCTAssertTrue(token.isCancelled)
    XCTAssertEqual(cancellations, [performance])
    play(UUID())
    ticks(3)
    XCTAssertTrue(view.isOverlayActive)
    stage.clearDropEffects(owner: UUID())
    XCTAssertTrue(view.isOverlayActive, "Clearing another module's drop effects must not revoke this module's active overlay")
    runtime.capabilityRegistry.setModuleEnabled(probe.descriptor.id, enabled: false)
    XCTAssertFalse(view.isOverlayActive)
    stage.setApproachStance(stance)
    ticks(36)
    XCTAssertEqual(view.activeApproachLeanForTesting, 0, accuracy: 0.0001)
    XCTAssertFalse(view.isOverlayActive)
    XCTAssertEqual(presented, Array(0...7))
    XCTAssertEqual(committed, presented)
    XCTAssertEqual(cancellations, [performance])
  }
}
