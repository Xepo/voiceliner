import SwiftUI
import UIKit

// MARK: - Preferences

enum PrefKey {
  static let shouldTranscribe = "should_transcribe"
  static let shouldLocate = "should_locate"
  static let showCompleted = "show_completed"
  static let showArchived = "show_archived"
  static let allowRetranscription = "allow_retranscription"
  static let lastOutline = "last_outline"
  static let locale = "transcription_locale"
  static let completedSetup = "completed_setup"
  static let warmMic = "warm_mic"
  static let exportLogseq = "export_logseq"
}

// MARK: - Colors

extension Color {
  init(r: Double, g: Double, b: Double, a: Double = 1) {
    self.init(.sRGB, red: r / 255, green: g / 255, blue: b / 255, opacity: a)
  }

  static let classicPurple = Color(r: 169, g: 129, b: 234)
  static let basePurple = Color(r: 163, g: 95, b: 255)
  static let warmRed = Color(r: 241, g: 52, b: 125)
  static let warningRed = Color(r: 255, g: 112, b: 112)
  static let completedNote = Color(r: 229, g: 229, b: 229, a: 0.3)
}

/// Linear blend in sRGB, t in 0...1.
func lerpColor(_ a: (Double, Double, Double, Double), _ b: (Double, Double, Double, Double), _ t: Double) -> Color {
  let t = min(max(t, 0), 1)
  return Color(r: a.0 + (b.0 - a.0) * t, g: a.1 + (b.1 - a.1) * t, b: a.2 + (b.2 - a.2) * t,
               a: a.3 + (b.3 - a.3) * t)
}

/// Note "temperature" 0...100 maps base purple -> warm red.
func noteColor(_ magnitude: Int?) -> Color {
  let t = magnitude.map { $0 <= 100 ? Double($0) / 100 : 0 } ?? 0
  return lerpColor((163, 95, 255, 1), (241, 52, 125, 1), t)
}

// MARK: - Haptics

@MainActor
enum Haptics {
  private static let medium = UIImpactFeedbackGenerator(style: .medium)
  static func impact() { medium.impactOccurred() }
}

// MARK: - Toasts (stand-in for the Flutter snackbars)

@MainActor
@Observable
final class Toaster {
  static let shared = Toaster()
  private(set) var message: String?
  private var hideTask: Task<Void, Never>?

  func show(_ text: String) {
    message = text
    hideTask?.cancel()
    hideTask = Task { [weak self] in
      try? await Task.sleep(for: .seconds(3))
      if !Task.isCancelled { self?.message = nil }
    }
  }

  func dismiss() { message = nil }
}

struct ToastOverlay: View {
  @State private var toaster = Toaster.shared

  var body: some View {
    VStack {
      Spacer()
      if let message = toaster.message {
        Text(message)
          .font(.work(.subheadline, .medium))
          .foregroundStyle(.primary)
          .padding(.horizontal, 16)
          .padding(.vertical, 12)
          .background(.regularMaterial, in: Capsule())
          .shadow(radius: 6, y: 2)
          .padding(.bottom, 140)
          .padding(.horizontal, 20)
          .transition(.move(edge: .bottom).combined(with: .opacity))
          .onTapGesture { toaster.dismiss() }
      }
    }
    .animation(.snappy, value: toaster.message)
    .allowsHitTesting(toaster.message != nil)
  }
}

// MARK: - Share sheet

struct ShareItems: Identifiable {
  let id = UUID()
  let items: [Any]
  var subject: String?
}

struct ActivityView: UIViewControllerRepresentable {
  let share: ShareItems

  func makeUIViewController(context: Context) -> UIActivityViewController {
    let vc = UIActivityViewController(activityItems: share.items, applicationActivities: nil)
    if let subject = share.subject { vc.setValue(subject, forKey: "subject") }
    return vc
  }

  func updateUIViewController(_ vc: UIActivityViewController, context: Context) {}
}
