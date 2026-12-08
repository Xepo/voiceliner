import SwiftUI

/// Hold to record; release to save. While holding, drag up to warm the note's color and drag to
/// either screen edge to cancel. A quick tap switches to hands-free recording; tap again to stop.
struct RecordButton: View {
  let model: NotesModel
  let containerSize: CGSize
  @Environment(AppModel.self) private var app

  @State private var pressStart: Date?
  @State private var wasContinuousAtPress = false
  @State private var moved = false
  @State private var translation: CGSize = .zero
  @State private var inCancelZone = false

  private static let holdThreshold: TimeInterval = 0.5

  private var state: PlayerState { app.audio.state }
  private var visible: Bool { state == .ready || state == .recording || state == .recordingContinuously }

  private var fill: Color {
    if inCancelZone { return .warningRed }
    return state == .recordingContinuously ? .warmRed : .classicPurple
  }

  private var glowColor: Color {
    let h = max(containerSize.height, 1)
    return lerpColor((169, 129, 234, 0.6), (248, 82, 150, 0.6), abs(translation.height) / h)
  }

  private var label: String {
    switch state {
    case .recordingContinuously: return "tap to stop"
    case .recording: return inCancelZone ? "release to cancel" : "recording"
    default: return "hold to record"
    }
  }

  var body: some View {
    HStack(spacing: 10) {
      if state != .recording {
        Image(systemName: state == .recordingContinuously ? "stop.fill" : "mic.fill")
      }
      Text(label).font(.work(size: 16, .medium))
    }
    .foregroundStyle(.white)
    .frame(width: 200, height: 75)
    .background {
      ZStack {
        if state == .recording {
          Circle()
            .fill(inCancelZone ? Color.warningRed : glowColor)
            .frame(width: 280, height: 280)
            .blur(radius: 70)
            .offset(translation)
            .allowsHitTesting(false)
        }
        Capsule()
          .fill(fill)
          .shadow(color: state == .recordingContinuously ? Color.warmRed.opacity(0.5)
                    : Color(r: 156, g: 103, b: 241, a: 0.36),
                  radius: 9, y: 7)
      }
    }
    .animation(.bouncy(duration: 0.15), value: state)
    .animation(.easeOut(duration: 0.1), value: inCancelZone)
    .contentShape(Capsule())
    .gesture(pressGesture)
    .opacity(visible ? 1 : 0)
    .allowsHitTesting(visible)
    .animation(.easeOut(duration: 0.1), value: visible)
    .accessibilityElement(children: .combine)
    .accessibilityAddTraits(.isButton)
  }

  private var pressGesture: some Gesture {
    DragGesture(minimumDistance: 0, coordinateSpace: .global)
      .onChanged { v in
        if pressStart == nil {
          // Touch down.
          pressStart = Date()
          moved = false
          wasContinuousAtPress = state == .recordingContinuously
          if state == .ready { model.startRecording() }
        }
        translation = v.translation
        if hypot(v.translation.width, v.translation.height) > 10 { moved = true }
        let width = containerSize.width > 0 ? containerSize.width : 400
        let margin = width * 0.05
        inCancelZone = app.audio.isRecording && (v.location.x < margin || v.location.x > width - margin)
      }
      .onEnded { v in
        let held = Date().timeIntervalSince(pressStart ?? Date())
        let isTap = !moved && held < Self.holdThreshold
        let cancel = inCancelZone
        pressStart = nil
        translation = .zero
        inCancelZone = false

        if isTap {
          if wasContinuousAtPress {
            model.stopRecording(color: 0)
          } else if state == .recording {
            model.setContinuousRecording()
          }
          return
        }
        guard app.audio.isRecording else { return }
        if cancel {
          model.cancelRecording()
        } else {
          let h = max(containerSize.height, 1)
          let magnitude = max(Int(-v.translation.height / h * 100), 0)
          model.stopRecording(color: magnitude)
        }
      }
  }
}
