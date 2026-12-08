import SwiftUI
import UIKit
import UIKit.UIGestureRecognizerSubclass

/// Raw touch-down/move/up for the record bar, the way Flutter's GestureDetector got them.
///
/// The SwiftUI DragGesture this replaces only started after about a system long-press duration
/// on device when held (a tap, which ends any competing recognizer early, was fast). That points
/// at SwiftUI arbitrating it against the List's long-press recognizers under the bar: the
/// context menu on the empty space at the bottom, and drag-to-reorder. This is a real UIView on
/// top, so hit-testing stops here and nothing underneath sees the touch. Its recognizer reports `touchesBegan` the moment UIKit delivers it, with no state
/// machine or other recognizer in between.
struct PressSurface: UIViewRepresentable {
  struct Handlers {
    /// Touch-down. `uptime` is the touch's own timestamp (ProcessInfo.systemUptime clock).
    var began: (_ uptime: TimeInterval) -> Void
    /// Finger moved; translation from the touch-down point in window coordinates.
    var moved: (_ translation: CGSize) -> Void
    /// Finger lifted (`cancelled` false), or iOS took the touch away (`cancelled` true): a home
    /// or app-switch swipe from the bottom edge, Control Center, a notification.
    var ended: (_ translation: CGSize, _ cancelled: Bool) -> Void
  }

  var handlers: Handlers

  func makeCoordinator() -> Coordinator { Coordinator() }

  func makeUIView(context: Context) -> UIView {
    let view = UIView()
    view.backgroundColor = .clear
    view.isMultipleTouchEnabled = false
    view.isAccessibilityElement = false
    let press = ImmediatePressRecognizer()
    press.cancelsTouchesInView = false
    press.delaysTouchesBegan = false
    press.delaysTouchesEnded = false
    press.delegate = context.coordinator
    press.coordinator = context.coordinator
    view.addGestureRecognizer(press)
    return view
  }

  func updateUIView(_ view: UIView, context: Context) {
    context.coordinator.handlers = handlers
  }

  final class Coordinator: NSObject, UIGestureRecognizerDelegate {
    var handlers: Handlers?

    // Never wait on, or block, any other recognizer.
    func gestureRecognizer(_ g: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }
  }
}

final class ImmediatePressRecognizer: UIGestureRecognizer {
  weak var coordinator: PressSurface.Coordinator?
  private var touch: UITouch?
  private var start: CGPoint = .zero

  private func translation(_ t: UITouch) -> CGSize {
    let p = t.location(in: nil)
    return CGSize(width: p.x - start.x, height: p.y - start.y)
  }

  override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
    guard touch == nil, let t = touches.first else {
      for t in touches where t !== touch { ignore(t, for: event) }
      return
    }
    touch = t
    start = t.location(in: nil)
    coordinator?.handlers?.began(t.timestamp)
    state = .began
  }

  override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
    guard let t = touch, touches.contains(t) else { return }
    coordinator?.handlers?.moved(translation(t))
    state = .changed
  }

  override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
    guard let t = touch, touches.contains(t) else { return }
    coordinator?.handlers?.ended(translation(t), false)
    state = .ended
  }

  override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
    guard let t = touch, touches.contains(t) else { return }
    coordinator?.handlers?.ended(translation(t), true)
    state = .cancelled
  }

  override func reset() {
    super.reset()
    touch = nil
  }
}
