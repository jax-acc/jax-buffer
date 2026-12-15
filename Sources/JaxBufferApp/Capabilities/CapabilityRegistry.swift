import Cocoa
import Foundation
import Observation
import PetCore
import SettingsDomain
import SwiftUI

/// Live hot-pluggable Capability Registry managing activation, deactivation,
/// dynamic UI tabs, settings sections, context menus, and desktop stage affordances.
@MainActor
@Observable
public final class CapabilityRegistry {
  public private(set) var modules: [any PetCapabilityModule] = []
  public private(set) var activeModuleIds: Set<String> = []
  public private(set) var revision: Int = 0

  @ObservationIgnored public let context: CapabilityRuntimeContext
  @ObservationIgnored public var onActiveRoutesChanged: (@MainActor (_ activeRouteIds: Set<String>) -> Void)?

  public init(context: CapabilityRuntimeContext) {
    self.context = context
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
        mod.activate(context: context)
        if mod.isActive {
          activeModuleIds.insert(id)
          changed = true
        }
      } else if !shouldBeActive && mod.isActive {
        mod.deactivate(context: context)
        activeModuleIds.remove(id)
        changed = true
      }
      if mod.isActive {
        mod.handleSettingsChanged(settings, context: context)
      }
    }

    let anyQuickAdd = modules.contains { $0.isActive && $0.supportsDesktopQuickAdd }
    let anyDrop = modules.contains { $0.isActive && $0.acceptsExternalDrop }
    context.floatingStage.setSupportsLeftQuickAdd(anyQuickAdd)
    context.floatingStage.setAcceptsExternalDropFeed(anyDrop)
    context.parasiteStage.setAcceptsExternalDropFeed(anyDrop)

    if changed {
      revision += 1
      let activeRoutes = Set(allActiveTabs().map(\.routeId))
      onActiveRoutesChanged?(activeRoutes)
    }
  }

  public func deactivateAll() {
    for mod in modules where mod.isActive {
      mod.deactivate(context: context)
    }
    activeModuleIds.removeAll()
    context.floatingStage.setSupportsLeftQuickAdd(false)
    context.floatingStage.setAcceptsExternalDropFeed(false)
    context.parasiteStage.setAcceptsExternalDropFeed(false)
    revision += 1
    onActiveRoutesChanged?([])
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
    for mod in modules where mod.isActive && mod.acceptsExternalDrop {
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
