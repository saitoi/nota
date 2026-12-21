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
