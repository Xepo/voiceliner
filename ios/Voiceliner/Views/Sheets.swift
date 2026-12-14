import SwiftUI

struct OutlineEditorSheet: View {
  let draft: OutlineDraft
  let onSubmit: (String, String) -> Void
  @Environment(\.dismiss) private var dismiss
  @Environment(\.scenePhase) private var scenePhase
  @Environment(AppModel.self) private var app
  @State private var name: String
  @State private var emoji: String
  @State private var dictation = TitleDictation()

  init(draft: OutlineDraft, onSubmit: @escaping (String, String) -> Void) {
    self.draft = draft
    self.onSubmit = onSubmit
    _name = State(initialValue: draft.name)
    _emoji = State(initialValue: draft.emoji)
  }

  private func submit() {
    let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty, !dictation.isBusy else { return }
    dismiss()
    onSubmit(trimmed, emoji.isEmpty ? defaultEmoji : emoji)
  }

  var body: some View {
    NavigationStack {
      WarmForm {
        Section {
          EmojiField(emoji: $emoji)
            .frame(height: 64)
            .frame(maxWidth: .infinity)
        } footer: {
          Text("tap to pick an emoji").frame(maxWidth: .infinity)
        }
        Section {
          HStack(spacing: 10) {
            FocusTextField(text: $name, placeholder: "Outline Title", capitalization: .words,
                           autofocus: true, selectAll: draft.selectAll, onSubmit: submit)
            DictateTitleButton(text: $name, dictation: dictation)
          }
        } footer: {
          TitleDictationStatus(dictation: dictation)
        }
      }
      .navigationTitle(draft.title)
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) { Button("cancel") { dismiss() } }
        ToolbarItem(placement: .confirmationAction) {
          Button(draft.confirm, action: submit)
            .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || dictation.isBusy)
        }
      }
    }
    // iOS can't record in the background, and other screens can stop the mic (the notes screen
    // does when the app leaves the foreground): keep what was said so far.
    .onChange(of: scenePhase) { _, phase in
      if phase == .background { dictation.finish(app: app) }
    }
    .onChange(of: app.audio.isRecording) { _, recording in
      if !recording { dictation.finish(app: app) }
    }
    .onDisappear { dictation.cancel(app: app) }
    .presentationDetents([.medium])
    .presentationBackground(Color.appBackground)
    .interactiveDismissDisabled()
  }
}

struct NoteDraft: Identifiable {
  let id = UUID()
  var noteId: String?
  var title: String
  var transcript: String
  var color: Int
}

struct NoteEditorSheet: View {
  let draft: NoteDraft
  let onSubmit: (String, Int) -> Void
  @Environment(\.dismiss) private var dismiss
  @State private var text: String
  @State private var color: Double

  init(draft: NoteDraft, onSubmit: @escaping (String, Int) -> Void) {
    self.draft = draft
    self.onSubmit = onSubmit
    _text = State(initialValue: draft.transcript)
    _color = State(initialValue: Double(abs(draft.color)))
  }

  private var isEmpty: Bool { text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

  var body: some View {
    NavigationStack {
      WarmForm {
        Section {
          FocusTextView(text: $text)
            .frame(minHeight: 120)
        }
        Section("temperature") {
          Slider(value: $color, in: 0...100, step: 1)
            .tint(noteColor(Int(color)))
            .accessibilityValue("\(Int(color)) of 100")
        }
      }
      .navigationTitle(draft.title)
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) { Button("cancel") { dismiss() } }
        ToolbarItem(placement: .confirmationAction) {
          Button("save") {
            dismiss()
            onSubmit(text, Int(color))
          }
          .disabled(isEmpty)
        }
      }
    }
    .presentationDetents([.medium, .large])
    .presentationBackground(Color.appBackground)
    .interactiveDismissDisabled()
  }
}

struct ExportSheet: View {
  let outline: Outline
  let onExport: (NotesModel.ExportOptions) -> Void
  @Environment(\.dismiss) private var dismiss
  @State private var o = NotesModel.ExportOptions()

  var body: some View {
    NavigationStack {
      WarmForm {
        Toggle("logseq format", isOn: $o.logseq)
        Toggle("as .md file", isOn: $o.toFile)
          .onChange(of: o.toFile) { _, v in
            if !v {
              o.exportAudio = false
              o.linkAudio = false
            }
          }
        if !o.logseq {
          Toggle("with checkboxes", isOn: $o.includeCheckboxes)
        }
        Toggle("with datestamps", isOn: $o.includeDate)
        if o.toFile {
          Toggle("include audio files", isOn: $o.exportAudio)
            .onChange(of: o.exportAudio) { _, v in if !v { o.linkAudio = false } }
        }
        if o.exportAudio {
          Toggle(o.logseq ? "embed audio (copy files to assets/)" : "link audio files in .md", isOn: $o.linkAudio)
        }
      }
      .navigationTitle("Export \(outline.name)")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) { Button("cancel") { dismiss() } }
        ToolbarItem(placement: .confirmationAction) {
          Button("export") {
            dismiss()
            onExport(o)
          }
        }
      }
    }
    .presentationDetents([.medium])
    .presentationBackground(Color.appBackground)
  }
}

struct MoveNoteSheet: View {
  let excludeOutlineId: String
  let onPick: (String) -> Void
  @Environment(AppModel.self) private var app
  @Environment(\.dismiss) private var dismiss

  var body: some View {
    NavigationStack {
      List(app.outlines.filter { $0.id != excludeOutlineId && (app.showArchived || !$0.archived) }) { outline in
        Button {
          dismiss()
          onPick(outline.id)
        } label: {
          OutlineRow(outline: outline)
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .card()
        }
        .buttonStyle(.plain)
        .listRowInsets(EdgeInsets(top: 5, leading: 16, bottom: 5, trailing: 16))
        .listRowBackground(Color.clear)
        .listRowSeparator(.hidden)
      }
      .listStyle(.plain)
      .warmListBackground()
      .navigationTitle("Select Outline")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) { Button("cancel") { dismiss() } }
      }
    }
  }
}
