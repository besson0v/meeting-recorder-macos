import SwiftUI

struct MeetingEditor: View {
    @EnvironmentObject private var recorder: RecorderModel
    @Environment(\.dismiss) private var dismiss
    let id: UUID
    @State private var title: String
    @State private var tags: String
    @State private var categoryID: UUID?
    @State private var error: String?

    init(meeting: Meeting) {
        id = meeting.id
        _title = State(initialValue: meeting.title)
        _tags = State(initialValue: meeting.tags.joined(separator: ", "))
        _categoryID = State(initialValue: meeting.categoryID)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Сведения о встрече").font(.headline)
            Form {
                TextField("Название", text: $title)
                TextField("Метки через запятую", text: $tags)
                Picker("Категория", selection: $categoryID) {
                    Text("Без категории").tag(nil as UUID?)
                    ForEach(recorder.categories.sorted { recorder.categories.path(of: $0.id) < recorder.categories.path(of: $1.id) }) { category in
                        Text(recorder.categories.path(of: category.id)).tag(Optional(category.id))
                    }
                }
            }
            if let error { Text(error).foregroundStyle(.red) }
            HStack {
                Spacer()
                Button("Отмена", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Сохранить") { save() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 510)
    }

    private func save() {
        do {
            try recorder.saveMeeting(id: id, title: title, tags: tags, categoryID: categoryID)
            dismiss()
        } catch {
            self.error = error.localizedDescription
        }
    }
}

struct CategoryManager: View {
    @EnvironmentObject private var recorder: RecorderModel
    @Environment(\.dismiss) private var dismiss
    @State private var selected: UUID?
    @State private var name = ""
    @State private var parentID: UUID?
    @State private var error: String?
    @State private var isConfirmingDeletion = false

    init(suggestedParent: UUID?, category: JournalCategory? = nil) {
        _selected = State(initialValue: category?.id)
        _name = State(initialValue: category?.name ?? "")
        _parentID = State(initialValue: category?.parentID ?? suggestedParent)
    }

    private var ordered: [JournalCategory] {
        recorder.categories.sorted { recorder.categories.path(of: $0.id) < recorder.categories.path(of: $1.id) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Категории журнала").font(.headline)
            Form {
                Picker("Категория", selection: $selected) {
                    Text("Новая категория").tag(nil as UUID?)
                    ForEach(ordered) { category in
                        Text(recorder.categories.path(of: category.id)).tag(Optional(category.id))
                    }
                }
                TextField("Название", text: $name)
                Picker("Вложить в", selection: $parentID) {
                    Text("Верхний уровень").tag(nil as UUID?)
                    ForEach(ordered.filter { entry in
                        !recorder.categories.ancestry(of: entry.id).contains { $0.id == selected }
                    }) { category in
                        Text(recorder.categories.path(of: category.id)).tag(Optional(category.id))
                    }
                }
            }
            if let error { Text(error).foregroundStyle(.red) }
            HStack {
                if selected != nil {
                    Button("Удалить", role: .destructive) { isConfirmingDeletion = true }
                }
                Spacer()
                Button("Закрыть") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(selected == nil ? "Создать" : "Сохранить") { save() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 500)
        .onChange(of: selected) { _, current in
            let category = recorder.categories.first { $0.id == current }
            name = category?.name ?? ""
            parentID = category?.parentID
            error = nil
        }
        .confirmationDialog("Удалить категорию?", isPresented: $isConfirmingDeletion, titleVisibility: .visible) {
            Button("Удалить категорию", role: .destructive) { remove() }
            Button("Отмена", role: .cancel) { }
        } message: {
            Text("\(recorder.meetings.filter { $0.categoryID == selected }.count) встреч перейдут в «Без категории».")
        }
    }

    private func save() {
        do {
            let id = selected ?? UUID()
            try recorder.saveCategory(id: id, name: name, parentID: parentID)
            selected = id
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func remove() {
        guard let selected else { return }
        do {
            try recorder.removeCategory(id: selected)
            self.selected = nil
        } catch {
            self.error = error.localizedDescription
        }
    }
}
