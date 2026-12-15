import Carbon
import Cocoa
import ServiceManagement
import SettingsDomain

/// Native macOS Global HotKey registry using Carbon `RegisterEventHotKey`
/// (`pet-core-blueprint.md` §4.5 — requires ZERO Accessibility permission!).
@MainActor
public final class GlobalHotKeyCenter {
  public private(set) var activeSpec: GlobalHotKeySpec = .disabled
  public private(set) var lastRegistrationStatus: OSStatus = noErr
  public private(set) var hasConflict: Bool = false

  public var onHotKeyPressed: (@MainActor () -> Void)?

  nonisolated(unsafe) private var hotKeyRef: EventHotKeyRef?
  nonisolated(unsafe) private var eventHandlerRef: EventHandlerRef?
  private let signature: OSType = 0x4A425546 // 'JBUF'

  public init() {
    installHandlerIfNeeded()
  }

  deinit {
    if let ref = hotKeyRef {
      UnregisterEventHotKey(ref)
    }
    if let handler = eventHandlerRef {
      RemoveEventHandler(handler)
    }
  }

  /// Registers or updates the global shortcut live (idempotent 0ms rebind from `SettingsStore`).
  @discardableResult
  public func apply(spec: GlobalHotKeySpec) -> Bool {
    if spec == activeSpec && (!spec.isEnabled || hotKeyRef != nil) && !hasConflict {
      return true
    }
    if let existing = hotKeyRef {
      UnregisterEventHotKey(existing)
      hotKeyRef = nil
    }
    hasConflict = false
    lastRegistrationStatus = noErr

    guard spec.isEnabled else {
      activeSpec = .disabled
      TransitionDiagnostics.shared.log("hotkey.disabled", "")
      return true
    }

    installHandlerIfNeeded()
    let hotKeyID = EventHotKeyID(signature: signature, id: 1)
    var ref: EventHotKeyRef?
    let status = RegisterEventHotKey(
      spec.keyCode,
      spec.modifiers,
      hotKeyID,
      GetApplicationEventTarget(),
      0,
      &ref
    )
    lastRegistrationStatus = status
    if status == noErr, let ref {
      hotKeyRef = ref
      activeSpec = spec
      hasConflict = false
      TransitionDiagnostics.shared.log("hotkey.registered", "preset=\(spec.presetId) label=\(spec.displayLabel)")
      return true
    }

    hasConflict = true
    activeSpec = .disabled
    TransitionDiagnostics.shared.log("hotkey.conflict", "preset=\(spec.presetId) status=\(status)")
    return false
  }

  public func unregister() {
    if let ref = hotKeyRef {
      UnregisterEventHotKey(ref)
      hotKeyRef = nil
    }
    activeSpec = .disabled
  }

  private func installHandlerIfNeeded() {
    guard eventHandlerRef == nil else { return }
    var eventType = EventTypeSpec(
      eventClass: OSType(kEventClassKeyboard),
      eventKind: UInt32(kEventHotKeyPressed)
    )
    let selfPtr = Unmanaged.passUnretained(self).toOpaque()
    InstallEventHandler(
      GetApplicationEventTarget(),
      { _, _, userData in
        guard let userData else { return noErr }
        let center = Unmanaged<GlobalHotKeyCenter>.fromOpaque(userData).takeUnretainedValue()
        Task { @MainActor in
          center.onHotKeyPressed?()
        }
        return noErr
      },
      1,
      &eventType,
      selfPtr,
      &eventHandlerRef
    )
  }
}

/// Native macOS 14+ Launch-at-Login coordinator backed by `SMAppService.mainApp`.
@MainActor
public final class LaunchAtLoginController {
  public static let shared = LaunchAtLoginController()

  private init() {}

  public var isSystemEnabled: Bool {
    SMAppService.mainApp.status == .enabled
  }

  /// Synchronizes `GeneralSettings.launchAtLogin` with macOS ServiceManagement safely.
  @discardableResult
  public func apply(enabled: Bool) -> Bool {
    let current = SMAppService.mainApp.status
    if enabled && current == .enabled { return true }
    if !enabled && current != .enabled { return true }

    do {
      if enabled {
        try SMAppService.mainApp.register()
      } else {
        try SMAppService.mainApp.unregister()
      }
      TransitionDiagnostics.shared.log("launchAtLogin.apply", "enabled=\(enabled) status=\(SMAppService.mainApp.status.rawValue)")
      return true
    } catch {
      TransitionDiagnostics.shared.log("launchAtLogin.error", "enabled=\(enabled) err=\(error.localizedDescription)")
      return false
    }
  }
}
