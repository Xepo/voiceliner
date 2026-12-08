import SwiftUI

/// Card shown while the speech model downloads/compiles (or failed), at the top of the outline
/// list and the notes screen.
struct ModelStatusBanner: View {
  @Environment(AppModel.self) private var app
  @State private var status = ModelStatus.shared

  var body: some View {
    if app.shouldTranscribe {
      switch status.phase {
      case let .downloading(fraction):
        row {
          Image(systemName: "arrow.down.circle.fill").foregroundStyle(Color.classicPurple)
          VStack(alignment: .leading, spacing: 6) {
            HStack {
              Text("downloading speech model").font(.work(.subheadline, .medium))
              Spacer()
              Text("\(Int(fraction * 100))%")
                .font(.work(.subheadline))
                .foregroundStyle(Color.mutedText)
                .monospacedDigit()
            }
            ProgressView(value: fraction).tint(.classicPurple)
          }
        }
      case .preparing:
        row {
          ProgressView().tint(.classicPurple)
          Text("preparing speech model...").font(.work(.subheadline, .medium))
          Spacer()
        }
      case .failed:
        row {
          Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Color.warmRed)
          Text("speech model download failed").font(.work(.subheadline, .medium))
          Spacer()
          Button("retry") { ParakeetTranscriber.warmUp(onlyIfDownloaded: false) }
            .font(.work(.subheadline, .semibold))
        }
      default:
        EmptyView()
      }
    }
  }

  private func row<C: View>(@ViewBuilder _ content: () -> C) -> some View {
    HStack(spacing: 12) { content() }
      .padding(.horizontal, 14)
      .padding(.vertical, 10)
      .card(radius: 16)
      .padding(.horizontal, 16)
      .padding(.top, 4)
      .transition(.move(edge: .top).combined(with: .opacity))
  }
}
