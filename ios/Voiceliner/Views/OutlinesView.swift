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
        VStack {
          Button("create your first outline") {
            draft = newDraft(name: "Inbox", emoji: "📥")
          }
          .font(.title3)
          .buttonStyle(.borderedProminent)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
      } else {
        List {
          ForEach(visibleOutlines) { outline in
            NavigationLink(value: Route.notes(outlineId: outline.id, scrollTo: nil)) {
              OutlineRow(outline: outline)
            }
            .listRowBackground(outline.archived ? Color.gray.opacity(0.1) : nil)
            .contextMenu {
              Button("Rename", systemImage: "pencil") { draft = editDraft(outline) }
              Button(outline.archived ? "Unarchive" : "Archive",
                     systemImage: outline.archived ? "tray.and.arrow.up" : "archivebox") {
                app.toggleArchive(outline.id)
              }
            }
          }
          Color.clear.frame(height: 70).listRowBackground(Color.clear).listRowSeparator(.hidden)
        }
        .listStyle(.plain)
      }
    }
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
          Image(systemName: "plus")
            .font(.title2.weight(.semibold))
            .foregroundStyle(.white)
            .frame(width: 60, height: 60)
            .background(Color.classicPurple, in: Circle())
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

  private func newDraft(name: String? = nil, emoji: String = defaultEmoji) -> OutlineDraft {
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

  var body: some View {
    HStack(spacing: 14) {
      if outline.archived {
        Image(systemName: "archivebox")
          .font(.title3)
          .frame(width: 44, height: 44)
          .foregroundStyle(.secondary)
      } else {
        Text(outline.emoji)
          .font(.system(size: 24))
          .frame(width: 44, height: 44)
          .background(Color.classicPurple.opacity(0.2), in: Circle())
      }
      VStack(alignment: .leading, spacing: 2) {
        Text(outline.name).font(.body)
        Text(Formatters.timeAgo(outline.dateUpdated))
          .font(.subheadline)
          .foregroundStyle(.secondary)
      }
    }
    .padding(.vertical, 4)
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
          }
        } header: {
          Button {
            app.openOutline(group.outline.id)
          } label: {
            HStack {
              Text("\(group.outline.emoji) \(group.outline.name)")
                .font(.headline)
                .foregroundStyle(.primary)
              Spacer()
              Image(systemName: "chevron.right").foregroundStyle(.secondary)
            }
          }
        }
      }
      .listStyle(.plain)
      .scrollDismissesKeyboard(.immediately)
    }
  }
}
