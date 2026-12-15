import Foundation

public enum FollowFocusPlacement {
  public struct Target: Equatable, Sendable {
    public let origin: CGPoint
    public let shouldLeap: Bool
  }

  public static func computeTarget(
    cursor: CGPoint,
    activeWindowFrame: CGRect?,
    visibleFrame: CGRect,
    currentPetFrame: CGRect,
    panelSize: CGSize,
    footLocalY: CGFloat,
    isFocusProtected: Bool = false,
    isOnSameScreen: Bool? = nil
  ) -> Target {
    let bounds = visibleFrame.insetBy(dx: 12, dy: 12)
    let upperY = visibleFrame.maxY - 150 - panelSize.height
    let currentCenter = CGPoint(x: currentPetFrame.midX, y: currentPetFrame.midY)
    let sameScreen = isOnSameScreen ?? visibleFrame.contains(currentCenter)
    let stay = Target(origin: currentPetFrame.origin, shouldLeap: false)
    guard !isFocusProtected, bounds.width >= panelSize.width, upperY >= bounds.minY else { return stay }
    guard !sameScreen || hypot(currentCenter.x - cursor.x, currentCenter.y - cursor.y) >= 220 else { return stay }

    let half = panelSize.width / 2
    let leftSpace = cursor.x - bounds.minX
    let rightSpace = bounds.maxX - cursor.x
    let directions: [CGFloat] = leftSpace > rightSpace ? [-1, 1] : [1, -1]
    let offset = min(150, max(110, half + 18))
    let focusBottom = activeWindowFrame.flatMap { $0.contains(cursor) ? $0.minY : nil }
    let desiredFootY = max(focusBottom ?? bounds.minY, cursor.y - 64)
    let y = min(upperY, max(bounds.minY, desiredFootY - footLocalY))

    func target(at origin: CGPoint) -> Target {
      let distance = hypot(origin.x - currentPetFrame.minX, origin.y - currentPetFrame.minY)
      return distance >= 16 ? Target(origin: origin, shouldLeap: true) : stay
    }

    for direction in directions {
      let candidate = cursor.x + direction * offset - half
      let x = min(bounds.maxX - panelSize.width, max(bounds.minX, candidate))
      let origin = CGPoint(x: x, y: y)
      let panel = CGRect(origin: origin, size: panelSize)
      let clearance = panel.insetBy(dx: -12, dy: -12)
      if !clearance.contains(cursor) {
        return target(at: origin)
      }
      // Large scales can be wider than the desired horizontal offset. Keep
      // the pet beside the pointer when there is room, otherwise land below it.
      let besideX = direction > 0 ? cursor.x + 12 : cursor.x - panelSize.width - 12
      if besideX >= bounds.minX, besideX + panelSize.width <= bounds.maxX {
        return target(at: CGPoint(x: besideX, y: y))
      }
    }
    let belowY = min(y, cursor.y - panelSize.height - 12)
    if belowY >= bounds.minY {
      let x = min(bounds.maxX - panelSize.width, max(bounds.minX, cursor.x - half))
      return target(at: CGPoint(x: x, y: belowY))
    }
    return stay
  }
}
