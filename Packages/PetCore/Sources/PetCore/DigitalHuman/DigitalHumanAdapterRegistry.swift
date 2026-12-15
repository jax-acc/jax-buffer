import Foundation

/// Central modular registry managing hot-swappable adapters across all 5 planes
/// plus the cross-cutting `ObservabilityHub`.
@MainActor
public final class DigitalHumanAdapterRegistry {
  public private(set) var sensors: [any WorldSensorAdapter] = []
  public private(set) var affectAdapter: any AffectEngineAdapter
  public private(set) var memoryAdapter: any MemoryStoreAdapter
  public private(set) var cognitionAdapters: [String: any CognitionAdapter] = [:]
  public private(set) var activeCognitionAdapterId: String
  public private(set) var slowBrainSlot: any SlowBrainCognitionSlot
  public private(set) var spatialAdapters: [SpatialAnchorMode: any SpatialAnchorAdapter] = [:]
  public private(set) var activeSpatialMode: SpatialAnchorMode
  public private(set) var locomotionAdapters: [LocomotionStyle: any LocomotionAdapter] = [:]
  public private(set) var activeLocomotionStyle: LocomotionStyle
  public private(set) var feedingAdapter: any FeedingEngineAdapter
  public let observability: ObservabilityHub

  public init(
    affectAdapter: any AffectEngineAdapter = HomeostaticAffectAdapter(),
    memoryAdapter: any MemoryStoreAdapter = LayeredMemoryStore(),
    cognitionAdapters: [any CognitionAdapter] = [
      UtilityAICognitionAdapter(),
      QuietGuardCognitionAdapter(),
    ],
    initialCognitionId: String = "cognition.system1.utility_ai",
    slowBrainSlot: any SlowBrainCognitionSlot = StubOfflineSlowBrainSlot(),
    spatialAdapters: [any SpatialAnchorAdapter] = [
      FreeDesktopAnchorAdapter(),
      WindowTopEdgeAnchorAdapter(),
    ],
    initialSpatialMode: SpatialAnchorMode = .freeDesktop,
    locomotionAdapters: [any LocomotionAdapter] = [
      ParabolicJumpLocomotionAdapter(),
      SmoothSlideLocomotionAdapter(),
    ],
    initialLocomotionStyle: LocomotionStyle = .parabolicJump,
    feedingAdapter: any FeedingEngineAdapter = TasteMemoryFeedingAdapter(),
    observability: ObservabilityHub = ObservabilityHub()
  ) {
    self.affectAdapter = affectAdapter
    self.memoryAdapter = memoryAdapter
    for c in cognitionAdapters {
      self.cognitionAdapters[c.adapterId] = c
    }
    self.activeCognitionAdapterId = self.cognitionAdapters[initialCognitionId] != nil
      ? initialCognitionId
      : (cognitionAdapters.first?.adapterId ?? initialCognitionId)
    self.slowBrainSlot = slowBrainSlot
    for s in spatialAdapters {
      self.spatialAdapters[s.mode] = s
    }
    self.activeSpatialMode = initialSpatialMode
    for l in locomotionAdapters {
      self.locomotionAdapters[l.style] = l
    }
    self.activeLocomotionStyle = initialLocomotionStyle
    self.feedingAdapter = feedingAdapter
    self.observability = observability
  }

  public var activeCognitionAdapter: any CognitionAdapter {
    cognitionAdapters[activeCognitionAdapterId]
      ?? cognitionAdapters.values.first
      ?? UtilityAICognitionAdapter()
  }

  public var activeSpatialAdapter: any SpatialAnchorAdapter {
    spatialAdapters[activeSpatialMode]
      ?? spatialAdapters[.freeDesktop]
      ?? FreeDesktopAnchorAdapter()
  }

  public var activeLocomotionAdapter: any LocomotionAdapter {
    locomotionAdapters[activeLocomotionStyle]
      ?? locomotionAdapters[.parabolicJump]
      ?? ParabolicJumpLocomotionAdapter()
  }

  public func registerSensor(_ sensor: any WorldSensorAdapter) {
    sensors.removeAll { $0.adapterId == sensor.adapterId }
    sensors.append(sensor)
  }

  public func setSensorEnabled(id: String, enabled: Bool, nowMs: Int64 = CoreClock.nowMs()) {
    guard let sensor = sensors.first(where: { $0.adapterId == id }) else { return }
    guard sensor.isEnabled != enabled else { return }
    sensor.setEnabled(enabled)
    observability.record(CausalTraceRecord(
      timestampMs: nowMs,
      category: .adapter,
      source: "感知插槽",
      headline: "\(enabled ? "启用" : "停用")传感器「\(sensor.displayName)」",
      humanSummary: enabled
        ? "已接入 \(sensor.displayName)，世界模型将实时接收该维感知"
        : "已拔出 \(sensor.displayName)，依赖该传感器的空间/决策能力将自动降级",
      steps: [
        CausalTraceStep(stage: "插槽热插拔", headline: sensor.adapterId, detail: "状态变更为：\(enabled ? "运行中" : "已停用")"),
      ]
    ))
  }

  public func isSensorEnabled(id: String) -> Bool {
    sensors.first(where: { $0.adapterId == id })?.isEnabled ?? false
  }

  public func swapCognitionAdapter(to adapterId: String, nowMs: Int64 = CoreClock.nowMs()) {
    guard let next = cognitionAdapters[adapterId], adapterId != activeCognitionAdapterId else { return }
    let prevName = activeCognitionAdapter.displayName
    activeCognitionAdapterId = adapterId
    observability.record(CausalTraceRecord(
      timestampMs: nowMs,
      category: .adapter,
      source: "认知插槽",
      headline: "热切换大脑：\(prevName) → \(next.displayName)",
      humanSummary: "零重启替换 System 1 决策适配器，立即生效",
      steps: [
        CausalTraceStep(stage: "认知热切换", headline: "\(prevName) → \(next.displayName)", detail: "适配器 ID：\(adapterId)"),
      ]
    ))
  }

  public func replaceSlowBrainSlot(_ slot: any SlowBrainCognitionSlot, nowMs: Int64 = CoreClock.nowMs()) {
    let prevName = slowBrainSlot.displayName
    slowBrainSlot = slot
    observability.record(CausalTraceRecord(
      timestampMs: nowMs,
      category: .adapter,
      source: "慢脑插槽",
      headline: "热挂载慢脑：\(prevName) → \(slot.displayName)",
      humanSummary: slot.isConfigured
        ? "模型无关慢脑适配器已就绪，可随时切换任意兼容模型"
        : "慢脑已切为待命/离线态，快脑 System 1 保持零延迟运行",
      steps: [
        CausalTraceStep(stage: "慢脑热插拔", headline: slot.displayName, detail: "适配器 ID：\(slot.adapterId)"),
      ]
    ))
  }

  public func swapSpatialAdapter(to mode: SpatialAnchorMode, nowMs: Int64 = CoreClock.nowMs()) {
    guard spatialAdapters[mode] != nil, mode != activeSpatialMode else { return }
    let prev = activeSpatialMode
    activeSpatialAdapter.resetTracking()
    activeSpatialMode = mode
    activeSpatialAdapter.resetTracking()
    observability.record(CausalTraceRecord(
      timestampMs: nowMs,
      category: .adapter,
      source: "空间插槽",
      headline: "热切换空间锚定：\(prev.label) → \(mode.label)",
      humanSummary: mode == .windowTopEdge
        ? "已启用前台窗口顶边吸附，寻找合适工作窗口自动落站"
        : "已切回自由桌面模式，奶蛙在桌面可见区自由巡逻",
      steps: [
        CausalTraceStep(stage: "空间热切换", headline: "\(prev.label) → \(mode.label)", detail: "适配器 ID：\(activeSpatialAdapter.adapterId)"),
      ]
    ))
  }

  public func swapLocomotionStyle(to style: LocomotionStyle, nowMs: Int64 = CoreClock.nowMs()) {
    guard locomotionAdapters[style] != nil, style != activeLocomotionStyle else { return }
    let prev = activeLocomotionStyle
    activeLocomotionStyle = style
    observability.record(CausalTraceRecord(
      timestampMs: nowMs,
      category: .adapter,
      source: "运动插槽",
      headline: "热切换位移方式：\(prev.label) → \(style.label)",
      humanSummary: style == .parabolicJump
        ? "已启用 Q 弹抛物线跳跃（蓄力 → 弧线腾空 → 落地轻弹）"
        : "已切换回低干扰柔和直线滑动",
      steps: [
        CausalTraceStep(stage: "运动热切换", headline: "\(prev.label) → \(style.label)", detail: "适配器 ID：\(activeLocomotionAdapter.adapterId)"),
      ]
    ))
  }

  public func setFeedingEnabled(_ enabled: Bool, nowMs: Int64 = CoreClock.nowMs()) {
    guard feedingAdapter.isEnabled != enabled else { return }
    feedingAdapter.setEnabled(enabled)
    observability.record(CausalTraceRecord(
      timestampMs: nowMs,
      category: .adapter,
      source: "能力插槽",
      headline: "\(enabled ? "启用" : "停用")「\(feedingAdapter.displayName)」",
      humanSummary: enabled
        ? "已开启 5 维饱食代谢、零食投喂与口味记忆"
        : "已拔出喂食与代谢能力，饱食不再消耗且停止馋嘴讨食",
      steps: [
        CausalTraceStep(stage: "能力热插拔", headline: feedingAdapter.adapterId, detail: "状态变更为：\(enabled ? "运行中" : "已停用")"),
      ]
    ))
  }

  public func setHungerPace(_ pace: HungerPace, nowMs: Int64 = CoreClock.nowMs()) {
    guard feedingAdapter.hungerPace != pace else { return }
    feedingAdapter.setHungerPace(pace)
    observability.record(CausalTraceRecord(
      timestampMs: nowMs,
      category: .adapter,
      source: "能力插槽",
      headline: "饥饿节奏调整为「\(pace.label)」",
      humanSummary: "已更新饱食度自然消耗速率，随时可调",
      steps: [
        CausalTraceStep(stage: "参数调节", headline: pace.label, detail: "基础消耗：\(String(format: "%.3f/s", pace.baseIdleDrainPerSecond))"),
      ]
    ))
  }

  public func sampleWorld(into world: inout WorldState, nowMs: Int64 = CoreClock.nowMs()) {
    var flags: [String: Bool] = [:]
    for sensor in sensors {
      flags[sensor.adapterId] = sensor.isEnabled
      if sensor.isEnabled {
        sensor.sample(into: &world, nowMs: nowMs)
      }
    }
    world.sensorEnabledFlags = flags
    world.updatedAtMs = nowMs
  }

  public func allAdapterTelemetries(nowMs: Int64 = CoreClock.nowMs()) -> [AdapterTelemetry] {
    var items: [AdapterTelemetry] = []
    for sensor in sensors {
      items.append(sensor.telemetrySnapshot(nowMs: nowMs))
    }
    items.append(affectAdapter.telemetrySnapshot(nowMs: nowMs))
    items.append(memoryAdapter.telemetrySnapshot(nowMs: nowMs))
    items.append(activeCognitionAdapter.telemetrySnapshot(nowMs: nowMs))
    items.append(slowBrainSlot.telemetrySnapshot(nowMs: nowMs))
    items.append(activeSpatialAdapter.telemetrySnapshot(nowMs: nowMs))
    items.append(activeLocomotionAdapter.telemetrySnapshot(nowMs: nowMs))
    items.append(feedingAdapter.telemetrySnapshot(nowMs: nowMs))
    return items
  }
}
