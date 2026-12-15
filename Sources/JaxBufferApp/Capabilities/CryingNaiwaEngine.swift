import SwiftUI

enum CryingNaiwaDifficulty: String, CaseIterable, Codable, Sendable {
  case easy, classic, devil, insane, hell, abyss, purgatory, eagleEye

  var title: String {
    switch self {
    case .easy: "轻松"
    case .classic: "经典"
    case .devil: "魔鬼"
    case .insane: "变态"
    case .hell: "地狱"
    case .abyss: "深渊"
    case .purgatory: "炼狱"
    case .eagleEye: "魔眼"
    }
  }

  /// Base grid rows on the standard canvas.
  var rows: Int {
    switch self {
    case .easy: 6
    case .classic: 9
    case .devil: 12
    case .insane: 15
    case .hell: 18
    case .abyss: 21
    case .purgatory: 24
    case .eagleEye: 27
    }
  }

  /// Base grid columns on the standard canvas.
  var cols: Int {
    switch self {
    case .easy: 8
    case .classic: 12
    case .devil: 16
    case .insane: 20
    case .hell: 25
    case .abyss: 29
    case .purgatory: 34
    case .eagleEye: 38
    }
  }

  /// Effective rows when scaled to a larger canvas (bigger arena + smaller, denser frogs).
  func rows(for canvasSize: CryingNaiwaCanvasSize) -> Int {
    switch canvasSize {
    case .standard: return rows
    case .large:
      return min(39, max(rows + 3, Int((Double(rows) * canvasSize.rowMultiplier).rounded())))
    case .giant:
      return min(50, max(rows + 6, Int((Double(rows) * canvasSize.rowMultiplier).rounded())))
    }
  }

  /// Effective columns when scaled to a larger canvas.
  func cols(for canvasSize: CryingNaiwaCanvasSize) -> Int {
    switch canvasSize {
    case .standard: return cols
    case .large:
      return min(68, max(cols + 6, Int((Double(cols) * canvasSize.colMultiplier).rounded())))
    case .giant:
      return min(100, max(cols + 14, Int((Double(cols) * canvasSize.colMultiplier).rounded())))
    }
  }

  var decoyCount: Int {
    switch self {
    case .easy, .classic: 0
    case .devil: 4
    case .insane: 6
    case .hell: 8
    case .abyss: 24
    case .purgatory: 44
    case .eagleEye: 78
    }
  }

  func decoyCount(for canvasSize: CryingNaiwaCanvasSize) -> Int {
    guard decoyCount > 0 else { return 0 }
    if canvasSize == .standard { return decoyCount }
    return Int((Double(decoyCount) * canvasSize.decoyMultiplier).rounded())
  }

  /// Whether this difficulty unlocks the advanced tear-lookalike decoys (`decoyCheekDrop` & `decoyGlintEye`).
  var usesAdvancedDecoys: Bool {
    switch self {
    case .abyss, .purgatory, .eagleEye: true
    default: false
    }
  }

  /// Whether frogs mix left/right facing to disrupt mechanical row scanning.
  var allowsMixedFacing: Bool {
    switch self {
    case .purgatory, .eagleEye: true
    default: false
    }
  }

  var scaleRange: ClosedRange<Double> {
    switch self {
    case .purgatory: 0.95...1.05
    case .eagleEye: 0.94...1.06
    default: 0.97...1.03
    }
  }

  var tiltRange: ClosedRange<Double> {
    switch self {
    case .purgatory: -0.042...0.042
    case .eagleEye: -0.050...0.050
    default: -0.025...0.025
    }
  }

  /// Subtle tear opacity attenuation on the ultimate tier so the tear doesn't pre-attentively pop out from afar.
  var tearOpacity: Double {
    switch self {
    case .eagleEye: 0.84
    case .purgatory: 0.92
    default: 1.0
    }
  }

  var xpReward: Int {
    switch self {
    case .easy: 6
    case .classic: 10
    case .devil: 16
    case .insane: 22
    case .hell: 30
    case .abyss: 40
    case .purgatory: 52
    case .eagleEye: 70
    }
  }

  var contourWidth: CGFloat {
    switch self {
    case .easy: 1.25
    case .classic: 1.10
    case .devil: 0.95
    case .insane: 0.82
    case .hell: 0.72
    case .abyss: 0.62
    case .purgatory: 0.54
    case .eagleEye: 0.46
    }
  }

  var tearSize: CGSize {
    switch self {
    case .easy: CGSize(width: 0.112, height: 0.155)
    case .classic: CGSize(width: 0.098, height: 0.136)
    case .devil: CGSize(width: 0.088, height: 0.122)
    case .insane: CGSize(width: 0.082, height: 0.114)
    case .hell: CGSize(width: 0.078, height: 0.108)
    case .abyss: CGSize(width: 0.072, height: 0.100)
    case .purgatory: CGSize(width: 0.066, height: 0.092)
    case .eagleEye: CGSize(width: 0.060, height: 0.084)
    }
  }

  var loupeZoom: CGFloat {
    switch self {
    case .easy: 1.8
    case .classic: 1.9
    case .devil: 2.0
    case .insane: 2.2
    case .hell: 2.5
    case .abyss: 2.9
    case .purgatory: 3.4
    case .eagleEye: 4.0
    }
  }

  func searchPrompt(frogCount: Int) -> String {
    switch self {
    case .easy, .classic: "找出偷偷流泪的那只奶蛙"
    case .devil: "找出真流泪的奶蛙 · 小心伪装蛙"
    case .insane: "\(frogCount) 只奶蛙海 · 开放大镜找泪滴"
    case .hell: "\(frogCount) 只地狱奶蛙海 · 祝你好运"
    case .abyss: "\(frogCount) 只深渊海 · 辨别露水与真泪"
    case .purgatory: "\(frogCount) 只炼狱乱向海 · 睁大眼睛"
    case .eagleEye: "\(frogCount) 只魔眼级微蛙海 · 建议开镜"
    }
  }
}

/// Expandable arena modes: larger window canvas + denser grid so frogs become physically smaller.
enum CryingNaiwaCanvasSize: String, CaseIterable, Codable, Sendable {
  case standard
  case large
  case giant

  var title: String {
    switch self {
    case .standard: "标准"
    case .large: "大画布"
    case .giant: "巨幕"
    }
  }

  var shortLabel: String {
    switch self {
    case .standard: "标准"
    case .large: "扩大"
    case .giant: "巨幕"
    }
  }

  var rowMultiplier: Double {
    switch self {
    case .standard: 1.0
    case .large: 1.55
    case .giant: 2.12
    }
  }

  var colMultiplier: Double {
    switch self {
    case .standard: 1.0
    case .large: 1.96
    case .giant: 3.05
    }
  }

  var decoyMultiplier: Double {
    switch self {
    case .standard: 1.0
    case .large: 1.70
    case .giant: 2.55
    }
  }

  var loupeZoomBonus: CGFloat {
    switch self {
    case .standard: 0.0
    case .large: 0.40
    case .giant: 0.85
    }
  }

  var preferredWindowSize: CGSize? {
    switch self {
    case .standard: nil
    case .large: CGSize(width: 840, height: 720)
    case .giant: CGSize(width: 1140, height: 820)
    }
  }

  var xpBonusMultiplier: Double {
    switch self {
    case .standard: 1.0
    case .large: 1.25
    case .giant: 1.5
    }
  }
}

enum CryingNaiwaFrogKind: Equatable, Sendable {
  case normal, crying
  case decoySunglasses, decoyYawning, decoySweating, decoyBlushing
  case decoyCheekDrop, decoyGlintEye

  static let decoys: [Self] = [.decoySunglasses, .decoyYawning, .decoySweating, .decoyBlushing]
  /// Weighted advanced decoy pool for Abyss / Purgatory / EagleEye: heavily breaks pre-attentive tear pop-out!
  static let advancedDecoyPool: [Self] = [
    .decoyCheekDrop, .decoySweating, .decoyGlintEye, .decoyCheekDrop,
    .decoyGlintEye, .decoySunglasses, .decoyYawning, .decoyBlushing,
  ]

  var decoyTag: String? {
    switch self {
    case .decoySunglasses: "墨镜别碰"
    case .decoyYawning: "只是困啦"
    case .decoySweating: "是汗不是泪"
    case .decoyBlushing: "在偷笑呢"
    case .decoyCheekDrop: "只是露水"
    case .decoyGlintEye: "眼里有光"
    default: nil
    }
  }
}

struct CryingNaiwaFrog: Equatable, Identifiable, Sendable {
  let id: Int
  let row: Int
  let col: Int
  let kind: CryingNaiwaFrogKind
  let center: CGPoint
  let scaleVariance: CGFloat
  let tiltRadians: CGFloat
  let facingLeft: Bool
  let shadeVariant: Int
  let blinkPeriod: Double
  let blinkOffset: Double
}

struct CryingNaiwaStats: Codable, Equatable, Sendable {
  var bestTimesMs: [String: Int] = [:]
  var bestStreak = 0
  var totalRescued = 0
  var lastDifficulty: CryingNaiwaDifficulty = .classic
  var lastCanvasSize: CryingNaiwaCanvasSize = .standard

  init(
    bestTimesMs: [String: Int] = [:],
    bestStreak: Int = 0,
    totalRescued: Int = 0,
    lastDifficulty: CryingNaiwaDifficulty = .classic,
    lastCanvasSize: CryingNaiwaCanvasSize = .standard
  ) {
    self.bestTimesMs = bestTimesMs
    self.bestStreak = bestStreak
    self.totalRescued = totalRescued
    self.lastDifficulty = lastDifficulty
    self.lastCanvasSize = lastCanvasSize
  }

  private enum CodingKeys: String, CodingKey {
    case bestTimesMs, bestStreak, totalRescued, lastDifficulty, lastCanvasSize
  }

  init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    bestTimesMs = try container.decodeIfPresent([String: Int].self, forKey: .bestTimesMs) ?? [:]
    bestStreak = try container.decodeIfPresent(Int.self, forKey: .bestStreak) ?? 0
    totalRescued = try container.decodeIfPresent(Int.self, forKey: .totalRescued) ?? 0
    lastDifficulty = try container.decodeIfPresent(CryingNaiwaDifficulty.self, forKey: .lastDifficulty) ?? .classic
    lastCanvasSize = try container.decodeIfPresent(CryingNaiwaCanvasSize.self, forKey: .lastCanvasSize) ?? .standard
  }

  static func recordKey(difficulty: CryingNaiwaDifficulty, canvasSize: CryingNaiwaCanvasSize = .standard) -> String {
    canvasSize == .standard ? difficulty.rawValue : "\(difficulty.rawValue)_\(canvasSize.rawValue)"
  }

  func bestTimeMs(for difficulty: CryingNaiwaDifficulty, canvasSize: CryingNaiwaCanvasSize = .standard) -> Int? {
    bestTimesMs[Self.recordKey(difficulty: difficulty, canvasSize: canvasSize)]
  }

  mutating func recordRescue(
    milliseconds: Int,
    streak: Int,
    difficulty: CryingNaiwaDifficulty,
    canvasSize: CryingNaiwaCanvasSize = .standard
  ) -> Bool {
    let key = Self.recordKey(difficulty: difficulty, canvasSize: canvasSize)
    let record = bestTimesMs[key].map { milliseconds < $0 } ?? true
    if record { bestTimesMs[key] = milliseconds }
    bestStreak = max(bestStreak, streak)
    totalRescued += 1
    lastDifficulty = difficulty
    lastCanvasSize = canvasSize
    return record
  }
}

struct CryingNaiwaBoard: Equatable, Sendable {
  let difficulty: CryingNaiwaDifficulty
  let canvasSize: CryingNaiwaCanvasSize
  let rows: Int
  let cols: Int
  let seed: UInt64
  let frogs: [CryingNaiwaFrog]
  let drawOrder: [Int]
  let cryingIndex: Int
  let hintRippleCenter: CGPoint

  var cryingFrog: CryingNaiwaFrog { frogs[cryingIndex] }
  var colPitch: CGFloat { 1 / (CGFloat(cols) - 0.5) }
  var rowPitch: CGFloat { Self.rowPitch(rows: rows) }

  static func rowPitch(rows: Int) -> CGFloat { 1 / (CGFloat(rows) - 0.15) }
}

/// The board, the loupe, and hit testing all use this face geometry.
struct CryingNaiwaHead {
  static let eye = CGPoint(x: -0.14, y: -0.23)
  static let eyeRadii = CGSize(width: 0.142, height: 0.156)
  static let crownY: CGFloat = -0.56
  static let tearTop = CGPoint(x: eye.x + 0.020, y: eye.y + 0.148)

  static func tearCenter(size: CGSize) -> CGPoint {
    CGPoint(x: tearTop.x, y: tearTop.y + size.height * 0.48)
  }

  static func tearBottom(size: CGSize) -> CGPoint {
    CGPoint(x: tearTop.x, y: tearTop.y + size.height)
  }

  private static let backBase = CGPoint(x: 0.46, y: 0.96)
  private static let frontBase = CGPoint(x: -0.32, y: 0.96)

  private static func silhouette(roundedBase: Bool) -> Path {
    var path = Path()
    path.move(to: roundedBase ? CGPoint(x: 0.46, y: 0.82) : backBase)
    path.addCurve(to: CGPoint(x: 0.44, y: -0.16),
                  control1: CGPoint(x: 0.47, y: 0.58), control2: CGPoint(x: 0.49, y: 0.06))
    path.addCurve(to: CGPoint(x: 0.32, y: -0.44),
                  control1: CGPoint(x: 0.416, y: -0.263), control2: CGPoint(x: 0.374, y: -0.389))
    path.addCurve(to: CGPoint(x: 0.08, y: crownY),
                  control1: CGPoint(x: 0.249, y: -0.507), control2: CGPoint(x: 0.173, y: crownY))
    path.addCurve(to: CGPoint(x: -0.18, y: -0.52),
                  control1: CGPoint(x: -0.013, y: crownY), control2: CGPoint(x: -0.089, y: -0.551))
    path.addCurve(to: CGPoint(x: -0.42, y: -0.30),
                  control1: CGPoint(x: -0.295, y: -0.479), control2: CGPoint(x: -0.368, y: -0.398))
    path.addCurve(to: CGPoint(x: -0.56, y: -0.02),
                  control1: CGPoint(x: -0.482, y: -0.202), control2: CGPoint(x: -0.564, y: -0.082))
    path.addCurve(to: CGPoint(x: -0.46, y: 0.09),
                  control1: CGPoint(x: -0.557, y: 0.029), control2: CGPoint(x: -0.499, y: 0.059))
    path.addCurve(to: CGPoint(x: -0.34, y: 0.20),
                  control1: CGPoint(x: -0.414, y: 0.126), control2: CGPoint(x: -0.354, y: 0.152))
    path.addCurve(to: roundedBase ? CGPoint(x: -0.32, y: 0.82) : frontBase,
                  control1: CGPoint(x: -0.292, y: 0.377), control2: CGPoint(x: -0.317, y: 0.624))
    if roundedBase {
      path.addCurve(to: CGPoint(x: 0.07, y: 0.96),
                    control1: CGPoint(x: -0.32, y: 0.94), control2: CGPoint(x: -0.19, y: 0.96))
      path.addCurve(to: CGPoint(x: 0.46, y: 0.82),
                    control1: CGPoint(x: 0.33, y: 0.96), control2: CGPoint(x: 0.46, y: 0.94))
      path.closeSubpath()
    }
    return path
  }

  static let frogStrokePath: Path = silhouette(roundedBase: false)
  static let frogFillPath: Path = {
    var path = silhouette(roundedBase: false)
    path.closeSubpath()
    return path
  }()
  static let portraitPath: Path = silhouette(roundedBase: true)
  private static let localBounds = frogStrokePath.boundingRect

  let center: CGPoint
  let width: CGFloat
  let height: CGFloat
  let tilt: CGFloat
  let facingLeft: Bool

  var transform: CGAffineTransform {
    CGAffineTransform(translationX: center.x, y: center.y)
      .scaledBy(x: facingLeft ? width : -width, y: height)
      .rotated(by: tilt)
  }

  func point(_ local: CGPoint) -> CGPoint { local.applying(transform) }

  /// The rotated control-point rectangle conservatively bounds the visible path.
  var bounds: CGRect { Self.localBounds.applying(transform) }
  var upperCrownBound: CGFloat { bounds.minY }

  func contains(_ point: CGPoint) -> Bool {
    Self.frogFillPath.contains(point.applying(transform.inverted()))
  }
}

struct CryingNaiwaLoupe {
  static let radius: CGFloat = 58

  let center: CGPoint
  let zoom: CGFloat

  init(cursor: CGPoint, difficulty: CryingNaiwaDifficulty, canvasSize: CryingNaiwaCanvasSize = .standard) {
    center = cursor
    zoom = difficulty.loupeZoom + canvasSize.loupeZoomBonus
  }

  var sourceBounds: CGRect {
    let span = Self.radius / zoom
    return CGRect(x: center.x - span, y: center.y - span, width: span * 2, height: span * 2)
  }
}

enum CryingNaiwaEngine {
  static func generateBoard(
    difficulty: CryingNaiwaDifficulty,
    canvasSize: CryingNaiwaCanvasSize = .standard,
    seed: UInt64 = UInt64.random(in: .min ... .max)
  ) -> CryingNaiwaBoard {
    var random = SplitMix64(state: seed)
    let rows = difficulty.rows(for: canvasSize)
    let cols = difficulty.cols(for: canvasSize)
    let interior = (1..<(rows - 1)).flatMap { row in (1..<(cols - 1)).map { row * cols + $0 } }
    let cryingIndex = interior[random.index(upperBound: interior.count)]
    var decoyCells = interior.filter { abs($0 / cols - cryingIndex / cols) + abs($0 % cols - cryingIndex % cols) >= 2 }
    var decoys: [Int: CryingNaiwaFrogKind] = [:]
    let decoyPool = difficulty.usesAdvancedDecoys ? CryingNaiwaFrogKind.advancedDecoyPool : CryingNaiwaFrogKind.decoys
    let targetDecoys = min(difficulty.decoyCount(for: canvasSize), decoyCells.count)
    for index in 0..<targetDecoys {
      let cell = decoyCells.remove(at: random.index(upperBound: decoyCells.count))
      decoys[cell] = decoyPool[index % decoyPool.count]
    }

    let colPitch = 1 / (CGFloat(cols) - 0.5)
    let rowPitch = CryingNaiwaBoard.rowPitch(rows: rows)
    let scaleRange = difficulty.scaleRange
    let tiltRange = difficulty.tiltRange
    let mixedFacing = difficulty.allowsMixedFacing

    let frogs = (0..<(rows * cols)).map { index in
      let row = index / cols
      let col = index % cols
      let stagger = row.isMultiple(of: 2) ? 0.0 : 0.5
      let xJitter = random.value(in: -0.035...0.035)
      let yJitter = random.value(in: -0.035...0.035)
      let scale = random.value(in: scaleRange)
      let tilt = random.value(in: tiltRange)
      let shade = random.index(upperBound: 3)
      let blinkPeriod = random.value(in: 3.8...8.5)
      let blinkOffset = random.unit()
      let facingLeft = mixedFacing ? (random.index(upperBound: 2) == 0) : true
      return CryingNaiwaFrog(
        id: index, row: row, col: col,
        kind: index == cryingIndex ? .crying : (decoys[index] ?? .normal),
        center: CGPoint(
          x: (CGFloat(col) + stagger + xJitter) * colPitch,
          y: (CGFloat(row) + 0.55 + yJitter) * rowPitch
        ),
        scaleVariance: scale,
        tiltRadians: tilt,
        facingLeft: facingLeft, shadeVariant: shade,
        blinkPeriod: blinkPeriod, blinkOffset: blinkOffset
      )
    }
    let crying = frogs[cryingIndex]
    let center = crying.center
    let distance = random.value(in: 0.05...0.09)
    let angle = random.value(in: 0...(2 * .pi))
    let ripple = CGPoint(x: max(0.14, min(0.86, center.x + cos(angle) * distance)),
                         y: max(0.14, min(0.86, center.y + sin(angle) * distance)))
    return CryingNaiwaBoard(
      difficulty: difficulty,
      canvasSize: canvasSize,
      rows: rows,
      cols: cols,
      seed: seed,
      frogs: frogs,
      drawOrder: Array(frogs.indices),
      cryingIndex: cryingIndex,
      hintRippleCenter: ripple
    )
  }

  static func quadrantLabel(for point: CGPoint) -> String {
    if (0.36...0.64).contains(point.x) && (0.36...0.64).contains(point.y) {
      return "正中间附近"
    }
    return (point.x < 0.5 ? "左" : "右") + (point.y < 0.5 ? "上角" : "下角")
  }

  static func head(for frog: CryingNaiwaFrog, in board: CryingNaiwaBoard, size: CGSize) -> CryingNaiwaHead {
    let width = size.width * board.colPitch * 1.17
    let height = size.height * board.rowPitch * 1.30
    return CryingNaiwaHead(
      center: CGPoint(x: frog.center.x * size.width, y: frog.center.y * size.height),
      width: width * frog.scaleVariance, height: height * frog.scaleVariance,
      tilt: frog.tiltRadians, facingLeft: frog.facingLeft
    )
  }

  static func hitTest(
    normalizedPoint: CGPoint, in board: CryingNaiwaBoard, boardSize: CGSize
  ) -> CryingNaiwaFrog? {
    guard boardSize.width > 0, boardSize.height > 0,
          (0...1).contains(normalizedPoint.x), (0...1).contains(normalizedPoint.y) else { return nil }
    let point = CGPoint(x: normalizedPoint.x * boardSize.width, y: normalizedPoint.y * boardSize.height)
    // Fast row-window culling preserves exact front-to-back order even on 5,000-frog giant boards.
    let approxRow = Int((normalizedPoint.y / board.rowPitch).rounded(.down))
    let minRow = max(0, approxRow - 2)
    let maxRow = min(board.rows - 1, approxRow + 2)
    for row in stride(from: maxRow, through: minRow, by: -1) {
      let startID = row * board.cols
      let endID = startID + board.cols - 1
      for id in stride(from: endID, through: startID, by: -1) {
        let frog = board.frogs[id]
        let head = head(for: frog, in: board, size: boardSize)
        if head.bounds.contains(point), head.contains(point) { return frog }
      }
    }
    return nil
  }
}

private struct SplitMix64 {
  var state: UInt64

  mutating func next() -> UInt64 {
    state &+= 0x9E3779B97F4A7C15
    var bits = state
    bits = (bits ^ (bits >> 30)) &* 0xBF58476D1CE4E5B9
    bits = (bits ^ (bits >> 27)) &* 0x94D049BB133111EB
    return bits ^ (bits >> 31)
  }

  mutating func unit() -> Double { Double(next() >> 11) / 9_007_199_254_740_992 }
  mutating func index(upperBound: Int) -> Int { Int(next() % UInt64(upperBound)) }
  mutating func value(in range: ClosedRange<Double>) -> Double {
    range.lowerBound + (range.upperBound - range.lowerBound) * unit()
  }
}
