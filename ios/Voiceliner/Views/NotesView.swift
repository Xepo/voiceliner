import SwiftUI

struct NotesScreen: View {
  let outlineId: String
  let scrollTo: String?
  @Environment(AppModel.self) private var app
  @State private var model: NotesModel?

  var body: some View {
    Group {
      if let model {
        NotesView(model: model, scrollTo: scrollTo)
      } else {
        ProgressView()
      }
    }
    .onAppear {
      if model == nil { model = NotesModel(outlineId: outlineId, app: app) }
    }
  }
}

/// Actions a row hands back to the screen (sheets/alerts live at screen level).
struct NoteRowActions {
  var edit: (Note) -> Void
  var delete: (Note) -> Void
  var move: (Note) -> Void
  var share: (Note) -> Void
}

struct NotesView: View {
  let model: NotesModel
  let scrollTo: String?
  @Environment(AppModel.self) private var app
  @Environment(\.colorScheme) private var colorScheme
  @Environment(\.openURL) private var openURL
  @Environment(\.scenePhase) private var scenePhase
  @State private var onScreen = false

  @State private var noteDraft: NoteDraft?
  @State private var outlineDraft: OutlineDraft?
  @State private var showExport = false
  @State private var share: ShareItems?
  @State private var pendingDelete: Note?
  @State private var confirmDeleteOutline = false
  @State private var moving: Note?
  @State private var highlightId: String?
  @State private var containerSize: CGSize = .zero
  @State private var bottomInset: CGFloat = 0
  @State private var didInitialScroll = false

  private var outline: Outline? { app.outline(model.outlineId) }

  /// Mic stays hot only while this screen is visible in the foreground (and the setting is on).
  private var wantsWarmMic: Bool { app.warmMic && onScreen && scenePhase == .active }

  var body: some View {
    ZStack(alignment: .bottom) {
      Color.appBackground.ignoresSafeArea()
      content
      if app.audio.state == .ready || app.audio.isRecording || app.audio.state == .playing {
        VStack(spacing: 12) {
          if app.audio.isRecording && !model.liveTranscript.isEmpty {
            Text(model.liveTranscript)
              .font(.work(.body))
              .lineLimit(4)
              .truncationMode(.head)
              .frame(maxWidth: .infinity, alignment: .leading)
              .padding(.horizontal, 16)
              .padding(.vertical, 12)
              .card(radius: 20)
              .padding(.horizontal, 16)
              .allowsHitTesting(false)
              .transition(.move(edge: .bottom).combined(with: .opacity))
          }
          RecordButton(model: model, containerSize: containerSize, bottomInset: bottomInset)
        }
        .animation(.snappy, value: model.liveTranscript.isEmpty)
        .ignoresSafeArea(edges: .bottom)
      }
    }
    .safeAreaInset(edge: .top, spacing: 0) { ModelStatusBanner() }
    .animation(.snappy, value: ModelStatus.shared.phase)
    .onGeometryChange(for: CGSize.self) { $0.size } action: { containerSize = $0 }
    .onGeometryChange(for: CGFloat.self) { $0.safeAreaInsets.bottom } action: { bottomInset = $0 }
    .navigationBarTitleDisplayMode(.inline)
    .toolbar { toolbar }
    .background(InteractivePopDisabler())
    .onAppear { onScreen = true }
    .onDisappear {
      onScreen = false
      model.stopAll()
    }
    .onChange(of: wantsWarmMic, initial: true) { _, on in app.audio.setWarm(on) }
    .onChange(of: outline == nil) { _, gone in
      if gone { app.path.removeAll() }
    }
    .sheet(item: $noteDraft) { d in
      NoteEditorSheet(draft: d) { text, color in
        if let id = d.noteId, let note = model.note(id) {
          if note.transcript != text { model.setTranscript(note, text) }
          if note.color != color { model.setColor(note, color) }
        } else {
          model.createTextNote(text, color: color)
        }
      }
    }
    .sheet(item: $outlineDraft) { d in
      OutlineEditorSheet(draft: d) { name, emoji in
        app.renameOutline(model.outlineId, name: name, emoji: emoji)
      }
    }
    .sheet(isPresented: $showExport) {
      if let outline {
        ExportSheet(outline: outline) { options in
          share = model.exportItems(outline: outline, options: options)
        }
      }
    }
    .sheet(item: $share) { s in
      ActivityView(share: s).presentationDetents([.medium, .large]).ignoresSafeArea()
    }
    .sheet(item: $moving) { note in
      MoveNoteSheet(excludeOutlineId: model.outlineId) { target in model.move(note, toOutline: target) }
    }
    .alert("Delete note?", isPresented: Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }),
           presenting: pendingDelete) { note in
      Button("delete", role: .destructive) { model.delete(note) }
      Button("cancel", role: .cancel) {}
    } message: { note in
      Text("\"\(note.displayText)\"\nIt cannot be restored")
    }
    .alert("Delete outline?", isPresented: $confirmDeleteOutline) {
      Button("delete", role: .destructive) {
        app.deleteOutline(model.outlineId)
        app.path.removeAll()
      }
      Button("cancel", role: .cancel) {}
    } message: {
      Text("It cannot be restored")
    }
  }

  // MARK: Content

  @ViewBuilder private var content: some View {
    switch app.audio.state {
    case .notLoaded, .notReady:
      Text("setting up...").frame(maxWidth: .infinity, maxHeight: .infinity)
    case .error:
      Text("Audio error. If another app is using the microphone, close it and relaunch this app.")
        .multilineTextAlignment(.center)
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    case .noPermission:
      VStack(spacing: 12) {
        Text("to start recording notes,").font(.work(.title3))
        Button("grant microphone access") {
          Task { await app.audio.requestPermission() }
        }
        .buttonStyle(.borderedProminent)
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
    default:
      if model.notes.isEmpty {
        emptyState
      } else {
        notesList
      }
    }
  }

  private var emptyState: some View {
    VStack(spacing: 8) {
      Text(outline?.emoji ?? defaultEmoji).font(.system(size: 80)).opacity(0.5)
      Text("no notes yet!").font(.work(.title3)).foregroundStyle(Color.mutedText)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .contentShape(Rectangle())
    .contextMenu { addTextNoteButton }
  }

  private var addTextNoteButton: some View {
    Button("add text note", systemImage: "textformat") { newTextNote() }
  }

  private func newTextNote() {
    noteDraft = NoteDraft(noteId: nil, title: "Add Text Note", transcript: "", color: 0)
  }

  private var rowActions: NoteRowActions {
    NoteRowActions(
      edit: { note in
        noteDraft = NoteDraft(noteId: note.id, title: "Edit Note", transcript: note.transcript ?? "",
                              color: note.color ?? 0)
      },
      delete: { pendingDelete = $0 },
      move: { moving = $0 },
      share: { share = model.shareItems(for: $0) })
  }

  private var notesList: some View {
    let visible = model.visibleNotes(showCompleted: app.showCompleted)
    let actions = rowActions
    return ScrollViewReader { proxy in
      List {
        ForEach(visible) { note in
          let depth = model.depth(of: note)
          NoteRow(
            note: note,
            isExpanded: model.currentlyExpandedId == note.id,
            isCurrent: model.currentlyPlayingOrRecordingId == note.id,
            isTranscribing: model.isTranscribing(note),
            isHighlighted: highlightId == note.id,
            model: model,
            actions: actions)
          .swipeToIndent(enabled: model.canIndent(note),
                         onIndent: { model.indent(note) },
                         onOutdent: { model.outdent(note) })
          .id(note.id)
          .listRowInsets(EdgeInsets(top: 3, leading: 10 + 30 * CGFloat(min(depth, 5)), bottom: 3, trailing: 10))
          .listRowBackground(Color.clear)
          .listRowSeparator(.hidden)
        }
        .onMove { model.move(visible: visible, from: $0, to: $1) }

        // Empty space under the notes; long-press it for a text note.
        Color.clear
          .frame(height: RecordButton.barHeight + 40)
          .contentShape(Rectangle())
          .contextMenu { addTextNoteButton }
          .id(Self.bottomId)
          .listRowBackground(Color.clear)
          .listRowSeparator(.hidden)
          .moveDisabled(true)
      }
      .listStyle(.plain)
      .scrollContentBackground(.hidden)
      .defaultScrollAnchor(.bottom)
      .onChange(of: model.scrollToBottomToken) {
        withAnimation(.snappy) { proxy.scrollTo(Self.bottomId, anchor: .bottom) }
      }
      .task {
        guard !didInitialScroll else { return }
        didInitialScroll = true
        try? await Task.sleep(for: .milliseconds(150))
        if let target = scrollTo, model.note(target) != nil {
          model.currentlyExpandedId = target
          withAnimation { proxy.scrollTo(target, anchor: .center) }
          highlightId = target
          try? await Task.sleep(for: .seconds(1.5))
          withAnimation { highlightId = nil }
        } else {
          proxy.scrollTo(Self.bottomId, anchor: .bottom)
        }
      }
    }
  }

  private static let bottomId = "__bottom__"

  // MARK: Toolbar

  @ToolbarContentBuilder private var toolbar: some ToolbarContent {
    ToolbarItem(placement: .principal) {
      Button {
        if let outline {
          outlineDraft = OutlineDraft(outlineId: outline.id, name: outline.name, emoji: outline.emoji,
                                      title: "Edit Outline", confirm: "save", selectAll: false)
        }
      } label: {
        Text("\(outline?.emoji ?? "") \(outline?.name ?? "")")
          .font(.work(size: 18, .semibold, relativeTo: .headline))
          .foregroundStyle(.primary)
          .lineLimit(1)
      }
      .accessibilityHint("rename outline")
    }
    ToolbarItemGroup(placement: .topBarTrailing) {
      if outline?.archived == true {
        Button { app.toggleArchive(model.outlineId) } label: { Image(systemName: "tray.and.arrow.up") }
          .accessibilityLabel("currently archived - unarchive?")
      }
      Menu {
        if app.shouldLocate {
          Button("map", systemImage: "map") { app.path.append(.map(outlineId: model.outlineId)) }
        }
        addTextNoteButton
        Divider()
        Button("rename outline", systemImage: "pencil") {
          if let outline {
            outlineDraft = OutlineDraft(outlineId: outline.id, name: outline.name, emoji: outline.emoji,
                                        title: "Edit Outline", confirm: "save", selectAll: false)
          }
        }
        Button("export outline", systemImage: "square.and.arrow.up") { showExport = true }
        if outline?.archived == true {
          Button("unarchive outline", systemImage: "tray.and.arrow.up") { app.toggleArchive(model.outlineId) }
          Button("delete outline", systemImage: "trash", role: .destructive) { confirmDeleteOutline = true }
        } else {
          Button("archive outline", systemImage: "archivebox") { app.toggleArchive(model.outlineId) }
        }
        if let outline {
          Divider()
          Text("created \(Formatters.timeAgo(outline.dateCreated))")
        }
      } label: {
        Image(systemName: "ellipsis.circle")
      }
      .accessibilityLabel("outline options")
    }
  }
}
