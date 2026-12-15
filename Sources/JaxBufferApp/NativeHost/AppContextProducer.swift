import Cocoa
import PetCore

/// L1 macOS Host SignalProducer for active application & focus-protection sensing:
/// - Subscribes to `NSWorkspace.didActivateApplicationNotification` and `activeSpaceDidChangeNotification`
/// - Classifies frontmost app via pure-Swift `AppContextClassifier` (ignoring self so opening Jax Buffer never clobbers context!)
/// - Detects fullscreen presentation/media windows via `CGWindowListCopyWindowInfo` (zero extra OS permissions required)
/// - Publishes continuous context to `ContextBlackboard`, updates L2 `PolicyGate.focusState`, emits `scene.app.changed`,
///   and emits low-frequency deduplicated autonomous check-in pulses (`ttlMs: 120_000`) strictly gated by L2 PolicyGate.
@MainActor
public final class AppContextProducer: SignalProducer {
  public let producerId = "producer.macos.app_context"

  private var emitSink: (@MainActor (PetSignal) -> Void)?
  private weak var blackboard: (any ContextBlackboard)?
  private var workspaceObservers: [NSObjectProtocol] = []
  private var autonomousTimer: Timer?
  private var lastSnapshot: AppContextSnapshot?
  private let fullscreenProbeQueue = DispatchQueue(label: "top.jaxcn.jaxbuffer.appctx.fs", qos: .utility)
  private var fullscreenProbeGeneration: UInt64 = 0

  /// Host binds this directly to `kernel.updateFocusState(...)`.
  public var onFocusStateUpdated: (@MainActor (_ isFullscreenOrMeeting: Bool) -> Void)?

  /// Fires on every observed external app switch or fullscreen state change for real-time World Model & spatial perching.
  public var onObservedAppChanged: (@MainActor (AppContextSnapshot) -> Void)?

  /// Current companion initiative level provider used to pace low-frequency autonomous pulses.
  public var initiativeLevelProvider: (@MainActor () -> InitiativeLevel)?

  /// Optional override bundle identifier treated as self (defaults to `Bundle.main.bundleIdentifier`).
  public var selfBundleIdentifier: String? = Bundle.main.bundleIdentifier

  public private(set) var currentSnapshot: AppContextSnapshot?

  public init() {}

  public func start(
    emittingTo sink: @escaping @MainActor (PetSignal) -> Void,
    blackboard: any ContextBlackboard
  ) {
    self.emitSink = sink
    self.blackboard = blackboard
    installWorkspaceObservers()
    startAutonomousHeartbeat()
    refreshFromCurrentWorkspace()
  }

  public func stop() {
    for token in workspaceObservers {
      NSWorkspace.shared.notificationCenter.removeObserver(token)
    }
    workspaceObservers.removeAll()
    autonomousTimer?.invalidate()
    autonomousTimer = nil
    emitSink = nil
    blackboard = nil
  }

  /// Deterministic entry point used both by real workspace events and automated Scene 3 diagnostics.
  public func applyObservedApplication(
    bundleId: String?,
    appName: String?,
    isFullscreenWindow: Bool,
    nowMs: Int64 = CoreClock.nowMs()
  ) {
    // Ignore our own app activation so opening Jax Buffer's panel preserves the user's underlying work context!
    if let bid = bundleId, !bid.isEmpty, let selfBid = selfBundleIdentifier, bid == selfBid {
      return
    }

    let snapshot = AppContextClassifier.classify(
      bundleId: bundleId,
      appName: appName,
      isFullscreenWindow: isFullscreenWindow
    )
    currentSnapshot = snapshot

    blackboard?.set(.string(snapshot.bundleId), for: BlackboardKey.frontmostAppBundleId)
    blackboard?.set(.string(snapshot.appName), for: BlackboardKey.frontmostAppName)
    blackboard?.set(.string(snapshot.category.rawValue), for: BlackboardKey.frontmostAppCategory)

    let previous = lastSnapshot
    lastSnapshot = snapshot

    if previous?.isFullscreenMediaOrMeeting != snapshot.isFullscreenMediaOrMeeting || previous == nil {
      onFocusStateUpdated?(snapshot.isFullscreenMediaOrMeeting)
    }
    if previous != snapshot {
      onObservedAppChanged?(snapshot)
    }

    if previous?.category != snapshot.category {
      TransitionDiagnostics.shared.log(
        "scene.appChanged",
        "bundle=\(snapshot.bundleId) name=\(snapshot.appName) cat=\(snapshot.category.rawValue) focusProtected=\(snapshot.isFullscreenMediaOrMeeting)"
      )
      emitSink?(PetSignal(
        kind: SceneSignalKind.appContextChanged,
        source: .localSystem,
        actor: .primaryPet,
        targetActorId: ActorRef.primaryPet.id,
        payload: [
          "bundleId": .string(snapshot.bundleId),
          "appName": .string(snapshot.appName),
          "category": .string(snapshot.category.rawValue),
          "isFullscreenMediaOrMeeting": .bool(snapshot.isFullscreenMediaOrMeeting),
        ],
        timestampMs: nowMs
      ))
    }
  }

  /// Emits one deduplicated, TTL-bounded autonomous companion check-in pulse for L2 PolicyGate arbitration.
  public func emitAutonomousCheckInPulse(
    tag: String = "heartbeat",
    ttlMs: Int64 = 120_000,
    nowMs: Int64 = CoreClock.nowMs()
  ) {
    emitSink?(PetSignal(
      kind: SceneSignalKind.autonomousCheckIn,
      source: .localSystem,
      actor: .primaryPet,
      targetActorId: ActorRef.primaryPet.id,
      payload: ["tag": .string(tag)],
      timestampMs: nowMs,
      dedupeKey: "autonomous.checkin",
      ttlMs: ttlMs
    ))
  }

  private func installWorkspaceObservers() {
    let nc = NSWorkspace.shared.notificationCenter
    let obs1 = nc.addObserver(
      forName: NSWorkspace.didActivateApplicationNotification,
      object: nil,
      queue: .main
    ) { [weak self] _ in
      Task { @MainActor [weak self] in
        self?.refreshFromCurrentWorkspace()
      }
    }
    let obs2 = nc.addObserver(
      forName: NSWorkspace.activeSpaceDidChangeNotification,
      object: nil,
      queue: .main
    ) { [weak self] _ in
      Task { @MainActor [weak self] in
        self?.refreshFromCurrentWorkspace()
      }
    }
    workspaceObservers = [obs1, obs2]
  }

  private func refreshFromCurrentWorkspace() {
    guard let app = NSWorkspace.shared.frontmostApplication else { return }
    let pid = app.processIdentifier
    let bundleId = app.bundleIdentifier
    let appName = app.localizedName
    let screenRects = NSScreen.screens.map(\.frame)
    fullscreenProbeGeneration &+= 1
    let gen = fullscreenProbeGeneration
    fullscreenProbeQueue.async { [weak self] in
      let t0 = CACurrentMediaTime()
      let (fullscreen, winCount) = Self.detectFullscreenWindow(forPID: pid, screenRects: screenRects)
      PetPerfLogger.shared.recordWindowListIPC(
        caller: "appContext.fullscreen",
        ms: (CACurrentMediaTime() - t0) * 1000.0,
        windowCount: winCount,
        onMainThread: false
      )
      DispatchQueue.main.async { [weak self] in
        MainActor.assumeIsolated {
          guard let self, self.fullscreenProbeGeneration == gen else { return }
          self.applyObservedApplication(
            bundleId: bundleId,
            appName: appName,
            isFullscreenWindow: fullscreen
          )
        }
      }
    }
  }

  /// Checks whether the active PID owns an on-screen normal-layer window covering >= 98% of any display frame.
  private nonisolated static func detectFullscreenWindow(forPID pid: pid_t, screenRects: [CGRect]) -> (Bool, Int) {
    guard let infoList = CGWindowListCopyWindowInfo(
      [.optionOnScreenOnly, .excludeDesktopElements],
      kCGNullWindowID
    ) as? [[String: Any]] else {
      return (false, 0)
    }
    guard let primary = screenRects.first(where: { $0.origin == .zero }) ?? screenRects.first else {
      return (false, infoList.count)
    }

    for info in infoList {
      guard let ownerPid = info[kCGWindowOwnerPID as String] as? pid_t, ownerPid == pid else { continue }
      let layer = (info[kCGWindowLayer as String] as? Int) ?? 0
      guard layer == 0 else { continue }
      guard let boundsDict = info[kCGWindowBounds as String] as? NSDictionary,
            let rect = CGRect(dictionaryRepresentation: boundsDict) else { continue }
      let window = CGRect(x: rect.minX, y: primary.maxY - rect.maxY, width: rect.width, height: rect.height)
      if screenRects.contains(where: { screen in
        let covered = screen.intersection(window)
        return !covered.isNull && covered.width >= screen.width * 0.98 && covered.height >= screen.height * 0.98
      }) {
        return (true, infoList.count)
      }
    }
    return (false, infoList.count)
  }

  private func startAutonomousHeartbeat() {
    guard autonomousTimer == nil else { return }
    let t = Timer(timeInterval: 60.0, repeats: true) { [weak self] _ in
      Task { @MainActor [weak self] in
        guard let self else { return }
        let level = self.initiativeLevelProvider?() ?? .balanced
        guard level != .silent else { return }
        self.emitAutonomousCheckInPulse(tag: "periodic_\(level.rawValue)")
      }
    }
    RunLoop.main.add(t, forMode: .common)
    autonomousTimer = t
  }
}
