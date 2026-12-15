import Cocoa
import CoreGraphics
import Foundation
import PetCore
import QuartzCore

// MARK: - Sensor 1: macOS Foreground Application & Focus Protection Sensor

@MainActor
public final class MacOSAppContextSensor: WorldSensorAdapter {
  public static let id = "sensor.macos.app_context"

  public let adapterId = MacOSAppContextSensor.id
  public let displayName = "应用与专注场景感知"
  public private(set) var isEnabled: Bool = true
  public var health: AdapterHealth { isEnabled ? .active : .disabled }

  private var latestSnapshot: AppContextSnapshot?
  private var simulatedFocusLocked: Bool = false

  public init() {}

  public func setEnabled(_ enabled: Bool) {
    isEnabled = enabled
  }

  public func updateObservedApp(
    appName: String,
    bundleId: String = "",
    category: AppContextCategory? = nil,
    isFullscreen: Bool
  ) {
    let classified = AppContextClassifier.classify(
      bundleId: bundleId.isEmpty ? nil : bundleId,
      appName: appName.isEmpty ? nil : appName,
      isFullscreenWindow: isFullscreen
    )
    latestSnapshot = AppContextSnapshot(
      bundleId: classified.bundleId,
      appName: appName.isEmpty ? classified.appName : appName,
      category: category ?? classified.category,
      isFullscreenMediaOrMeeting: isFullscreen || classified.isFullscreenMediaOrMeeting
    )
  }

  public func setSimulatedFocusLocked(_ locked: Bool) {
    simulatedFocusLocked = locked
  }

  public func sample(into world: inout WorldState, nowMs: Int64) {
    world.isSimulatedFocusLocked = simulatedFocusLocked
    guard isEnabled else {
      world.isFullscreenOrMeeting = false
      return
    }
    if let snap = latestSnapshot {
      world.frontmostAppName = snap.appName.isEmpty ? "桌面" : snap.appName
      world.frontmostBundleId = snap.bundleId
      world.appCategory = snap.category
      world.isFullscreenOrMeeting = snap.isFullscreenMediaOrMeeting
    }
  }

  public func telemetrySnapshot(nowMs: Int64) -> AdapterTelemetry {
    let app = latestSnapshot?.appName ?? "桌面"
    let fs = (latestSnapshot?.isFullscreenMediaOrMeeting ?? false) || simulatedFocusLocked
    return AdapterTelemetry(
      adapterId: adapterId,
      displayName: displayName,
      plane: .perception,
      health: health,
      summary: isEnabled ? "当前：\(app)\(fs ? "（全屏专注锁定）" : "")" : "已停用（不感知前台应用与全屏锁）",
      metrics: [
        "前台应用": app,
        "全屏专注": fs ? "是" : "否",
      ],
      updatedAtMs: nowMs
    )
  }
}

// MARK: - Sensor 2: macOS User Idle / Return & Day-Phase Rhythm Sensor

@MainActor
public final class MacOSUserIdleSensor: WorldSensorAdapter {
  public static let id = "sensor.macos.user_idle"

  public let adapterId = MacOSUserIdleSensor.id
  public let displayName = "键鼠活跃与昼夜节律感知"
  public private(set) var isEnabled: Bool = true
  public var health: AdapterHealth { isEnabled ? .active : .disabled }

  public var onUserReturned: ((_ awaySeconds: Double) -> Void)?
  public var onUserBecameLongIdle: (() -> Void)?

  private var lastIdleSeconds: Double = 0
  private var lastPresence: UserPresenceState = .active
  private var awayPeakSeconds: Double = 0
  private var returnedUntilMs: Int64 = 0
  private var didNotifyLongIdleInCurrentStretch: Bool = false
  private var syntheticIdleOverride: Double? = nil

  public init() {}

  public func setEnabled(_ enabled: Bool) {
    isEnabled = enabled
  }

  public func setSyntheticIdleSeconds(_ seconds: Double?) {
    syntheticIdleOverride = seconds
  }

  public func triggerSimulatedReturn(awaySeconds: Double = 720, nowMs: Int64 = CoreClock.nowMs()) {
    lastPresence = .justReturned
    lastIdleSeconds = 0
    awayPeakSeconds = awaySeconds
    returnedUntilMs = nowMs + 28_000
    didNotifyLongIdleInCurrentStretch = false
    onUserReturned?(awaySeconds)
  }

  public func sample(into world: inout WorldState, nowMs: Int64) {
    let hour = Calendar.current.component(.hour, from: Date())
    world.dayPhase = DayPhase.fromHour(hour)

    guard isEnabled else {
      world.userIdleSeconds = 0
      world.userPresence = .active
      return
    }

    let idleSec: Double
    if let override = syntheticIdleOverride {
      idleSec = max(0, override)
    } else if NSClassFromString("XCTestCase") != nil {
      // Keep unit tests deterministic even on headless CI runners or idle developer machines.
      idleSec = 0
    } else {
      // Zero-permission macOS HID idle query
      let raw = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!)
      idleSec = (raw.isFinite && raw >= 0 && raw < 86_400) ? raw : 0
    }
    lastIdleSeconds = idleSec

    var presence: UserPresenceState
    if nowMs < returnedUntilMs && idleSec < 25 {
      presence = .justReturned
    } else if idleSec >= 180 {
      presence = .away
      awayPeakSeconds = max(awayPeakSeconds, idleSec)
      if !didNotifyLongIdleInCurrentStretch {
        didNotifyLongIdleInCurrentStretch = true
        onUserBecameLongIdle?()
      }
    } else if idleSec >= 35 {
      presence = .idle
      if lastPresence == .away && awayPeakSeconds >= 180 {
        returnedUntilMs = nowMs + 28_000
        let peak = awayPeakSeconds
        awayPeakSeconds = 0
        didNotifyLongIdleInCurrentStretch = false
        onUserReturned?(peak)
        presence = .justReturned
      }
    } else {
      if lastPresence == .away && awayPeakSeconds >= 180 {
        returnedUntilMs = nowMs + 28_000
        let peak = awayPeakSeconds
        awayPeakSeconds = 0
        didNotifyLongIdleInCurrentStretch = false
        onUserReturned?(peak)
        presence = .justReturned
      } else {
        didNotifyLongIdleInCurrentStretch = false
        presence = .active
      }
    }

    lastPresence = presence
    world.userIdleSeconds = idleSec
    world.userPresence = presence
  }

  public func telemetrySnapshot(nowMs: Int64) -> AdapterTelemetry {
    let hour = Calendar.current.component(.hour, from: Date())
    let phase = DayPhase.fromHour(hour)
    return AdapterTelemetry(
      adapterId: adapterId,
      displayName: displayName,
      plane: .perception,
      health: health,
      summary: isEnabled
        ? "\(lastPresence.label) · 空闲 \(Int(round(lastIdleSeconds)))s · \(phase.label)"
        : "已停用（不感知键鼠空闲与离开归来）",
      metrics: [
        "状态": lastPresence.label,
        "空闲": "\(Int(round(lastIdleSeconds)))s",
        "时段": phase.label,
      ],
      updatedAtMs: nowMs
    )
  }
}

// MARK: - Sensor 3 (Phase B): macOS Zero-Permission Foreground Window Geometry Sensor

/// Reads the real-time bounding box of the user's active external application window via
/// `CGWindowListCopyWindowInfo` (ZERO Accessibility or Screen Recording permission required!).
/// Remembers the last external PID so interacting with our own non-activating Inspector never
/// drops tracking of Cursor / Chrome / Finder!
@MainActor
public final class MacOSWindowGeometrySensor: WorldSensorAdapter {
  public static let id = WindowTopEdgeAnchorAdapter.geometrySensorId

  public let adapterId = MacOSWindowGeometrySensor.id
  public let displayName = "前台窗口几何感知（窗顶吸附）"
  public private(set) var isEnabled: Bool = true
  public var health: AdapterHealth {
    if !isEnabled { return .disabled }
    return lastWindowSnapshot != nil ? .active : .standby
  }

  private let ownPID: pid_t = ProcessInfo.processInfo.processIdentifier
  private var lastExternalPID: pid_t?
  private var lastExternalBundleId: String = ""
  private var lastExternalAppName: String = ""
  public private(set) var lastWindowSnapshot: WindowGeometrySnapshot?
  public private(set) var lastPollDidMove: Bool = false
  private var syntheticOverride: WindowGeometrySnapshot? = nil
  public var hasSyntheticOverride: Bool { syntheticOverride != nil }

  /// Fired on `@MainActor` whenever a background `CGWindowListCopyWindowInfo` poll produces a new or moved window snapshot.
  public var onAsyncWindowSnapshotUpdated: ((_ moved: Bool) -> Void)?

  private struct ScreenGeomSnapshot: Sendable {
    let frame: CGRect
    let visibleFrame: CGRect
  }

  private let windowQueryQueue = DispatchQueue(label: "top.jaxcn.jaxbuffer.windowlist", qos: .utility)
  private var isActiveWindowQueryInFlight: Bool = false
  private var isTrackedWindowQueryInFlight: Bool = false
  private var isSidePeekQueryInFlight: Bool = false
  private var isDropLedgeQueryInFlight: Bool = false
  private var lastDropLedgeQueryAtMs: Int64 = 0
  private var cachedFrontmostPID: pid_t = -1
  private var cachedFrontmostBundleId: String = ""
  private var cachedFrontmostAppName: String = ""

  public init() {}

  /// Updates the cached frontmost application metadata from `NSWorkspace` activation events so periodic
  /// spatial polls never block `@MainActor` on LaunchServices XPC (`bundleIdentifier` / `processIdentifier`).
  public func noteObservedFrontmostApp(pid: pid_t, bundleId: String, appName: String) {
    cachedFrontmostPID = pid
    cachedFrontmostBundleId = bundleId
    cachedFrontmostAppName = appName
    if pid > 0, pid != ownPID, bundleId != Bundle.main.bundleIdentifier {
      lastExternalPID = pid
      lastExternalBundleId = bundleId
      lastExternalAppName = appName
    }
    lastWindowListQueryAtMs = 0
  }

  private static func captureScreenGeometries() -> [ScreenGeomSnapshot] {
    NSScreen.screens.map { ScreenGeomSnapshot(frame: $0.frame, visibleFrame: $0.visibleFrame) }
  }

  public func setEnabled(_ enabled: Bool) {
    isEnabled = enabled
    if !enabled {
      lastWindowSnapshot = nil
      lastPollDidMove = false
    }
  }

  public func setSyntheticWindow(_ window: WindowGeometrySnapshot?) {
    syntheticOverride = window
    lastWindowSnapshot = window
  }

  /// Minimum interval between full `CGWindowListCopyWindowInfo` scans when passively polling on free desktop
  /// (app switches always bypass this cache immediately; active window-perch tracking sets a shorter interval).
  public var passiveWindowListThrottleMs: Int64 = 5_000
  private var lastWindowListQueryAtMs: Int64 = 0
  private var lastObservedFrontmostPID: pid_t = -1

  public func sample(into world: inout WorldState, nowMs: Int64) {
    guard isEnabled else {
      world.frontmostWindow = nil
      lastWindowSnapshot = nil
      lastPollDidMove = false
      return
    }

    if let synthetic = syntheticOverride {
      let moved = lastWindowSnapshot?.frame != synthetic.frame
      lastPollDidMove = moved
      lastWindowSnapshot = synthetic
      world.frontmostWindow = synthetic
      return
    }

    // Serve the latest cached snapshot immediately with 0.00ms main-thread blocking!
    world.frontmostWindow = lastWindowSnapshot

    let frontPID: pid_t
    if cachedFrontmostPID > 0 {
      frontPID = cachedFrontmostPID
    } else if let front = NSWorkspace.shared.frontmostApplication {
      frontPID = front.processIdentifier
      cachedFrontmostPID = frontPID
      if frontPID != ownPID {
        lastExternalPID = frontPID
        lastExternalBundleId = front.bundleIdentifier ?? ""
        lastExternalAppName = front.localizedName ?? ""
      }
    } else {
      frontPID = -1
    }

    let appChanged = (frontPID != lastObservedFrontmostPID)
    let minIntervalMs = max(Int64(180), passiveWindowListThrottleMs)
    if !appChanged,
       lastWindowListQueryAtMs > 0,
       (nowMs - lastWindowListQueryAtMs) < minIntervalMs {
      lastPollDidMove = false
      return
    }
    guard !isActiveWindowQueryInFlight else { return }

    lastObservedFrontmostPID = frontPID
    lastWindowListQueryAtMs = nowMs
    isActiveWindowQueryInFlight = true

    let screens = Self.captureScreenGeometries()
    let ownPID = self.ownPID
    let targetExternalPID = self.lastExternalPID
    let extBundleId = self.lastExternalBundleId
    let extAppName = self.lastExternalAppName

    windowQueryQueue.async { [weak self] in
      let t0 = CACurrentMediaTime()
      let (resolved, winCount) = Self.queryActiveExternalWindowOffMain(
        screens: screens,
        ownPID: ownPID,
        targetExternalPID: targetExternalPID,
        lastExternalBundleId: extBundleId,
        lastExternalAppName: extAppName,
        nowMs: nowMs
      )
      let ipcMs = (CACurrentMediaTime() - t0) * 1000.0
      PetPerfLogger.shared.recordWindowListIPC(
        caller: "activeExternalWindow",
        ms: ipcMs,
        windowCount: winCount,
        onMainThread: false
      )
      DispatchQueue.main.async { [weak self] in
        MainActor.assumeIsolated {
          guard let self else { return }
          self.isActiveWindowQueryInFlight = false
          guard self.isEnabled, self.syntheticOverride == nil else { return }
          let previousFrame = self.lastWindowSnapshot?.frame
          let previousNum = self.lastWindowSnapshot?.windowNumber
          self.lastWindowSnapshot = resolved
          let moved: Bool
          if let resolved {
            moved = (resolved.windowNumber != previousNum)
              || (previousFrame.map {
                abs($0.x - resolved.frame.x) > 0.5
                  || abs($0.y - resolved.frame.y) > 0.5
                  || abs($0.width - resolved.frame.width) > 0.5
                  || abs($0.height - resolved.frame.height) > 0.5
              } ?? true)
          } else {
            moved = (previousNum != nil)
          }
          self.lastPollDidMove = moved
          self.onAsyncWindowSnapshotUpdated?(moved)
        }
      }
    }
  }

  public func telemetrySnapshot(nowMs: Int64) -> AdapterTelemetry {
    guard isEnabled else {
      return AdapterTelemetry(
        adapterId: adapterId,
        displayName: displayName,
        plane: .perception,
        health: .disabled,
        summary: "已停用（窗顶吸附能力自动降级回桌面）",
        metrics: ["状态": "已拔出"],
        updatedAtMs: nowMs
      )
    }
    if let w = lastWindowSnapshot {
      let headroomText: String
      if w.isFullscreen {
        headroomText = "全屏态"
      } else if w.topHeadroom < 84 {
        headroomText = "贴近菜单栏"
      } else {
        headroomText = "顶留白 \(Int(round(w.topHeadroom)))pt"
      }
      return AdapterTelemetry(
        adapterId: adapterId,
        displayName: displayName,
        plane: .perception,
        health: .active,
        summary: "探测到「\(w.ownerName)」（宽 \(Int(round(w.frame.width)))pt · \(headroomText)）",
        metrics: [
          "目标窗口": w.ownerName,
          "宽度": "\(Int(round(w.frame.width)))pt",
          "顶边状态": headroomText,
        ],
        updatedAtMs: nowMs
      )
    }
    return AdapterTelemetry(
      adapterId: adapterId,
      displayName: displayName,
      plane: .perception,
      health: .standby,
      summary: "待命中 · 当前前台无普通外部窗口",
      metrics: ["目标窗口": "无"],
      updatedAtMs: nowMs
    )
  }

  /// Thread-safe background implementation of active external window discovery via `CGWindowListCopyWindowInfo`.
  private nonisolated static func queryActiveExternalWindowOffMain(
    screens: [ScreenGeomSnapshot],
    ownPID: pid_t,
    targetExternalPID: pid_t?,
    lastExternalBundleId: String,
    lastExternalAppName: String,
    nowMs: Int64
  ) -> (WindowGeometrySnapshot?, Int) {
    guard !screens.isEmpty else { return (nil, 0) }
    guard let infoList = CGWindowListCopyWindowInfo(
      [.optionOnScreenOnly, .excludeDesktopElements],
      kCGNullWindowID
    ) as? [[String: Any]] else {
      return (nil, 0)
    }

    let primaryScreen = screens.first(where: { abs($0.frame.origin.x) < 0.5 && abs($0.frame.origin.y) < 0.5 }) ?? screens[0]
    let primaryHeight = primaryScreen.frame.height

    let ignoredOwners: Set<String> = [
      "Window Server", "Dock", "Control Center", "Notification Center", "SystemUIServer", "Spotlight",
    ]

    func parseCandidate(from dict: [String: Any]) -> WindowGeometrySnapshot? {
      guard let layer = dict[kCGWindowLayer as String] as? Int, layer == 0,
            let pid = dict[kCGWindowOwnerPID as String] as? pid_t, pid != ownPID,
            let winNum = dict[kCGWindowNumber as String] as? Int,
            let boundsDict = dict[kCGWindowBounds as String] as? NSDictionary,
            let qRect = CGRect(dictionaryRepresentation: boundsDict),
            qRect.width >= 140, qRect.height >= 120 else {
        return nil
      }
      if let alpha = dict[kCGWindowAlpha as String] as? Double, alpha <= 0.05 {
        return nil
      }
      let ownerName = (dict[kCGWindowOwnerName as String] as? String) ?? ""
      if ignoredOwners.contains(ownerName) { return nil }

      let appKitY = primaryHeight - qRect.origin.y - qRect.height
      let appKitRect = CGRect(x: qRect.origin.x, y: appKitY, width: qRect.width, height: qRect.height)

      let containingScreen = screens.max(by: { a, b in
        let ia = a.frame.intersection(appKitRect)
        let ib = b.frame.intersection(appKitRect)
        let areaA = ia.isNull ? 0 : ia.width * ia.height
        let areaB = ib.isNull ? 0 : ib.width * ib.height
        return areaA < areaB
      }) ?? primaryScreen

      let sf = containingScreen.frame
      let vf = containingScreen.visibleFrame
      let isFullscreen = (appKitRect.width >= sf.width * 0.97 && appKitRect.height >= sf.height * 0.94)

      let bundleId = (pid == targetExternalPID) ? lastExternalBundleId : ""
      let resolvedName = ownerName.isEmpty ? (pid == targetExternalPID ? lastExternalAppName : "外部窗口") : ownerName

      return WindowGeometrySnapshot(
        windowNumber: winNum,
        ownerPID: Int32(pid),
        ownerName: resolvedName,
        bundleId: bundleId,
        frame: CoreRect(x: appKitRect.origin.x, y: appKitRect.origin.y, width: appKitRect.width, height: appKitRect.height),
        screenVisibleFrame: CoreRect(x: vf.origin.x, y: vf.origin.y, width: vf.width, height: vf.height),
        isOnScreen: true,
        isMinimized: false,
        isFullscreen: isFullscreen,
        capturedAtMs: nowMs
      )
    }

    if let targetPID = targetExternalPID {
      for dict in infoList {
        guard let pid = dict[kCGWindowOwnerPID as String] as? pid_t, pid == targetPID else { continue }
        if let candidate = parseCandidate(from: dict) {
          return (candidate, infoList.count)
        }
      }
    }

    for dict in infoList {
      if let candidate = parseCandidate(from: dict) {
        return (candidate, infoList.count)
      }
    }
    return (nil, infoList.count)
  }

  /// Non-blocking throttled off-main-thread variant of `queryWindowLedgeBelow` for 60Hz drag hover
  /// so dragging Naiwa across 40+ open macOS windows causes ZERO main-thread WindowServer IPC hitches!
  public func queryWindowLedgeBelowAsync(
    panelFrame: NSRect,
    footLocalY: CGFloat,
    excludedWindowNumbers: Set<Int> = [],
    maxDropBelowFoot: CGFloat = 4000.0,
    toleranceAboveFoot: CGFloat = 44.0,
    minIntervalMs: Int64 = 80,
    nowMs: Int64 = CoreClock.nowMs(),
    completion: @escaping @MainActor (WindowGeometrySnapshot?) -> Void
  ) {
    guard isEnabled else {
      completion(nil)
      return
    }
    if syntheticOverride != nil {
      completion(queryWindowLedgeBelow(
        panelFrame: panelFrame,
        footLocalY: footLocalY,
        excludedWindowNumbers: excludedWindowNumbers,
        maxDropBelowFoot: maxDropBelowFoot,
        toleranceAboveFoot: toleranceAboveFoot,
        nowMs: nowMs
      ))
      return
    }
    guard !isDropLedgeQueryInFlight, (nowMs - lastDropLedgeQueryAtMs) >= minIntervalMs else { return }
    isDropLedgeQueryInFlight = true
    lastDropLedgeQueryAtMs = nowMs
    let screens = Self.captureScreenGeometries()
    let extPID = lastExternalPID
    let extBundle = lastExternalBundleId
    let rect = CGRect(x: panelFrame.origin.x, y: panelFrame.origin.y, width: panelFrame.width, height: panelFrame.height)
    windowQueryQueue.async { [weak self] in
      let t0 = CACurrentMediaTime()
      let (best, winCount) = Self.queryWindowLedgeBelowOffMain(
        panelFrame: rect,
        footLocalY: footLocalY,
        excludedWindowNumbers: excludedWindowNumbers,
        maxDropBelowFoot: maxDropBelowFoot,
        toleranceAboveFoot: toleranceAboveFoot,
        screens: screens,
        lastExternalPID: extPID,
        lastExternalBundleId: extBundle,
        nowMs: nowMs
      )
      PetPerfLogger.shared.recordWindowListIPC(
        caller: "queryWindowLedgeBelow.drag",
        ms: (CACurrentMediaTime() - t0) * 1000.0,
        windowCount: winCount,
        onMainThread: false
      )
      DispatchQueue.main.async { [weak self] in
        MainActor.assumeIsolated {
          self?.isDropLedgeQueryInFlight = false
          completion(best)
        }
      }
    }
  }

  private nonisolated static func queryWindowLedgeBelowOffMain(
    panelFrame: CGRect,
    footLocalY: CGFloat,
    excludedWindowNumbers: Set<Int>,
    maxDropBelowFoot: CGFloat,
    toleranceAboveFoot: CGFloat,
    screens: [ScreenGeomSnapshot],
    lastExternalPID: pid_t?,
    lastExternalBundleId: String,
    nowMs: Int64
  ) -> (WindowGeometrySnapshot?, Int) {
    guard !screens.isEmpty else { return (nil, 0) }
    let petMidX = panelFrame.midX
    let petFootY = panelFrame.minY + footLocalY

    func matchesDropCatch(_ win: WindowGeometrySnapshot) -> Bool {
      guard !win.isFullscreen, win.isOnScreen, !win.isMinimized else { return false }
      let minX = CGFloat(win.frame.x) + 12.0
      let maxX = CGFloat(win.frame.x + win.frame.width) - 12.0
      guard petMidX >= minX && petMidX <= maxX else { return false }
      let winTopY = CGFloat(win.frame.y + win.frame.height)
      let headroom = CGFloat(win.screenVisibleFrame.y + win.screenVisibleFrame.height) - winTopY
      guard headroom >= 32.0 else { return false }
      let drop = petFootY - winTopY
      return drop >= -toleranceAboveFoot && drop <= maxDropBelowFoot
    }

    guard let infoList = CGWindowListCopyWindowInfo(
      [.optionOnScreenOnly, .excludeDesktopElements],
      kCGNullWindowID
    ) as? [[String: Any]] else {
      return (nil, 0)
    }

    let primaryScreen = screens.first(where: { abs($0.frame.origin.x) < 0.5 && abs($0.frame.origin.y) < 0.5 }) ?? screens[0]
    let primaryHeight = primaryScreen.frame.height
    let ignoredOwners: Set<String> = [
      "Window Server", "Dock", "Control Center", "Notification Center", "SystemUIServer", "Spotlight",
    ]

    var higherWindowRects: [CGRect] = []
    var bestMatch: WindowGeometrySnapshot? = nil
    var bestTopY: CGFloat = -.greatestFiniteMagnitude

    for dict in infoList {
      guard let layer = dict[kCGWindowLayer as String] as? Int, layer == 0,
            let pid = dict[kCGWindowOwnerPID as String] as? pid_t,
            let winNum = dict[kCGWindowNumber as String] as? Int,
            !excludedWindowNumbers.contains(winNum),
            let boundsDict = dict[kCGWindowBounds as String] as? NSDictionary,
            let qRect = CGRect(dictionaryRepresentation: boundsDict),
            qRect.width >= 180, qRect.height >= 120 else {
        continue
      }
      if let alpha = dict[kCGWindowAlpha as String] as? Double, alpha <= 0.05 { continue }
      let ownerName = (dict[kCGWindowOwnerName as String] as? String) ?? ""
      if ignoredOwners.contains(ownerName) { continue }

      let appKitY = primaryHeight - qRect.origin.y - qRect.height
      let appKitRect = CGRect(x: qRect.origin.x, y: appKitY, width: qRect.width, height: qRect.height)
      let containingScreen = screens.max(by: { a, b in
        let ia = a.frame.intersection(appKitRect)
        let ib = b.frame.intersection(appKitRect)
        return (ia.isNull ? 0 : ia.width * ia.height) < (ib.isNull ? 0 : ib.width * ib.height)
      }) ?? primaryScreen
      let sf = containingScreen.frame
      let vf = containingScreen.visibleFrame
      let isFullscreen = (appKitRect.width >= sf.width * 0.97 && appKitRect.height >= sf.height * 0.94)

      let snap = WindowGeometrySnapshot(
        windowNumber: winNum,
        ownerPID: Int32(pid),
        ownerName: ownerName.isEmpty ? "应用窗口" : ownerName,
        bundleId: (pid == lastExternalPID) ? lastExternalBundleId : "",
        frame: CoreRect(x: appKitRect.origin.x, y: appKitRect.origin.y, width: appKitRect.width, height: appKitRect.height),
        screenVisibleFrame: CoreRect(x: vf.origin.x, y: vf.origin.y, width: vf.width, height: vf.height),
        isOnScreen: true,
        isMinimized: false,
        isFullscreen: isFullscreen,
        capturedAtMs: nowMs
      )

      let topProbe = CGPoint(x: petMidX, y: appKitRect.maxY - 2.0)
      let occluded = higherWindowRects.contains(where: { $0.contains(topProbe) })
      if !occluded && matchesDropCatch(snap) && appKitRect.maxY > bestTopY {
        bestTopY = appKitRect.maxY
        bestMatch = snap
      }
      higherWindowRects.append(appKitRect)
    }

    return (bestMatch, infoList.count)
  }

  /// Scans all visible normal-layer windows (front-to-back Z-order, including app windows other than
  /// the excluded floating pet panels!) to find the highest unoccluded standable window top edge anywhere
  /// along the vertical drop path beneath the pet.
  public func queryWindowLedgeBelow(
    panelFrame: NSRect,
    footLocalY: CGFloat,
    excludedWindowNumbers: Set<Int> = [],
    maxDropBelowFoot: CGFloat = 4000.0,
    toleranceAboveFoot: CGFloat = 44.0,
    nowMs: Int64 = CoreClock.nowMs()
  ) -> WindowGeometrySnapshot? {
    guard isEnabled else { return nil }
    let petMidX = panelFrame.midX
    let petFootY = panelFrame.minY + footLocalY

    func matchesDropCatch(_ win: WindowGeometrySnapshot) -> Bool {
      guard !win.isFullscreen, win.isOnScreen, !win.isMinimized else { return false }
      let minX = CGFloat(win.frame.x) + 12.0
      let maxX = CGFloat(win.frame.x + win.frame.width) - 12.0
      guard petMidX >= minX && petMidX <= maxX else { return false }
      let winTopY = CGFloat(win.frame.y + win.frame.height)
      let headroom = CGFloat(win.screenVisibleFrame.y + win.screenVisibleFrame.height) - winTopY
      guard headroom >= 32.0 else { return false }
      let drop = petFootY - winTopY
      return drop >= -toleranceAboveFoot && drop <= maxDropBelowFoot
    }

    if let synthetic = syntheticOverride {
      return matchesDropCatch(synthetic) ? synthetic : nil
    }

    let ipcStart = CACurrentMediaTime()
    guard let infoList = CGWindowListCopyWindowInfo(
      [.optionOnScreenOnly, .excludeDesktopElements],
      kCGNullWindowID
    ) as? [[String: Any]] else {
      return nil
    }
    PetPerfLogger.shared.recordWindowListIPC(
      caller: "queryWindowLedgeBelow",
      ms: (CACurrentMediaTime() - ipcStart) * 1000.0,
      windowCount: infoList.count,
      onMainThread: Thread.isMainThread
    )

    let screens = NSScreen.screens
    guard !screens.isEmpty else { return nil }
    let primaryScreen = screens.first(where: { abs($0.frame.origin.x) < 0.5 && abs($0.frame.origin.y) < 0.5 }) ?? screens[0]
    let primaryHeight = primaryScreen.frame.height
    let ignoredOwners: Set<String> = [
      "Window Server", "Dock", "Control Center", "Notification Center", "SystemUIServer", "Spotlight",
    ]

    var higherWindowRects: [NSRect] = []
    var bestMatch: WindowGeometrySnapshot? = nil
    var bestTopY: CGFloat = -.greatestFiniteMagnitude

    for dict in infoList {
      guard let layer = dict[kCGWindowLayer as String] as? Int, layer == 0,
            let pid = dict[kCGWindowOwnerPID as String] as? pid_t,
            let winNum = dict[kCGWindowNumber as String] as? Int,
            !excludedWindowNumbers.contains(winNum),
            let boundsDict = dict[kCGWindowBounds as String] as? NSDictionary,
            let qRect = CGRect(dictionaryRepresentation: boundsDict),
            qRect.width >= 180, qRect.height >= 120 else {
        continue
      }
      if let alpha = dict[kCGWindowAlpha as String] as? Double, alpha <= 0.05 { continue }
      let ownerName = (dict[kCGWindowOwnerName as String] as? String) ?? ""
      if ignoredOwners.contains(ownerName) { continue }

      let appKitY = primaryHeight - qRect.origin.y - qRect.height
      let appKitRect = NSRect(x: qRect.origin.x, y: appKitY, width: qRect.width, height: qRect.height)
      let containingScreen = screens.max(by: { a, b in
        let ia = a.frame.intersection(appKitRect)
        let ib = b.frame.intersection(appKitRect)
        return (ia.isNull ? 0 : ia.width * ia.height) < (ib.isNull ? 0 : ib.width * ib.height)
      }) ?? primaryScreen
      let sf = containingScreen.frame
      let vf = containingScreen.visibleFrame
      let isFullscreen = (appKitRect.width >= sf.width * 0.97 && appKitRect.height >= sf.height * 0.94)

      let snap = WindowGeometrySnapshot(
        windowNumber: winNum,
        ownerPID: Int32(pid),
        ownerName: ownerName.isEmpty ? "应用窗口" : ownerName,
        bundleId: (pid == lastExternalPID) ? lastExternalBundleId : "",
        frame: CoreRect(x: appKitRect.origin.x, y: appKitRect.origin.y, width: appKitRect.width, height: appKitRect.height),
        screenVisibleFrame: CoreRect(x: vf.origin.x, y: vf.origin.y, width: vf.width, height: vf.height),
        isOnScreen: true,
        isMinimized: false,
        isFullscreen: isFullscreen,
        capturedAtMs: nowMs
      )

      let topProbe = NSPoint(x: petMidX, y: appKitRect.maxY - 2.0)
      let occluded = higherWindowRects.contains(where: { $0.contains(topProbe) })
      if !occluded && matchesDropCatch(snap) && appKitRect.maxY > bestTopY {
        bestTopY = appKitRect.maxY
        bestMatch = snap
      }
      higherWindowRects.append(appKitRect)
    }

    return bestMatch
  }

  /// Real-time visibility & standability status of a specific perched host window (`CGWindowNumber`).
  public enum TrackedWindowStatus: Sendable, Equatable {
    case visible(WindowGeometrySnapshot)
    case occluded(WindowGeometrySnapshot)
    case headroomTooTight(WindowGeometrySnapshot)
    case vanished
  }

  /// Non-blocking off-main-thread variant of `queryTrackedWindowStatus` used by periodic spatial timers
  /// so WindowServer IPC never stalls 60fps animations or state transitions.
  public func queryTrackedWindowStatusAsync(
    windowNumber: Int,
    petMidX: CGFloat,
    excludedWindowNumbers: Set<Int> = [],
    minHeadroom: CGFloat = 28.0,
    nowMs: Int64 = CoreClock.nowMs(),
    completion: @escaping @MainActor (TrackedWindowStatus) -> Void
  ) {
    guard isEnabled else {
      completion(.vanished)
      return
    }
    if syntheticOverride != nil {
      completion(queryTrackedWindowStatus(
        windowNumber: windowNumber,
        petMidX: petMidX,
        excludedWindowNumbers: excludedWindowNumbers,
        minHeadroom: minHeadroom,
        nowMs: nowMs
      ))
      return
    }
    guard !isTrackedWindowQueryInFlight else { return }
    isTrackedWindowQueryInFlight = true
    let screens = Self.captureScreenGeometries()
    let extPID = lastExternalPID
    let extBundle = lastExternalBundleId
    windowQueryQueue.async { [weak self] in
      let t0 = CACurrentMediaTime()
      let (status, winCount) = Self.queryTrackedWindowStatusOffMain(
        windowNumber: windowNumber,
        petMidX: petMidX,
        excludedWindowNumbers: excludedWindowNumbers,
        minHeadroom: minHeadroom,
        screens: screens,
        lastExternalPID: extPID,
        lastExternalBundleId: extBundle,
        nowMs: nowMs
      )
      PetPerfLogger.shared.recordWindowListIPC(
        caller: "trackedWindowHost",
        ms: (CACurrentMediaTime() - t0) * 1000.0,
        windowCount: winCount,
        onMainThread: false
      )
      DispatchQueue.main.async { [weak self] in
        MainActor.assumeIsolated {
          self?.isTrackedWindowQueryInFlight = false
          completion(status)
        }
      }
    }
  }

  /// Inspects the exact `windowNumber` currently hosting the pet (in front-to-back Z-order),
  /// detecting moves, resizes, occlusion by higher windows, menu-bar headroom loss, or close/minimize.
  public func queryTrackedWindowStatus(
    windowNumber: Int,
    petMidX: CGFloat,
    excludedWindowNumbers: Set<Int> = [],
    minHeadroom: CGFloat = 28.0,
    nowMs: Int64 = CoreClock.nowMs()
  ) -> TrackedWindowStatus {
    guard isEnabled else { return .vanished }
    if let synthetic = syntheticOverride {
      guard synthetic.windowNumber == windowNumber, synthetic.isOnScreen, !synthetic.isMinimized else {
        return .vanished
      }
      let winTopY = CGFloat(synthetic.frame.y + synthetic.frame.height)
      let headroom = CGFloat(synthetic.screenVisibleFrame.y + synthetic.screenVisibleFrame.height) - winTopY
      if synthetic.isFullscreen || headroom < minHeadroom {
        return .headroomTooTight(synthetic)
      }
      return .visible(synthetic)
    }

    let t0 = CACurrentMediaTime()
    let (status, winCount) = Self.queryTrackedWindowStatusOffMain(
      windowNumber: windowNumber,
      petMidX: petMidX,
      excludedWindowNumbers: excludedWindowNumbers,
      minHeadroom: minHeadroom,
      screens: Self.captureScreenGeometries(),
      lastExternalPID: lastExternalPID,
      lastExternalBundleId: lastExternalBundleId,
      nowMs: nowMs
    )
    PetPerfLogger.shared.recordWindowListIPC(
      caller: "trackedWindowHost.sync",
      ms: (CACurrentMediaTime() - t0) * 1000.0,
      windowCount: winCount,
      onMainThread: Thread.isMainThread
    )
    return status
  }

  private nonisolated static func queryTrackedWindowStatusOffMain(
    windowNumber: Int,
    petMidX: CGFloat,
    excludedWindowNumbers: Set<Int>,
    minHeadroom: CGFloat,
    screens: [ScreenGeomSnapshot],
    lastExternalPID: pid_t?,
    lastExternalBundleId: String,
    nowMs: Int64
  ) -> (TrackedWindowStatus, Int) {
    guard !screens.isEmpty else { return (.vanished, 0) }
    guard let infoList = CGWindowListCopyWindowInfo(
      [.optionOnScreenOnly, .excludeDesktopElements],
      kCGNullWindowID
    ) as? [[String: Any]] else {
      return (.vanished, 0)
    }

    let primaryScreen = screens.first(where: { abs($0.frame.origin.x) < 0.5 && abs($0.frame.origin.y) < 0.5 }) ?? screens[0]
    let primaryHeight = primaryScreen.frame.height
    let ignoredOwners: Set<String> = [
      "Window Server", "Dock", "Control Center", "Notification Center", "SystemUIServer", "Spotlight",
    ]

    var higherWindowRects: [CGRect] = []
    for dict in infoList {
      guard let layer = dict[kCGWindowLayer as String] as? Int, layer == 0,
            let pid = dict[kCGWindowOwnerPID as String] as? pid_t,
            let winNum = dict[kCGWindowNumber as String] as? Int,
            !excludedWindowNumbers.contains(winNum),
            let boundsDict = dict[kCGWindowBounds as String] as? NSDictionary,
            let qRect = CGRect(dictionaryRepresentation: boundsDict),
            qRect.width >= 120, qRect.height >= 90 else {
        continue
      }
      if let alpha = dict[kCGWindowAlpha as String] as? Double, alpha <= 0.05 { continue }
      let ownerName = (dict[kCGWindowOwnerName as String] as? String) ?? ""
      if ignoredOwners.contains(ownerName) { continue }

      let appKitY = primaryHeight - qRect.origin.y - qRect.height
      let appKitRect = CGRect(x: qRect.origin.x, y: appKitY, width: qRect.width, height: qRect.height)

      if winNum == windowNumber {
        let containingScreen = screens.max(by: { a, b in
          let ia = a.frame.intersection(appKitRect)
          let ib = b.frame.intersection(appKitRect)
          return (ia.isNull ? 0 : ia.width * ia.height) < (ib.isNull ? 0 : ib.width * ib.height)
        }) ?? primaryScreen
        let sf = containingScreen.frame
        let vf = containingScreen.visibleFrame
        let isFullscreen = (appKitRect.width >= sf.width * 0.97 && appKitRect.height >= sf.height * 0.94)
        let snap = WindowGeometrySnapshot(
          windowNumber: winNum,
          ownerPID: Int32(pid),
          ownerName: ownerName.isEmpty ? "应用窗口" : ownerName,
          bundleId: (pid == lastExternalPID) ? lastExternalBundleId : "",
          frame: CoreRect(x: appKitRect.origin.x, y: appKitRect.origin.y, width: appKitRect.width, height: appKitRect.height),
          screenVisibleFrame: CoreRect(x: vf.origin.x, y: vf.origin.y, width: vf.width, height: vf.height),
          isOnScreen: true,
          isMinimized: false,
          isFullscreen: isFullscreen,
          capturedAtMs: nowMs
        )
        let headroom = vf.maxY - appKitRect.maxY
        if isFullscreen || headroom < minHeadroom || appKitRect.width < 180 {
          return (.headroomTooTight(snap), infoList.count)
        }
        let clampedProbeX = min(max(petMidX, appKitRect.minX + 18.0), appKitRect.maxX - 18.0)
        let topProbe = CGPoint(x: clampedProbeX, y: appKitRect.maxY - 2.0)
        if higherWindowRects.contains(where: { $0.contains(topProbe) }) {
          return (.occluded(snap), infoList.count)
        }
        return (.visible(snap), infoList.count)
      }

      higherWindowRects.append(appKitRect)
    }

    return (.vanished, infoList.count)
  }

  /// Finds the frontmost visible, unoccluded, standable window on screen (ignoring floating pet panels
  /// and menu-bar-flush maximized windows) so clicking `"窗沿坐姿"` from the desktop always finds a real ledge!
  public func queryBestStandableWindowForSit(
    excludedWindowNumbers: Set<Int> = [],
    minWidth: CGFloat = 200.0,
    minHeadroom: CGFloat = 32.0,
    nowMs: Int64 = CoreClock.nowMs()
  ) -> WindowGeometrySnapshot? {
    guard isEnabled else { return nil }
    if let synthetic = syntheticOverride {
      guard synthetic.isOnScreen, !synthetic.isMinimized, !synthetic.isFullscreen,
            CGFloat(synthetic.frame.width) >= minWidth else { return nil }
      let winTopY = CGFloat(synthetic.frame.y + synthetic.frame.height)
      let headroom = CGFloat(synthetic.screenVisibleFrame.y + synthetic.screenVisibleFrame.height) - winTopY
      return headroom >= minHeadroom ? synthetic : nil
    }

    guard let infoList = CGWindowListCopyWindowInfo(
      [.optionOnScreenOnly, .excludeDesktopElements],
      kCGNullWindowID
    ) as? [[String: Any]] else {
      return nil
    }

    let screens = NSScreen.screens
    guard !screens.isEmpty else { return nil }
    let primaryScreen = screens.first(where: { abs($0.frame.origin.x) < 0.5 && abs($0.frame.origin.y) < 0.5 }) ?? screens[0]
    let primaryHeight = primaryScreen.frame.height
    let ignoredOwners: Set<String> = [
      "Window Server", "Dock", "Control Center", "Notification Center", "SystemUIServer", "Spotlight",
    ]

    var higherWindowRects: [NSRect] = []
    for dict in infoList {
      guard let layer = dict[kCGWindowLayer as String] as? Int, layer == 0,
            let pid = dict[kCGWindowOwnerPID as String] as? pid_t,
            let winNum = dict[kCGWindowNumber as String] as? Int,
            !excludedWindowNumbers.contains(winNum),
            let boundsDict = dict[kCGWindowBounds as String] as? NSDictionary,
            let qRect = CGRect(dictionaryRepresentation: boundsDict),
            qRect.width >= 160, qRect.height >= 120 else {
        continue
      }
      if let alpha = dict[kCGWindowAlpha as String] as? Double, alpha <= 0.05 { continue }
      let ownerName = (dict[kCGWindowOwnerName as String] as? String) ?? ""
      if ignoredOwners.contains(ownerName) { continue }

      let appKitY = primaryHeight - qRect.origin.y - qRect.height
      let appKitRect = NSRect(x: qRect.origin.x, y: appKitY, width: qRect.width, height: qRect.height)
      let containingScreen = screens.max(by: { a, b in
        let ia = a.frame.intersection(appKitRect)
        let ib = b.frame.intersection(appKitRect)
        return (ia.isNull ? 0 : ia.width * ia.height) < (ib.isNull ? 0 : ib.width * ib.height)
      }) ?? primaryScreen
      let sf = containingScreen.frame
      let vf = containingScreen.visibleFrame
      let isFullscreen = (appKitRect.width >= sf.width * 0.97 && appKitRect.height >= sf.height * 0.94)
      let headroom = vf.maxY - appKitRect.maxY

      if !isFullscreen && appKitRect.width >= minWidth && headroom >= minHeadroom {
        // Test 3 probe points along the window top edge (65%, 50%, 35%) to find an unoccluded ledge spot!
        let probeXs = [
          appKitRect.minX + appKitRect.width * 0.65,
          appKitRect.midX,
          appKitRect.minX + appKitRect.width * 0.35,
        ]
        let hasOpenSpot = probeXs.contains { px in
          let pt = NSPoint(x: px, y: appKitRect.maxY - 2.0)
          return !higherWindowRects.contains(where: { $0.contains(pt) })
        }
        if hasOpenSpot {
          return WindowGeometrySnapshot(
            windowNumber: winNum,
            ownerPID: Int32(pid),
            ownerName: ownerName.isEmpty ? "应用窗口" : ownerName,
            bundleId: (pid == lastExternalPID) ? lastExternalBundleId : "",
            frame: CoreRect(x: appKitRect.origin.x, y: appKitRect.origin.y, width: appKitRect.width, height: appKitRect.height),
            screenVisibleFrame: CoreRect(x: vf.origin.x, y: vf.origin.y, width: vf.width, height: vf.height),
            isOnScreen: true,
            isMinimized: false,
            isFullscreen: false,
            capturedAtMs: nowMs
          )
        }
      }
      higherWindowRects.append(appKitRect)
    }

    return nil
  }

  // MARK: - Plan A Floating-Window Side-Edge Peeking (`peek.edge`) Geometry Queries

  public enum WindowSideEdge: String, Sendable, Equatable {
    case left
    case right
  }

  public struct SidePeekWindowTarget: Sendable, Equatable {
    public let window: WindowGeometrySnapshot
    public let edge: WindowSideEdge

    public init(window: WindowGeometrySnapshot, edge: WindowSideEdge) {
      self.window = window
      self.edge = edge
    }
  }

  public enum TrackedSidePeekStatus: Sendable, Equatable {
    case visible(WindowGeometrySnapshot)
    case occluded(WindowGeometrySnapshot)
    case clearanceTooTight(WindowGeometrySnapshot)
    case vanished
  }

  /// Scans visible non-fullscreen normal-layer windows front-to-back to find the best floating window
  /// whose `.left` or `.right` vertical border has enough open screen clearance (`minClearance`) and
  /// is unoccluded so Naiwa can leap behind it, press her 3 fingers ON TOP of the window edge, and walk cleanly back out!
  /// When both edges of the best window are clear, picks the side closest to `petCenter` for the most natural hop!
  public func queryBestWindowForSidePeek(
    excludedWindowNumbers: Set<Int> = [],
    preferredEdge: WindowSideEdge = .left,
    petCenter: NSPoint? = nil,
    minClearance: CGFloat = 76.0,
    minWindowHeight: CGFloat = 180.0,
    nowMs: Int64 = CoreClock.nowMs()
  ) -> SidePeekWindowTarget? {
    guard isEnabled else { return nil }

    func pickClearEdge(for snap: WindowGeometrySnapshot, higherRects: [NSRect]) -> WindowSideEdge? {
      guard snap.isOnScreen, !snap.isMinimized, !snap.isFullscreen else { return nil }
      guard CGFloat(snap.frame.height) >= minWindowHeight, CGFloat(snap.frame.width) >= 180.0 else { return nil }
      let leftClear = CGFloat(snap.frame.x - snap.screenVisibleFrame.x)
      let rightClear = CGFloat((snap.screenVisibleFrame.x + snap.screenVisibleFrame.width) - (snap.frame.x + snap.frame.width))
      let probeY = CGFloat(snap.frame.y) + CGFloat(snap.frame.height) * 0.62

      let order: [WindowSideEdge]
      if let petCenter {
        let distLeft = abs(petCenter.x - CGFloat(snap.frame.x))
        let distRight = abs(petCenter.x - CGFloat(snap.frame.x + snap.frame.width))
        order = (distLeft <= distRight) ? [.left, .right] : [.right, .left]
      } else {
        order = (preferredEdge == .left) ? [.left, .right] : [.right, .left]
      }
      for edge in order {
        let clearance = (edge == .left) ? leftClear : rightClear
        guard clearance >= minClearance else { continue }
        let borderProbeX = (edge == .left)
          ? (CGFloat(snap.frame.x) + 4.0)
          : (CGFloat(snap.frame.x + snap.frame.width) - 4.0)
        let outsideProbeX = (edge == .left)
          ? (CGFloat(snap.frame.x) - 24.0)
          : (CGFloat(snap.frame.x + snap.frame.width) + 24.0)
        let borderPt = NSPoint(x: borderProbeX, y: probeY)
        let outsidePt = NSPoint(x: outsideProbeX, y: probeY)
        let borderOccluded = higherRects.contains(where: { $0.contains(borderPt) })
        let outsideOccluded = higherRects.contains(where: { $0.contains(outsidePt) })
        if !borderOccluded && !outsideOccluded {
          return edge
        }
      }
      return nil
    }

    if let synthetic = syntheticOverride {
      if let edge = pickClearEdge(for: synthetic, higherRects: []) {
        return SidePeekWindowTarget(window: synthetic, edge: edge)
      }
      return nil
    }

    guard let infoList = CGWindowListCopyWindowInfo(
      [.optionOnScreenOnly, .excludeDesktopElements],
      kCGNullWindowID
    ) as? [[String: Any]] else {
      return nil
    }

    let screens = NSScreen.screens
    guard !screens.isEmpty else { return nil }
    let primaryScreen = screens.first(where: { abs($0.frame.origin.x) < 0.5 && abs($0.frame.origin.y) < 0.5 }) ?? screens[0]
    let primaryHeight = primaryScreen.frame.height
    let ignoredOwners: Set<String> = [
      "Window Server", "Dock", "Control Center", "Notification Center", "SystemUIServer", "Spotlight",
    ]

    var higherWindowRects: [NSRect] = []
    var fallbackOwnWindowTarget: SidePeekWindowTarget? = nil

    for dict in infoList {
      guard let layer = dict[kCGWindowLayer as String] as? Int, layer == 0,
            let pid = dict[kCGWindowOwnerPID as String] as? pid_t,
            let winNum = dict[kCGWindowNumber as String] as? Int,
            !excludedWindowNumbers.contains(winNum),
            let boundsDict = dict[kCGWindowBounds as String] as? NSDictionary,
            let qRect = CGRect(dictionaryRepresentation: boundsDict),
            qRect.width >= 160, qRect.height >= 120 else {
        continue
      }
      if let alpha = dict[kCGWindowAlpha as String] as? Double, alpha <= 0.05 { continue }
      let ownerName = (dict[kCGWindowOwnerName as String] as? String) ?? ""
      if ignoredOwners.contains(ownerName) { continue }

      let appKitY = primaryHeight - qRect.origin.y - qRect.height
      let appKitRect = NSRect(x: qRect.origin.x, y: appKitY, width: qRect.width, height: qRect.height)
      let containingScreen = screens.max(by: { a, b in
        let ia = a.frame.intersection(appKitRect)
        let ib = b.frame.intersection(appKitRect)
        return (ia.isNull ? 0 : ia.width * ia.height) < (ib.isNull ? 0 : ib.width * ib.height)
      }) ?? primaryScreen
      let sf = containingScreen.frame
      let vf = containingScreen.visibleFrame
      let isFullscreen = (appKitRect.width >= sf.width * 0.97 && appKitRect.height >= sf.height * 0.94)

      let snap = WindowGeometrySnapshot(
        windowNumber: winNum,
        ownerPID: Int32(pid),
        ownerName: ownerName.isEmpty ? "应用窗口" : ownerName,
        bundleId: (pid == lastExternalPID) ? lastExternalBundleId : "",
        frame: CoreRect(x: appKitRect.origin.x, y: appKitRect.origin.y, width: appKitRect.width, height: appKitRect.height),
        screenVisibleFrame: CoreRect(x: vf.origin.x, y: vf.origin.y, width: vf.width, height: vf.height),
        isOnScreen: true,
        isMinimized: false,
        isFullscreen: isFullscreen,
        capturedAtMs: nowMs
      )

      if let edge = pickClearEdge(for: snap, higherRects: higherWindowRects) {
        let candidate = SidePeekWindowTarget(window: snap, edge: edge)
        if pid != ownPID {
          return candidate
        }
        if fallbackOwnWindowTarget == nil {
          fallbackOwnWindowTarget = candidate
        }
      }
      higherWindowRects.append(appKitRect)
    }

    return fallbackOwnWindowTarget
  }

  /// Non-blocking off-main-thread variant of `queryTrackedSidePeekStatus` for periodic side-peek tracking.
  public func queryTrackedSidePeekStatusAsync(
    windowNumber: Int,
    edge: WindowSideEdge,
    targetCenterY: CGFloat,
    excludedWindowNumbers: Set<Int> = [],
    minClearance: CGFloat = 52.0,
    nowMs: Int64 = CoreClock.nowMs(),
    completion: @escaping @MainActor (TrackedSidePeekStatus) -> Void
  ) {
    guard isEnabled else {
      completion(.vanished)
      return
    }
    if syntheticOverride != nil {
      completion(queryTrackedSidePeekStatus(
        windowNumber: windowNumber,
        edge: edge,
        targetCenterY: targetCenterY,
        excludedWindowNumbers: excludedWindowNumbers,
        minClearance: minClearance,
        nowMs: nowMs
      ))
      return
    }
    guard !isSidePeekQueryInFlight else { return }
    isSidePeekQueryInFlight = true
    let screens = Self.captureScreenGeometries()
    let extPID = lastExternalPID
    let extBundle = lastExternalBundleId
    windowQueryQueue.async { [weak self] in
      let t0 = CACurrentMediaTime()
      let (status, winCount) = Self.queryTrackedSidePeekStatusOffMain(
        windowNumber: windowNumber,
        edge: edge,
        targetCenterY: targetCenterY,
        excludedWindowNumbers: excludedWindowNumbers,
        minClearance: minClearance,
        screens: screens,
        lastExternalPID: extPID,
        lastExternalBundleId: extBundle,
        nowMs: nowMs
      )
      PetPerfLogger.shared.recordWindowListIPC(
        caller: "trackedSidePeek",
        ms: (CACurrentMediaTime() - t0) * 1000.0,
        windowCount: winCount,
        onMainThread: false
      )
      DispatchQueue.main.async { [weak self] in
        MainActor.assumeIsolated {
          self?.isSidePeekQueryInFlight = false
          completion(status)
        }
      }
    }
  }

  /// Tracks the exact `windowNumber` + side edge currently hosting a `peek.edge` session in real time.
  public func queryTrackedSidePeekStatus(
    windowNumber: Int,
    edge: WindowSideEdge,
    targetCenterY: CGFloat,
    excludedWindowNumbers: Set<Int> = [],
    minClearance: CGFloat = 52.0,
    nowMs: Int64 = CoreClock.nowMs()
  ) -> TrackedSidePeekStatus {
    guard isEnabled else { return .vanished }

    if let synthetic = syntheticOverride {
      guard synthetic.windowNumber == windowNumber, synthetic.isOnScreen, !synthetic.isMinimized else {
        return .vanished
      }
      let clearance = (edge == .left)
        ? CGFloat(synthetic.frame.x - synthetic.screenVisibleFrame.x)
        : CGFloat((synthetic.screenVisibleFrame.x + synthetic.screenVisibleFrame.width) - (synthetic.frame.x + synthetic.frame.width))
      if synthetic.isFullscreen || clearance < minClearance || synthetic.frame.height < 150 {
        return .clearanceTooTight(synthetic)
      }
      return .visible(synthetic)
    }

    let t0 = CACurrentMediaTime()
    let (status, winCount) = Self.queryTrackedSidePeekStatusOffMain(
      windowNumber: windowNumber,
      edge: edge,
      targetCenterY: targetCenterY,
      excludedWindowNumbers: excludedWindowNumbers,
      minClearance: minClearance,
      screens: Self.captureScreenGeometries(),
      lastExternalPID: lastExternalPID,
      lastExternalBundleId: lastExternalBundleId,
      nowMs: nowMs
    )
    PetPerfLogger.shared.recordWindowListIPC(
      caller: "trackedSidePeek.sync",
      ms: (CACurrentMediaTime() - t0) * 1000.0,
      windowCount: winCount,
      onMainThread: Thread.isMainThread
    )
    return status
  }

  private nonisolated static func queryTrackedSidePeekStatusOffMain(
    windowNumber: Int,
    edge: WindowSideEdge,
    targetCenterY: CGFloat,
    excludedWindowNumbers: Set<Int>,
    minClearance: CGFloat,
    screens: [ScreenGeomSnapshot],
    lastExternalPID: pid_t?,
    lastExternalBundleId: String,
    nowMs: Int64
  ) -> (TrackedSidePeekStatus, Int) {
    guard !screens.isEmpty else { return (.vanished, 0) }
    guard let infoList = CGWindowListCopyWindowInfo(
      [.optionOnScreenOnly, .excludeDesktopElements],
      kCGNullWindowID
    ) as? [[String: Any]] else {
      return (.vanished, 0)
    }

    let primaryScreen = screens.first(where: { abs($0.frame.origin.x) < 0.5 && abs($0.frame.origin.y) < 0.5 }) ?? screens[0]
    let primaryHeight = primaryScreen.frame.height
    let ignoredOwners: Set<String> = [
      "Window Server", "Dock", "Control Center", "Notification Center", "SystemUIServer", "Spotlight",
    ]

    var higherWindowRects: [CGRect] = []
    for dict in infoList {
      guard let layer = dict[kCGWindowLayer as String] as? Int, layer == 0,
            let pid = dict[kCGWindowOwnerPID as String] as? pid_t,
            let winNum = dict[kCGWindowNumber as String] as? Int,
            !excludedWindowNumbers.contains(winNum),
            let boundsDict = dict[kCGWindowBounds as String] as? NSDictionary,
            let qRect = CGRect(dictionaryRepresentation: boundsDict),
            qRect.width >= 120, qRect.height >= 90 else {
        continue
      }
      if let alpha = dict[kCGWindowAlpha as String] as? Double, alpha <= 0.05 { continue }
      let ownerName = (dict[kCGWindowOwnerName as String] as? String) ?? ""
      if ignoredOwners.contains(ownerName) { continue }

      let appKitY = primaryHeight - qRect.origin.y - qRect.height
      let appKitRect = CGRect(x: qRect.origin.x, y: appKitY, width: qRect.width, height: qRect.height)

      if winNum == windowNumber {
        let containingScreen = screens.max(by: { a, b in
          let ia = a.frame.intersection(appKitRect)
          let ib = b.frame.intersection(appKitRect)
          return (ia.isNull ? 0 : ia.width * ia.height) < (ib.isNull ? 0 : ib.width * ib.height)
        }) ?? primaryScreen
        let sf = containingScreen.frame
        let vf = containingScreen.visibleFrame
        let isFullscreen = (appKitRect.width >= sf.width * 0.97 && appKitRect.height >= sf.height * 0.94)
        let snap = WindowGeometrySnapshot(
          windowNumber: winNum,
          ownerPID: Int32(pid),
          ownerName: ownerName.isEmpty ? "应用窗口" : ownerName,
          bundleId: (pid == lastExternalPID) ? lastExternalBundleId : "",
          frame: CoreRect(x: appKitRect.origin.x, y: appKitRect.origin.y, width: appKitRect.width, height: appKitRect.height),
          screenVisibleFrame: CoreRect(x: vf.origin.x, y: vf.origin.y, width: vf.width, height: vf.height),
          isOnScreen: true,
          isMinimized: false,
          isFullscreen: isFullscreen,
          capturedAtMs: nowMs
        )
        let clearance = (edge == .left) ? (appKitRect.minX - vf.minX) : (vf.maxX - appKitRect.maxX)
        if isFullscreen || clearance < minClearance || appKitRect.height < 150 {
          return (.clearanceTooTight(snap), infoList.count)
        }
        let clampedProbeY = min(max(targetCenterY, appKitRect.minY + 32.0), appKitRect.maxY - 32.0)
        let borderProbeX = (edge == .left) ? (appKitRect.minX + 4.0) : (appKitRect.maxX - 4.0)
        let probePt = CGPoint(x: borderProbeX, y: clampedProbeY)
        if higherWindowRects.contains(where: { $0.contains(probePt) }) {
          return (.occluded(snap), infoList.count)
        }
        return (.visible(snap), infoList.count)
      }

      higherWindowRects.append(appKitRect)
    }

    return (.vanished, infoList.count)
  }
}
