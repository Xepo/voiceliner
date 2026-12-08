import SwiftUI
import UIKit

extension View {
  /// Drag a row sideways past a short threshold and let go: right indents, left outdents.
  /// No button to tap afterwards (replaces List swipe actions).
  func swipeToIndent(enabled: Bool, onIndent: @escaping () -> Void,
                     onOutdent: @escaping () -> Void) -> some View {
    modifier(SwipeToIndent(enabled: enabled, onIndent: onIndent, onOutdent: onOutdent))
  }
}

private struct SwipeToIndent: ViewModifier {
  let enabled: Bool
  let onIndent: () -> Void
  let onOutdent: () -> Void

  @State private var offset: CGFloat = 0
  @State private var armed = false

  private static let threshold: CGFloat = 60
  private static let maxTravel: CGFloat = 110

  func body(content: Content) -> some View {
    content
      .offset(x: offset)
      .background(alignment: offset > 0 ? .leading : .trailing) {
        if offset != 0 {
          Image(systemName: offset > 0 ? "arrow.right" : "arrow.left")
            .font(.body.weight(.semibold))
            .foregroundStyle(armed ? Color.classicPurple : Color.secondary)
            .scaleEffect(armed ? 1.2 : 1)
            .padding(.horizontal, 18)
            .animation(.snappy(duration: 0.15), value: armed)
        }
      }
      .gesture(HorizontalPan(
        onChange: { t in
          guard enabled else { return }
          // Rubber-band past maxTravel.
          let sign: CGFloat = t < 0 ? -1 : 1
          let mag = abs(t)
          offset = sign * (mag <= Self.maxTravel ? mag : Self.maxTravel + (mag - Self.maxTravel) * 0.2)
          let nowArmed = mag >= Self.threshold
          if nowArmed != armed {
            armed = nowArmed
            if nowArmed { Haptics.impact() }
          }
        },
        onEnd: { t, velocity in
          guard enabled else { return }
          let fling = abs(velocity) > 900 && abs(t) > 25 && (velocity < 0) == (t < 0)
          if abs(t) >= Self.threshold || fling {
            if t > 0 { onIndent() } else { onOutdent() }
          }
          armed = false
          withAnimation(.snappy(duration: 0.2)) { offset = 0 }
        }))
  }
}

/// A pan that only begins when the movement is clearly horizontal, so vertical scrolling and the
/// List's long-press reorder keep working.
private struct HorizontalPan: UIGestureRecognizerRepresentable {
  var onChange: (CGFloat) -> Void
  var onEnd: (_ translation: CGFloat, _ velocity: CGFloat) -> Void

  func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

  func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
    let pan = UIPanGestureRecognizer()
    pan.delegate = context.coordinator
    return pan
  }

  func handleUIGestureRecognizerAction(_ pan: UIPanGestureRecognizer, context: Context) {
    let t = pan.translation(in: pan.view).x
    switch pan.state {
    case .changed:
      onChange(t)
    case .ended:
      onEnd(t, pan.velocity(in: pan.view).x)
    case .cancelled, .failed:
      onEnd(0, 0)
    default:
      break
    }
  }

  final class Coordinator: NSObject, UIGestureRecognizerDelegate {
    func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
      guard let pan = g as? UIPanGestureRecognizer else { return true }
      let v = pan.velocity(in: pan.view)
      return abs(v.x) > abs(v.y) * 1.5
    }
  }
}
