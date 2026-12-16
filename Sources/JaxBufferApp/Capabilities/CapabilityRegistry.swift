import Cocoa
import Foundation
import Observation
import PetCore
import SettingsDomain
import SwiftUI

@MainActor
protocol CapabilityActivationObserver: AnyObject {
  func activationChanged(moduleId: String, activationID: UUID?)
}

/// Live hot-pluggable Capability Registry managing activation, deactivation,
/// dynamic UI tabs, settings sections, context menus, and desktop stage affordances.
@MainActor
@Observable
public final class CapabilityRegistry {
  @ObservationIgnored private var suspension = CapabilitySuspension()
  public private(set) var modules: [any PetCapabilityModule] = []
  public private(set) var activeModuleIds: Set<String> = []
  public private(set) var revision: Int = 0

  @ObservationIgnored public let context: CapabilityRuntimeContext
  @ObservationIgnored public var onActiveRoutesChanged: (@MainActor (_ activeRouteIds: Set<String>) -> Void)?

  // Panels already receive the runtime's theme controller. Use its object
  // identity to scope subscriptions without retaining either runtime or panel.
  private static let registries = NSMapTable<ThemeController, CapabilityRegistry>(
    keyOptions: [.weakMemory, .objectPointerPersonality], valueOptions: .weakMemory
  )
  @ObservationIgnored private let activationObservers = NSHashTable<AnyObject>.weakObjects()

  static func registry(for theme: ThemeController) -> CapabilityRegistry? {
    registries.object(forKey: theme)
  }

  func observeActivations(_ observer: any CapabilityActivationObserver) {
    activationObservers.add(observer)
  }

  func removeActivationObserver(_ observer: any CapabilityActivationObserver) {
    activationObservers.remove(observer)
  }

  private func notifyActivation(_ moduleId: String, _ id: UUID?) {
    for case let observer as any CapabilityActivationObserver in activationObservers.allObjects {
      observer.activationChanged(moduleId: moduleId, activationID: id)
    }
  }

  public init(context: CapabilityRuntimeContext) {
    self.context = context
    context.registry = self
    Self.registries.setObject(self, forKey: context.themeController)
  }

  public func register(_ module: any PetCapabilityModule) {
    guard !modules.contains(where: { $0.descriptor.id == module.descriptor.id }) else { return }
    modules.append(module)
    revision += 1
  }

  public func module(id: String) -> (any PetCapabilityModule)? {
    modules.first { $0.descriptor.id == id }
  }

  public func isEnabled(_ moduleId: String) -> Bool {
    activeModuleIds.contains(moduleId)
  }

  public func setModuleEnabled(_ moduleId: String, enabled: Bool) {
    context.settingsStore.setModuleEnabled(moduleId, enabled: enabled)
  }

  /// Synchronizes runtime module lifecycle with `AppSettings.enabledModules` (0ms live hot-swap!).
  public func syncWithSettings(_ settings: AppSettings) {
    let desired = settings.enabledModules
    var changed = false

    for mod in modules {
      let id = mod.descriptor.id
      let shouldBeActive = desired.contains(id)
      if shouldBeActive && !mod.isActive {
        // A module without an asset pack can subscribe from inside activate().
        context.floatingStage.playbackEvents.activate(id, as: UUID())
        mod.activate(context: context)
        if mod.isActive {
          activeModuleIds.insert(id)
          notifyActivation(id, context.playbackActivation(for: id))
          if let observer = mod as? any SystemLifecycleObservingCapability {
            if suspension.sleeping { observer.handleLifecycle(.sleep) }
            if suspension.screenSaver { observer.handleLifecycle(.screenSaverStarted) }
          }
          changed = true
        } else {
          context.revokePlayback(moduleId: id)
        }
      } else if !shouldBeActive && mod.isActive {
        disable(mod)
        changed = true
      }
      if mod.isActive {
        mod.handleSettingsChanged(settings, context: context)
      }
    }

    let receivers = active(DropReceivingCapability.self)
    let anyQuickAdd = receivers.contains { $0.supportsDesktopQuickAdd }
    let anyDrop = receivers.contains { $0.acceptsExternalDrop }
    context.floatingStage.internalDropTypes = receivers.compactMap(\.internalDropType)
    context.floatingStage.setSupportsLeftQuickAdd(anyQuickAdd)
    context.floatingStage.setAcceptsExternalDropFeed(anyDrop)
    context.parasiteStage.setAcceptsExternalDropFeed(anyDrop)

    if changed {
      revision += 1
      let activeRoutes = Set(allActiveTabs().map(\.routeId))
      onActiveRoutesChanged?(activeRoutes)
      context.onCapabilitiesDidChange?()
    }
  }

  public func deactivateAll() {
    for mod in modules where mod.isActive {
      disable(mod)
    }
    activeModuleIds.removeAll()
    context.floatingStage.internalDropTypes = []
    context.floatingStage.setSupportsLeftQuickAdd(false)
    context.floatingStage.setAcceptsExternalDropFeed(false)
    context.parasiteStage.setAcceptsExternalDropFeed(false)
    revision += 1
    onActiveRoutesChanged?([])
  }

  private func active<T>(_ type: T.Type) -> [T] {
    modules.compactMap { $0.isActive ? $0 as? T : nil }
  }

  private func disable(_ module: any PetCapabilityModule) {
    context.revokePlayback(moduleId: module.descriptor.id)
    (module as? any SystemLifecycleObservingCapability)?.handleLifecycle(.willUnload)
    module.deactivate(context: context)
    activeModuleIds.remove(module.descriptor.id)
    notifyActivation(module.descriptor.id, nil)
  }

  func dispatchInternalDrop(_ source: any PetInternalDragSource) -> Bool {
    guard let receiver = module(id: source.sourceModuleID) as? any DropReceivingCapability,
          receiver.isActive, receiver.internalDropType != nil else { return false }
    return receiver.handleInternalDrop(source)
  }

  func dropHover(_ hovering: Bool, internalDrag: Bool) {
    for mod in active(DropReceivingCapability.self) {
      mod.handleDesktopDropHoverChanged(hovering: hovering, isInternalCard: internalDrag)
    }
  }

  func dropApproach(_ approaching: Bool, internalDrag: Bool, directionX: CGFloat) {
    for mod in active(DropReceivingCapability.self) {
      mod.handleDesktopDropApproachChanged(approaching: approaching, isInternalCard: internalDrag, directionX: directionX)
    }
  }

  var liftOwner: UUID? {
    guard let module = active(LiftShakeHandlingCapability.self).first else { return nil }
    return context.floatingStage.playbackEvents.activation(for: module.descriptor.id)
  }

  func shakeProgress(_ step: Int, nowMs: Int64 = CoreClock.nowMs()) -> Bool {
    active(LiftShakeHandlingCapability.self).contains { $0.handleDesktopLiftShakeProgress(step: step, nowMs: nowMs) }
  }

  func shakeDetected(nowMs: Int64 = CoreClock.nowMs()) -> Bool {
    active(LiftShakeHandlingCapability.self).contains { $0.handleDesktopPetShaken(nowMs: nowMs) }
  }

  func endShakeSession() {
    for mod in active(LiftShakeHandlingCapability.self) { mod.handleDesktopLiftShakeSessionEnded() }
  }

  func cancelLiftEffects(_ token: LiftSessionToken) {
    for mod in active(LiftShakeHandlingCapability.self)
    where context.floatingStage.playbackEvents.activation(for: mod.descriptor.id) == token.ownerActivationID {
      mod.cancelLiftEffects(token)
    }
  }

  func interceptPoke() -> Bool {
    active(PetPokeInterceptingCapability.self).contains { $0.interceptPoke() }
  }

  var windowRoutes: [any WindowPresentationCapability] {
    modules.compactMap { $0 as? any WindowPresentationCapability }
  }

  func windowLayout(for route: String) -> CapabilityWindowLayout {
    windowRoutes.first { $0.windowRoute == route }?.windowLayout ?? .scrolling
  }

  func presentWindow(route: String, visible: Bool, frame: NSRect?) {
    windowRoutes.first { $0.isActive && $0.windowRoute == route }?
      .windowPresentationChanged(visible: visible, frame: frame)
  }

  func presentWorkbench(route: String, visible: Bool, frame: NSRect?) {
    windowRoutes.first { $0.isActive && $0.windowRoute == route }?
      .workbenchPresentationChanged(visible: visible, frame: frame)
  }

  func dispatchLifecycle(_ event: CapabilityLifecycleEvent) {
    _ = suspension.update(event)
    for mod in active(SystemLifecycleObservingCapability.self) { mod.handleLifecycle(event) }
  }

  func dispatchNaturalCommand(_ input: String) -> String? {
    let handlers = modules.compactMap { $0 as? any NaturalCommandHandlingCapability }
    for mod in handlers where mod.isActive {
      if let reply = mod.handleNaturalCommand(input) { return reply }
    }
    // Disabled capabilities may explain how to enable them without running a command.
    for mod in handlers where !mod.isActive {
      if let reply = mod.disabledCommandResponse(input) { return reply }
    }
    return nil
  }

  public func allActiveTabs() -> [CapabilityTabDescriptor] {
    modules.filter(\.isActive).flatMap { $0.contributedTabs() }
  }

  public func firstRoute(forModule moduleId: String) -> String? {
    module(id: moduleId)?.contributedTabs().first?.routeId
  }

  public func activeSettingsModules() -> [any PetCapabilityModule] {
    modules.filter { $0.isActive && $0.settingsAnchorId != nil && $0.settingsAnchorLabel != nil }
  }

  public func allActiveContextMenuItems() -> [CapabilityMenuItem] {
    modules.filter(\.isActive).flatMap { $0.contributedContextMenuItems(context: context) }
  }

  public func allActiveQuickSurfaces() -> [CapabilityQuickSurfaceDescriptor] {
    modules.filter(\.isActive).compactMap { $0.quickSurfaceDescriptor(context: context) }
  }

  public func makeQuickFlyoutView(
    forModule moduleId: String,
    onDismissAll: @escaping @MainActor () -> Void,
    onInteract: @escaping @MainActor () -> Void
  ) -> AnyView? {
    guard let mod = module(id: moduleId), mod.isActive else { return nil }
    return mod.makeQuickFlyoutView(context: context, onDismissAll: onDismissAll, onInteract: onInteract)
  }

  public func makeTabView(for routeId: String) -> AnyView? {
    for mod in modules where mod.isActive {
      if let view = mod.makeTabView(routeId: routeId, context: context) {
        return view
      }
    }
    return nil
  }

  @discardableResult
  public func dispatchExternalDrop(
    text: String?,
    fileURLs: [URL],
    imageData: Data?,
    screenPoint: NSPoint,
    onParasiteStage: Bool
  ) -> Bool {
    for mod in active(DropReceivingCapability.self) where mod.acceptsExternalDrop {
      if mod.handleExternalDrop(
        text: text,
        fileURLs: fileURLs,
        imageData: imageData,
        screenPoint: screenPoint,
        onParasiteStage: onParasiteStage,
        context: context
      ) {
        return true
      }
    }
    return false
  }
}
