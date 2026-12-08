import SwiftUI

struct OutlineDraft: Identifiable {
  let id = UUID()
  var outlineId: String?
  var name: String
  var emoji: String
  var title: String
  var confirm: String
  var selectAll: Bool
}

struct OutlinesView: View {
  @Environment(AppModel.self) private var app
  @State private var query = ""
  @State private var draft: OutlineDraft?

  private var visibleOutlines: [Outline] {
    app.outlines.filter { app.showArchived || !$0.archived }
  }

  var body: some View {
    Group {
      if !query.isEmpty {
        SearchResultsView(query: query)
      } else if app.outlines.isEmpty {
        VStack(spacing: 18) {
          Text("📥").font(.system(size: 72)).opacity(0.6)
          Button {
            draft = newDraft(name: "Inbox", emoji: "📥")
          } label: {
            Text("create your first outline")
              .font(.work(.title3, .medium))
              .foregroundStyle(.white)
              .padding(.horizontal, 24)
              .padding(.vertical, 14)
              .background(Color.classicPurple, in: Capsule())
              .shadow(color: Color(r: 156, g: 104, b: 241, a: 0.45), radius: 14, y: 8)
          }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
      } else {
        List {
          ForEach(visibleOutlines) { outline in
            Button {
              app.openOutline(outline.id)
            } label: {
              OutlineRow(outline: outline, showsChevron: true)
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .card()
                .opacity(outline.archived ? 0.65 : 1)
            }
            .buttonStyle(.plain)
            .listRowInsets(EdgeInsets(top: 5, leading: 16, bottom: 5, trailing: 16))
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
            .contentShape(.contextMenuPreview, RoundedRectangle(cornerRadius: 18, style: .continuous))
            .contextMenu {
              Button("Rename", systemImage: "pencil") { draft = editDraft(outline) }
              Button(outline.archived ? "Unarchive" : "Archive",
                     systemImage: outline.archived ? "tray.and.arrow.up" : "archivebox") {
                app.toggleArchive(outline.id)
              }
            }
          }
          Color.clear.frame(height: 80).listRowBackground(Color.clear).listRowSeparator(.hidden)
        }
        .listStyle(.plain)
        .warmListBackground()
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(Color.appBackground.ignoresSafeArea())
    .safeAreaInset(edge: .top, spacing: 0) { ModelStatusBanner() }
    .animation(.snappy, value: ModelStatus.shared.phase)
    .navigationTitle("Outlines")
    .searchable(text: $query, prompt: "search outlines and notes")
    .autocorrectionDisabled()
    .textInputAutocapitalization(.never)
    .toolbar {
      ToolbarItemGroup(placement: .topBarTrailing) {
        NavigationLink(value: Route.timeline) { Image(systemName: "clock.arrow.circlepath") }
          .accessibilityLabel("timeline")
        NavigationLink(value: Route.settings) { Image(systemName: "gearshape") }
          .accessibilityLabel("settings")
      }
    }
    .overlay(alignment: .bottomTrailing) {
      if query.isEmpty && !app.outlines.isEmpty {
        Button {
          draft = newDraft()
        } label: {
          Image(systemName: "square.and.pencil")
            .font(.title2.weight(.semibold))
            .foregroundStyle(.white)
            .frame(width: 62, height: 62)
            .background(
              LinearGradient(colors: [.classicPurple, .basePurple], startPoint: .topLeading,
                             endPoint: .bottomTrailing), in: Circle())
            .shadow(color: Color(r: 156, g: 104, b: 241, a: 0.5), radius: 15, y: 10)
        }
        .accessibilityLabel("add outline")
        .padding(24)
      }
    }
    .sheet(item: $draft) { d in
      OutlineEditorSheet(draft: d) { name, emoji in
        if let id = d.outlineId {
          app.renameOutline(id, name: name, emoji: emoji)
        } else {
          let o = app.createOutline(name: name, emoji: emoji)
          app.openOutline(o.id)
        }
      }
    }
    .onAppear { app.reloadOutlines() }
  }

  private func newDraft(name: String? = nil, emoji: String = randomEmoji()) -> OutlineDraft {
    OutlineDraft(outlineId: nil, name: name ?? Formatters.shortDate.string(from: Date()), emoji: emoji,
                 title: "Create Outline", confirm: "create", selectAll: true)
  }

  private func editDraft(_ o: Outline) -> OutlineDraft {
    OutlineDraft(outlineId: o.id, name: o.name, emoji: o.emoji, title: "Edit Outline", confirm: "save",
                 selectAll: false)
  }
}

struct OutlineRow: View {
  let outline: Outline
  var showsChevron = false

  var body: some View {
    HStack(spacing: 14) {
      ZStack {
        Circle().fill(Color.classicPurple.opacity(outline.archived ? 0.1 : 0.2))
        if outline.archived {
          Image(systemName: "archivebox").font(.title3).foregroundStyle(Color.mutedText)
        } else {
          Text(outline.emoji).font(.system(size: 24))
        }
      }
      .frame(width: 46, height: 46)
      VStack(alignment: .leading, spacing: 3) {
        Text(outline.name)
          .font(.work(.body, .medium))
          .foregroundStyle(.primary)
          .lineLimit(2)
        Text(Formatters.timeAgo(outline.dateUpdated))
          .font(.work(.subheadline))
          .foregroundStyle(Color.mutedText)
      }
      Spacer(minLength: 0)
      if showsChevron {
        Image(systemName: "chevron.right")
          .font(.footnote.weight(.semibold))
          .foregroundStyle(Color.classicPurple.opacity(0.7))
      }
    }
    .contentShape(Rectangle())
  }
}

struct SearchResultsView: View {
  @Environment(AppModel.self) private var app
  let query: String

  private struct ResultGroup: Identifiable {
    let outline: Outline
    var notes: [Note]
    var id: String { outline.id }
  }

  private var results: [ResultGroup] {
    let notes = app.db.searchNotes(query, uncompleteOnly: !app.showCompleted)
    let outlines = app.db.searchOutlines(query, unarchivedOnly: !app.showArchived)
    var order: [String] = []
    var groups: [String: ResultGroup] = [:]
    for o in outlines {
      groups[o.id] = ResultGroup(outline: o, notes: [])
      order.append(o.id)
    }
    for n in notes {
      if groups[n.outlineId] == nil {
        guard let o = app.outline(n.outlineId) else { continue }
        groups[n.outlineId] = ResultGroup(outline: o, notes: [])
        order.append(n.outlineId)
      }
      groups[n.outlineId]?.notes.append(n)
    }
    return order.compactMap { groups[$0] }.filter { app.showArchived || !$0.outline.archived }
  }

  var body: some View {
    let results = results
    if results.isEmpty {
      ContentUnavailableView.search(text: query)
    } else {
      List(results) { group in
        Section {
          ForEach(group.notes) { note in
            ResultNoteRow(note: note, truncate: false)
              .listRowSeparator(.hidden)
              .listRowBackground(Color.clear)
          }
        } header: {
          Button {
            app.openOutline(group.outline.id)
          } label: {
            HStack {
              Text("\(group.outline.emoji) \(group.outline.name)")
                .font(.work(.headline, .semibold))
                .foregroundStyle(.primary)
              Spacer()
              Image(systemName: "chevron.right").foregroundStyle(Color.classicPurple.opacity(0.7))
            }
          }
        }
      }
      .listStyle(.plain)
      .warmListBackground()
      .scrollDismissesKeyboard(.immediately)
    }
  }
}
