import SwiftUI

/// Full-width bottom bar, easy to hit without looking. Hold to record; release to save. While
/// holding, drag up to warm the note's color, or drag sideways a third of the screen to cancel.
/// A quick tap switches to hands-free recording; tap again to stop. While a note is playing, the
/// bar becomes a stop button: touching it stops playback and it goes back to recording.
struct RecordButton: View {
  let model: NotesModel
  let containerSize: CGSize
  /// Home-indicator inset; the bar extends under it so the whole bottom edge is hittable.
  var bottomInset: CGFloat = 0

  static let barHeight: CGFloat = 96
  @Environment(AppModel.self) private var app

  @State private var pressStart: Date?
  @State private var wasContinuousAtPress = false
  @State private var moved = false
  @State private var translation: CGSize = .zero
  @State private var inCancelZone = false

  private static let holdThreshold: TimeInterval = 0.5

  private var state: PlayerState { app.audio.state }
  private var visible: Bool {
    state == .ready || state == .playing || state == .recording || state == .recordingContinuously
  }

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
    case .playing: return "tap to stop playing"
    case .recording: return inCancelZone ? "release to cancel" : "recording"
    default: return "hold to record"
    }
  }

  var body: some View {
    HStack(spacing: 12) {
      if state != .recording {
        Image(systemName: state == .recordingContinuously || state == .playing ? "stop.fill" : "mic.fill")
          .font(.title2)
      }
      Text(label).font(.work(size: 20, .medium, relativeTo: .title3))
    }
    .foregroundStyle(.white)
    .frame(maxWidth: .infinity)
    .frame(height: Self.barHeight)
    .padding(.bottom, bottomInset)
    .background {
      ZStack {
        if state == .recording {
          Circle()
            .fill(inCancelZone ? Color.warningRed : glowColor)
            .frame(width: 320, height: 320)
            .blur(radius: 80)
            .offset(translation)
            .allowsHitTesting(false)
        }
        UnevenRoundedRectangle(topLeadingRadius: 30, topTrailingRadius: 30, style: .continuous)
          .fill(fill.gradient)
          .shadow(color: state == .recordingContinuously ? Color.warmRed.opacity(0.5)
                    : Color(r: 156, g: 103, b: 241, a: 0.4),
                  radius: 14, y: -2)
      }
    }
    .animation(.bouncy(duration: 0.15), value: state)
    .onChange(of: state) { _, new in
      if new == .recording { app.audio.markRecordingShown() }
    }
    .animation(.easeOut(duration: 0.1), value: inCancelZone)
    .overlay {
      PressSurface(handlers: .init(began: pressBegan, moved: pressMoved, ended: pressEnded))
    }
    .opacity(visible ? 1 : 0)
    .allowsHitTesting(visible)
    .animation(.easeOut(duration: 0.1), value: visible)
    .accessibilityElement(children: .combine)
    .accessibilityAddTraits(.isButton)
  }

  private func pressBegan(_ uptime: TimeInterval) {
    pressStart = Date()
    moved = false
    translation = .zero
    wasContinuousAtPress = state == .recordingContinuously
    switch state {
    case .ready: model.startRecording(touchUptime: uptime)
    // Stop on touch-down, like recording starts; the rest of the press then does nothing
    // because nothing is recording.
    case .playing: model.stopPlayback()
    default: break
    }
  }

  private func pressMoved(_ t: CGSize) {
    translation = t
    if hypot(t.width, t.height) > 10 { moved = true }
    let width = containerSize.width > 0 ? containerSize.width : 400
    inCancelZone = app.audio.isRecording && abs(t.width) > width * 0.33
  }

  private func pressEnded(_ t: CGSize, cancelled: Bool) {
    let held = Date().timeIntervalSince(pressStart ?? Date())
    let isTap = !moved && held < Self.holdThreshold
    let cancel = inCancelZone
    pressStart = nil
    translation = .zero
    inCancelZone = false

    if cancelled {
      // iOS took the touch. Within the tap window that means the press was really a home or
      // app-switch swipe from the bottom edge: throw away the recording it started instead of
      // treating it as a tap (which would leave hands-free recording running). After a real
      // hold, keep what was said. A hands-free recording in progress is left alone.
      if !wasContinuousAtPress, app.audio.isRecording {
        if held < Self.holdThreshold {
          model.cancelRecording()
        } else {
          model.stopRecording(color: 0)
        }
      }
      return
    }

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
      let magnitude = max(Int(-t.height / h * 100), 0)
      model.stopRecording(color: magnitude)
    }
  }
}
