import AppKit
import CoreGraphics
import Observation
import SwiftUI

struct CryingNaiwaGameView: View {
  let module: MiniGameCapabilityModule
  let theme: ThemeController

  private func difficultyOptions(for canvasSize: CryingNaiwaCanvasSize) -> [ClayTextSegmentedOption<CryingNaiwaDifficulty>] {
    CryingNaiwaDifficulty.allCases.map { diff in
      let count = diff.rows(for: canvasSize) * diff.cols(for: canvasSize)
      return ClayTextSegmentedOption(
        value: diff,
        label: diff.title,
        tooltip: difficultyTooltip(for: diff, frogCount: count)
      )
    }
  }

  private func difficultyTooltip(for difficulty: CryingNaiwaDifficulty, frogCount: Int) -> String {
    switch difficulty {
    case .easy: "\(difficulty.title) · \(frogCount) 只奶蛙，轻松热身找真泪"
    case .classic: "\(difficulty.title) · \(frogCount) 只奶蛙，经典密度寻宝"
    case .devil: "\(difficulty.title) · \(frogCount) 只奶蛙，混入墨镜/冒汗等伪装蛙"
    case .insane: "\(difficulty.title) · \(frogCount) 只奶蛙海，建议配合放大镜寻找"
    case .hell: "\(difficulty.title) · \(frogCount) 只高密蛙海，更细微的泪滴"
    case .abyss: "\(difficulty.title) · \(frogCount) 只深渊蛙海，加入颊边露水与眼底高光伪装"
    case .purgatory: "\(difficulty.title) · \(frogCount) 只炼狱蛙海，左右朝向混排 + 进阶伪装"
    case .eagleEye: "\(difficulty.title) · \(frogCount) 只魔眼级微缩蛙海，极微弱泪光挑战"
    }
  }

  var body: some View {
    if let board = module.board {
      VStack(spacing: 7) {
        difficultyRow
        toolsRow
        CryingNaiwaTelemetryBar(module: module, board: board, theme: theme)
        CryingNaiwaBoardStage(module: module, board: board, theme: theme)
          .frame(maxWidth: .infinity, maxHeight: .infinity)
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
      .accessibilityElement(children: .contain)
      .accessibilityLabel("寻找流泪的奶蛙")
    }
  }

  private var difficultyRow: some View {
    ClayTextSegmentedControl(
      selection: Binding(get: { module.difficulty }, set: {
        ClayHoverTooltipController.shared.hideAll()
        module.startRound(difficulty: $0)
      }),
      options: difficultyOptions(for: module.canvasSize),
      theme: theme,
      horizontalPadding: 4,
      equalWidth: true
    )
  }

  private var toolsRow: some View {
    HStack(spacing: ClayMetrics.itemSpacing) {
      canvasSizeSwitcher
      Spacer(minLength: 4)
      if module.canUseHint {
        ClayActionChip(
          title: module.hintStage == 0 ? "听哭声" : (module.hintStage == 1 ? "缩小范围" : "直接圈出"),
          theme: theme,
          tooltip: module.hintStage == 0
            ? "水波纹提示流泪奶蛙的大致方位"
            : (module.hintStage == 1 ? "用暖黄小圈进一步缩小流泪奶蛙所在区域" : "直接用光圈标出流泪奶蛙的准确位置")
        ) {
          ClayHoverTooltipController.shared.hideAll()
          module.useHint()
        }
      }
      ClayIconButton(theme: theme, tooltip: "放大镜（棋盘内右键按住或按住 ⌥ 也可呼出）", isActive: module.loupeToggled) {
        ClayHoverTooltipController.shared.hideAll()
        module.loupeToggled.toggle()
      } content: {
        Image(systemName: "magnifyingglass").foregroundStyle(theme.inkPrimary)
      }
      ClayIconButton(theme: theme, tooltip: "换一局（重新排布蛙海）") {
        ClayHoverTooltipController.shared.hideAll()
        module.startRound()
      } content: {
        Image(systemName: "arrow.clockwise").foregroundStyle(theme.inkPrimary)
      }
    }
  }

  private var canvasSizeSwitcher: some View {
    HStack(spacing: 4) {
      Image(systemName: "arrow.up.left.and.arrow.down.right")
        .font(.system(size: 10.5, weight: .semibold))
        .foregroundStyle(theme.inkMuted)
        .padding(.leading, 4)
        .clayHoverTooltip("画布尺寸：切换后窗口会自动放大或恢复紧凑尺寸", theme: theme)

      HStack(spacing: 2) {
        ForEach(CryingNaiwaCanvasSize.allCases, id: \.self) { size in
          let isActive = (module.canvasSize == size)
          let count = module.difficulty.rows(for: size) * module.difficulty.cols(for: size)
          Button {
            ClayHoverTooltipController.shared.hideAll()
            module.setCanvasSize(size)
          } label: {
            Text(size.shortLabel)
              .font(ClayMetrics.fontTag)
              .fontWeight(isActive ? .semibold : .medium)
              .lineLimit(1)
              .fixedSize(horizontal: true, vertical: false)
              .foregroundStyle(isActive ? (theme.isDark ? theme.accentPrimary : theme.inkPrimary) : theme.inkSecondary)
              .padding(.horizontal, 8)
              .padding(.vertical, 4)
              .background(
                RoundedRectangle(cornerRadius: ClayMetrics.radiusSegment, style: .continuous)
                  .fill(isActive ? theme.activeWashSurface : Color.clear)
              )
              .overlay(
                RoundedRectangle(cornerRadius: ClayMetrics.radiusSegment, style: .continuous)
                  .stroke(isActive ? theme.accentPrimary.opacity(0.45) : Color.clear, lineWidth: 0.8)
              )
          }
          .buttonStyle(.clayPlain)
          .focusEffectDisabled()
          .clayHoverTooltip(canvasTooltip(for: size, frogCount: count), theme: theme)
        }
      }
    }
    .padding(3)
    .background(
      RoundedRectangle(cornerRadius: ClayMetrics.radiusSurface, style: .continuous)
        .fill(theme.controlTrackSurface)
    )
  }

  private func canvasTooltip(for size: CryingNaiwaCanvasSize, frogCount: Int) -> String {
    switch size {
    case .standard: "标准画布（紧凑窗口 · 当前难度约 \(frogCount) 只）"
    case .large: "扩大画布（更大视野、奶蛙更小更密 · 当前难度约 \(frogCount) 只）"
    case .giant: "巨幕蛙海（超大画布、微缩寻宝 · 当前难度约 \(frogCount) 只）"
    }
  }
}

/// Isolated 10Hz telemetry strip so elapsed-time ticks NEVER trigger re-renders on the
/// difficulty bar, canvas switcher, tooltip anchors, or the game board!
private struct CryingNaiwaTelemetryBar: View {
  let module: MiniGameCapabilityModule
  let board: CryingNaiwaBoard
  let theme: ThemeController

  var body: some View {
    HStack(spacing: ClayMetrics.itemSpacing) {
      Text(String(format: "%04.1fs", module.elapsedSeconds))
        .font(ClayMetrics.fontMonoCount)
        .foregroundStyle(theme.inkPrimary)
        .accessibilityLabel("用时 \(Self.timeLabel(module.elapsedSeconds))")
        .clayHoverTooltip("本局已用时间（超过 15 秒或误点 3 次可开启「听哭声」提示）", theme: theme)
      Text("\(String(board.frogs.count))只")
        .foregroundStyle(theme.inkSecondary)
        .clayHoverTooltip("当前棋盘共 \(board.frogs.count) 只奶蛙，其中只有 1 只真的在流泪", theme: theme)
      if module.streakCount > 0 {
        Text("连胜 \(module.streakCount)")
          .clayHoverTooltip("连续找出的局数，3 连胜起奶蛙会跳特别庆祝舞", theme: theme)
      }
      if let best = module.stats.bestTimeMs(for: module.difficulty, canvasSize: module.canvasSize) {
        Text("最快 \(Self.timeLabel(Double(best) / 1000))")
          .clayHoverTooltip("当前难度与画布下的历史最快救援纪录", theme: theme)
      }
      Spacer(minLength: 4)
      Text(module.difficulty.searchPrompt(frogCount: board.frogs.count))
        .truncationMode(.tail)
    }
    .font(ClayMetrics.fontMonoMeta)
    .foregroundStyle(theme.inkSecondary)
    .lineLimit(1)
  }

  private static func timeLabel(_ seconds: Double) -> String { String(format: "%.1fs", seconds) }
}

/// Reference-type pointer store so 120Hz `mouseMoved` updates NEVER invalidate SwiftUI view trees.
/// Tracks coarse pointer presence AND short-lived motion bursts so magnifier Canvas cleanly drops
/// from 60Hz to 12Hz whenever the pointer stops moving!
@MainActor
private final class CryingNaiwaPointerBox {
  var pointer = GamePointer()
  var onActivityChanged: ((Bool) -> Void)?
  var onMotionChanged: ((Bool) -> Void)?
  private var lastActivity = false
  private var isMoving = false
  private var idleMotionTask: Task<Void, Never>?

  func update(_ next: GamePointer) {
    let moved = (next.point != pointer.point) || (next.overHUD != pointer.overHUD)
      || (next.rightDown != pointer.rightDown) || (next.optionDown != pointer.optionDown)
    pointer = next
    let active = (next.point != nil && !next.overHUD) || next.rightDown || next.optionDown
    if active != lastActivity {
      lastActivity = active
      onActivityChanged?(active)
    }
    if moved && active {
      if !isMoving {
        isMoving = true
        onMotionChanged?(true)
      }
      idleMotionTask?.cancel()
      idleMotionTask = Task { @MainActor [weak self] in
        do { try await Task.sleep(for: .milliseconds(260)) } catch { return }
        guard let self, self.isMoving else { return }
        self.isMoving = false
        self.onMotionChanged?(false)
      }
    } else if !active {
      idleMotionTask?.cancel()
      idleMotionTask = nil
      if isMoving {
        isMoving = false
        onMotionChanged?(false)
      }
    }
  }

  func reset() {
    idleMotionTask?.cancel()
    idleMotionTask = nil
    update(GamePointer())
  }
}

private struct BoardHUDRectsPreferenceKey: PreferenceKey {
  static var defaultValue: [CGRect] { [] }
  static func reduce(value: inout [CGRect], nextValue: () -> [CGRect]) {
    value.append(contentsOf: nextValue())
  }
}

/// Isolated board stage combining:
/// 1. Off-main-thread @2x CoreGraphics static crowd `CGImage` (stretched smoothly on GPU during window resize),
/// 2. O(1) transparent dynamic overlay `Canvas` for cursor gaze, strided blinks, hints, tags, and crisp vector loupe.
private struct CryingNaiwaBoardStage: View {
  let module: MiniGameCapabilityModule
  let board: CryingNaiwaBoard
  let theme: ThemeController

  @State private var pointerBox = CryingNaiwaPointerBox()
  @State private var isPointerActive = false
  @State private var isPointerMoving = false
  @State private var hudExclusionRects: [CGRect] = []
  @State private var staticBoardStore = CryingNaiwaStaticBoardStore()

  var body: some View {
    let tray = RoundedRectangle(cornerRadius: ClayMetrics.radiusSurface, style: .continuous)
    let palette = ClayFrogPalette(isDark: theme.isDark, accent: theme.accentPrimary, ink: theme.inkPrimary,
                                tagSurface: theme.bubbleBg)
    return GeometryReader { geometry in
      let size = geometry.size
      // Offscreen snapshots have no pointer events. Use the rescue frog as the loupe's focal point.
      let snapshotCursor = module.isSnapshot && module.loupeToggled
        ? CryingNaiwaEngine.head(for: board.cryingFrog, in: board, size: size).point(CryingNaiwaHead.eye) : nil
      // Drop magnifier Canvas from 60Hz to 12Hz whenever the mouse is stationary & zero tags/hints/celebrations are animating!
      let hasActiveHintRipple = (module.hintTime != nil && module.hintStage >= 1)
      let needs60Hz = (module.loupeToggled && isPointerMoving) || module.phase == .celebrating
        || !module.taps.isEmpty || hasActiveHintRipple
      let frameInterval: TimeInterval = needs60Hz ? (1.0 / 60.0) : (isPointerActive ? (1.0 / 24.0) : (1.0 / 12.0))
      let cachedBackdrop = module.isSnapshot ? nil : staticBoardStore.image(for: board)

      ZStack(alignment: board.cryingFrog.center.y >= 0.65 ? .top : .bottom) {
        Group {
          if module.isSnapshot {
            let state = drawingState(pointer: GamePointer(), snapshotCursor: snapshotCursor)
            Canvas { context, canvasSize in
              let showLoupe = state.loupe && state.phase == .playing && state.cursor != nil
              drawCrowd(in: context, size: canvasSize, board: board, state: state, palette: palette, now: module.animationTime(), drawTapTags: !showLoupe)
              if showLoupe, let cursor = state.cursor {
                drawLoupe(in: context, size: canvasSize, board: board, state: state, palette: palette, now: module.animationTime(), cursor: cursor)
                drawScreenSpaceTapTags(in: context, size: canvasSize, board: board, state: state, palette: palette, now: module.animationTime(), loupeCursor: cursor)
              }
            }
          } else {
            ZStack {
              if module.phase == .playing, let staticImg = cachedBackdrop {
                Image(decorative: staticImg, scale: 2.0)
                  .resizable()
                  .interpolation(.medium)
                  .frame(width: size.width, height: size.height)
              }

              if module.isAnimating {
                TimelineView(.animation(minimumInterval: frameInterval)) { _ in
                  overlayCanvas(size: size, palette: palette, time: module.animationTime(),
                                hasStaticBackdrop: module.phase == .playing && cachedBackdrop != nil)
                }
              } else {
                overlayCanvas(size: size, palette: palette, time: module.animationTime(),
                              hasStaticBackdrop: module.phase == .playing && cachedBackdrop != nil)
              }
            }
          }
        }
        .contentShape(tray)
        .gesture(SpatialTapGesture().onEnded { value in
          guard size.width > 0, size.height > 0 else { return }
          // Never steal taps targeting interactive HUD overlays (teaseOfferBar / resultBar)
          if hudExclusionRects.contains(where: { $0.insetBy(dx: -4, dy: -4).contains(value.location) }) {
            return
          }
          let point = CGPoint(x: value.location.x / size.width, y: value.location.y / size.height)
          if let frog = CryingNaiwaEngine.hitTest(normalizedPoint: point, in: board, boardSize: size) {
            module.tap(frog)
          }
        })
        .accessibilityLabel("奶蛙棋盘")

        if module.isViewVisible && !module.isSuspended && !module.isSnapshot {
          GamePointerMonitor(
            pointerBox: pointerBox,
            loupeToggled: module.loupeToggled,
            isPlaying: module.phase == .playing,
            hudExclusionRects: hudExclusionRects,
            onBoardScreenRectChanged: { rect in
              module.updateBoardScreenRect(rect)
            },
            onNext: {
              guard module.phase == .won else { return false }
              module.startRound()
              return true
            }
          )
          .accessibilityHidden(true)
        }

        if module.phase == .won {
          resultBar
            .background(
              GeometryReader { barGeo in
                Color.clear.preference(key: BoardHUDRectsPreferenceKey.self, value: [barGeo.frame(in: .named("cryingNaiwaBoard"))])
              }
            )
            .padding(ClayMetrics.itemSpacing + 2)
        } else if module.phase == .playing, let offer = module.teaseOffer {
          teaseOfferBar(offer, palette: palette)
            .background(
              GeometryReader { barGeo in
                Color.clear.preference(key: BoardHUDRectsPreferenceKey.self, value: [barGeo.frame(in: .named("cryingNaiwaBoard"))])
              }
            )
            .padding(ClayMetrics.itemSpacing + 2)
            .transition(
              .move(edge: board.cryingFrog.center.y >= 0.65 ? .top : .bottom)
                .combined(with: .opacity)
            )
        }
      }
      .coordinateSpace(name: "cryingNaiwaBoard")
      .onPreferenceChange(BoardHUDRectsPreferenceKey.self) { rects in
        let filtered = rects.filter { $0.width > 1 && $0.height > 1 }
        if filtered != hudExclusionRects {
          hudExclusionRects = filtered
        }
      }
      .animation(.spring(response: 0.30, dampingFraction: 0.84), value: module.teaseOffer)
      .background(palette.tray)
      .clipShape(tray)
      .onAppear {
        pointerBox.onActivityChanged = { active in
          if isPointerActive != active { isPointerActive = active }
        }
        pointerBox.onMotionChanged = { moving in
          if isPointerMoving != moving { isPointerMoving = moving }
        }
        if !module.isSnapshot {
          staticBoardStore.requestRender(board: board, size: size, isDark: theme.isDark)
        }
      }
      .onChange(of: board.seed) { _, _ in
        if !module.isSnapshot {
          staticBoardStore.requestRender(board: board, size: size, isDark: theme.isDark)
        }
      }
      .onChange(of: board.difficulty) { _, _ in
        if !module.isSnapshot {
          staticBoardStore.requestRender(board: board, size: size, isDark: theme.isDark)
        }
      }
      .onChange(of: board.canvasSize) { _, _ in
        if !module.isSnapshot {
          staticBoardStore.requestRender(board: board, size: size, isDark: theme.isDark)
        }
      }
      .onChange(of: theme.isDark) { _, isDark in
        if !module.isSnapshot {
          staticBoardStore.requestRender(board: board, size: size, isDark: isDark)
        }
      }
      .onChange(of: size) { _, newSize in
        if !module.isSnapshot {
          staticBoardStore.requestRender(board: board, size: newSize, isDark: theme.isDark)
        }
      }
      .onChange(of: module.isViewVisible) { _, visible in
        if !visible { pointerBox.reset() }
      }
      .onChange(of: module.isSuspended) { _, suspended in
        if suspended { pointerBox.reset() }
      }
      .onDisappear {
        staticBoardStore.cancel()
      }
    }
  }

  private func drawingState(pointer: GamePointer, snapshotCursor: CGPoint? = nil) -> CrowdDrawingState {
    CrowdDrawingState(
      phase: module.phase, cursor: snapshotCursor ?? pointer.point,
      loupe: pointer.showsLoupe(toggled: module.loupeToggled, isPlaying: module.phase == .playing) || snapshotCursor != nil,
      taps: module.taps, hintStage: module.hintStage, hintTime: module.hintTime,
      celebrationStart: module.celebrationStart
    )
  }

  private func overlayCanvas(size: CGSize, palette: ClayFrogPalette, time: Double, hasStaticBackdrop: Bool) -> some View {
    let pointer = pointerBox.pointer
    let state = drawingState(pointer: pointer)
    let showLoupe = state.loupe && state.phase == .playing && state.cursor != nil
    return Canvas { context, canvasSize in
      if state.phase == .playing && hasStaticBackdrop {
        drawCachedCrowdOverlay(in: context, size: canvasSize, board: board, state: state, palette: palette, now: time, drawTapTags: !showLoupe)
      } else if state.phase != .playing {
        // For huge boards (> 450 frogs), keep the static crowd image underneath + dim shade + rescued portrait
        // so winning a 5,000-frog giant round never drops frames during celebration!
        if board.frogs.count > 450, let staticImg = staticBoardStore.image(for: board) {
          context.draw(Image(decorative: staticImg, scale: 2.0), in: CGRect(origin: .zero, size: canvasSize))
          let crying = board.cryingFrog
          let rescue = state.head(for: crying, in: board, size: canvasSize, time: time)
          context.fill(Path(CGRect(origin: .zero, size: canvasSize)), with: .color(palette.rescueShade))
          drawFrog(in: context, frog: crying, head: rescue, gaze: nil, gazeAll: false, happy: true,
                   palette: palette, time: time, difficulty: board.difficulty)
          if state.phase == .celebrating, let start = state.celebrationStart {
            drawRescueBurst(in: context, head: rescue, palette: palette, age: time - start)
          }
        } else {
          drawCrowd(in: context, size: canvasSize, board: board, state: state, palette: palette, now: time, drawTapTags: !showLoupe)
        }
      }
      if showLoupe, let cursor = state.cursor {
        drawLoupe(in: context, size: canvasSize, board: board, state: state, palette: palette, now: time, cursor: cursor)
        // Always draw active decoy/mistake tags AFTER `drawLoupe` in 1:1 screen coordinates so tags
        // ("只是露水" / "是汗不是泪" / "墨镜别碰") are 100% readable and never clipped by magnification!
        drawScreenSpaceTapTags(in: context, size: canvasSize, board: board, state: state, palette: palette, now: time, loupeCursor: cursor)
      }
    }
  }

  private var resultBar: some View {
    HStack(spacing: ClayMetrics.itemSpacing) {
      Text("找到啦！ \(String(format: "%.1fs", module.elapsedSeconds))")
        .font(ClayMetrics.fontMonoCount)
        .foregroundStyle(theme.inkPrimary)
      if module.isNewRecordThisRound {
        Text("新纪录")
          .foregroundStyle(theme.inkPrimary)
          .padding(.horizontal, 6)
          .padding(.vertical, 3)
          .background(theme.activeWashSurface, in: RoundedRectangle(cornerRadius: ClayMetrics.radiusSegment))
      }
      Text("连胜 \(module.streakCount)")
        .foregroundStyle(theme.inkSecondary)
      ClayActionChip(title: "下一局", theme: theme, primary: true, tooltip: "按回车或空格也可快速开始下一局") {
        module.startRound()
      }
    }
    .font(ClayMetrics.fontTag.monospacedDigit())
    .lineLimit(1)
    .fixedSize(horizontal: true, vertical: false)
    .padding(.horizontal, 10)
    .padding(.vertical, 6)
    .background(theme.bubbleBg, in: RoundedRectangle(cornerRadius: ClayMetrics.radiusSurface, style: .continuous))
    .shadow(color: theme.inkPrimary.opacity(theme.isDark ? 0.30 : 0.14), radius: 5, y: 2)
  }

  private func teaseOfferBar(_ offer: MiniGameCapabilityModule.TeaseOffer, palette: ClayFrogPalette) -> some View {
    VStack(alignment: .leading, spacing: 7) {
      HStack(alignment: .center, spacing: 8) {
        teaseNaiwaBadge(palette: palette)
        Text(offer.message)
          .font(ClayMetrics.fontTag)
          .fontWeight(.medium)
          .foregroundStyle(theme.inkPrimary)
          .lineLimit(2)
          .fixedSize(horizontal: false, vertical: true)
      }
      HStack(spacing: 6) {
        Spacer(minLength: 0)
        ClayActionChip(
          title: offer.declineTitle,
          theme: theme,
          primary: false,
          tooltip: "嘴硬拒绝奶蛙，继续靠自己找出来"
        ) {
          ClayHoverTooltipController.shared.hideAll()
          module.declineTeaseHelp()
        }
        ClayActionChip(
          title: offer.acceptTitle,
          theme: theme,
          primary: true,
          tooltip: offer.targetHintStage == 1
            ? "让奶蛙用水波纹提示流泪奶蛙的大致方位"
            : (offer.targetHintStage == 2 ? "让奶蛙画出暖黄区域圈进一步缩小寻找范围" : "让奶蛙直接用光圈标出流泪奶蛙的准确位置")
        ) {
          ClayHoverTooltipController.shared.hideAll()
          module.acceptTeaseHelp()
        }
      }
    }
    .padding(.horizontal, 11)
    .padding(.vertical, 8)
    .frame(maxWidth: 364, alignment: .leading)
    .background(theme.bubbleBg, in: RoundedRectangle(cornerRadius: ClayMetrics.radiusSurface, style: .continuous))
    .overlay(
      RoundedRectangle(cornerRadius: ClayMetrics.radiusSurface, style: .continuous)
        .stroke(theme.accentPrimary.opacity(theme.isDark ? 0.34 : 0.28), lineWidth: 1)
    )
    .shadow(color: theme.inkPrimary.opacity(theme.isDark ? 0.32 : 0.16), radius: 6, y: 2)
    .accessibilityElement(children: .contain)
    .accessibilityLabel("奶蛙围观互动")
  }

  private func teaseNaiwaBadge(palette: ClayFrogPalette) -> some View {
    Canvas { context, size in
      let center = CGPoint(x: size.width * 0.52, y: size.height * 0.56)
      let head = CryingNaiwaHead(center: center, width: size.width * 0.88, height: size.height * 0.84, tilt: -0.06, facingLeft: true)
      let fill = CryingNaiwaHead.portraitPath.applying(head.transform)
      context.fill(fill, with: .linearGradient(
        palette.clay[0],
        startPoint: head.point(CGPoint(x: -0.30, y: -0.52)),
        endPoint: head.point(CGPoint(x: 0.44, y: 0.88))
      ))
      context.stroke(fill, with: .color(palette.contour),
                     style: StrokeStyle(lineWidth: 1.1, lineCap: .round, lineJoin: .round))
      var face = context
      face.concatenate(head.transform)
      let eye = CryingNaiwaHead.eye
      // Cheeky half-lidded teasing eye + smug grin
      let socket = oval(at: eye, radiusX: 0.15, radiusY: 0.12)
      face.fill(socket, with: .color(palette.sclera))
      face.fill(oval(at: CGPoint(x: eye.x - 0.02, y: eye.y + 0.01), radiusX: 0.08, radiusY: 0.08), with: .color(palette.pupil))
      face.fill(oval(at: CGPoint(x: eye.x - 0.045, y: eye.y - 0.02), radiusX: 0.024, radiusY: 0.024), with: .color(palette.specular))
      face.stroke(socket, with: .color(palette.contour), lineWidth: 0.032)
      stroke(in: face, from: CGPoint(x: eye.x - 0.16, y: eye.y - 0.08),
             through: CGPoint(x: eye.x, y: eye.y - 0.03),
             to: CGPoint(x: eye.x + 0.16, y: eye.y - 0.08),
             color: palette.contour, width: 0.045)
      stroke(in: face, from: CGPoint(x: -0.52, y: 0.02),
             through: CGPoint(x: -0.40, y: 0.11),
             to: CGPoint(x: -0.28, y: -0.03),
             color: palette.pupil.opacity(0.88), width: 0.045)
    }
    .frame(width: 26, height: 26)
    .background(theme.activeWashSurface, in: Circle())
    .accessibilityHidden(true)
  }
}

/// Asynchronous, pure-CoreGraphics @2x static crowd store:
/// - Renders off `@MainActor` via `Task.detached(priority: .userInitiated)` so even 5,000-frog giant boards
///   NEVER stall the UI thread.
/// - Debounces live window-resize frames by 90ms while smoothly stretching the previous GPU texture,
///   then snaps crisp @2x vector resolution as soon as resize settles.
@MainActor
@Observable
final class CryingNaiwaStaticBoardStore {
  private struct Key: Equatable {
    let seed: UInt64
    let difficulty: CryingNaiwaDifficulty
    let canvasSize: CryingNaiwaCanvasSize
    let widthPx: Int
    let heightPx: Int
    let isDark: Bool
  }

  private(set) var renderedImage: CGImage?
  /// Tracked revision bumped on every completed render so SwiftUI ALWAYS subscribes even when `image(for:)` returns `nil`.
  private(set) var renderRevision: Int = 0
  @ObservationIgnored private var renderedKey: Key?
  @ObservationIgnored private var requestedKey: Key?
  @ObservationIgnored private var renderTask: Task<Void, Never>?

  func image(for board: CryingNaiwaBoard) -> CGImage? {
    _ = renderRevision
    guard let renderedKey,
          renderedKey.seed == board.seed,
          renderedKey.difficulty == board.difficulty,
          renderedKey.canvasSize == board.canvasSize else {
      return nil
    }
    return renderedImage
  }

  func cancel() {
    renderTask?.cancel()
    renderTask = nil
  }

  func requestRender(board: CryingNaiwaBoard, size: CGSize, isDark: Bool) {
    guard size.width > 4, size.height > 4 else { return }
    let key = Key(
      seed: board.seed,
      difficulty: board.difficulty,
      canvasSize: board.canvasSize,
      widthPx: Int((size.width * 2).rounded()),
      heightPx: Int((size.height * 2).rounded()),
      isDark: isDark
    )
    if key == renderedKey && renderedImage != nil { return }
    if key == requestedKey && renderTask != nil { return }

    let isPureResize = (renderedKey != nil
      && renderedKey?.seed == key.seed
      && renderedKey?.difficulty == key.difficulty
      && renderedKey?.canvasSize == key.canvasSize
      && renderedKey?.isDark == key.isDark)

    requestedKey = key
    renderTask?.cancel()

    let targetBoard = board
    let targetSize = size
    let targetDark = isDark
    let debounceMs: UInt64 = isPureResize ? 75 : 0

    renderTask = Task { [weak self] in
      if debounceMs > 0 {
        do { try await Task.sleep(for: .milliseconds(debounceMs)) } catch { return }
      }
      if Task.isCancelled { return }
      let img = await Task.detached(priority: .userInitiated) {
        CryingNaiwaStaticBoardRenderer.render(board: targetBoard, size: targetSize, isDark: targetDark)
      }.value
      guard !Task.isCancelled, let self, self.requestedKey == key else { return }
      self.renderedKey = key
      self.renderedImage = img
      self.renderRevision &+= 1
      self.renderTask = nil
    }
  }
}

/// Thread-safe, pure-CoreGraphics @2x static board renderer for 48–5,000 frog boards.
enum CryingNaiwaStaticBoardRenderer {
  nonisolated(unsafe) private static let frogFillCGPath: CGPath = CryingNaiwaHead.frogFillPath.cgPath
  nonisolated(unsafe) private static let frogStrokeCGPath: CGPath = CryingNaiwaHead.frogStrokePath.cgPath
  nonisolated(unsafe) private static let unitDropCGPath: CGPath = {
    let p = CGMutablePath()
    p.move(to: CGPoint(x: 0, y: -0.5))
    p.addCurve(to: CGPoint(x: 0, y: 0.5), control1: CGPoint(x: -0.15, y: -0.35), control2: CGPoint(x: -1.0, y: 0.42))
    p.addCurve(to: CGPoint(x: 0, y: -0.5), control1: CGPoint(x: 0.86, y: 0.50), control2: CGPoint(x: 0.34, y: -0.16))
    p.closeSubpath()
    return p.copy() ?? p
  }()

  private static let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()

  private struct RGB {
    let r: CGFloat
    let g: CGFloat
    let b: CGFloat
    let a: CGFloat

    init(_ hex: UInt32, alpha: CGFloat = 1.0) {
      r = CGFloat((hex >> 16) & 0xFF) / 255.0
      g = CGFloat((hex >> 8) & 0xFF) / 255.0
      b = CGFloat(hex & 0xFF) / 255.0
      a = alpha
    }

    init(r: CGFloat, g: CGFloat, b: CGFloat, a: CGFloat = 1.0) {
      self.r = r; self.g = g; self.b = b; self.a = a
    }

    func blended(fraction f: CGFloat, with other: RGB) -> RGB {
      RGB(
        r: r + (other.r - r) * f,
        g: g + (other.g - g) * f,
        b: b + (other.b - b) * f,
        a: a + (other.a - a) * f
      )
    }

    var cgColor: CGColor {
      CGColor(colorSpace: CryingNaiwaStaticBoardRenderer.colorSpace, components: [r, g, b, a])!
    }
  }

  static func render(board: CryingNaiwaBoard, size: CGSize, isDark: Bool, scale: CGFloat = 2.0) -> CGImage? {
    let widthPx = max(1, Int((size.width * scale).rounded()))
    let heightPx = max(1, Int((size.height * scale).rounded()))
    guard let ctx = CGContext(
      data: nil,
      width: widthPx,
      height: heightPx,
      bitsPerComponent: 8,
      bytesPerRow: 0,
      space: colorSpace,
      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else { return nil }

    ctx.setAllowsAntialiasing(true)
    ctx.setShouldAntialias(true)
    // Flip to top-left board coordinate space matching SwiftUI Canvas.
    ctx.translateBy(x: 0, y: CGFloat(heightPx))
    ctx.scaleBy(x: scale, y: -scale)

    let tray = RGB(isDark ? 0xCFAF3C : 0xF4DA52).cgColor
    let shade = RGB(isDark ? 0x8A6C18 : 0xDFB834)
    let blendF: CGFloat = isDark ? 0.26 : 0.22
    let clayBases: [RGB] = isDark
      ? [RGB(0xD9BE4C), RGB(0xCFAF3C), RGB(0xE2C85D)]
      : [RGB(0xF9E366), RGB(0xF4DA52), RGB(0xFCE879)]
    let clayLocations: [CGFloat] = [0.0, 0.25, 1.0]
    let clayGradients: [CGGradient] = clayBases.map { base in
      let lower = base.blended(fraction: blendF, with: shade)
      return CGGradient(colorsSpace: colorSpace, colors: [base.cgColor, base.cgColor, lower.cgColor] as CFArray, locations: clayLocations)!
    }

    let cocoaHex: UInt32 = isDark ? 0x241D10 : 0x59451F
    let contour = RGB(cocoaHex, alpha: isDark ? 0.88 : 0.80).cgColor
    let sclera = RGB(isDark ? 0xE6ECDD : 0xF3F7EC).cgColor
    let iris = RGB(isDark ? 0xA3BE8C : 0xBBD6A3, alpha: isDark ? 0.52 : 0.55).cgColor
    let pupil = RGB(0x161410).cgColor
    let pearl = RGB(isDark ? 0xF4F1E4 : 0xFDFCF7, alpha: isDark ? 0.92 : 0.94).cgColor
    let pearlSheenClear = RGB(0xDFF0F7, alpha: 0.0).cgColor
    let pearlSheen = RGB(0xDFF0F7, alpha: 0.30).cgColor
    let pearlSheenGrad = CGGradient(colorsSpace: colorSpace, colors: [pearlSheenClear, pearlSheen] as CFArray, locations: [0.0, 1.0])!
    let pearlEdge = RGB(cocoaHex, alpha: 0.82).cgColor
    let charcoal = RGB(0x382E27).cgColor
    let specular = RGB(0xFFFFFF).cgColor
    let specular91 = RGB(0xFFFFFF, alpha: 0.91).cgColor
    let pupil87 = RGB(0x161410, alpha: 0.87).cgColor
    let blushGrad = CGGradient(
      colorsSpace: colorSpace,
      colors: [RGB(0xE78769, alpha: 0.82).cgColor, RGB(0xE78769, alpha: 0.0).cgColor] as CFArray,
      locations: [0.0, 1.0]
    )!

    ctx.setFillColor(tray)
    ctx.fill(CGRect(origin: .zero, size: size))

    let difficulty = board.difficulty
    let contourWidth = difficulty.contourWidth
    let tearSize = difficulty.tearSize
    let tearOpacity = CGFloat(difficulty.tearOpacity)
    let eye = CryingNaiwaHead.eye
    let eyeRadii = CryingNaiwaHead.eyeRadii
    let eyeSocketRect = CGRect(x: eye.x - eyeRadii.width, y: eye.y - eyeRadii.height,
                               width: eyeRadii.width * 2, height: eyeRadii.height * 2)
    let irisRect = CGRect(x: eye.x - 0.128, y: eye.y - 0.141, width: 0.256, height: 0.282)
    let pupilCenter = CGPoint(x: eye.x - 0.009, y: eye.y)
    let pupilRect = CGRect(x: pupilCenter.x - 0.088, y: pupilCenter.y - 0.092, width: 0.176, height: 0.184)
    let glintRect = CGRect(x: pupilCenter.x - 0.029 - 0.024, y: pupilCenter.y - 0.033 - 0.024, width: 0.048, height: 0.048)
    let decoyGlintRect = CGRect(x: eye.x + 0.020 - 0.034, y: eye.y + 0.095 - 0.028, width: 0.068, height: 0.056)
    let blushRect = CGRect(x: -0.29, y: -0.04, width: 0.19, height: 0.125)
    let blushCenter = CGPoint(x: blushRect.midX, y: blushRect.midY)
    let yawnMouthRect = CGRect(x: -0.42 - 0.065, y: 0.024 - 0.052, width: 0.130, height: 0.104)

    // For dense boards (> 400 frogs), pre-rasterize 3 super-sampled vector stamps (one per normal clay shade)
    // so 4,800+ normal frogs blit in ~15ms instead of running 45,000 clip+gradient+stroke calls!
    let stampMinX: CGFloat = -0.64
    let stampMinY: CGFloat = -0.64
    let stampSpanW: CGFloat = 1.20
    let stampSpanH: CGFloat = 1.68
    let stampDrawRect = CGRect(x: stampMinX, y: -(stampMinY + stampSpanH), width: stampSpanW, height: stampSpanH)
    var normalStamps: [CGImage]? = nil
    if board.frogs.count > 400 {
      let avgHeadW = max(8.0, size.width * board.colPitch * 1.17)
      let avgHeadH = max(10.0, size.height * board.rowPitch * 1.30)
      let supersample: CGFloat = 2.0
      let stW = max(36, min(140, Int(ceil(avgHeadW * scale * stampSpanW * supersample))))
      let stH = max(48, min(192, Int(ceil(avgHeadH * scale * stampSpanH * supersample))))
      let scaleX = CGFloat(stW) / stampSpanW
      let scaleY = CGFloat(stH) / stampSpanH
      let avgDetailStroke = max(0.018, 0.55 / avgHeadW)
      let scaledContourLineW = contourWidth / max(1.0, avgHeadW)
      var built: [CGImage] = []
      built.reserveCapacity(clayGradients.count)
      for shadeIdx in 0..<clayGradients.count {
        guard let sctx = CGContext(
          data: nil,
          width: stW,
          height: stH,
          bitsPerComponent: 8,
          bytesPerRow: 0,
          space: colorSpace,
          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { break }
        sctx.setAllowsAntialiasing(true)
        sctx.setShouldAntialias(true)
        // Flip stamp top-down matching frog local space (crown at y=-0.56 -> top of bitmap).
        sctx.translateBy(x: 0, y: CGFloat(stH))
        sctx.scaleBy(x: scaleX, y: -scaleY)
        sctx.translateBy(x: -stampMinX, y: -stampMinY)

        sctx.saveGState()
        sctx.addPath(frogFillCGPath)
        sctx.clip()
        sctx.drawLinearGradient(
          clayGradients[shadeIdx],
          start: CGPoint(x: -0.30, y: -0.52),
          end: CGPoint(x: 0.44, y: 0.88),
          options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
        )
        sctx.restoreGState()

        sctx.setStrokeColor(contour)
        sctx.setLineWidth(scaledContourLineW)
        sctx.setLineCap(.round)
        sctx.setLineJoin(.round)
        sctx.addPath(frogStrokeCGPath)
        sctx.strokePath()

        sctx.setFillColor(sclera)
        sctx.fillEllipse(in: eyeSocketRect)
        sctx.setFillColor(iris)
        sctx.fillEllipse(in: irisRect)
        sctx.setFillColor(pupil)
        sctx.fillEllipse(in: pupilRect)
        sctx.setFillColor(specular)
        sctx.fillEllipse(in: glintRect)
        sctx.setStrokeColor(contour)
        sctx.setLineWidth(avgDetailStroke * 0.60)
        sctx.strokeEllipse(in: eyeSocketRect)

        strokeQuadCG(sctx, from: CGPoint(x: -0.54, y: 0.01),
                     control: CGPoint(x: -0.42, y: 0.02),
                     to: CGPoint(x: -0.29, y: 0.02),
                     color: contour, width: avgDetailStroke * 0.9)

        if let stamp = sctx.makeImage() {
          built.append(stamp)
        }
      }
      if built.count == clayGradients.count {
        normalStamps = built
      }
    }

    for id in board.drawOrder {
      let frog = board.frogs[id]
      let head = CryingNaiwaEngine.head(for: frog, in: board, size: size)
      var transform = head.transform

      if frog.kind == .normal, let stamps = normalStamps {
        ctx.saveGState()
        ctx.concatenate(transform)
        ctx.scaleBy(x: 1, y: -1)
        ctx.draw(stamps[frog.shadeVariant], in: stampDrawRect)
        ctx.restoreGState()
        continue
      }

      // 1. Body clay gradient fill
      ctx.saveGState()
      ctx.concatenate(transform)
      ctx.addPath(frogFillCGPath)
      ctx.clip()
      ctx.drawLinearGradient(
        clayGradients[frog.shadeVariant],
        start: CGPoint(x: -0.30, y: -0.52),
        end: CGPoint(x: 0.44, y: 0.88),
        options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
      )
      ctx.restoreGState()

      // 2. Body contour in board-space points (unscaled lineWidth)
      if let stroked = frogStrokeCGPath.copy(using: &transform) {
        ctx.setStrokeColor(contour)
        ctx.setLineWidth(contourWidth)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        ctx.addPath(stroked)
        ctx.strokePath()
      }

      // 3. Facial features in head local space
      ctx.saveGState()
      ctx.concatenate(transform)
      let detailStroke = max(0.018, 0.55 / head.width)

      if frog.kind == .decoyBlushing {
        ctx.saveGState()
        ctx.addEllipse(in: blushRect)
        ctx.clip()
        ctx.drawRadialGradient(blushGrad, startCenter: blushCenter, startRadius: 0.015,
                               endCenter: blushCenter, endRadius: 0.091, options: [])
        ctx.restoreGState()
      }

      if frog.kind == .decoySunglasses {
        let glasses = CGRect(x: eye.x - 0.18, y: eye.y - 0.089, width: 0.36, height: 0.178)
        let glassesPath = CGPath(roundedRect: glasses, cornerWidth: 0.055, cornerHeight: 0.055, transform: nil)
        ctx.setFillColor(charcoal)
        ctx.addPath(glassesPath)
        ctx.fillPath()
        strokeQuadCG(ctx, from: CGPoint(x: eye.x - 0.12, y: eye.y + 0.024),
                     control: CGPoint(x: eye.x - 0.09, y: eye.y - 0.034),
                     to: CGPoint(x: eye.x - 0.042, y: eye.y - 0.054), color: specular91, width: detailStroke)
        strokeQuadCG(ctx, from: CGPoint(x: eye.x + 0.15, y: eye.y - 0.012),
                     control: CGPoint(x: eye.x + 0.22, y: eye.y - 0.033),
                     to: CGPoint(x: eye.x + 0.32, y: eye.y - 0.06), color: charcoal, width: detailStroke * 1.5)
      } else if frog.kind == .decoyYawning {
        strokeQuadCG(ctx, from: CGPoint(x: eye.x - 0.108, y: eye.y + 0.022),
                     control: CGPoint(x: eye.x, y: eye.y - 0.09),
                     to: CGPoint(x: eye.x + 0.105, y: eye.y + 0.022), color: pupil, width: detailStroke * 1.35)
      } else {
        ctx.setFillColor(sclera)
        ctx.fillEllipse(in: eyeSocketRect)
        ctx.setFillColor(iris)
        ctx.fillEllipse(in: irisRect)
        ctx.setFillColor(pupil)
        ctx.fillEllipse(in: pupilRect)
        ctx.setFillColor(specular)
        ctx.fillEllipse(in: glintRect)
        if frog.kind == .decoyGlintEye {
          ctx.setFillColor(pearl)
          ctx.fillEllipse(in: decoyGlintRect)
        }
        ctx.setStrokeColor(contour)
        ctx.setLineWidth(detailStroke * 0.60)
        ctx.strokeEllipse(in: eyeSocketRect)
      }

      if frog.kind == .decoyYawning {
        ctx.setFillColor(pupil)
        ctx.fillEllipse(in: yawnMouthRect)
      } else {
        let expressive = (frog.kind == .decoyBlushing)
        strokeQuadCG(ctx, from: CGPoint(x: -0.54, y: 0.01),
                     control: CGPoint(x: -0.42, y: expressive ? 0.09 : 0.02),
                     to: CGPoint(x: -0.29, y: expressive ? -0.024 : 0.02),
                     color: expressive ? pupil87 : contour, width: detailStroke * 0.9)
      }

      if frog.kind == .crying {
        ctx.saveGState()
        ctx.setAlpha(tearOpacity)
        drawPearlDropCG(ctx, top: CryingNaiwaHead.tearTop, size: tearSize,
                        pearl: pearl, sheenGrad: pearlSheenGrad, edge: pearlEdge, specular: specular)
        ctx.restoreGState()
      } else if frog.kind == .decoySweating {
        drawPearlDropCG(ctx, top: CGPoint(x: 0.18, y: -0.34), size: CGSize(width: 0.074, height: 0.100),
                        pearl: pearl, sheenGrad: pearlSheenGrad, edge: pearlEdge, specular: specular)
      } else if frog.kind == .decoyCheekDrop {
        drawPearlDropCG(ctx, top: CGPoint(x: -0.33, y: -0.10),
                        size: CGSize(width: tearSize.width * 0.92, height: tearSize.height * 0.90),
                        pearl: pearl, sheenGrad: pearlSheenGrad, edge: pearlEdge, specular: specular)
      }

      ctx.restoreGState()
    }

    return ctx.makeImage()
  }

  private static func strokeQuadCG(
    _ ctx: CGContext, from: CGPoint, control: CGPoint, to: CGPoint, color: CGColor, width: CGFloat
  ) {
    ctx.setStrokeColor(color)
    ctx.setLineWidth(width)
    ctx.setLineCap(.round)
    ctx.beginPath()
    ctx.move(to: from)
    ctx.addQuadCurve(to: to, control: control)
    ctx.strokePath()
  }

  private static func drawPearlDropCG(
    _ ctx: CGContext, top: CGPoint, size: CGSize,
    pearl: CGColor, sheenGrad: CGGradient, edge: CGColor, specular: CGColor
  ) {
    var t = CGAffineTransform(translationX: top.x, y: top.y + size.height / 2)
      .scaledBy(x: size.width, y: size.height)
    guard let drop = unitDropCGPath.copy(using: &t) else { return }

    ctx.setFillColor(pearl)
    ctx.addPath(drop)
    ctx.fillPath()

    ctx.saveGState()
    ctx.addPath(drop)
    ctx.clip()
    ctx.drawLinearGradient(sheenGrad, start: top, end: CGPoint(x: top.x, y: top.y + size.height), options: [])
    ctx.restoreGState()

    ctx.setStrokeColor(edge)
    ctx.setLineWidth(size.width * 0.12)
    ctx.setLineJoin(.round)
    ctx.addPath(drop)
    ctx.strokePath()

    let glint = CGPoint(x: top.x - size.width * 0.13, y: top.y + size.height * 0.39)
    let rx = size.width * 0.14
    let ry = size.height * 0.11
    ctx.setFillColor(specular)
    ctx.fillEllipse(in: CGRect(x: glint.x - rx, y: glint.y - ry, width: rx * 2, height: ry * 2))
  }
}

struct ClayFrogPalette {
  let tray: Color
  let clay: [Gradient]
  let contour: Color
  let sclera: Color
  let iris: Color
  let pupil: Color
  let pearl: Color
  let pearlSheen: Color
  let pearlEdge: Color
  let feedbackAqua: Color
  let feedbackAquaEdge: Color
  let accent: Color
  let ink: Color
  let tagSurface: Color
  let rescueShade: Color
  let coral = ThemeColorParser.color(hex: "#E78769")
  let charcoal = ThemeColorParser.color(hex: "#382E27")
  let cocoa = ThemeColorParser.color(hex: "#785339")
  let specular = Color.white

  init(isDark: Bool, accent: Color, ink: Color, tagSurface: Color) {
    func color(_ light: String, _ dark: String) -> Color {
      ThemeColorParser.color(hex: isDark ? dark : light)
    }
    tray = color("#F4DA52", "#CFAF3C")
    let clayHex = isDark ? ["#D9BE4C", "#CFAF3C", "#E2C85D"] : ["#F9E366", "#F4DA52", "#FCE879"]
    let shade = ThemeColorParser.nsColor(hex: isDark ? "#8A6C18" : "#DFB834")
    clay = clayHex.map { hex in
      let base = ThemeColorParser.nsColor(hex: hex)
      let lowerBack = base.blended(withFraction: isDark ? 0.26 : 0.22, of: shade) ?? base
      return Gradient(stops: [.init(color: Color(nsColor: base), location: 0),
                              .init(color: Color(nsColor: base), location: 0.25),
                              .init(color: Color(nsColor: lowerBack), location: 1)])
    }
    let cocoaInk = color("#59451F", "#241D10")
    contour = cocoaInk.opacity(isDark ? 0.88 : 0.80)
    sclera = color("#F3F7EC", "#E6ECDD")
    iris = color("#BBD6A3", "#A3BE8C").opacity(isDark ? 0.52 : 0.55)
    pupil = color("#161410", "#161410")
    pearl = color("#FDFCF7", "#F4F1E4").opacity(isDark ? 0.92 : 0.94)
    pearlSheen = color("#DFF0F7", "#DFF0F7").opacity(0.30)
    pearlEdge = cocoaInk.opacity(0.82)
    feedbackAqua = color("#74C9F7", "#78D0FA")
    feedbackAquaEdge = color("#3A85B5", "#2F7AA8")
    self.accent = accent
    self.ink = ink
    self.tagSurface = tagSurface
    rescueShade = charcoal.opacity(isDark ? 0.26 : 0.18)
  }
}

struct CrowdDrawingState {
  let phase: MiniGameCapabilityModule.RoundPhase
  let cursor: CGPoint?
  let loupe: Bool
  let taps: [Int: MiniGameCapabilityModule.Tap]
  let hintStage: Int
  let hintTime: Double?
  let celebrationStart: Double?

  func head(for frog: CryingNaiwaFrog, in board: CryingNaiwaBoard, size: CGSize, time: Double) -> CryingNaiwaHead {
    let base = CryingNaiwaEngine.head(for: frog, in: board, size: size)
    // Keep the playing silhouette fixed so the eye, tear, and hit path never diverge.
    guard phase != .playing, frog.kind == .crying else { return base }
    let fraction = phase == .won ? 1 : max(0, min(1, (time - (celebrationStart ?? time)) / 0.55))
    let scale = fraction == 1 ? 1.36 : 1 + 0.36 * (1 - exp(-8 * fraction) * cos(12 * fraction))
    let width = base.width * scale
    let height = base.height * scale
    let center = CGPoint(x: base.center.x, y: base.center.y - base.height * 0.17 * sin(min(1, fraction * 1.45) * .pi / 2))
    let portrait = CryingNaiwaHead(center: center, width: width, height: height, tilt: base.tilt, facingLeft: base.facingLeft)
    let bounds = CryingNaiwaHead.portraitPath.boundingRect.applying(portrait.transform)
    let margin = board.difficulty.contourWidth
    let dx = max(0, margin - bounds.minX) - max(0, bounds.maxX - size.width + margin)
    let dy = max(0, margin - bounds.minY) - max(0, bounds.maxY - size.height + margin)
    return CryingNaiwaHead(center: CGPoint(x: center.x + dx * fraction, y: center.y + dy * fraction),
                          width: width, height: height, tilt: base.tilt, facingLeft: base.facingLeft)
  }
}

/// Ultra-fast transparent dynamic overlay drawn ABOVE the static GPU-cached crowd `Image`:
/// 1. O(1) row/col-windowed cursor gaze updates (only ~12–40 nearby frogs instead of scanning 5,000),
/// 2. O(<=320) strided ambient blinks so giant boards stay at sub-millisecond frame cost,
/// 3. Hint rings and mistake tags.
private func drawCachedCrowdOverlay(
  in context: GraphicsContext, size: CGSize, board: CryingNaiwaBoard,
  state: CrowdDrawingState, palette: ClayFrogPalette, now: Double,
  drawTapTags: Bool = true
) {
  let isRegularGrid = (board.frogs.count == board.rows * board.cols)
  let approxHeadW = max(10.0, size.width * board.colPitch * 1.17)
  // Scale cursor-gaze neighborhood proportionally to frog width so 5,000-frog boards animate ~18 nearby frogs instead of 250!
  let gazeRadius: CGFloat = min(110.0, max(38.0, approxHeadW * 2.8))
  var gazeRangeRows: ClosedRange<Int>? = nil
  var gazeRangeCols: ClosedRange<Int>? = nil
  if let cursor = state.cursor, size.width > 0, size.height > 0 {
    let ny = cursor.y / size.height
    let nx = cursor.x / size.width
    let rowSpan = min(4, Int(ceil((gazeRadius / size.height) / board.rowPitch)) + 1)
    let colSpan = min(4, Int(ceil((gazeRadius / size.width) / board.colPitch)) + 1)
    let centerRow = Int((ny / board.rowPitch).rounded())
    let centerCol = Int((nx / board.colPitch).rounded())
    gazeRangeRows = max(0, centerRow - rowSpan)...min(board.rows - 1, centerRow + rowSpan)
    gazeRangeCols = max(0, centerCol - colSpan)...min(board.cols - 1, centerCol + colSpan)
  }

  func redrawAnimatedEye(for frog: CryingNaiwaFrog) {
    let head = CryingNaiwaEngine.head(for: frog, in: board, size: size)
    var face = context
    face.concatenate(head.transform)
    let eye = CryingNaiwaHead.eye
    let radii = CryingNaiwaHead.eyeRadii
    let detailStroke = max(0.018, 0.55 / head.width)
    face.fill(
      oval(at: eye, radiusX: radii.width + detailStroke * 0.9, radiusY: radii.height + detailStroke * 0.9),
      with: .linearGradient(
        palette.clay[frog.shadeVariant],
        startPoint: CGPoint(x: -0.30, y: -0.52),
        endPoint: CGPoint(x: 0.44, y: 0.88)
      )
    )
    drawEye(in: face, head: head, frog: frog, gaze: state.cursor, gazeAll: false,
            palette: palette, time: now, width: detailStroke, forceOpen: false)
  }

  // 1. Direct O(1) cursor-gaze neighborhood
  if isRegularGrid, let cursor = state.cursor, let rRange = gazeRangeRows, let cRange = gazeRangeCols {
    for row in rRange {
      let rowBase = row * board.cols
      for col in cRange {
        let frog = board.frogs[rowBase + col]
        guard frog.kind != .decoySunglasses && frog.kind != .decoyYawning else { continue }
        let head = CryingNaiwaEngine.head(for: frog, in: board, size: size)
        let focus = head.point(CryingNaiwaHead.eye)
        let dist = hypot(cursor.x - focus.x, cursor.y - focus.y)
        let isBlinking: Bool
        if frog.kind != .crying {
          let cycle = (now + frog.blinkPeriod * frog.blinkOffset).truncatingRemainder(dividingBy: frog.blinkPeriod)
          isBlinking = cycle >= 0 && cycle < 0.18
        } else {
          isBlinking = false
        }
        guard dist < gazeRadius || isBlinking else { continue }
        redrawAnimatedEye(for: frog)
      }
    }
  }

  // 2. Strided ambient blinks outside the cursor window (caps work to <= 80 frogs even on 5,000-frog boards)
  let total = board.frogs.count
  let step = max(1, total / 80)
  var idx = 0
  while idx < total {
    let frog = board.frogs[idx]
    idx += step
    guard frog.kind != .crying && frog.kind != .decoySunglasses && frog.kind != .decoyYawning else { continue }
    if isRegularGrid, let rRange = gazeRangeRows, let cRange = gazeRangeCols,
       rRange.contains(frog.row), cRange.contains(frog.col) {
      continue
    }
    let cycle = (now + frog.blinkPeriod * frog.blinkOffset).truncatingRemainder(dividingBy: frog.blinkPeriod)
    guard cycle >= 0 && cycle < 0.18 else { continue }
    redrawAnimatedEye(for: frog)
  }

  let rescue = state.head(for: board.cryingFrog, in: board, size: size, time: now)
  drawHint(in: context, size: size, board: board, state: state, palette: palette, rescue: rescue, now: now)
  if drawTapTags {
    drawScreenSpaceTapTags(in: context, size: size, board: board, state: state, palette: palette, now: now, loupeCursor: nil)
  }
}

private func drawCrowd(
  in context: GraphicsContext, size: CGSize, board: CryingNaiwaBoard,
  state: CrowdDrawingState, palette: ClayFrogPalette, now: Double,
  sourceBounds: CGRect? = nil, forceOpenEyes: Bool = false, drawTapTags: Bool = true
) {
  context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(palette.tray))
  let playing = state.phase == .playing
  let crying = board.cryingFrog
  let rescue = state.head(for: crying, in: board, size: size, time: now)
  let visible = sourceBounds?.insetBy(dx: -board.difficulty.contourWidth, dy: -board.difficulty.contourWidth)

  // O(1) row/col spatial culling for loupe magnification so even 5,000-frog giant boards inspect ~20 frogs per frame.
  if let visible, playing, board.frogs.count == board.rows * board.cols, size.width > 0, size.height > 0 {
    let padX = size.width * board.colPitch * 1.5
    let padY = size.height * board.rowPitch * 1.8
    let minRow = max(0, Int(floor(((visible.minY - padY) / size.height) / board.rowPitch)) - 1)
    let maxRow = min(board.rows - 1, Int(ceil(((visible.maxY + padY) / size.height) / board.rowPitch)) + 1)
    let minCol = max(0, Int(floor(((visible.minX - padX) / size.width) / board.colPitch)) - 1)
    let maxCol = min(board.cols - 1, Int(ceil(((visible.maxX + padX) / size.width) / board.colPitch)) + 1)
    if minRow <= maxRow && minCol <= maxCol {
      for row in minRow...maxRow {
        let rowBase = row * board.cols
        for col in minCol...maxCol {
          let frog = board.frogs[rowBase + col]
          let head = frog.id == crying.id ? rescue : state.head(for: frog, in: board, size: size, time: now)
          if !head.bounds.intersects(visible) { continue }
          drawFrog(in: context, frog: frog, head: head, gaze: state.cursor,
                   gazeAll: false, happy: false, palette: palette, time: now, difficulty: board.difficulty,
                   forceOpenEyes: forceOpenEyes)
        }
      }
    }
  } else {
    for id in board.drawOrder where playing || id != crying.id {
      let frog = board.frogs[id]
      let head = frog.id == crying.id ? rescue : state.head(for: frog, in: board, size: size, time: now)
      if let visible, !head.bounds.intersects(visible) { continue }
      drawFrog(in: context, frog: frog, head: head, gaze: playing ? state.cursor : rescue.center,
               gazeAll: !playing, happy: false, palette: palette, time: now, difficulty: board.difficulty,
               forceOpenEyes: forceOpenEyes)
    }
  }

  if playing {
    drawHint(in: context, size: size, board: board, state: state, palette: palette, rescue: rescue, now: now)
    if drawTapTags {
      drawScreenSpaceTapTags(in: context, size: size, board: board, state: state, palette: palette, now: now, loupeCursor: nil)
    }
  } else {
    context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(palette.rescueShade))
    drawFrog(in: context, frog: crying, head: rescue, gaze: nil, gazeAll: false, happy: true,
             palette: palette, time: now, difficulty: board.difficulty)
    if state.phase == .celebrating, let start = state.celebrationStart {
      drawRescueBurst(in: context, head: rescue, palette: palette, age: now - start)
    }
  }
}

private func drawFrog(
  in context: GraphicsContext, frog: CryingNaiwaFrog, head: CryingNaiwaHead,
  gaze: CGPoint?, gazeAll: Bool, happy: Bool, palette: ClayFrogPalette, time: Double,
  difficulty: CryingNaiwaDifficulty, forceOpenEyes: Bool = false
) {
  let fill = (happy ? CryingNaiwaHead.portraitPath : CryingNaiwaHead.frogFillPath).applying(head.transform)
  let contour = (happy ? CryingNaiwaHead.portraitPath : CryingNaiwaHead.frogStrokePath).applying(head.transform)
  context.fill(fill, with: .linearGradient(
    palette.clay[frog.shadeVariant],
    startPoint: head.point(CGPoint(x: -0.30, y: -0.52)),
    endPoint: head.point(CGPoint(x: 0.44, y: 0.88))
  ))
  context.stroke(contour, with: .color(palette.contour),
                 style: StrokeStyle(lineWidth: difficulty.contourWidth, lineCap: .round, lineJoin: .round))

  var face = context
  face.concatenate(head.transform)
  let eye = CryingNaiwaHead.eye
  let detailStroke = max(0.018, 0.55 / head.width)
  if happy || frog.kind == .decoyBlushing {
    let blush = CGRect(x: -0.29, y: -0.04, width: 0.19, height: 0.125)
    face.fill(Path(ellipseIn: blush), with: .radialGradient(
      Gradient(colors: [palette.coral.opacity(0.82), palette.coral.opacity(0)]),
      center: CGPoint(x: blush.midX, y: blush.midY), startRadius: 0.015, endRadius: 0.091
    ))
  }

  if frog.kind == .decoySunglasses {
    let glasses = CGRect(x: eye.x - 0.18, y: eye.y - 0.089, width: 0.36, height: 0.178)
    face.fill(Path(roundedRect: glasses, cornerRadius: 0.055), with: .color(palette.charcoal))
    stroke(in: face, from: CGPoint(x: eye.x - 0.12, y: eye.y + 0.024),
           through: CGPoint(x: eye.x - 0.09, y: eye.y - 0.034),
           to: CGPoint(x: eye.x - 0.042, y: eye.y - 0.054), color: palette.specular.opacity(0.91), width: detailStroke)
    stroke(in: face, from: CGPoint(x: eye.x + 0.15, y: eye.y - 0.012),
           through: CGPoint(x: eye.x + 0.22, y: eye.y - 0.033),
           to: CGPoint(x: eye.x + 0.32, y: eye.y - 0.06), color: palette.charcoal, width: detailStroke * 1.5)
  } else if frog.kind == .decoyYawning || happy {
    stroke(in: face, from: CGPoint(x: eye.x - 0.108, y: eye.y + 0.022),
           through: CGPoint(x: eye.x, y: eye.y - (happy ? 0.155 : 0.09)),
           to: CGPoint(x: eye.x + 0.105, y: eye.y + 0.022), color: palette.pupil, width: detailStroke * 1.35)
  } else {
    drawEye(in: face, head: head, frog: frog, gaze: gaze, gazeAll: gazeAll,
            palette: palette, time: time, width: detailStroke, forceOpen: forceOpenEyes)
  }

  if frog.kind == .decoyYawning {
    face.fill(oval(at: CGPoint(x: -0.42, y: 0.024), radiusX: 0.065, radiusY: 0.052), with: .color(palette.pupil))
  } else {
    let expressive = happy || frog.kind == .decoyBlushing
    stroke(in: face, from: CGPoint(x: -0.54, y: 0.01),
           through: CGPoint(x: -0.42, y: expressive ? (happy ? 0.14 : 0.09) : 0.02),
           to: CGPoint(x: -0.29, y: expressive ? -0.024 : 0.02),
           color: expressive ? palette.pupil.opacity(0.87) : palette.contour, width: detailStroke * 0.9)
  }

  if frog.kind == .crying && !happy {
    var tearCtx = face
    tearCtx.opacity = difficulty.tearOpacity
    drawPearlDrop(in: tearCtx, top: CryingNaiwaHead.tearTop, size: difficulty.tearSize, palette: palette)
  } else if frog.kind == .decoySweating {
    drawPearlDrop(in: face, top: CGPoint(x: 0.18, y: -0.34), size: CGSize(width: 0.074, height: 0.100),
                  palette: palette)
  } else if frog.kind == .decoyCheekDrop {
    // Dewdrop resting on the cheek/snout (NOT attached to the eye) — breaks pre-attentive white-drop pop-out!
    drawPearlDrop(
      in: face,
      top: CGPoint(x: -0.33, y: -0.10),
      size: CGSize(width: difficulty.tearSize.width * 0.92, height: difficulty.tearSize.height * 0.90),
      palette: palette
    )
  }
}

private func drawEye(
  in context: GraphicsContext, head: CryingNaiwaHead, frog: CryingNaiwaFrog, gaze: CGPoint?, gazeAll: Bool,
  palette: ClayFrogPalette, time: Double, width: CGFloat, forceOpen: Bool = false
) {
  let eye = CryingNaiwaHead.eye
  let blink: Double
  if forceOpen || gazeAll || frog.kind == .crying || time < 0 {
    blink = 0
  } else {
    let cycle = (time + frog.blinkPeriod * frog.blinkOffset).truncatingRemainder(dividingBy: frog.blinkPeriod)
    blink = (cycle >= 0 && cycle < 0.18) ? sin(cycle / 0.18 * .pi) : 0
  }
  let open = 1 - blink * 0.94
  let radii = CryingNaiwaHead.eyeRadii
  let socket = oval(at: eye, radiusX: radii.width, radiusY: radii.height * open)
  context.fill(socket, with: .color(palette.sclera))
  context.fill(oval(at: eye, radiusX: 0.128, radiusY: 0.141 * open), with: .color(palette.iris))
  var pupil = CGPoint(x: eye.x - 0.009, y: eye.y)
  if let gaze {
    let focus = head.point(eye)
    let distance = hypot(gaze.x - focus.x, gaze.y - focus.y)
    if gazeAll || distance < 110 {
      let local = gaze.applying(head.transform.inverted())
      let dx = local.x - eye.x
      let dy = local.y - eye.y
      let weight = gazeAll ? 1 : min(1, (110 - distance) / 23)
      let denominator = max(0.52, hypot(dx, dy))
      pupil.x += dx / denominator * 0.032 * weight
      pupil.y += dy / denominator * 0.041 * weight * open
    }
  }
  context.fill(oval(at: pupil, radiusX: 0.088, radiusY: 0.092 * open), with: .color(palette.pupil))
  context.fill(oval(at: CGPoint(x: pupil.x - 0.029, y: pupil.y - 0.033 * open), radiusX: 0.024, radiusY: 0.024 * open),
               with: .color(palette.specular))
  if frog.kind == .decoyGlintEye && open > 0.65 {
    // Bright lower-rim eye sparkle decoy: mimics a glistening tear from afar without being a real drop!
    context.fill(
      oval(at: CGPoint(x: eye.x + 0.020, y: eye.y + 0.095 * open), radiusX: 0.034, radiusY: 0.028 * open),
      with: .color(palette.pearl)
    )
  }
  context.stroke(socket, with: .color(palette.contour), lineWidth: width * 0.60)
}

private func oval(at center: CGPoint, radiusX: CGFloat, radiusY: CGFloat) -> Path {
  Path(ellipseIn: CGRect(x: center.x - radiusX, y: center.y - radiusY, width: 2 * radiusX, height: 2 * radiusY))
}

private func stroke(
  in context: GraphicsContext, from: CGPoint, through: CGPoint, to: CGPoint, color: Color, width: CGFloat
) {
  var path = Path()
  path.move(to: from)
  path.addQuadCurve(to: to, control: through)
  context.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: width, lineCap: .round))
}

private func dropPath(at center: CGPoint, width: CGFloat, height: CGFloat) -> Path {
  var drop = Path()
  drop.move(to: CGPoint(x: 0, y: -0.5))
  drop.addCurve(to: CGPoint(x: 0, y: 0.5), control1: CGPoint(x: -0.15, y: -0.35),
                control2: CGPoint(x: -1.0, y: 0.42))
  drop.addCurve(to: CGPoint(x: 0, y: -0.5), control1: CGPoint(x: 0.86, y: 0.50),
                control2: CGPoint(x: 0.34, y: -0.16))
  drop.closeSubpath()
  return drop.applying(CGAffineTransform(translationX: center.x, y: center.y).scaledBy(x: width, y: height))
}

private func drawPearlDrop(in context: GraphicsContext, top: CGPoint, size: CGSize, palette: ClayFrogPalette) {
  let drop = dropPath(at: CGPoint(x: top.x, y: top.y + size.height / 2), width: size.width, height: size.height)
  let glint = CGPoint(x: top.x - size.width * 0.13, y: top.y + size.height * 0.39)
  context.fill(drop, with: .color(palette.pearl))
  context.fill(drop, with: .linearGradient(
    Gradient(colors: [palette.pearlSheen.opacity(0), palette.pearlSheen]),
    startPoint: top, endPoint: CGPoint(x: top.x, y: top.y + size.height)
  ))
  context.stroke(drop, with: .color(palette.pearlEdge),
                 style: StrokeStyle(lineWidth: size.width * 0.12, lineJoin: .round))
  context.fill(oval(at: glint, radiusX: size.width * 0.14, radiusY: size.height * 0.11),
               with: .color(palette.specular))
}

private func drawDrop(
  in context: GraphicsContext, at center: CGPoint, width: CGFloat, height: CGFloat, color: Color, edge: Color, glint: Color
) {
  let drop = dropPath(at: center, width: width, height: height)
  context.fill(drop, with: .color(color))
  context.stroke(drop, with: .color(edge), lineWidth: width * 0.12)
  context.fill(oval(at: CGPoint(x: center.x - width * 0.15, y: center.y + height * 0.055),
                    radiusX: width * 0.12, radiusY: height * 0.13), with: .color(glint))
}

/// Pure layout anchor computing screen-space tag placement so decoy/mistake bubbles NEVER vanish
/// beneath the magnifier lens or clip outside board bounds.
func computeMiniGameScreenTagCenter(
  frogCenter: CGPoint,
  boardSize: CGSize,
  tagSize: CGSize,
  progress: Double,
  loupeCenter: CGPoint?,
  loupeRadius: CGFloat
) -> CGPoint {
  let halfW = tagSize.width * 0.5
  let halfH = tagSize.height * 0.5
  let pad: CGFloat = 6
  let rawX: CGFloat
  let rawY: CGFloat
  if let lc = loupeCenter, hypot(frogCenter.x - lc.x, frogCenter.y - lc.y) <= loupeRadius + 24 {
    rawX = lc.x
    let aboveRim = lc.y - loupeRadius - halfH - 8 - progress * 10
    if aboveRim >= halfH + pad {
      rawY = aboveRim
    } else {
      rawY = lc.y + loupeRadius + halfH + 8 + progress * 8
    }
  } else {
    rawX = frogCenter.x
    rawY = frogCenter.y - 17 - progress * 14
  }
  let x = max(halfW + pad, min(boardSize.width - halfW - pad, rawX))
  let y = max(halfH + pad, min(boardSize.height - halfH - pad, rawY))
  return CGPoint(x: x, y: y)
}

private func drawScreenSpaceTapTags(
  in context: GraphicsContext, size: CGSize, board: CryingNaiwaBoard,
  state: CrowdDrawingState, palette: ClayFrogPalette, now: Double, loupeCursor: CGPoint?
) {
  let loupeCenter = loupeCursor.map {
    CryingNaiwaLoupe(cursor: $0, difficulty: board.difficulty, canvasSize: board.canvasSize).center
  }
  for tap in state.taps.values.sorted(by: { $0.time < $1.time }) {
    guard board.frogs.indices.contains(tap.frogID) else { continue }
    let head = state.head(for: board.frogs[tap.frogID], in: board, size: size, time: now)
    let progress = max(0, min(1, (now - tap.time) / 0.85))
    if progress < 1 {
      drawTag(
        tap.tag,
        near: head.center,
        in: context,
        size: size,
        palette: palette,
        progress: progress,
        loupeCenter: loupeCenter
      )
    }
  }
}

private func drawTag(
  _ text: String, near center: CGPoint, in context: GraphicsContext, size: CGSize,
  palette: ClayFrogPalette, progress: Double, loupeCenter: CGPoint? = nil
) {
  var layer = context
  layer.opacity = max(0, min(1, 1 - progress * progress))
  let label = context.resolve(Text(text).font(ClayMetrics.fontTag).fontWeight(.medium).foregroundStyle(palette.ink))
  let sizeNeeded = label.measure(in: size)
  let width = sizeNeeded.width + 14
  let height = sizeNeeded.height + 6
  let anchor = computeMiniGameScreenTagCenter(
    frogCenter: center,
    boardSize: size,
    tagSize: CGSize(width: width, height: height),
    progress: progress,
    loupeCenter: loupeCenter,
    loupeRadius: CryingNaiwaLoupe.radius
  )
  let rect = CGRect(x: anchor.x - width / 2, y: anchor.y - height / 2, width: width, height: height)
  let pill = Path(roundedRect: rect, cornerRadius: ClayMetrics.radiusSegment)
  layer.fill(pill, with: .color(palette.tagSurface))
  layer.stroke(pill, with: .color(palette.accent.opacity(0.65)), lineWidth: 1.0)
  layer.draw(label, at: anchor)
}

private func drawHint(
  in context: GraphicsContext, size: CGSize, board: CryingNaiwaBoard, state: CrowdDrawingState,
  palette: ClayFrogPalette, rescue: CryingNaiwaHead, now: Double
) {
  guard let since = state.hintTime else { return }
  if state.hintStage >= 3 {
    // Stage 3: Exact crying-frog golden lock ring
    let pulse = (1 + sin((now - since) * 4.5)) / 2
    let ring = oval(at: rescue.center, radiusX: max(12, rescue.width * (0.61 + 0.07 * pulse)),
                    radiusY: max(12, rescue.height * (0.59 + 0.07 * pulse)))
    context.stroke(ring, with: .color(palette.specular.opacity(0.67)), lineWidth: 4)
    context.stroke(ring, with: .color(palette.accent.opacity(0.80 + 0.19 * pulse)), lineWidth: 2)
  } else if state.hintStage == 2 {
    // Stage 2: Localized ~12% area warm breathing spotlight zone (offset gently so player still spots the frog!)
    let pulse = (1 + sin((now - since) * 3.2)) / 2
    let hashAngle = Double((board.seed &* 2654435761) % 360) * .pi / 180.0
    let zoneR = max(44.0, min(size.width, size.height) * 0.16)
    let jitter = zoneR * 0.34
    let rawCenter = CGPoint(
      x: rescue.center.x + cos(hashAngle) * jitter,
      y: rescue.center.y + sin(hashAngle) * jitter
    )
    let cx = max(zoneR + 6, min(size.width - zoneR - 6, rawCenter.x))
    let cy = max(zoneR + 6, min(size.height - zoneR - 6, rawCenter.y))
    let r = zoneR * (0.95 + 0.06 * pulse)
    let halo = oval(at: CGPoint(x: cx, y: cy), radiusX: r, radiusY: r * 0.92)
    context.fill(halo, with: .color(palette.accent.opacity(0.08 + 0.05 * pulse)))
    context.stroke(
      halo,
      with: .color(palette.accent.opacity(0.62 + 0.24 * pulse)),
      style: StrokeStyle(lineWidth: 2.2, lineCap: .round, dash: [7, 5])
    )
  } else {
    // Stage 1: Quadrant acoustic water-drop ripple
    let center = CGPoint(x: board.hintRippleCenter.x * size.width, y: board.hintRippleCenter.y * size.height)
    for delay in [0.0, 0.38] {
      let progress = (now - since - delay) / (2.4 - delay)
      guard (0..<1).contains(progress) else { continue }
      let radius = 19 + 86 * progress
      let ring = oval(at: center, radiusX: radius, radiusY: radius * 0.86)
      context.stroke(ring, with: .color(palette.feedbackAquaEdge.opacity(0.38 * (1 - progress))), lineWidth: 4)
      context.stroke(ring, with: .color(palette.feedbackAqua.opacity(0.86 * (1 - progress))), lineWidth: 2)
    }
  }
}

private func drawRescueBurst(in context: GraphicsContext, head: CryingNaiwaHead, palette: ClayFrogPalette, age: Double) {
  let progress = max(0, min(1, age / 0.55))
  var layer = context
  layer.opacity = min(1, progress * 10) * (1 - pow(progress, 3))
  let spread = max(24, head.width)
  for index in 0..<10 {
    let angle = Double(index) * 2 * .pi / 10 + 0.17
    let distance = spread * (0.45 + progress * (0.52 + CGFloat(index % 3) * 0.18))
    let point = CGPoint(x: head.center.x + cos(angle) * distance,
                        y: head.center.y + sin(angle) * distance - 6 * progress + 11 * progress * progress)
    if index.isMultiple(of: 2) {
      drawDrop(in: layer, at: point, width: 4.5, height: 6.5,
               color: palette.feedbackAqua, edge: palette.feedbackAquaEdge, glint: palette.specular)
    } else {
      var star = Path()
      for tip in 0..<8 {
        let direction = Double(tip) * .pi / 4
        let radius = tip.isMultiple(of: 2) ? 4.1 : 1.4
        let vertex = CGPoint(x: point.x + cos(direction) * radius, y: point.y + sin(direction) * radius)
        if tip == 0 { star.move(to: vertex) } else { star.addLine(to: vertex) }
      }
      star.closeSubpath()
      layer.fill(star, with: .color(palette.accent))
    }
  }
}

private func drawLoupe(
  in context: GraphicsContext, size: CGSize, board: CryingNaiwaBoard, state: CrowdDrawingState,
  palette: ClayFrogPalette, now: Double, cursor: CGPoint
) {
  let loupe = CryingNaiwaLoupe(cursor: cursor, difficulty: board.difficulty, canvasSize: board.canvasSize)
  let center = loupe.center
  let radius = CryingNaiwaLoupe.radius
  let lens = oval(at: center, radiusX: radius, radiusY: radius)
  let angle = 44 * CGFloat.pi / 180
  func onHandle(_ distance: CGFloat) -> CGPoint {
    CGPoint(x: center.x + cos(angle) * distance, y: center.y + sin(angle) * distance)
  }
  var handle = Path()
  handle.move(to: onHandle(radius - 2))
  handle.addLine(to: onHandle(radius + 24))
  var ferrule = Path()
  ferrule.move(to: onHandle(radius))
  ferrule.addLine(to: onHandle(radius + 6))

  var shadow = context
  shadow.addFilter(.shadow(color: palette.charcoal.opacity(0.44), radius: 5, x: 1, y: 3))
  shadow.stroke(handle, with: .color(palette.charcoal), style: StrokeStyle(lineWidth: 13, lineCap: .round))
  shadow.fill(lens, with: .color(palette.tray))
  context.stroke(handle, with: .color(palette.cocoa), style: StrokeStyle(lineWidth: 10, lineCap: .round))
  context.stroke(ferrule, with: .color(palette.accent), style: StrokeStyle(lineWidth: 11, lineCap: .round))

  var magnified = context
  magnified.clip(to: lens)
  magnified.translateBy(x: center.x, y: center.y)
  magnified.scaleBy(x: loupe.zoom, y: loupe.zoom)
  magnified.translateBy(x: -cursor.x, y: -cursor.y)
  drawCrowd(in: magnified, size: size, board: board, state: state, palette: palette, now: now,
            sourceBounds: loupe.sourceBounds, drawTapTags: false)

  context.stroke(lens, with: .color(palette.accent), lineWidth: 3.2)
  context.stroke(oval(at: center, radiusX: radius - 2.7, radiusY: radius - 2.7),
                 with: .color(palette.specular.opacity(0.40)), lineWidth: 0.7)
  var crescent = Path()
  crescent.addArc(center: center, radius: radius - 7, startAngle: .degrees(201), endAngle: .degrees(253), clockwise: false)
  context.stroke(crescent, with: .color(palette.specular.opacity(0.57)),
                 style: StrokeStyle(lineWidth: 1.3, lineCap: .round))
  let reticle = oval(at: center, radiusX: 4, radiusY: 4)
  context.stroke(oval(at: center, radiusX: 3.2, radiusY: 3.2),
                 with: .color(palette.specular.opacity(0.65)), lineWidth: 0.8)
  context.stroke(reticle, with: .color(palette.ink.opacity(0.45)), lineWidth: 0.9)
}

struct GamePointer: Equatable {
  var point: CGPoint?
  var overHUD = false
  var optionDown = false
  var rightDown = false

  func showsLoupe(toggled: Bool, isPlaying: Bool) -> Bool {
    isPlaying && point != nil && !overHUD && (toggled || rightDown || optionDown)
  }
}

/// Pure hit-test helper checking whether a board-space pointer lies inside any interactive HUD overlay
/// (`teaseOfferBar` or `resultBar`) so the magnifier yields cleanly to clickable buttons!
func isPointerOverMiniGameHUD(_ point: CGPoint, hudRects: [CGRect], padding: CGFloat = 6) -> Bool {
  hudRects.contains { $0.insetBy(dx: -padding, dy: -padding).contains(point) }
}

private struct GamePointerMonitor: NSViewRepresentable {
  let pointerBox: CryingNaiwaPointerBox
  let loupeToggled: Bool
  let isPlaying: Bool
  let hudExclusionRects: [CGRect]
  let onBoardScreenRectChanged: (NSRect?) -> Void
  let onNext: () -> Bool

  func makeNSView(context: Context) -> TrackingView { TrackingView() }

  func updateNSView(_ view: TrackingView, context: Context) {
    let box = pointerBox
    view.onPointer = { value in
      box.update(value)
    }
    view.onBoardScreenRectChanged = onBoardScreenRectChanged
    view.onNext = onNext
    view.configureLoupe(toggled: loupeToggled, isPlaying: isPlaying, hudRects: hudExclusionRects)
    view.publishBoardScreenRectIfNeeded()
  }

  static func dismantleNSView(_ view: TrackingView, coordinator: ()) { view.stopMonitoring() }

  final class TrackingView: NSView {
    static let hiddenCursor = NSCursor(image: NSImage(size: NSSize(width: 1, height: 1)), hotSpot: .zero)

    var onPointer: ((GamePointer) -> Void)?
    var onBoardScreenRectChanged: ((NSRect?) -> Void)?
    var onNext: (() -> Bool)?
    private(set) var isLoupeVisualActive = false
    private var loupeToggled = false
    private var isPlaying = false
    private var hudExclusionRects: [CGRect] = []
    private var lastReportedScreenRect: NSRect?
    private var pointer = GamePointer()
    private var tracker: NSTrackingArea?
    private var monitor: Any?

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func configureLoupe(toggled: Bool, isPlaying: Bool, hudRects: [CGRect]) {
      loupeToggled = toggled
      self.isPlaying = isPlaying
      hudExclusionRects = hudRects
      if let pt = pointer.point {
        let nowOverHUD = isPointerOverMiniGameHUD(pt, hudRects: hudExclusionRects)
        if nowOverHUD != pointer.overHUD {
          pointer.overHUD = nowOverHUD
          publishPointer(reassertCursor: true)
          return
        }
      }
      updateCursor()
    }

    func publishBoardScreenRectIfNeeded() {
      guard let window, bounds.width > 1, bounds.height > 1 else { return }
      let rectInWin = convert(bounds, to: nil)
      let screenRect = window.convertToScreen(rectInWin)
      if lastReportedScreenRect != screenRect {
        lastReportedScreenRect = screenRect
        onBoardScreenRectChanged?(screenRect)
      }
    }

    override func layout() {
      super.layout()
      publishBoardScreenRectIfNeeded()
    }

    override func updateTrackingAreas() {
      super.updateTrackingAreas()
      if let tracker { removeTrackingArea(tracker) }
      let tracker = NSTrackingArea(rect: .zero,
                                   options: [.inVisibleRect, .activeInKeyWindow, .mouseEnteredAndExited, .mouseMoved, .cursorUpdate],
                                   owner: self, userInfo: nil)
      addTrackingArea(tracker)
      self.tracker = tracker
      publishBoardScreenRectIfNeeded()
    }

    override func cursorUpdate(with event: NSEvent) { updatePointer(event) }
    override func mouseEntered(with event: NSEvent) { updatePointer(event) }
    override func mouseMoved(with event: NSEvent) { updatePointer(event) }
    override func mouseExited(with event: NSEvent) {
      pointer.point = nil
      pointer.overHUD = false
      publishPointer()
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
      if newWindow !== window { stopMonitoring() }
      super.viewWillMove(toWindow: newWindow)
    }

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      guard let window, monitor == nil else { return }
      NotificationCenter.default.addObserver(self, selector: #selector(windowResignedKey(_:)),
                                             name: NSWindow.didResignKeyNotification, object: window)
      NotificationCenter.default.addObserver(self, selector: #selector(windowFrameChanged(_:)),
                                             name: NSWindow.didMoveNotification, object: window)
      NotificationCenter.default.addObserver(self, selector: #selector(windowFrameChanged(_:)),
                                             name: NSWindow.didResizeNotification, object: window)
      monitor = NSEvent.addLocalMonitorForEvents(matching: [.rightMouseDown, .rightMouseDragged, .rightMouseUp, .flagsChanged, .keyDown]) {
        [weak self] event in
        guard let self else { return event }
        return self.handle(event)
      }
      publishBoardScreenRectIfNeeded()
    }

    func stopMonitoring() {
      if let monitor { NSEvent.removeMonitor(monitor) }
      monitor = nil
      NotificationCenter.default.removeObserver(self, name: NSWindow.didResignKeyNotification, object: nil)
      NotificationCenter.default.removeObserver(self, name: NSWindow.didMoveNotification, object: nil)
      NotificationCenter.default.removeObserver(self, name: NSWindow.didResizeNotification, object: nil)
      pointer = GamePointer()
      updateCursor()
      onBoardScreenRectChanged?(nil)
    }

    @objc private func windowResignedKey(_ notification: Notification) {
      pointer = GamePointer()
      publishPointer()
    }

    @objc private func windowFrameChanged(_ notification: Notification) {
      publishBoardScreenRectIfNeeded()
    }

    private func updateCursor(reassert: Bool = false) {
      let active = window?.isKeyWindow == true && pointer.showsLoupe(toggled: loupeToggled, isPlaying: isPlaying)
      if active {
        if !isLoupeVisualActive || reassert { Self.hiddenCursor.set() }
      } else if isLoupeVisualActive || (reassert && pointer.point != nil) {
        NSCursor.arrow.set()
      }
      isLoupeVisualActive = active
    }

    private func publishPointer(reassertCursor: Bool = false) {
      updateCursor(reassert: reassertCursor)
      onPointer?(pointer)
    }

    private func boardPosition(_ event: NSEvent) -> CGPoint? {
      guard window?.isKeyWindow == true else { return nil }
      let position = convert(event.locationInWindow, from: nil)
      let tray = RoundedRectangle(cornerRadius: ClayMetrics.radiusSurface, style: .continuous)
      return tray.path(in: bounds).contains(position) ? position : nil
    }

    private func updatePointer(_ event: NSEvent) {
      let pos = boardPosition(event)
      pointer.point = pos
      pointer.overHUD = pos.map { isPointerOverMiniGameHUD($0, hudRects: hudExclusionRects) } ?? false
      pointer.optionDown = event.modifierFlags.contains(.option)
      publishPointer(reassertCursor: true)
    }

    private func handle(_ event: NSEvent) -> NSEvent? {
      if event.type == .rightMouseUp, pointer.rightDown {
        pointer.rightDown = false
        if event.window === window { updatePointer(event) }
        else {
          pointer.point = nil
          publishPointer()
        }
        return nil
      }
      guard event.window === window else { return event }
      switch event.type {
      case .rightMouseDown:
        guard isPlaying, boardPosition(event) != nil else { return event }
        pointer.rightDown = true
        updatePointer(event)
        return nil
      case .rightMouseDragged where pointer.rightDown:
        updatePointer(event)
        return nil
      case .flagsChanged:
        pointer.optionDown = event.modifierFlags.contains(.option)
        publishPointer()
      case .keyDown where [36, 49, 76].contains(event.keyCode) && !event.isARepeat &&
        event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty:
        if onNext?() == true { return nil }
      default:
        break
      }
      return event
    }
  }
}
