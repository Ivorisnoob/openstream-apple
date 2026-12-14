import OpenStreamCore
import SwiftUI

/// One of the viewer's own lists, newest addition first.
struct UserListView: View {
    let id: UUID
    @Environment(AppModel.self) private var app
    @State private var confirmsDelete = false

    var body: some View {
        let list = app.library.list(id)
        Group {
            if let list, !list.titles.isEmpty {
                ScrollView {
                    PosterGrid(items: list.titles) { title in
                        TitleLink(title: title, list: id) { PosterCard(title: title, showsCaption: true) }
                    }
                    .padding(.vertical, 24)
                }
            } else {
                ContentUnavailableView("Nothing in This List Yet", systemImage: "list.bullet.rectangle",
                                       description: Text("Add films and series with Add to List in their menus."))
            }
        }
        .navigationTitle(list?.name ?? "List")
        .navigationSubtitle(list.map { $0.titles.count == 1 ? "1 title" : "\($0.titles.count) titles" } ?? "")
        .toolbar {
            ToolbarItem {
                Menu("List", systemImage: "ellipsis") {
                    Button("Rename…") { if let list { app.listNaming = .rename(list) } }
                    Button("Delete List…", role: .destructive) { confirmsDelete = true }
                }
                .disabled(list == nil)
            }
        }
        .confirmationDialog("Delete “\(list?.name ?? "")”?", isPresented: $confirmsDelete) {
            Button("Delete List", role: .destructive) { app.deleteList(id) }
        } message: {
            Text("The titles in it stay wherever else you've saved them.")
        }
    }
}

/// Names a new list or renames one, as a small sheet over the window.
struct ListNameSheet: View {
    let naming: ListNaming
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(isNew ? "New List" : "Rename List")
                .font(.headline)
            TextField("Name", text: $name, prompt: Text("Untitled List"))
                .textFieldStyle(.roundedBorder)
                .labelsHidden()
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(isNew ? "Create" : "Rename", action: save)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 340)
        .onAppear {
            if case .rename(let list) = naming { name = list.name }
        }
    }

    private var isNew: Bool {
        if case .new = naming { true } else { false }
    }

    private func save() {
        switch naming {
        case .new(let title):
            let list = app.library.createList(named: name, with: title)
            // A list made from a title's menu stays where the viewer was; File → New List opens it.
            if title == nil { app.select(.userList(list.id)) }
        case .rename(let list):
            app.library.renameList(list.id, to: name)
        }
        dismiss()
    }
}
