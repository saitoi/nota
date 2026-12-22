import AVFoundation
import Combine
import SwiftUI

@main
struct NotaApp: App {
    @StateObject private var book = Notebook()

    var body: some Scene {
        WindowGroup {
            Home()
                .environmentObject(book)
                .environmentObject(book.player)
        }
    }
}

/// Barra inferior: botões de vidro, com a borda suave do iOS 26 esfumando a lista por baixo.
private struct BottomBar<Bar: View>: ViewModifier {
    @ViewBuilder let bar: () -> Bar

    func body(content: Content) -> some View {
        content
            .scrollEdgeEffectStyle(.soft, for: .bottom)
            .safeAreaBar(edge: .bottom, spacing: 0) { GlassEffectContainer(spacing: 12) { bar() } }
    }
}

extension Animation {
    /// Ritmo das animações do app inteiro. Para voltar ao anterior, use `.snappy` (0,5 s).
    static let agile = Animation.snappy(duration: 0.25)
}

/// Ícone redondo de vidro da barra inferior; todos têm o mesmo tamanho.
struct BarIcon: View {
    static let size: CGFloat = 52
    let name: String
    var tint: Color?

    var body: some View {
        Image(systemName: name)
            .font(.title3.weight(.medium))
            .foregroundStyle(tint == nil ? Color.primary : Color.white)
            .contentTransition(.symbolEffect(.replace))
            .frame(width: Self.size, height: Self.size)
            .contentShape(.circle)
            .glassEffect(.regular.tint(tint), in: .circle)
            // Sem fundir com os vizinhos: aparece e some no lugar, sem encolher.
            .glassEffectTransition(.materialize)
    }
}

/// Toque nos botões de vidro: o ícone e o círculo reagem juntos, sempre centrados.
struct BarButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.9 : 1)
            .animation(.snappy(duration: 0.15), value: configuration.isPressed)
    }
}

enum Screen: Hashable {
    case edit(String)
    case trash
    case categories
}

struct Home: View {
    @EnvironmentObject private var book: Notebook
    @Environment(\.scenePhase) private var phase
    @Environment(\.openURL) private var openURL
    @Environment(\.calendar) private var calendar
    @Environment(\.timeZone) private var timeZone
    @Environment(\.locale) private var locale
    @EnvironmentObject private var player: Playback
    @State private var path = [Screen]()
    @State private var search = ""
    /// O campo de busca ocupa a barra inferior.
    @State private var searching = false
    @FocusState private var typing: Bool
    @State private var configuring = false
    /// A linha com um botão de arraste aberto.
    @State private var swiped: String?
    /// O texto buscado, aplicado um instante depois da última tecla.
    @State private var query = ""
    /// Notas com as palavras buscadas (nil sem busca) e, no modo híbrido, as ligadas ao assunto.
    @State private var matches: Set<String>?
    @State private var related = [String]()
    /// Notas que o assistente mostrou (nil sem esse filtro).
    @State private var found: Set<String>?
    /// Guardado sem observar: só o painel do assistente se redesenha enquanto ele ouve.
    @State private var assistant = Assistant()
    @State private var talking = false
    @State private var filter: NoteCategory?
    /// Notas marcadas para exportar; nil fora do modo de seleção.
    @State private var selection: Set<String>?
    @State private var exporting = false
    @State private var shared: SharedFile?

    private var capturing: Bool { book.recordingID != nil }
    private var selecting: Bool { selection != nil }
    /// Notas da lista, calculadas uma vez por desenho da tela.
    private struct Shown {
        let notes: [Note]
        let days: [NoteDay]
        /// Na busca híbrida: notas sobre o assunto que não têm as palavras.
        let related: [Note]
        /// Categorias com alguma nota (para o filtro), mais a escolhida.
        let used: [NoteCategory]
    }

    private func shown() -> Shown {
        var notes = [Note]()
        var used = Set<NoteCategory>()
        for note in book.notes.values where !note.isTrashed {
            let digest = book.digest(note)
            if let category = digest.category { used.insert(category) }
            guard filter == nil || digest.category == filter else { continue }
            if let matches, !matches.contains(note.id) { continue }
            if let found, !found.contains(note.id) { continue }
            notes.append(note)
        }
        if let filter { used.insert(filter) }
        let days = NoteDay.grouped(notes, calendar: localCalendar) { book.digest($0).date }
        let extra = matches == nil ? [] : related.compactMap { book.notes[$0] }
            .filter { !$0.isTrashed && (filter == nil || book.digest($0).category == filter) }
        return Shown(notes: notes, days: days, related: extra, used: book.categories.filter(used.contains))
    }
    private var localCalendar: Calendar {
        var value = calendar
        value.timeZone = timeZone
        return value
    }
    private var timeFormat: Date.FormatStyle {
        Date.FormatStyle(date: .omitted, time: .shortened,
                         locale: locale, calendar: localCalendar, timeZone: timeZone)
    }

    var body: some View {
        let shown = shown()
        let notes = shown.notes
        return NavigationStack(path: $path) {
            Group {
                if book.ledger == nil {
                    ContentUnavailableView {
                        Label("Não foi possível abrir suas notas", systemImage: "lock")
                    } actions: {
                        Button("Tentar novamente") { book.open() }
                    }
                } else {
                    list(shown)
                }
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if selecting {
                    ToolbarItem(placement: .topBarLeading) {
                        Button(selection?.count == notes.count ? "Nenhuma" : "Todas") {
                            withAnimation(.agile) {
                                selection = selection?.count == notes.count ? [] : Set(notes.map(\.id))
                            }
                        }
                    }
                    ToolbarItem(placement: .principal) {
                        let count = selection?.count ?? 0
                        Text(count == 0 ? "Selecione notas" : count == 1 ? "1 selecionada" : "\(count) selecionadas")
                            .font(.headline)
                            .monospacedDigit()
                            .contentTransition(.numericText())
                            .animation(.agile, value: count)
                    }
                } else {
                    ToolbarItem(placement: .principal) {
                        Menu {
                            Picker("Categoria", selection: $filter.animation(.agile)) {
                                Text("Todas").tag(NoteCategory?.none)
                                ForEach(shown.used) { category in
                                    Text(category.label).tag(NoteCategory?.some(category))
                                }
                            }
                        } label: {
                            HStack(spacing: 4) {
                                Text(filter?.label ?? "Todas").font(.headline)
                                Image(systemName: "chevron.down").font(.caption.weight(.bold))
                            }
                            .foregroundStyle(.primary)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 6)
                            .contentShape(Capsule())
                        }
                        .accessibilityLabel("Filtrar por categoria")
                    }
                }
            }
            .modifier(BottomBar {
                if book.ledger != nil {
                    if selecting {
                        selectionBar(notes)
                    } else if talking {
                        AssistantPanel(assistant: assistant) { id in
                            if path.last != .edit(id) { path.append(.edit(id)) }
                        } close: {
                            // Fechar encerra a conversa (onDisappear): a próxima começa do zero.
                            withAnimation(.agile) { talking = false }
                        }
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                    } else if searching && !capturing {
                        searchBar.transition(.opacity)
                    } else {
                        controls(notes).transition(.opacity)
                    }
                }
            })
            .navigationDestination(for: Screen.self) { screen in
                switch screen {
                case .edit(let id): Editor(id: id)
                case .trash: TrashView { path.append(.edit($0)) }
                case .categories: CategoriesView()
                }
            }
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            PlayerBar { id in
                if path.last != .edit(id) { path.append(.edit(id)) }
            }
        }
        .animation(.agile, value: player.noteID)
        .sheet(item: $shared) { file in
            ShareSheet(url: file.url).presentationDetents([.medium, .large])
        }
        .sheet(isPresented: $configuring) { SettingsView() }
        .overlay(alignment: .bottom) { ToastView().padding(.bottom, 96) }
        .sheet(item: $book.categorizing) { CategoryPicker(ids: $0.ids) }
        .modifier(NewCategoryPrompt())
        .onChange(of: shown.used) { _, all in
            if let current = filter, !all.contains(current) { filter = nil }
        }
        .task(id: search) {
            // Busca com uma pausa curta entre teclas, para não filtrar tudo a cada letra.
            guard !search.isEmpty else {
                query = ""
                matches = nil
                related = []
                return
            }
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled else { return }
            let found = Set(book.findWords(search).map(\.id))
            query = search
            matches = found
            related = []
            // O assunto (modelo da Apple) só depois de uma pausa maior: não roda a cada letra.
            guard NoteFinder.mode == .hybrid, search.count >= 3 else { return }
            try? await Task.sleep(for: .milliseconds(450))
            guard !Task.isCancelled else { return }
            let extra = await book.findRelated(search, excluding: found)
            guard !Task.isCancelled else { return }
            withAnimation(.agile) { related = extra.map(\.id) }
        }
        #if DEBUG
        .task {
            // Só em testes: abre uma nota fictícia pelo título, para conferências visuais automatizadas.
            if let title = ProcessInfo.processInfo.environment["NOTA_TEST_OPEN"], path.isEmpty,
               let note = book.notes.values.first(where: { $0.title == title }) {
                path.append(.edit(note.id))
            }
        }
        #endif
        .onChange(of: phase, initial: true) { _, new in
            if new == .active { book.foreground() }
            if new == .background { book.background() }
        }
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification)) { event in
            if let value = event.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
               AVAudioSession.InterruptionType(rawValue: value) == .began {
                book.stop(interruption: "A gravação foi interrompida.")
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.routeChangeNotification)) { event in
            if let value = event.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt,
               AVAudioSession.RouteChangeReason(rawValue: value) == .oldDeviceUnavailable {
                book.stop(interruption: "O microfone foi desconectado.")
            }
        }
        .alert("Permita o uso do microfone", isPresented: $book.permissionDenied) {
            Button("Abrir Ajustes") {
                if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
            }
            Button("Agora não", role: .cancel) {}
        } message: {
            Text("A transcrição acontece no aparelho. Você pode continuar escrevendo pelo teclado.")
        }
        // Com os Ajustes abertos, é a aba deles que mostra o aviso.
        .modifier(BookAlert(active: !configuring))
    }

    /// "Hoje", "Ontem" ou a data por extenso (sem o ano quando é o ano corrente).
    private func dayName(_ day: Date) -> String {
        if localCalendar.isDateInToday(day) { return "Hoje" }
        if localCalendar.isDateInYesterday(day) { return "Ontem" }
        var style = Date.FormatStyle(locale: locale, calendar: localCalendar, timeZone: timeZone)
            .weekday(.wide).day().month(.wide)
        if !localCalendar.isDate(day, equalTo: Date(), toGranularity: .year) { style = style.year() }
        return day.formatted(style)
    }

    // MARK: Lista

    private func list(_ shown: Shown) -> some View {
        let days = shown.days
        return ScrollViewReader { proxy in
            List {
                if let found {
                    Button {
                        withAnimation(.agile) { self.found = nil }
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "sparkles")
                            Text(found.count == 1 ? "1 nota do assistente" : "\(found.count) notas do assistente")
                            Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                        }
                        .font(.subheadline.weight(.medium))
                        .padding(.horizontal, 14).padding(.vertical, 8)
                        .glassEffect(.regular.interactive(), in: .capsule)
                    }
                    .buttonStyle(.plain)
                    .frame(maxWidth: .infinity)
                    .listRowSeparator(.hidden)
                    .accessibilityLabel("Mostrar todas as notas")
                    .accessibilityHint("Tira o filtro do assistente")
                }
                ForEach(days) { day in
                    Section {
                        ForEach(day.notes) { note in
                            row(note)
                        }
                    } header: {
                        Text(dayName(day.id))
                            .font(.headline).foregroundStyle(.primary)
                            .padding(.top, 6)
                        .textCase(nil)
                        .accessibilityElement(children: .combine)
                        .accessibilityAddTraits(.isHeader)
                    }
                }
                if !shown.related.isEmpty {
                    Section {
                        ForEach(shown.related) { note in row(note) }
                    } header: {
                        Label("Sobre o assunto", systemImage: "sparkles")
                            .font(.headline).foregroundStyle(.primary)
                            .padding(.top, 6)
                            .textCase(nil)
                            .accessibilityAddTraits(.isHeader)
                    }
                }
            }
            .listStyle(.plain)
            .scrollDismissesKeyboard(.interactively)
            .onScrollPhaseChange { _, new in if new != .idle { swiped = nil } }
            .animation(.agile, value: days.flatMap { $0.notes.map(\.id) })
            .onChange(of: book.recordingID) { _, id in
                // A nota que começou a ser gravada aparece no topo da lista.
                guard let id else { return }
                withAnimation(.agile) { proxy.scrollTo(id, anchor: .top) }
            }
            .overlay {
                if shown.notes.isEmpty && shown.related.isEmpty && !query.isEmpty {
                    ContentUnavailableView.search(text: query)
                }
            }
        }
    }

    private func noteRow(_ note: Note) -> NoteRow {
        let digest = book.digest(note)
        return NoteRow(note: note, digest: digest, time: digest.date.formatted(timeFormat),
                complete: digest.completable && selection == nil ? {
                    withAnimation(.agile) { book.setCompleted(!digest.completed, of: note.id) }
                } : nil,
                recordingSince: book.recordingID == note.id ? book.started : nil,
                reviewing: book.reviewing.contains(note.id) || book.adding.contains(note.id),
                summarizing: book.summarizing.contains(note.id))
    }

    @ViewBuilder
    private func row(_ note: Note) -> some View {
        if let selection {
            let chosen = selection.contains(note.id)
            Button {
                withAnimation(.agile) {
                    if chosen { self.selection?.remove(note.id) } else { self.selection?.insert(note.id) }
                }
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: chosen ? "checkmark.circle.fill" : "circle")
                        .font(.title3)
                        .foregroundStyle(chosen ? Color.accentColor : Color.secondary)
                        .contentTransition(.symbolEffect(.replace))
                    noteRow(note)
                }
            }
            .buttonStyle(.plain)
            .id(note.id)
            .accessibilityAddTraits(chosen ? .isSelected : [])
        } else {
            let done = book.digest(note).completed
            SwipeRow(id: note.id, open: $swiped,
                     leading: SwipeAction(label: done ? "Reabrir" : "Concluir",
                                          symbol: done ? "arrow.uturn.backward" : "checkmark", color: .accentColor) {
                         withAnimation(.agile) { book.setCompleted(!done, of: note.id) }
                     },
                     trailing: book.recordingID == note.id ? nil :
                        SwipeAction(label: "Excluir", symbol: "trash", color: .red) {
                            withAnimation(.agile) { book.trashOffering([note.id]) }
                        }) {
                path.append(.edit(note.id))
            } content: {
                noteRow(note)
            }
                .id(note.id)
                .contextMenu {
                    completeButton(note)
                    Button("Selecionar", systemImage: "checkmark.circle") {
                        withAnimation(.agile) { selection = [note.id] }
                    }
                    Button("Exportar", systemImage: "square.and.arrow.up") { export([note.id]) }
                    Button("Categoria", systemImage: "tag") { book.categorizing = CategoryChoice(ids: [note.id]) }
                    trashButton(note)
                }
        }
    }

    private func completeButton(_ note: Note) -> some View {
        let done = book.digest(note).completed
        return Button {
            withAnimation(.agile) { book.setCompleted(!done, of: note.id) }
        } label: {
            Label(done ? "Reabrir" : "Concluir", systemImage: done ? "arrow.uturn.backward" : "checkmark")
        }
        .tint(.accentColor)
    }

    private func export(_ ids: [String]) {
        guard !exporting, let ledger = book.ledger else { return }
        let items = ids.compactMap { id in book.notes[id].map { Exporter.item($0, folder: ledger.audioDirectory(id)) } }
            .sorted { $0.date < $1.date }
        guard !items.isEmpty else { return }
        exporting = true
        Task {
            defer { exporting = false }
            do {
                let url = try await Task.detached(priority: .userInitiated) { try Exporter.archive(items) }.value
                withAnimation(.agile) { selection = nil }
                shared = SharedFile(url: url)
            } catch {
                book.alert = "Não foi possível exportar as notas."
            }
        }
    }

    private func selectionBar(_ notes: [Note]) -> some View {
        let chosen = Array(selection ?? [])
        return HStack(spacing: 12) {
            Button {
                withAnimation(.agile) { selection = nil }
            } label: {
                BarIcon(name: "xmark")
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Cancelar seleção")
            Spacer(minLength: 0)
            Menu {
                Button("Categoria", systemImage: "tag") { book.categorizing = CategoryChoice(ids: chosen) }
                Button("Exportar em ZIP", systemImage: "square.and.arrow.up") { export(chosen) }
            } label: {
                if exporting {
                    ProgressView()
                        .frame(width: BarIcon.size, height: BarIcon.size)
                        .glassEffect(.regular, in: .circle)
                } else {
                    BarIcon(name: "ellipsis")
                }
            }
            .buttonStyle(.plain)
            .disabled(chosen.isEmpty || exporting)
            .accessibilityLabel("Mais ações com as selecionadas")
            Button(role: .destructive) {
                withAnimation(.agile) {
                    book.trashOffering(chosen)
                    selection = nil
                }
            } label: {
                BarIcon(name: "trash", tint: .red)
            }
            .buttonStyle(.plain)
            .disabled(chosen.isEmpty)
            .accessibilityLabel("Excluir as selecionadas")
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
        .transition(.move(edge: .bottom).combined(with: .opacity))
    }

    private func trashButton(_ note: Note) -> some View {
        Button(role: .destructive) {
            withAnimation(.agile) { book.trashOffering([note.id]) }
        } label: {
            Label("Excluir", systemImage: "trash")
        }
        .disabled(book.recordingID == note.id)
    }

    // MARK: Barra inferior

    /// Opções e busca, lado a lado na mesma cápsula.
    private func tools(_ notes: [Note]) -> some View {
        HStack(spacing: 0) {
            Menu {
                Button("Nova nota de texto", systemImage: "square.and.pencil") {
                    if let id = book.newText() {
                        endSearch()
                        path.append(.edit(id))
                    }
                }
                Button("Selecionar notas", systemImage: "checkmark.circle") {
                    withAnimation(.agile) { selection = [] }
                }.disabled(notes.isEmpty)
                if book.settings.enabled {
                    Button("Sincronizar agora", systemImage: "arrow.triangle.2.circlepath") {
                        book.sync(manual: true)
                    }.disabled(book.syncing)
                }
                Button("Categorias", systemImage: "tag") { path.append(.categories) }
                if book.notes.values.contains(where: { $0.isTrashed }) {
                    Button("Excluídas", systemImage: "trash") { path.append(.trash) }
                }
            } label: {
                toolIcon("ellipsis")
            }
            .menuOrder(.fixed)
            .accessibilityLabel("Opções")
            Button {
                withAnimation(.agile) { searching = true }
            } label: {
                toolIcon("magnifyingglass")
            }
            .accessibilityLabel("Buscar notas")
        }
        .buttonStyle(BarButtonStyle())
        .glassEffect(.regular, in: .capsule)
        .glassEffectTransition(.materialize)
        // Sem esmaecer enquanto o microfone abre: a barra troca de uma vez só.
        .allowsHitTesting(!book.requestingMic)
    }

    private func toolIcon(_ name: String) -> some View {
        Image(systemName: name)
            .font(.title3.weight(.medium))
            .foregroundStyle(Color.primary)
            .frame(width: BarIcon.size, height: BarIcon.size)
            .contentShape(.rect)
    }

    private var searchBar: some View {
        HStack(spacing: 12) {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass").font(.title3).accessibilityHidden(true)
                TextField("Buscar notas", text: $search)
                    .focused($typing)
                    .submitLabel(.search)
                    .autocorrectionDisabled()
                if !search.isEmpty {
                    Button {
                        search = ""
                        typing = true
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                            .frame(width: 32, height: BarIcon.size)
                            .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Limpar busca")
                }
            }
            .padding(.leading, 16)
            .padding(.trailing, 10)
            .frame(height: BarIcon.size)
            .contentShape(.capsule)
            .onTapGesture { typing = true }
            .glassEffect(.regular.interactive(), in: .capsule)
            Button {
                withAnimation(.agile) { endSearch() }
            } label: {
                BarIcon(name: "xmark")
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Fechar busca")
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
        // Voltando de uma nota aberta pela busca, o teclado não reaparece.
        .onAppear { if search.isEmpty { typing = true } }
    }

    private func endSearch() {
        search = ""
        typing = false
        searching = false
    }

    private func controls(_ notes: [Note]) -> some View {
        HStack(spacing: 12) {
            // Um botão só: a engrenagem vira lixeira no mesmo lugar.
            Button {
                if capturing {
                    withAnimation(.agile) { book.stop(cancel: true) }
                } else {
                    configuring = true
                }
            } label: {
                BarIcon(name: capturing ? "trash" : "gear")
            }
            .buttonStyle(BarButtonStyle())
            .accessibilityLabel(capturing ? "Descartar gravação" : "Ajustes")
            .accessibilityHint(capturing ? "Move a gravação para Excluídas." : "")
            Spacer(minLength: 0)
            if capturing {
                Text(book.started, style: .timer)
                    .font(.body.monospacedDigit().weight(.medium))
                    .foregroundStyle(.red)
                    .fixedSize()
                    .accessibilityLabel("Tempo de gravação")
                    .transition(.opacity)
                    .onReceive(Timer.publish(every: 1, on: .main, in: .common).autoconnect()) { _ in
                        book.checkRecording()
                    }
            } else {
                tools(notes)
                    .transition(.opacity)
                Button {
                    assistant.book = book
                    assistant.present = { ids in
                        withAnimation(.agile) {
                            endSearch()
                            filter = nil
                            found = Set(ids)
                        }
                    }
                    withAnimation(.agile) { talking = true }
                } label: {
                    BarIcon(name: "sparkles")
                }
                .buttonStyle(BarButtonStyle())
                .accessibilityLabel("Assistente")
                .transition(.opacity)
            }
            Button {
                if capturing {
                    withAnimation(.agile) { book.stop() }
                } else {
                    endSearch()
                    Task { await book.begin() }
                }
            } label: {
                BarIcon(name: capturing ? "stop.fill" : "mic.fill", tint: capturing ? .red : .accentColor)
            }
            .buttonStyle(BarButtonStyle())
            .allowsHitTesting(!book.requestingMic)
            .sensoryFeedback(.impact(weight: .medium), trigger: capturing)
            .accessibilityLabel(capturing ? "Parar" : "Gravar nota de voz")
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
        .animation(.agile, value: capturing)
    }
}

/// Mensagem breve, com desfazer quando dá. Aparece na lista e na aba de Ajustes.
struct ToastView: View {
    @EnvironmentObject private var book: Notebook

    var body: some View {
        Group {
            if let message = book.toast {
                HStack(spacing: 14) {
                    Text(message.text).font(.subheadline)
                    if let undo = message.undo {
                        Button("Desfazer") {
                            withAnimation(.agile) { undo() }
                            book.dismissToast()
                        }
                        .font(.subheadline.weight(.semibold))
                        .tint(.accentColor)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .glassEffect(.regular.interactive(), in: .capsule)
                .transition(.move(edge: .bottom).combined(with: .opacity))
                .accessibilityAddTraits(.updatesFrequently)
            }
        }
        .animation(.agile, value: book.toast)
    }
}

/// O aviso de erro do caderno, na tela que estiver à frente.
struct BookAlert: ViewModifier {
    @EnvironmentObject private var book: Notebook
    var active = true

    func body(content: Content) -> some View {
        content.alert("Não foi possível concluir",
                      isPresented: Binding(get: { active && book.alert != nil },
                                           set: { if !$0 && active { book.alert = nil } })) {
            Button("OK", role: .cancel) { book.alert = nil }
        } message: {
            Text(book.alert ?? "")
        }
    }
}

private struct NoteRow: View {
    let note: Note
    let digest: NoteDigest
    var time: String?
    /// Nas notas com algo a concluir: um círculo à direita conclui ou reabre direto na lista.
    var complete: (() -> Void)?
    let recordingSince: Date?
    let reviewing: Bool
    let summarizing: Bool

    private var state: String? {
        switch note.voice?.state {
        case .recording: return recordingSince == nil ? "Gravação interrompida" : nil
        case .processing: return "Transcrevendo…"
        case .failed, .interrupted: return "Confira a gravação"
        default: break
        }
        if summarizing { return "Resumindo…" }
        if reviewing { return "Revisando…" }
        if note.conflict != nil { return "Conflito para comparar" }
        if note.summary != nil { return "Resumo para conferir" }
        if note.review != nil { return "Revisão disponível" }
        return nil
    }

    var body: some View {
        HStack(spacing: 6) {
            content
            if let complete, recordingSince == nil {
                Button(action: complete) {
                    Image(systemName: digest.completed ? "checkmark.circle.fill" : "circle")
                        .font(.title3)
                        .foregroundStyle(digest.completed ? Color.accentColor : Color.secondary)
                        .contentTransition(.symbolEffect(.replace))
                        .frame(width: 44, height: 44)
                        .contentShape(.rect)
                }
                .buttonStyle(.borderless)
                .padding(.trailing, -10)
                .sensoryFeedback(.success, trigger: digest.completed) { _, done in done }
                .accessibilityLabel(digest.completed ? "Reabrir \(digest.heading)" : "Concluir \(digest.heading)")
            }
        }
        .animation(.agile, value: recordingSince)
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 3) {
            if let since = recordingSince {
                HStack(spacing: 8) {
                    Image(systemName: "waveform")
                        .symbolEffect(.variableColor.iterative, options: .repeating)
                        .foregroundStyle(.red)
                    Text("Gravando").font(.headline)
                    Text(since, style: .timer).font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
                }
                .transition(.opacity)
            } else {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(verbatim: digest.heading).font(.headline).lineLimit(1)
                        .strikethrough(digest.completed)
                        .foregroundStyle(digest.completed ? .secondary : .primary)
                    Spacer(minLength: 4)
                    if let time {
                        Text(time).font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
                    }
                }
                if let gist = digest.gist {
                    Text(verbatim: gist).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            if let state {
                Text(state).font(.footnote).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 4)
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

private struct TrashView: View {
    @EnvironmentObject private var book: Notebook
    let open: (String) -> Void
    @State private var swiped: String?

    var body: some View {
        List(book.notes.values.filter { $0.isTrashed }.sorted { $0.modified > $1.modified }) { note in
            SwipeRow(id: note.id, open: $swiped,
                     trailing: SwipeAction(label: "Restaurar", symbol: "arrow.uturn.backward", color: .accentColor) {
                         withAnimation(.agile) { book.edit(note.id) { $0.deleted = false } }
                     }) {
                open(note.id)
            } content: {
                NoteRow(note: note, digest: book.digest(note),
                        time: book.digest(note).date.formatted(date: .abbreviated, time: .shortened),
                        recordingSince: nil, reviewing: false, summarizing: false)
            }
        }
        .listStyle(.plain)
        .navigationTitle("Excluídas")
        .navigationBarTitleDisplayMode(.inline)
        .overlay {
            if !book.notes.values.contains(where: { $0.isTrashed }) {
                ContentUnavailableView("Nenhuma nota excluída", systemImage: "trash")
            }
        }
    }
}

/// Barra no topo enquanto um áudio toca: título, progresso (arraste para avançar) e parar.
/// Some sozinha quando o áudio chega ao fim.
private struct PlayerBar: View {
    @EnvironmentObject private var player: Playback
    let open: (String) -> Void

    private func clock(_ seconds: TimeInterval) -> String {
        let value = max(0, Int(seconds.rounded()))
        return String(format: "%d:%02d", value / 60, value % 60)
    }

    var body: some View {
        if let id = player.noteID {
            TimelineView(.periodic(from: .now, by: 0.25)) { _ in
                let fraction = player.duration > 0 ? min(1, player.elapsed / player.duration) : 0
                VStack(spacing: 6) {
                    HStack(spacing: 10) {
                        Button { player.toggle() } label: {
                            Image(systemName: player.playing ? "pause.fill" : "play.fill")
                                .font(.body.weight(.semibold))
                                .contentTransition(.symbolEffect(.replace))
                                .frame(width: 32, height: 32)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(player.playing ? "Pausar" : "Continuar")
                        Button { open(id) } label: {
                            Text(verbatim: player.title.isEmpty ? "Nota de voz" : player.title)
                                .font(.subheadline.weight(.semibold))
                                .lineLimit(1)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .buttonStyle(.plain)
                        .accessibilityHint("Abre a nota.")
                        Text(clock(player.duration - player.elapsed))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                        Button { withAnimation(.agile) { player.stop() } } label: {
                            Image(systemName: "xmark")
                                .font(.footnote.weight(.bold))
                                .frame(width: 32, height: 32)
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(.secondary)
                        .accessibilityLabel("Parar áudio")
                    }
                    GeometryReader { geometry in
                        ZStack(alignment: .leading) {
                            Capsule().fill(.quaternary)
                            Capsule().fill(Color.accentColor)
                                .frame(width: max(4, geometry.size.width * fraction))
                        }
                        .contentShape(Rectangle().inset(by: -10))
                        .gesture(DragGesture(minimumDistance: 0).onEnded { value in
                            player.seek(to: value.location.x / max(1, geometry.size.width))
                        })
                    }
                    .frame(height: 4)
                    .accessibilityElement()
                    .accessibilityLabel("Progresso")
                    .accessibilityValue("\(Int(fraction * 100)) por cento")
                    .accessibilityAdjustableAction { direction in
                        let step = 10 / max(1, player.duration)
                        player.seek(to: fraction + (direction == .increment ? step : -step))
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .glassEffect(.regular, in: .rect(cornerRadius: 20))
                .padding(.horizontal, 12)
                .padding(.bottom, 4)
            }
            .transition(.move(edge: .top).combined(with: .opacity))
        }
    }
}
