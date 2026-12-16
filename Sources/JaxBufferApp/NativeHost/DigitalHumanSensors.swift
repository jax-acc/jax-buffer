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

// MARK: - WindowServer boundary

struct ScreenGeomSnapshot: Equatable, Sendable {
  let frame: CGRect
  let visibleFrame: CGRect

  @MainActor static func capture() -> [Self] {
    NSScreen.screens.map { Self(frame: $0.frame, visibleFrame: $0.visibleFrame) }
  }
}

/// Front-to-back, normal-layer windows in AppKit screen coordinates.
public struct WindowRectInfo: Equatable, Sendable {
  public let windowNumber: Int
  public let ownerPID: pid_t
  public let ownerName: String
  public let frame: CGRect
  public let alpha: Double

  public init(windowNumber: Int, ownerPID: pid_t, ownerName: String = "", frame: CGRect, alpha: Double = 1) {
    self.windowNumber = windowNumber
    self.ownerPID = ownerPID
    self.ownerName = ownerName
    self.frame = frame
    self.alpha = alpha
  }
}

public enum WindowListQueryResult: Equatable, Sendable {
  case windows([WindowRectInfo])
  case empty
  case failed

  init(_ windows: [WindowRectInfo]) {
    self = windows.isEmpty ? .empty : .windows(windows)
  }

  var records: [WindowRectInfo]? {
    switch self {
    case .windows(let windows): windows
    case .empty: []
    case .failed: nil
    }
  }
}

/// All AppKit inputs are captured on the main actor. Raw CF dictionaries stay on
/// the queue which created them. Queries can finish out of order.
@MainActor
final class WindowListIPC: NSObject {
  static let shared = WindowListIPC()
  private static let passive = DispatchQueue(label: "top.jaxcn.jaxbuffer.windowlist.passive", qos: .utility)
  private static let interactive = DispatchQueue(
    label: "top.jaxcn.jaxbuffer.windowlist.interactive", qos: .userInteractive, attributes: .concurrent
  )

  typealias Reader = @Sendable () -> [[String: Any]]?
  private let reader: Reader
  private let screenProvider: @MainActor () -> [ScreenGeomSnapshot]
  private let logger: PetPerfLogger
  private var lastScreens: [ScreenGeomSnapshot]?
  private(set) var screenLayoutRevision: UInt64 = 0

  init(
    logger: PetPerfLogger = .shared,
    screens: @escaping @MainActor () -> [ScreenGeomSnapshot] = ScreenGeomSnapshot.capture,
    reader: @escaping Reader = {
      CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]
    }
  ) {
    self.logger = logger
    self.screenProvider = screens
    self.reader = reader
    super.init()
    NotificationCenter.default.addObserver(
      self, selector: #selector(screenParametersChanged(_:)),
      name: NSApplication.didChangeScreenParametersNotification, object: nil
    )
  }

  @objc private func screenParametersChanged(_ notification: Notification) {
    invalidateScreenLayout()
  }

  func invalidateScreenLayout() {
    screenLayoutRevision &+= 1
    lastScreens = nil
  }

  private func captureScreens() -> [ScreenGeomSnapshot] {
    let screens = screenProvider()
    if let lastScreens, lastScreens != screens { screenLayoutRevision &+= 1 }
    lastScreens = screens
    return screens
  }

  private nonisolated static func read(
    caller: String, screens: [ScreenGeomSnapshot], reader: Reader, logger: PetPerfLogger
  ) -> WindowListQueryResult {
    guard let primary = screens.first(where: { $0.frame.origin == .zero }) ?? screens.first else { return .failed }
    let start = CACurrentMediaTime()
    let raw = reader()
    logger.recordWindowListIPC(
      caller: caller, ms: (CACurrentMediaTime() - start) * 1000,
      windowCount: raw?.count ?? 0, onMainThread: Thread.isMainThread
    )
    guard let raw else { return .failed }
    var windows: [WindowRectInfo] = []
    for info in raw {
      guard let layer = info[kCGWindowLayer as String] as? Int else { return .failed }
      let alpha = info[kCGWindowAlpha as String] as? Double ?? 1
      guard layer == 0, alpha > 0.01 else { continue }
      guard let number = info[kCGWindowNumber as String] as? Int,
            let pid = info[kCGWindowOwnerPID as String] as? pid_t,
            let bounds = info[kCGWindowBounds as String] as? NSDictionary,
            let rect = CGRect(dictionaryRepresentation: bounds),
            rect.minX.isFinite, rect.maxY.isFinite, rect.width.isFinite, rect.height.isFinite else { return .failed }
      guard rect.width > 1, rect.height > 1 else { continue }
      windows.append(WindowRectInfo(
        windowNumber: number, ownerPID: pid, ownerName: info[kCGWindowOwnerName as String] as? String ?? "",
        frame: CGRect(x: rect.minX, y: primary.frame.maxY - rect.maxY, width: rect.width, height: rect.height),
        alpha: alpha
      ))
    }
    return WindowListQueryResult(windows)
  }

  func readSync(caller: String) -> (WindowListQueryResult, [ScreenGeomSnapshot]) {
    let screens = captureScreens()
    return (Self.read(caller: caller, screens: screens, reader: reader, logger: logger), screens)
  }

  /// 'receive' always runs so callers can retire in-flight work, including discarded requests.
  /// Return true only when the result actually reached its current owner.
  func query<Value: Sendable>(
    caller: String, passive: Bool = false,
    transform: @escaping @Sendable (WindowListQueryResult, [ScreenGeomSnapshot]) -> Value,
    receive: @escaping @MainActor (Value, _ layoutCurrent: Bool) -> Bool
  ) {
    let created = CACurrentMediaTime()
    let id = UUID()
    let screens = captureScreens()
    let revision = screenLayoutRevision
    let queue = passive ? Self.passive : Self.interactive
    let enqueued = CACurrentMediaTime()
    queue.async(qos: passive ? .utility : .userInteractive, flags: .enforceQoS) { [reader, logger] in
      let started = CACurrentMediaTime()
      let result = Self.read(caller: caller, screens: screens, reader: reader, logger: logger)
      let value = transform(result, screens)
      let completed = CACurrentMediaTime()
      DispatchQueue.main.async {
        let received = CACurrentMediaTime()
        let current = self.captureScreens() == screens && self.screenLayoutRevision == revision
        let applied = receive(value, current)
        logger.recordAsyncStageTimestamps(
          kind: caller, id: id, requestCreated: created, queueEnqueued: enqueued, executionStarted: started,
          completed: completed, mainReceived: received, applied: CACurrentMediaTime(), discarded: !current || !applied
        )
      }
    }
  }

  func queryPanel(
    presentationGeneration: UInt64, currentPresentationGeneration: @escaping @MainActor () -> UInt64?,
    completion: @escaping @MainActor (WindowListQueryResult) -> Void
  ) {
    let ownPID = ProcessInfo.processInfo.processIdentifier
    query(caller: "quickPanel.dismiss") { result, _ in
      guard let windows = result.records else { return WindowListQueryResult.failed }
      return WindowListQueryResult(windows.filter { $0.ownerPID != ownPID })
    } receive: { result, current in
      guard current, currentPresentationGeneration() == presentationGeneration else { return false }
      completion(result)
      return true
    }
  }
}

/// Shared geometry rules for the synchronous compatibility path and interactive workers.
private struct WindowScan: Sendable {
  typealias Sensor = MacOSWindowGeometrySensor
  private static let ignoredOwners: Set<String> = [
    "Window Server", "Dock", "Control Center", "Notification Center", "SystemUIServer", "Spotlight",
  ]

  let windows: [WindowGeometrySnapshot]
  // Synthetic snapshots have already been selected by their provider. Keep
  // size filters used only to cull raw WindowServer candidates off this path.
  private let isSynthetic: Bool

  init(
    records: [WindowRectInfo], screens: [ScreenGeomSnapshot], excluded: Set<Int>,
    externalPID: pid_t?, bundleId: String, appName: String = "", nowMs: Int64
  ) {
    isSynthetic = false
    windows = records.compactMap { record in
      let rect = record.frame
      guard record.alpha > 0.05, rect.width >= 120, rect.height >= 90,
            !excluded.contains(record.windowNumber), !Self.ignoredOwners.contains(record.ownerName) else { return nil }
      func area(_ screen: ScreenGeomSnapshot) -> CGFloat {
        let intersection = screen.frame.intersection(rect)
        return intersection.isNull ? 0 : intersection.width * intersection.height
      }
      guard let screen = screens.max(by: { area($0) < area($1) }) else { return nil }
      let vf = screen.visibleFrame
      let name = record.ownerPID == externalPID && !appName.isEmpty ? appName : "应用窗口"
      return WindowGeometrySnapshot(
        windowNumber: record.windowNumber, ownerPID: record.ownerPID,
        ownerName: record.ownerName.isEmpty ? name : record.ownerName,
        bundleId: record.ownerPID == externalPID ? bundleId : "",
        frame: CoreRect(x: rect.minX, y: rect.minY, width: rect.width, height: rect.height),
        screenVisibleFrame: CoreRect(x: vf.minX, y: vf.minY, width: vf.width, height: vf.height),
        isFullscreen: rect.width >= screen.frame.width * 0.97 && rect.height >= screen.frame.height * 0.94,
        capturedAtMs: nowMs
      )
    }
  }

  init(synthetic: WindowGeometrySnapshot?) {
    isSynthetic = true
    windows = synthetic.map { [$0] } ?? []
  }

  func activeWindow(ownPID: pid_t, preferredPID: pid_t?) -> WindowGeometrySnapshot? {
    let eligible = windows.lazy.filter { $0.ownerPID != ownPID && $0.frame.width >= 140 && $0.frame.height >= 120 }
    return eligible.first { $0.ownerPID == preferredPID } ?? eligible.first
  }

  func ledge(
    panelFrame: CGRect, footLocalY: CGFloat, maxDropBelowFoot: CGFloat, toleranceAboveFoot: CGFloat
  ) -> WindowGeometrySnapshot? {
    let x = panelFrame.midX
    var higher: [CGRect] = []
    var best: WindowGeometrySnapshot?
    for window in windows where isSynthetic || (window.frame.width >= 180 && window.frame.height >= 120) {
      let rect = window.screenRect
      defer { higher.append(rect) }
      let drop = panelFrame.minY + footLocalY - rect.maxY
      guard window.isOnScreen, !window.isMinimized, !window.isFullscreen,
            x >= rect.minX + 12, x <= rect.maxX - 12, window.topHeadroom >= 32,
            drop >= -toleranceAboveFoot, drop <= maxDropBelowFoot,
            rect.maxY > (best?.topEdgeY ?? -.greatestFiniteMagnitude),
            !higher.contains(where: { $0.contains(CGPoint(x: x, y: rect.maxY - 2)) }) else { continue }
      best = window
    }
    return best
  }

  func trackedWindow(windowNumber: Int, petMidX: CGFloat, minHeadroom: CGFloat) -> Sensor.TrackedWindowStatus {
    guard let index = windows.firstIndex(where: { $0.windowNumber == windowNumber }) else { return .vanished }
    let window = windows[index]
    guard window.isOnScreen, !window.isMinimized else { return .vanished }
    let rect = window.screenRect
    guard !window.isFullscreen, window.topHeadroom >= minHeadroom, isSynthetic || rect.width >= 180 else {
      return .headroomTooTight(window)
    }
    let x = min(max(petMidX, rect.minX + 18), rect.maxX - 18)
    let probe = CGPoint(x: x, y: rect.maxY - 2)
    return windows[..<index].contains { $0.screenRect.contains(probe) } ? .occluded(window) : .visible(window)
  }

  func bestForSit(minWidth: CGFloat, minHeadroom: CGFloat) -> WindowGeometrySnapshot? {
    var higher: [CGRect] = []
    for window in windows where isSynthetic || (window.frame.width >= 160 && window.frame.height >= 120) {
      let rect = window.screenRect
      defer { higher.append(rect) }
      guard window.isOnScreen, !window.isMinimized, !window.isFullscreen,
            rect.width >= minWidth, window.topHeadroom >= minHeadroom else { continue }
      let hasOpenSpot = [0.65, 0.5, 0.35].contains { fraction in
        let probe = CGPoint(x: rect.minX + rect.width * fraction, y: rect.maxY - 2)
        return !higher.contains { $0.contains(probe) }
      }
      if hasOpenSpot { return window }
    }
    return nil
  }

  func bestForSidePeek(
    ownPID: pid_t, preferredEdge: Sensor.WindowSideEdge, petCenter: CGPoint?,
    minClearance: CGFloat, minWindowHeight: CGFloat
  ) -> Sensor.SidePeekWindowTarget? {
    var higher: [CGRect] = []
    var fallback: Sensor.SidePeekWindowTarget?
    for window in windows where isSynthetic || (window.frame.width >= 160 && window.frame.height >= 120) {
      let rect = window.screenRect
      defer { higher.append(rect) }
      guard window.isOnScreen, !window.isMinimized, !window.isFullscreen,
            rect.width >= 180, rect.height >= minWindowHeight else { continue }
      let leftFirst = petCenter.map { $0.x <= rect.midX } ?? (preferredEdge == .left)
      let order: [Sensor.WindowSideEdge] = leftFirst ? [.left, .right] : [.right, .left]
      for edge in order where window.clearance(at: edge) >= minClearance {
        let y = rect.minY + rect.height * 0.62
        let border = CGPoint(x: edge == .left ? rect.minX + 4 : rect.maxX - 4, y: y)
        let outside = CGPoint(x: edge == .left ? rect.minX - 24 : rect.maxX + 24, y: y)
        guard !higher.contains(where: { $0.contains(border) || $0.contains(outside) }) else { continue }
        let target = Sensor.SidePeekWindowTarget(window: window, edge: edge)
        if window.ownerPID != ownPID { return target }
        if fallback == nil { fallback = target }
        break
      }
    }
    return fallback
  }

  func trackedSide(
    windowNumber: Int, edge: Sensor.WindowSideEdge, targetCenterY: CGFloat, minClearance: CGFloat
  ) -> Sensor.TrackedSidePeekStatus {
    guard let index = windows.firstIndex(where: { $0.windowNumber == windowNumber }) else { return .vanished }
    let window = windows[index]
    guard window.isOnScreen, !window.isMinimized else { return .vanished }
    let rect = window.screenRect
    guard !window.isFullscreen, window.clearance(at: edge) >= minClearance, rect.height >= 150 else {
      return .clearanceTooTight(window)
    }
    let y = min(max(targetCenterY, rect.minY + 32), rect.maxY - 32)
    let probe = CGPoint(x: edge == .left ? rect.minX + 4 : rect.maxX - 4, y: y)
    return windows[..<index].contains { $0.screenRect.contains(probe) } ? .occluded(window) : .visible(window)
  }
}

private extension WindowGeometrySnapshot {
  var screenRect: CGRect { CGRect(x: frame.x, y: frame.y, width: frame.width, height: frame.height) }

  func clearance(at edge: MacOSWindowGeometrySensor.WindowSideEdge) -> CGFloat {
    edge == .left ? frame.x - screenVisibleFrame.x : screenVisibleFrame.x + screenVisibleFrame.width - maxX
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
  private var syntheticOverride: WindowGeometrySnapshot?? = nil
  public var hasSyntheticOverride: Bool { syntheticOverride != nil }

  /// Fired on `@MainActor` whenever a background `CGWindowListCopyWindowInfo` poll produces a new or moved window snapshot.
  public var onAsyncWindowSnapshotUpdated: ((_ moved: Bool) -> Void)?

  private let ipc: WindowListIPC
  private var sensorRevision: UInt64 = 0
  private var activeWindowRevision: UInt64 = 0
  private var lastSnapshotLayoutRevision: UInt64 = 0
  private var isActiveWindowQueryInFlight = false
  private var isTrackedWindowQueryInFlight = false
  private var isSidePeekQueryInFlight = false
  private var lastDropLedgeQueryAtMs: Int64?
  private var previewsInFlight = 0
  private var verifyingRelease = false
  public private(set) var dragGeneration: UInt64 = 0
  public private(set) var querySequence: UInt64 = 0
  public var screenLayoutRevision: UInt64 { ipc.screenLayoutRevision }
  private var cachedFrontmostPID: pid_t = -1

  public init() { ipc = .shared }

  init(ipc: WindowListIPC) { self.ipc = ipc }

  /// A close/reopen or a display change invalidates a pending double-click decision.
  /// Only .empty or a successful list can establish that the point is on the desktop.
  public static func queryVisibleNormalWindowsAsync(
    presentationGeneration: UInt64, currentPresentationGeneration: @escaping @MainActor () -> UInt64?,
    completion: @escaping @MainActor (WindowListQueryResult) -> Void
  ) {
    WindowListIPC.shared.queryPanel(
      presentationGeneration: presentationGeneration,
      currentPresentationGeneration: currentPresentationGeneration, completion: completion
    )
  }

  /// Updates the cached frontmost application metadata from `NSWorkspace` activation events so periodic
  /// spatial polls never block `@MainActor` on LaunchServices XPC (`bundleIdentifier` / `processIdentifier`).
  public func noteObservedFrontmostApp(pid: pid_t, bundleId: String, appName: String) {
    cachedFrontmostPID = pid
    activeWindowRevision &+= 1
    if pid > 0, pid != ownPID, bundleId != Bundle.main.bundleIdentifier {
      lastExternalPID = pid
      lastExternalBundleId = bundleId
      lastExternalAppName = appName
    }
    lastWindowListQueryAtMs = 0
  }

  public func setEnabled(_ enabled: Bool) {
    guard isEnabled != enabled else { return }
    sensorRevision &+= 1
    cancelDrag(generation: dragGeneration)
    lastWindowListQueryAtMs = 0
    isEnabled = enabled
    if !enabled {
      lastWindowSnapshot = nil
      lastPollDidMove = false
    }
  }

  public func setSyntheticWindow(_ window: WindowGeometrySnapshot?) {
    sensorRevision &+= 1
    cancelDrag(generation: dragGeneration)
    lastWindowListQueryAtMs = 0
    syntheticOverride = .some(window)
    lastWindowSnapshot = window
  }

  public func clearSyntheticWindow() {
    sensorRevision &+= 1
    cancelDrag(generation: dragGeneration)
    lastWindowListQueryAtMs = 0
    syntheticOverride = nil
    lastWindowSnapshot = nil
    lastPollDidMove = false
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
      let moved = lastWindowSnapshot?.frame != synthetic?.frame
      lastPollDidMove = moved
      lastWindowSnapshot = synthetic
      world.frontmostWindow = synthetic
      return
    }

    if lastSnapshotLayoutRevision != screenLayoutRevision {
      lastWindowSnapshot = nil
      lastSnapshotLayoutRevision = screenLayoutRevision
      lastWindowListQueryAtMs = 0
    }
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
    let revision = activeWindowRevision
    let targetPID = lastExternalPID
    let ownPID = ownPID
    query(caller: "activeExternalWindow", passive: true, excluded: [], nowMs: nowMs) { scan in
      scan.activeWindow(ownPID: ownPID, preferredPID: targetPID)
    } receive: { [weak self] resolved, result, current in
      guard let self else { return false }
      self.isActiveWindowQueryInFlight = false
      guard current, revision == self.activeWindowRevision, result != .failed else {
        self.lastWindowListQueryAtMs = 0
        return false
      }
      let previous = self.lastWindowSnapshot
      self.lastWindowSnapshot = resolved
      self.lastSnapshotLayoutRevision = self.screenLayoutRevision
      let moved: Bool
      if let old = previous?.frame, let new = resolved?.frame {
        moved = previous?.windowNumber != resolved?.windowNumber
          || abs(old.x - new.x) > 0.5 || abs(old.y - new.y) > 0.5
          || abs(old.width - new.width) > 0.5 || abs(old.height - new.height) > 0.5
      } else {
        moved = previous != nil || resolved != nil
      }
      self.lastPollDidMove = moved
      self.onAsyncWindowSnapshotUpdated?(moved)
      return true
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

  private func scanSync(caller: String, excluded: Set<Int>, nowMs: Int64) -> WindowScan {
    if let synthetic = syntheticOverride { return WindowScan(synthetic: synthetic) }
    let (result, screens) = ipc.readSync(caller: caller)
    return WindowScan(
      records: result.records ?? [], screens: screens, excluded: excluded,
      externalPID: lastExternalPID, bundleId: lastExternalBundleId, nowMs: nowMs
    )
  }

  private func query<Value: Sendable>(
    caller: String, passive: Bool = false, excluded: Set<Int>, nowMs: Int64,
    transform: @escaping @Sendable (WindowScan) -> Value,
    receive: @escaping @MainActor (Value, WindowListQueryResult, Bool) -> Bool
  ) {
    if let synthetic = syntheticOverride {
      let queryResult: WindowListQueryResult
      if let win = synthetic {
        let info = WindowRectInfo(
          windowNumber: win.windowNumber, ownerPID: win.ownerPID,
          ownerName: win.ownerName, frame: win.screenRect
        )
        queryResult = .windows([info])
      } else {
        queryResult = .empty
      }
      _ = receive(transform(WindowScan(synthetic: synthetic)), queryResult, true)
      return
    }
    let revision = sensorRevision
    let pid = lastExternalPID
    let bundle = lastExternalBundleId
    let name = lastExternalAppName
    ipc.query(caller: caller, passive: passive) { result, screens in
      let scan = WindowScan(
        records: result.records ?? [], screens: screens, excluded: excluded,
        externalPID: pid, bundleId: bundle, appName: name, nowMs: nowMs
      )
      return (transform(scan), result)
    } receive: { [weak self] pair, current in
      receive(pair.0, pair.1, current && self?.sensorRevision == revision && self?.isEnabled == true)
    }
  }

  @discardableResult
  public func beginDrag() -> UInt64 {
    dragGeneration &+= 1
    querySequence = 0
    previewsInFlight = 0
    lastDropLedgeQueryAtMs = nil
    verifyingRelease = false
    return dragGeneration
  }

  public func cancelDrag(generation: UInt64) {
    guard generation == dragGeneration else { return }
    beginDrag()
  }

  /// Legacy hover API. The explicit generation variant also supports unthrottled
  /// mouse-up verification using the final frame, never a cached preview.
  public func queryWindowLedgeBelowAsync(
    panelFrame: NSRect, footLocalY: CGFloat, excludedWindowNumbers: Set<Int> = [],
    maxDropBelowFoot: CGFloat = 4000.0, toleranceAboveFoot: CGFloat = 44.0,
    minIntervalMs: Int64 = 80, nowMs: Int64 = CoreClock.nowMs(),
    completion: @escaping @MainActor (WindowGeometrySnapshot?) -> Void
  ) {
    guard isEnabled else { return completion(nil) }
    queryWindowLedgeBelowAsync(
      dragGeneration: dragGeneration, panelFrame: panelFrame, footLocalY: footLocalY,
      excludedWindowNumbers: excludedWindowNumbers, maxDropBelowFoot: maxDropBelowFoot,
      toleranceAboveFoot: toleranceAboveFoot, minIntervalMs: minIntervalMs, nowMs: nowMs
    ) { ledge, result in
      if result != .failed { completion(ledge) }
    }
  }

  public func queryWindowLedgeBelowAsync(
    dragGeneration generation: UInt64, isFinal: Bool = false,
    panelFrame: NSRect, footLocalY: CGFloat, excludedWindowNumbers: Set<Int> = [],
    maxDropBelowFoot: CGFloat = 4000.0, toleranceAboveFoot: CGFloat = 44.0,
    minIntervalMs: Int64 = 80, nowMs: Int64 = CoreClock.nowMs(),
    completion: @escaping @MainActor (WindowGeometrySnapshot?, WindowListQueryResult) -> Void
  ) {
    guard isEnabled, generation == dragGeneration, !verifyingRelease else { return }
    if isFinal {
      verifyingRelease = true
    } else {
      if syntheticOverride == nil {
        guard previewsInFlight < 2 else { return }
        if let last = lastDropLedgeQueryAtMs, nowMs >= last, nowMs - last < minIntervalMs { return }
      }
      previewsInFlight += 1
      lastDropLedgeQueryAtMs = nowMs
    }
    querySequence &+= 1
    let sequence = querySequence
    let caller = isFinal ? "queryWindowLedgeBelow.release" : "queryWindowLedgeBelow.drag"
    query(caller: caller, excluded: excludedWindowNumbers, nowMs: nowMs) { scan in
      scan.ledge(
        panelFrame: panelFrame, footLocalY: footLocalY, maxDropBelowFoot: maxDropBelowFoot,
        toleranceAboveFoot: toleranceAboveFoot
      )
    } receive: { [weak self] ledge, result, current in
      guard let self, generation == self.dragGeneration else { return false }
      if !isFinal { self.previewsInFlight -= 1 }
      guard sequence == self.querySequence else { return false }
      if isFinal { self.cancelDrag(generation: generation) }
      guard current else { return false }
      completion(ledge, result)
      return true
    }
  }

  public func queryWindowLedgeBelow(
    panelFrame: NSRect, footLocalY: CGFloat, excludedWindowNumbers: Set<Int> = [],
    maxDropBelowFoot: CGFloat = 4000.0, toleranceAboveFoot: CGFloat = 44.0, nowMs: Int64 = CoreClock.nowMs()
  ) -> WindowGeometrySnapshot? {
    guard isEnabled else { return nil }
    cancelDrag(generation: dragGeneration)
    return scanSync(caller: "queryWindowLedgeBelow", excluded: excludedWindowNumbers, nowMs: nowMs).ledge(
      panelFrame: panelFrame, footLocalY: footLocalY, maxDropBelowFoot: maxDropBelowFoot,
      toleranceAboveFoot: toleranceAboveFoot
    )
  }

  public enum TrackedWindowStatus: Sendable, Equatable {
    case visible(WindowGeometrySnapshot)
    case occluded(WindowGeometrySnapshot)
    case headroomTooTight(WindowGeometrySnapshot)
    case vanished
  }

  public func queryTrackedWindowStatusAsync(
    windowNumber: Int, petMidX: CGFloat, excludedWindowNumbers: Set<Int> = [],
    minHeadroom: CGFloat = 28.0, nowMs: Int64 = CoreClock.nowMs(),
    completion: @escaping @MainActor (TrackedWindowStatus) -> Void
  ) {
    guard isEnabled else { return completion(.vanished) }
    guard !isTrackedWindowQueryInFlight || syntheticOverride != nil else { return }
    isTrackedWindowQueryInFlight = true
    query(caller: "trackedWindowHost", excluded: excludedWindowNumbers, nowMs: nowMs) { scan in
      scan.trackedWindow(windowNumber: windowNumber, petMidX: petMidX, minHeadroom: minHeadroom)
    } receive: { [weak self] status, result, current in
      self?.isTrackedWindowQueryInFlight = false
      guard current, result != .failed else { return false }
      completion(status)
      return true
    }
  }

  public func queryTrackedWindowStatus(
    windowNumber: Int, petMidX: CGFloat, excludedWindowNumbers: Set<Int> = [],
    minHeadroom: CGFloat = 28.0, nowMs: Int64 = CoreClock.nowMs()
  ) -> TrackedWindowStatus {
    guard isEnabled else { return .vanished }
    return scanSync(caller: "trackedWindowHost.sync", excluded: excludedWindowNumbers, nowMs: nowMs)
      .trackedWindow(windowNumber: windowNumber, petMidX: petMidX, minHeadroom: minHeadroom)
  }

  public func queryBestStandableWindowForSitAsync(
    excludedWindowNumbers: Set<Int> = [], minWidth: CGFloat = 200.0, minHeadroom: CGFloat = 32.0,
    nowMs: Int64 = CoreClock.nowMs(), completion: @escaping @MainActor (WindowGeometrySnapshot?) -> Void
  ) {
    guard isEnabled else { return completion(nil) }
    query(caller: "bestStandableWindow", excluded: excludedWindowNumbers, nowMs: nowMs) { scan in
      scan.bestForSit(minWidth: minWidth, minHeadroom: minHeadroom)
    } receive: { window, result, current in
      guard current, result != .failed else { return false }
      completion(window)
      return true
    }
  }

  public func queryBestStandableWindowForSit(
    excludedWindowNumbers: Set<Int> = [], minWidth: CGFloat = 200.0, minHeadroom: CGFloat = 32.0,
    nowMs: Int64 = CoreClock.nowMs()
  ) -> WindowGeometrySnapshot? {
    guard isEnabled else { return nil }
    return scanSync(caller: "bestStandableWindow.sync", excluded: excludedWindowNumbers, nowMs: nowMs)
      .bestForSit(minWidth: minWidth, minHeadroom: minHeadroom)
  }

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

  public func queryBestWindowForSidePeekAsync(
    excludedWindowNumbers: Set<Int> = [], preferredEdge: WindowSideEdge = .left,
    petCenter: NSPoint? = nil, minClearance: CGFloat = 76.0, minWindowHeight: CGFloat = 180.0,
    nowMs: Int64 = CoreClock.nowMs(), completion: @escaping @MainActor (SidePeekWindowTarget?) -> Void
  ) {
    guard isEnabled else { return completion(nil) }
    let ownPID = ownPID
    query(caller: "bestWindowForSidePeek", excluded: excludedWindowNumbers, nowMs: nowMs) { scan in
      scan.bestForSidePeek(
        ownPID: ownPID, preferredEdge: preferredEdge, petCenter: petCenter,
        minClearance: minClearance, minWindowHeight: minWindowHeight
      )
    } receive: { target, result, current in
      guard current, result != .failed else { return false }
      completion(target)
      return true
    }
  }

  public func queryBestWindowForSidePeek(
    excludedWindowNumbers: Set<Int> = [], preferredEdge: WindowSideEdge = .left,
    petCenter: NSPoint? = nil, minClearance: CGFloat = 76.0, minWindowHeight: CGFloat = 180.0,
    nowMs: Int64 = CoreClock.nowMs()
  ) -> SidePeekWindowTarget? {
    guard isEnabled else { return nil }
    return scanSync(caller: "bestWindowForSidePeek.sync", excluded: excludedWindowNumbers, nowMs: nowMs)
      .bestForSidePeek(
        ownPID: ownPID, preferredEdge: preferredEdge, petCenter: petCenter,
        minClearance: minClearance, minWindowHeight: minWindowHeight
      )
  }

  public func queryTrackedSidePeekStatusAsync(
    windowNumber: Int, edge: WindowSideEdge, targetCenterY: CGFloat, excludedWindowNumbers: Set<Int> = [],
    minClearance: CGFloat = 52.0, nowMs: Int64 = CoreClock.nowMs(),
    completion: @escaping @MainActor (TrackedSidePeekStatus) -> Void
  ) {
    guard isEnabled else { return completion(.vanished) }
    guard !isSidePeekQueryInFlight || syntheticOverride != nil else { return }
    isSidePeekQueryInFlight = true
    query(caller: "trackedSidePeek", excluded: excludedWindowNumbers, nowMs: nowMs) { scan in
      scan.trackedSide(windowNumber: windowNumber, edge: edge, targetCenterY: targetCenterY, minClearance: minClearance)
    } receive: { [weak self] status, result, current in
      self?.isSidePeekQueryInFlight = false
      guard current, result != .failed else { return false }
      completion(status)
      return true
    }
  }

  public func queryTrackedSidePeekStatus(
    windowNumber: Int, edge: WindowSideEdge, targetCenterY: CGFloat, excludedWindowNumbers: Set<Int> = [],
    minClearance: CGFloat = 52.0, nowMs: Int64 = CoreClock.nowMs()
  ) -> TrackedSidePeekStatus {
    guard isEnabled else { return .vanished }
    return scanSync(caller: "trackedSidePeek.sync", excluded: excludedWindowNumbers, nowMs: nowMs)
      .trackedSide(windowNumber: windowNumber, edge: edge, targetCenterY: targetCenterY, minClearance: minClearance)
  }
}
