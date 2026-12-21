import SwiftUI

/// Escolha de categoria para uma ou várias notas, com a opção de criar uma nova.
struct CategoryPicker: View {
    @EnvironmentObject private var book: Notebook
    let ids: [String]

    private var current: NoteCategory? {
        let values = Set(ids.map { book.notes[$0]?.category })
        return values.count == 1 ? values.first ?? nil : nil
    }

    var body: some View {
        Picker("Categoria", selection: Binding(get: { current }, set: { value in
            for id in ids { book.setCategory(value, of: id) }
        })) {
            Text("Sem categoria").tag(NoteCategory?.none)
            ForEach(book.categories) { category in
                Label(category.label, systemImage: category.symbol).tag(NoteCategory?.some(category))
            }
        }
        Button("Nova categoria…", systemImage: "plus") { book.naming = ids }
    }
}

/// Pede o nome de uma categoria nova e a aplica às notas que pediram.
struct NewCategoryPrompt: ViewModifier {
    @EnvironmentObject private var book: Notebook
    @State private var name = ""

    func body(content: Content) -> some View {
        content.alert("Nova categoria", isPresented: Binding(get: { book.naming != nil }, set: { shown in
            if !shown { Task { @MainActor in book.naming = nil } }
        })) {
            TextField("Nome", text: $name)
            Button("Criar") {
                if let category = book.createCategory(name) {
                    for id in book.naming ?? [] { book.setCategory(category, of: id) }
                }
                name = ""
            }
            Button("Cancelar", role: .cancel) { name = "" }
        } message: {
            Text("Ela aparece no filtro da lista e no menu de cada nota.")
        }
    }
}

/// Lista de categorias: criar e apagar uma ou várias de uma vez.
struct CategoriesView: View {
    @EnvironmentObject private var book: Notebook
    @State private var selection = Set<NoteCategory>()
    @State private var confirming: [NoteCategory]?
    @Environment(\.editMode) private var editMode

    private func count(_ category: NoteCategory) -> Int {
        book.notes.values.filter { !$0.isTrashed && $0.category == category }.count
    }

    var body: some View {
        List(selection: $selection) {
            Section {
                ForEach(book.categories) { category in
                    let fixed = NoteCategory.builtIn.contains(category)
                    HStack {
                        Label(category.label, systemImage: category.symbol)
                        Spacer()
                        Text("\(count(category))").foregroundStyle(.secondary).monospacedDigit()
                    }
                    .tag(category)
                    .selectionDisabled(fixed)
                    .deleteDisabled(fixed)
                }
                .onDelete { offsets in confirming = offsets.map { book.categories[$0] } }
            } footer: {
                Text("Apagar uma categoria não apaga as notas: elas só ficam sem categoria. Tarefas e Registros são fixas.")
            }
        }
        .navigationTitle("Categorias")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) { EditButton() }
            ToolbarItem(placement: .bottomBar) {
                if editMode?.wrappedValue.isEditing == true {
                    Button("Apagar (\(selection.count))", role: .destructive) { confirming = Array(selection) }
                        .disabled(selection.isEmpty)
                } else {
                    Button("Nova categoria", systemImage: "plus") { book.naming = [] }
                }
            }
        }
        .confirmationDialog(title, isPresented: Binding(get: { confirming != nil }, set: { if !$0 { confirming = nil } }),
                            titleVisibility: .visible) {
            Button("Apagar", role: .destructive) {
                let list = confirming ?? []
                let (_, undo) = book.deleteCategories(list)
                book.show(list.count == 1 ? "Categoria \(list[0].label) apagada" : "\(list.count) categorias apagadas", undo: undo)
                selection.removeAll()
                confirming = nil
                withAnimation { editMode?.wrappedValue = .inactive }
            }
        } message: {
            Text("As notas continuam, só ficam sem categoria.")
        }
    }

    private var title: String {
        guard let list = confirming else { return "" }
        return list.count == 1 ? "Apagar a categoria \(list[0].label)?" : "Apagar \(list.count) categorias?"
    }
}
