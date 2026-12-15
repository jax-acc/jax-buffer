import Foundation

// MARK: - Plane 4 Spatial Anchor #1: Free Desktop Adapter

@MainActor
public final class FreeDesktopAnchorAdapter: SpatialAnchorAdapter {
  public let adapterId = "spatial.anchor.free_desktop"
  public let displayName = "自由桌面空间锚定"
  public let mode: SpatialAnchorMode = .freeDesktop
  public private(set) var health: AdapterHealth = .active

  private var lastSummary: String = "在桌面可见区域自由活动与来回巡逻"

  public init() {}

  public func resolve(context: SpatialAnchorContext) -> SpatialAnchorResolution {
    let vf = context.screenVisibleFrame
    let minX = vf.x + 12.0
    let maxX = max(minX, vf.x + vf.width - context.currentPanelFrame.width - 12.0)
    lastSummary = "桌面可见区自由巡逻（宽度 \(Int(round(maxX - minX)))pt）"
    return SpatialAnchorResolution(
      mode: .freeDesktop,
      targetOrigin: nil,
      patrolMinX: minX,
      patrolMaxX: maxX,
      isPerchedOnWindow: false,
      statusSummary: "自由停靠桌面"
    )
  }

  public func resetTracking() {}

  public func telemetrySnapshot(nowMs: Int64) -> AdapterTelemetry {
    AdapterTelemetry(
      adapterId: adapterId,
      displayName: displayName,
      plane: .spatial,
      health: health,
      summary: lastSummary,
      metrics: ["模式": "自由桌面"],
      updatedAtMs: nowMs
    )
  }
}

// MARK: - Plane 4 Spatial Anchor #2: External Foreground Window Top-Edge Adapter (Phase B)

/// Pure-geometry, AppKit-free spatial grounding adapter for perching Adult Naiwa's exact feet
/// onto the top edge of the user's active external application window.
/// - Follows horizontal & vertical window drags smoothly by preserving relative X offset along the titlebar.
/// - Restricts patrol bounds strictly to the active window's top-edge span so Naiwa paces back and forth ON the window.
/// - Gracefully falls back to free desktop with a human-readable `fallbackReason` when sensor is disabled,
///   window is fullscreen/minimized/too narrow/too close to top menu bar, or user manually dragged Naiwa off.
@MainActor
public final class WindowTopEdgeAnchorAdapter: SpatialAnchorAdapter {
  public static let geometrySensorId = "sensor.macos.window_geometry"

  public let adapterId = "spatial.anchor.window_top_edge"
  public let displayName = "前台窗口顶边吸附锚定"
  public let mode: SpatialAnchorMode = .windowTopEdge
  public private(set) var health: AdapterHealth = .active

  private var lastTrackedWindowNumber: Int?
  private var lastTrackedWindowFrame: CoreRect?
  private var lastSummary: String = "等待可落脚的前台窗口"
  private var lastMetrics: [String: String] = [:]

  public init() {}

  public func resetTracking() {
    lastTrackedWindowNumber = nil
    lastTrackedWindowFrame = nil
  }

  public func resolve(context: SpatialAnchorContext) -> SpatialAnchorResolution {
    let vf = context.screenVisibleFrame
    let panelW = context.currentPanelFrame.width
    let panelH = context.currentPanelFrame.height
    let desktopMinX = vf.x + 12.0
    let desktopMaxX = max(desktopMinX, vf.x + vf.width - panelW - 12.0)

    func fallback(_ reason: String, health: AdapterHealth = .standby) -> SpatialAnchorResolution {
      self.health = health
      self.lastSummary = reason
      self.lastMetrics = ["落点": "已退回桌面", "原因": reason]
      resetTracking()
      return SpatialAnchorResolution(
        mode: .windowTopEdge,
        targetOrigin: nil,
        patrolMinX: desktopMinX,
        patrolMaxX: desktopMaxX,
        isPerchedOnWindow: false,
        fallbackReason: reason,
        statusSummary: "退回桌面 · \(reason)"
      )
    }

    // 1. Sensor dependency check (proves true pluggable degradation!)
    if context.world.sensorEnabledFlags[Self.geometrySensorId] == false {
      return fallback("窗口几何传感器已关闭", health: .degraded)
    }

    // 2. Manual drag-detach cooldown check
    if context.isUserDraggingPet {
      return fallback("正在手动拖拽中", health: .standby)
    }
    if context.detachCooldownRemainingSeconds > 0 {
      return fallback("刚被拖回桌面（防吸回冷却 \(context.detachCooldownRemainingSeconds)s）", health: .standby)
    }

    // 3. Focus / fullscreen protection check
    if context.world.isFocusProtectedRaw {
      return fallback("专注全屏保护中，不遮挡窗口", health: .standby)
    }

    // 4. Foreground window existence & visibility check
    guard let win = context.world.frontmostWindow, win.isOnScreen, !win.isMinimized else {
      return fallback("当前无可见外部普通窗口", health: .standby)
    }
    if win.isFullscreen {
      return fallback("「\(win.ownerName)」处于全屏态", health: .standby)
    }

    // 5. Minimum walkable width check (reject tiny tool palettes / popovers)
    let minWalkableWindowWidth = max(220.0, panelW * 1.12)
    if win.frame.width < minWalkableWindowWidth {
      return fallback("「\(win.ownerName)」窗口过窄（\(Int(round(win.frame.width)))pt）", health: .standby)
    }

    // 6. Top headroom check below menu bar (scales sensibly at 1.0x–2.0x so normal windows stay perchable!)
    let requiredHeadroom = min(76.0, max(32.0, panelH * 0.24))
    let targetScreenVF = win.screenVisibleFrame
    let headroom = (targetScreenVF.y + targetScreenVF.height) - win.topEdgeY
    if headroom < requiredHeadroom {
      return fallback("「\(win.ownerName)」顶边紧贴顶部菜单栏（余量 \(Int(round(headroom)))pt）", health: .standby)
    }

    // 7. Compute exact foot-contact Y and clamped walkable X interval on the window top edge!
    let edgeInset = min(22.0, panelW * 0.12)
    let rawMinX = win.frame.x + edgeInset
    let rawMaxX = win.maxX - panelW - edgeInset
    let screenMinX = targetScreenVF.x + 8.0
    let screenMaxX = max(screenMinX, targetScreenVF.x + targetScreenVF.width - panelW - 8.0)

    let patrolMinX = max(screenMinX, min(rawMinX, screenMaxX))
    let patrolMaxX = max(patrolMinX, min(rawMaxX, screenMaxX))

    // Exact pixel-accurate foot seat: Naiwa's soles sit at `panelOrigin.y + footLocalY` -> align to `win.topEdgeY - 1.5`
    let targetY = round(win.topEdgeY - context.footLocalY - 1.5)

    // Preserve horizontal riding offset when the foreground window itself is dragged!
    let desiredX: Double
    if lastTrackedWindowNumber == win.windowNumber, let prev = lastTrackedWindowFrame {
      let windowDeltaX = win.frame.x - prev.x
      desiredX = context.currentPanelFrame.x + windowDeltaX
    } else {
      // Newly perched window: prefer landing toward the right-center third (natural unobtrusive titlebar spot)
      let preferredSpot = win.frame.x + win.frame.width * 0.68 - panelW * 0.5
      desiredX = preferredSpot
    }

    let clampedX = round(min(max(desiredX, patrolMinX), patrolMaxX))
    lastTrackedWindowNumber = win.windowNumber
    lastTrackedWindowFrame = win.frame

    health = .active
    lastSummary = "踩在「\(win.ownerName)」窗顶（巡逻宽 \(Int(round(patrolMaxX - patrolMinX)))pt）"
    lastMetrics = [
      "宿主窗口": win.ownerName,
      "窗顶坐标": "y=\(Int(round(win.topEdgeY)))",
      "可走宽度": "\(Int(round(patrolMaxX - patrolMinX)))pt",
    ]

    return SpatialAnchorResolution(
      mode: .windowTopEdge,
      targetOrigin: CorePoint(x: clampedX, y: targetY),
      patrolMinX: patrolMinX,
      patrolMaxX: patrolMaxX,
      isPerchedOnWindow: true,
      perchedWindowName: win.ownerName,
      perchedWindowNumber: win.windowNumber,
      fallbackReason: nil,
      statusSummary: "站在「\(win.ownerName)」窗口顶边"
    )
  }

  public func telemetrySnapshot(nowMs: Int64) -> AdapterTelemetry {
    AdapterTelemetry(
      adapterId: adapterId,
      displayName: displayName,
      plane: .spatial,
      health: health,
      summary: lastSummary,
      metrics: lastMetrics,
      updatedAtMs: nowMs
    )
  }
}
