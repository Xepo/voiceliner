import SwiftUI

struct NoteRow: View {
  let note: Note
  let isExpanded: Bool
  let isCurrent: Bool
  let isTranscribing: Bool
  let isHighlighted: Bool
  let model: NotesModel
  let actions: NoteRowActions
  @Environment(AppModel.self) private var app
  @Environment(\.openURL) private var openURL

  private var background: Color {
    note.isComplete ? .completedNote : noteColor(note.color).opacity(0.2)
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      HStack(spacing: 10) {
        leadingButton
        title
          .frame(maxWidth: .infinity, alignment: .leading)
          .padding(.vertical, 12)
      }
      .padding(.leading, 12)
      .padding(.trailing, 14)
      .contentShape(Rectangle())
      .onTapGesture {
        withAnimation(.snappy(duration: 0.25)) { model.toggleExpanded(note) }
      }

      if isExpanded {
        expandedBar
          .transition(.opacity.combined(with: .move(edge: .top)))
      }
    }
    .background(background, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    .overlay {
      if isHighlighted {
        RoundedRectangle(cornerRadius: 20, style: .continuous)
          .fill(Color.classicPurple.opacity(0.35))
          .allowsHitTesting(false)
      }
    }
    .contentShape(.contextMenuPreview, RoundedRectangle(cornerRadius: 20, style: .continuous))
    .contextMenu {
      Button(note.isComplete ? "mark incomplete" : "mark complete",
             systemImage: note.isComplete ? "circle" : "checkmark.circle") {
        model.setComplete(note, !note.isComplete)
        Haptics.impact()
      }
      menuItems
    }
  }

  @ViewBuilder private var leadingButton: some View {
    if note.filePath != nil {
      Button {
        model.togglePlay(note)
      } label: {
        Image(systemName: isCurrent ? "stop.circle" : "play.circle.fill")
          .font(.title2)
          .foregroundStyle(Color.classicPurple)
          .contentTransition(.symbolEffect(.replace))
      }
      .buttonStyle(.borderless)
      .accessibilityLabel(isCurrent ? "stop" : "play note")
    } else {
      Button {
        actions.edit(note)
      } label: {
        Image(systemName: "textformat")
          .font(.title3)
          .foregroundStyle(Color.classicPurple)
      }
      .buttonStyle(.borderless)
      .accessibilityLabel("edit note")
    }
  }

  @ViewBuilder private var title: some View {
    if isTranscribing {
      Text(model.provisional[note.id] ?? ModelStatus.shared.waitingLabel ?? "waiting to transcribe...")
        .foregroundStyle(Color.mutedText)
    } else {
      Text(note.displayText)
        .strikethrough(note.isComplete)
        .foregroundStyle(.primary)
    }
  }

  private var expandedBar: some View {
    HStack(spacing: 10) {
      Button {
        model.setComplete(note, !note.isComplete)
        Haptics.impact()
      } label: {
        Image(systemName: note.isComplete ? "checkmark.square.fill" : "square")
          .font(.title3)
          .foregroundStyle(Color.basePurple)
      }
      .accessibilityLabel("mark note complete")
      if let d = note.duration {
        Text("\(Int(d))s").foregroundStyle(Color.mutedText)
      }
      Spacer()
      Button {
        Toaster.shared.show("Created on: \(Formatters.longDateTime.string(from: note.dateCreated))")
      } label: {
        SwiftUI.TimelineView(.periodic(from: .now, by: 30)) { _ in
          Text(Formatters.timeAgo(note.dateCreated)).foregroundStyle(Color.mutedText)
        }
      }
      Menu {
        menuItems
      } label: {
        Image(systemName: "ellipsis")
          .font(.body.weight(.semibold))
          .foregroundStyle(Color.classicPurple)
          .frame(width: 36, height: 32)
      }
      .accessibilityLabel("note options")
    }
    .buttonStyle(.borderless)
    .font(.work(.subheadline))
    .padding(.leading, 12)
    .padding(.trailing, 6)
    .padding(.bottom, 8)
  }

  @ViewBuilder private var menuItems: some View {
    Button("share", systemImage: "square.and.arrow.up") { actions.share(note) }
    Button("edit", systemImage: "pencil") { actions.edit(note) }
    Button("move", systemImage: "folder") { actions.move(note) }
    if let url = model.mapsURL(for: note) {
      Button("location", systemImage: "mappin.and.ellipse") { openURL(url) }
    }
    if app.allowRetranscription && app.shouldTranscribe && note.filePath != nil {
      Button("re-transcribe", systemImage: "arrow.clockwise") { model.retranscribe(note) }
    }
    Button("delete", systemImage: "trash", role: .destructive) { actions.delete(note) }
    if isTranscribing {
      Text("waiting to transcribe...")
    }
  }
}
