import Cocoa
import OSLog

/// macOS power, sleep/lock, and multi-display lifecycle guardian:
/// - Automatically suspends rendering & telemetry timers on Mac sleep, display sleep, or screen lock (0% idle wakeups).
/// - Resumes smoothly on wake / unlock.
/// - Clamps off-screen floating pet and workspace panels back inside valid displays on monitor hot-plug/unplug.
@MainActor
public final class SystemLifecycleGuard {
  private let logger = Logger(subsystem: "top.jaxcn.buffer", category: "SystemLifecycleGuard")

  public private(set) var isSuspended: Bool = false
  public private(set) var suspendCount: Int = 0
  public private(set) var resumeCount: Int = 0
  public private(set) var screenRescueCount: Int = 0

  public var onSuspendRequested: (@MainActor (_ reason: String) -> Void)?
  public var onResumeRequested: (@MainActor (_ reason: String) -> Void)?
  var onScreenSaverChanged: ((Bool) -> Void)?
  public var onScreenParametersChanged: (@MainActor () -> Void)?

  private var workspaceObservers: [NSObjectProtocol] = []
  private var appObservers: [NSObjectProtocol] = []
  private var distributedObservers: [NSObjectProtocol] = []

  public init() {}

  public func start() {
    guard workspaceObservers.isEmpty else { return }
    let wsCenter = NSWorkspace.shared.notificationCenter

    let sleepNames: [(NSNotification.Name, String)] = [
      (NSWorkspace.willSleepNotification, "mac_will_sleep"),
      (NSWorkspace.screensDidSleepNotification, "screens_did_sleep"),
    ]
    for (name, reason) in sleepNames {
      let token = wsCenter.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
        Task { @MainActor [weak self] in
          self?.enterSuspendedState(reason: reason)
        }
      }
      workspaceObservers.append(token)
    }

    let wakeNames: [(NSNotification.Name, String)] = [
      (NSWorkspace.didWakeNotification, "mac_did_wake"),
      (NSWorkspace.screensDidWakeNotification, "screens_did_wake"),
    ]
    for (name, reason) in wakeNames {
      let token = wsCenter.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
        Task { @MainActor [weak self] in
          self?.exitSuspendedState(reason: reason)
        }
      }
      workspaceObservers.append(token)
    }

    let distCenter = DistributedNotificationCenter.default()
    for (name, active) in [("com.apple.screensaver.didstart", true), ("com.apple.screensaver.didstop", false)] {
      distributedObservers.append(distCenter.addObserver(
        forName: Notification.Name(name), object: nil, queue: .main
      ) { [weak self] _ in
        Task { @MainActor [weak self] in self?.onScreenSaverChanged?(active) }
      })
    }
    distributedObservers.append(
      distCenter.addObserver(forName: Notification.Name("com.apple.screenIsLocked"), object: nil, queue: .main) { [weak self] _ in
        Task { @MainActor [weak self] in
          self?.enterSuspendedState(reason: "screen_locked")
        }
      }
    )
    distributedObservers.append(
      distCenter.addObserver(forName: Notification.Name("com.apple.screenIsUnlocked"), object: nil, queue: .main) { [weak self] _ in
        Task { @MainActor [weak self] in
          self?.exitSuspendedState(reason: "screen_unlocked")
        }
      }
    )

    appObservers.append(
      NotificationCenter.default.addObserver(
        forName: NSApplication.didChangeScreenParametersNotification,
        object: nil,
        queue: .main
      ) { [weak self] _ in
        Task { @MainActor [weak self] in
          self?.handleScreenParametersChanged()
        }
      }
    )
  }

  public func stop() {
    let wsCenter = NSWorkspace.shared.notificationCenter
    for token in workspaceObservers { wsCenter.removeObserver(token) }
    workspaceObservers.removeAll()

    let distCenter = DistributedNotificationCenter.default()
    for token in distributedObservers { distCenter.removeObserver(token) }
    distributedObservers.removeAll()

    for token in appObservers { NotificationCenter.default.removeObserver(token) }
    appObservers.removeAll()
  }

  public func enterSuspendedState(reason: String) {
    guard !isSuspended else { return }
    isSuspended = true
    suspendCount += 1
    logger.info("Suspending pet rendering/telemetry: \(reason, privacy: .public)")
    TransitionDiagnostics.shared.log("lifecycle.suspend", "reason=\(reason)")
    onSuspendRequested?(reason)
  }

  public func exitSuspendedState(reason: String) {
    guard isSuspended else { return }
    isSuspended = false
    resumeCount += 1
    logger.info("Resuming pet rendering/telemetry: \(reason, privacy: .public)")
    TransitionDiagnostics.shared.log("lifecycle.resume", "reason=\(reason)")
    onResumeRequested?(reason)
  }

  public func handleScreenParametersChanged() {
    screenRescueCount += 1
    logger.info("Display topology changed; clamping off-screen windows")
    TransitionDiagnostics.shared.log("lifecycle.screensChanged", "screens=\(NSScreen.screens.count)")
    onScreenParametersChanged?()
  }

  /// Deterministic helper clamping any window/pet rectangle cleanly back inside the nearest valid display frame.
  public static func clampedOrigin(for frame: NSRect, within availableFrames: [NSRect], inset: CGFloat = 12) -> NSPoint {
    guard !availableFrames.isEmpty else { return frame.origin }
    // If already intersecting a valid display with decent visibility, keep origin or softly clamp inside it
    let targetDisplay: NSRect = availableFrames.first(where: { $0.intersects(frame) })
      ?? availableFrames.min(by: { lhs, rhs in
        hypot(lhs.midX - frame.midX, lhs.midY - frame.midY) < hypot(rhs.midX - frame.midX, rhs.midY - frame.midY)
      })
      ?? availableFrames[0]

    let minX = targetDisplay.minX + inset
    let maxX = max(minX, targetDisplay.maxX - frame.width - inset)
    let minY = targetDisplay.minY + inset
    let maxY = max(minY, targetDisplay.maxY - frame.height - inset)
    return NSPoint(
      x: round(min(max(frame.origin.x, minX), maxX)),
      y: round(min(max(frame.origin.y, minY), maxY))
    )
  }
}
