import Cocoa
import SwiftUI

struct TitlebarDragAndDoubleClickArea: NSViewRepresentable {
  let onDragStart: () -> Void
  let onDoubleClick: () -> Void

  func makeNSView(context: Context) -> _DragDoubleClickNSView {
    let view = _DragDoubleClickNSView()
    view.onDragStart = onDragStart
    view.onDoubleClick = onDoubleClick
    return view
  }

  func updateNSView(_ nsView: _DragDoubleClickNSView, context: Context) {
    nsView.onDragStart = onDragStart
    nsView.onDoubleClick = onDoubleClick
  }
}

final class _DragDoubleClickNSView: NSView {
  var onDragStart: (() -> Void)?
  var onDoubleClick: (() -> Void)?
  private var downScreen: NSPoint = .zero
  private var didDrag = false

  override func mouseDown(with event: NSEvent) {
    downScreen = NSEvent.mouseLocation
    didDrag = false
  }

  override func mouseDragged(with event: NSEvent) {
    if !didDrag {
      let cur = NSEvent.mouseLocation
      if hypot(cur.x - downScreen.x, cur.y - downScreen.y) > 5.0 {
        didDrag = true
        onDragStart?()
      }
    }
  }

  override func mouseUp(with event: NSEvent) {
    if !didDrag && event.clickCount >= 2 {
      onDoubleClick?()
    }
    didDrag = false
  }
}
