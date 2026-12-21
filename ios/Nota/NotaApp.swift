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

enum Screen: Hashable {
    case edit(String)
    case settings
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
    /// Busca ativa (campo focado) e se a barra de busca deve existir mesmo com poucas notas.
    @State private var searching = false
    @FocusState private var searchFocus: Bool
    @State private var searchForced = false
    /// Puxar a lista para baixo além do topo (como para atualizar) arma a busca, que abre quando o dedo solta.
    @State private var pullArmed = false
    @State private var scrollPhase = ScrollPhase.idle
    @StateObject private var assistant = Assistant()
    @State private var talking = false
    @State private var filter: NoteCategory?
    /// Notas marcadas para exportar; nil fora do modo de seleção.
    @State private var selection: Set<String>?
    @State private var exporting = false
    @State private var shared: SharedFile?

    private var capturing: Bool { book.recordingID != nil }
    private var selecting: Bool { selection != nil }
    private var visible: [Note] { book.notes.values.filter { !$0.isTrashed } }
    private var notes: [Note] {
        visible.filter {
            (filter == nil || $0.category == filter) &&
            (search.isEmpty || $0.title.localizedStandardContains(search)
             || $0.body.localizedStandardContains(search))
        }
    }
    private var categorized: Bool { visible.contains { $0.category != nil } }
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
        NavigationStack(path: $path) {
            Group {
                if book.ledger == nil {
                    ContentUnavailableView {
                        Label("Banco indisponível", systemImage: "lock")
                    } actions: {
                        Button("Tentar novamente") { book.open() }
                    }
                } else if notes.count > 4 || !search.isEmpty || searchForced {
                    list.searchable(text: $search, isPresented: $searching,
                                    placement: .navigationBarDrawer(displayMode: .automatic),
                                    prompt: "Buscar notas")
                        .searchFocused($searchFocus)
                } else {
                    list
                }
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if selecting {
                    ToolbarItem(placement: .topBarLeading) {
                        Button(selection?.count == notes.count ? "Nenhuma" : "Todas") {
                            withAnimation(.snappy) {
                                selection = selection?.count == notes.count ? [] : Set(notes.map(\.id))
                            }
                        }
                    }
                } else if categorized {
                    ToolbarItem(placement: .principal) {
                        Menu {
                            Picker("Categoria", selection: $filter.animation(.snappy)) {
                                Label("Todas", systemImage: "tray.full").tag(NoteCategory?.none)
                                ForEach(book.categories) { category in
                                    Label(category.label, systemImage: category.symbol).tag(NoteCategory?.some(category))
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
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if book.ledger != nil {
                    if selecting {
                        selectionBar
                    } else if talking {
                        AssistantPanel(assistant: assistant) { id in
                            if path.last != .edit(id) { path.append(.edit(id)) }
                        } close: {
                            // Fechar encerra a conversa (onDisappear): a próxima começa do zero.
                            withAnimation(.snappy) { talking = false }
                        }
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                    } else {
                        controls.transition(.opacity)
                    }
                }
            }
            .navigationDestination(for: Screen.self) { screen in
                switch screen {
                case .edit(let id): Editor(id: id)
                case .settings: SettingsView()
                case .trash: TrashView()
                case .categories: CategoriesView()
                }
            }
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            PlayerBar { id in
                if path.last != .edit(id) { path.append(.edit(id)) }
            }
        }
        .animation(.snappy, value: player.noteID)
        .sheet(item: $shared) { file in
            ShareSheet(url: file.url).presentationDetents([.medium, .large])
        }
        .overlay(alignment: .bottom) { toast }
        .modifier(NewCategoryPrompt())
        .onChange(of: book.categories) { _, all in
            if let current = filter, !all.contains(current) { filter = nil }
        }
        .onChange(of: searching) { _, active in
            if !active && search.isEmpty { searchForced = false }
        }
        .animation(.snappy, value: book.toast)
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
        .alert("Nota", isPresented: Binding(get: { book.alert != nil }, set: { if !$0 { book.alert = nil } })) {
            Button("OK", role: .cancel) { book.alert = nil }
        } message: {
            Text(book.alert ?? "")
        }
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

    private var list: some View {
        let days = NoteDay.grouped(notes, calendar: localCalendar)
        return ScrollViewReader { proxy in
            List {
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
            }
            .listStyle(.plain)
            .scrollDismissesKeyboard(.interactively)
            .onScrollGeometryChange(for: CGFloat.self) { geometry in
                // Quanto a lista foi puxada para baixo além do topo (o gesto de atualizar).
                -(geometry.contentOffset.y + geometry.contentInsets.top)
            } action: { _, pull in
                guard scrollPhase == .interacting else { return }
                if pull < 35 { pullArmed = false }
                if pull > 60, !selecting, !searching, book.ledger != nil { pullArmed = true }
            }
            .onScrollPhaseChange { old, new in
                scrollPhase = new
                if old == .interacting, new != .interacting, pullArmed {
                    pullArmed = false
                    openSearch()
                }
            }
            .sensoryFeedback(.impact(weight: .light), trigger: pullArmed) { _, armed in armed }
            .animation(.snappy, value: days.flatMap { $0.notes.map(\.id) })
            .onChange(of: book.recordingID) { _, id in
                // A nota que começou a ser gravada aparece no topo da lista.
                guard let id else { return }
                withAnimation(.snappy) { proxy.scrollTo(id, anchor: .top) }
            }
            .overlay {
                if notes.isEmpty && !search.isEmpty {
                    ContentUnavailableView.search(text: search)
                }
            }
        }
    }

    private func openSearch() {
        searchForced = true
        Task { @MainActor in
            // Espera a lista voltar do repique antes de focar o campo.
            try? await Task.sleep(for: .milliseconds(250))
            withAnimation(.snappy) { searching = true }
            searchFocus = true
        }
    }

    private func noteRow(_ note: Note) -> NoteRow {
        NoteRow(note: note, time: note.date.formatted(timeFormat),
                recordingSince: book.recordingID == note.id ? book.started : nil,
                reviewing: book.reviewing.contains(note.id) || book.adding.contains(note.id),
                summarizing: book.summarizing.contains(note.id))
    }

    @ViewBuilder
    private func row(_ note: Note) -> some View {
        if let selection {
            let chosen = selection.contains(note.id)
            Button {
                withAnimation(.snappy) {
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
            NavigationLink(value: Screen.edit(note.id)) { noteRow(note) }
                .navigationLinkIndicatorVisibility(.hidden)
                .id(note.id)
                .swipeActions(edge: .leading, allowsFullSwipe: true) {
                    if note.category == .tarefa { completeButton(note) } else { trashButton(note) }
                }
                .swipeActions(edge: .trailing, allowsFullSwipe: true) { trashButton(note) }
                .contextMenu {
                    if note.category == .tarefa { completeButton(note) }
                    Button("Selecionar", systemImage: "checkmark.circle") {
                        withAnimation(.snappy) { selection = [note.id] }
                    }
                    Button("Exportar", systemImage: "square.and.arrow.up") { export([note.id]) }
                    Menu("Categoria", systemImage: "tag") { CategoryPicker(ids: [note.id]) }
                    trashButton(note)
                }
        }
    }

    private func completeButton(_ note: Note) -> some View {
        Button {
            withAnimation(.snappy) { book.setCompleted(!note.isCompleted, of: note.id) }
        } label: {
            Label(note.isCompleted ? "Reabrir" : "Concluir",
                  systemImage: note.isCompleted ? "arrow.uturn.backward" : "checkmark")
        }
        .tint(.green)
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
                withAnimation(.snappy) { selection = nil }
                shared = SharedFile(url: url)
            } catch {
                book.alert = "Não foi possível exportar as notas."
            }
        }
    }

    private var selectionBar: some View {
        HStack(spacing: 12) {
            Button {
                withAnimation(.snappy) { selection = nil }
            } label: {
                Image(systemName: "xmark")
                    .font(.title3.weight(.semibold))
                    .frame(width: 50, height: 50)
            }
            .buttonStyle(.glass)
            .buttonBorderShape(.circle)
            .foregroundStyle(.primary)
            .accessibilityLabel("Cancelar seleção")
            Spacer(minLength: 0)
            Text(selection?.isEmpty == false ? "\(selection?.count ?? 0) selecionada(s)" : "Toque nas notas")
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.secondary)
                .contentTransition(.numericText())
            Spacer(minLength: 0)
            Menu {
                CategoryPicker(ids: Array(selection ?? []))
            } label: {
                Image(systemName: "tag")
                    .font(.title3.weight(.semibold))
                    .frame(width: 50, height: 50)
            }
            .buttonStyle(.glass)
            .buttonBorderShape(.circle)
            .foregroundStyle(.primary)
            .disabled(selection?.isEmpty != false)
            .accessibilityLabel("Categoria das selecionadas")
            Button {
                export(Array(selection ?? []))
            } label: {
                Group {
                    if exporting { ProgressView() } else { Image(systemName: "square.and.arrow.up").font(.title2) }
                }
                .frame(width: 58, height: 58)
            }
            .buttonStyle(.glassProminent)
            .buttonBorderShape(.circle)
            .disabled(selection?.isEmpty != false || exporting)
            .accessibilityLabel("Exportar em ZIP")
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
        .transition(.move(edge: .bottom).combined(with: .opacity))
    }

    private func trashButton(_ note: Note) -> some View {
        Button(role: .destructive) {
            withAnimation(.snappy) { book.trash(note.id) }
        } label: {
            Label("Excluir", systemImage: "trash")
        }
        .disabled(book.recordingID == note.id)
    }

    // MARK: Barra inferior

    private var options: some View {
        Menu {
            Button("Selecionar notas", systemImage: "checkmark.circle") {
                withAnimation(.snappy) { selection = [] }
            }.disabled(notes.isEmpty)
            Button("Sincronizar agora", systemImage: "arrow.triangle.2.circlepath") {
                if book.settings.enabled { book.sync(manual: true) }
                else { path.append(.settings) }
            }.disabled(book.syncing)
            Button("Categorias", systemImage: "tag") { path.append(.categories) }
            if book.notes.values.contains(where: { $0.isTrashed }) {
                Button("Excluídas", systemImage: "trash") { path.append(.trash) }
            }
            Button("Ajustes", systemImage: "gear") { path.append(.settings) }
        } label: {
            Image(systemName: "ellipsis")
                .font(.title3.weight(.semibold))
                .frame(width: 50, height: 50)
        }
        .buttonStyle(.glass)
        .buttonBorderShape(.circle)
        .foregroundStyle(.primary)
        .accessibilityLabel("Opções")
        .disabled(book.requestingMic || book.ledger == nil)
    }

    private var compose: some View {
        Button {
            if let id = book.newText() {
                search = ""
                path.append(.edit(id))
            }
        } label: {
            Image(systemName: "square.and.pencil")
                .font(.title3.weight(.semibold))
                .frame(width: 50, height: 50)
        }
        .buttonStyle(.glass)
        .buttonBorderShape(.circle)
        .foregroundStyle(.primary)
        .accessibilityLabel("Nova nota de texto")
    }

    private var discard: some View {
        Button(role: .destructive) {
            withAnimation(.snappy) { book.stop(cancel: true) }
        } label: {
            Image(systemName: "trash")
                .font(.title3.weight(.semibold))
                .frame(width: 50, height: 50)
        }
        .buttonStyle(.glass)
        .buttonBorderShape(.circle)
        .foregroundStyle(.red)
        .accessibilityLabel("Descartar gravação")
        .accessibilityHint("Move a gravação para Excluídas.")
    }

    private var controls: some View {
        HStack(spacing: 12) {
            Group {
                if capturing { discard } else { options }
            }
            .transition(.scale(scale: 0.6).combined(with: .opacity))
            Spacer(minLength: 0)
            if capturing {
                Text(book.started, style: .timer)
                    .font(.body.monospacedDigit().weight(.medium))
                    .foregroundStyle(.red)
                    .fixedSize()
                    .accessibilityLabel("Tempo de gravação")
                    .transition(.move(edge: .trailing).combined(with: .opacity))
                    .onReceive(Timer.publish(every: 1, on: .main, in: .common).autoconnect()) { _ in
                        book.checkRecording()
                    }
            } else {
                Button {
                    assistant.book = book
                    withAnimation(.snappy) { talking = true }
                } label: {
                    Image(systemName: "sparkles")
                        .font(.title3.weight(.semibold))
                        .frame(width: 50, height: 50)
                }
                .buttonStyle(.glass)
                .buttonBorderShape(.circle)
                .foregroundStyle(.primary)
                .accessibilityLabel("Assistente")
                .transition(.scale(scale: 0.6).combined(with: .opacity))
                compose
                    .transition(.scale(scale: 0.6).combined(with: .opacity))
            }
            Button {
                if capturing {
                    withAnimation(.snappy) { book.stop() }
                } else {
                    search = ""
                    Task { await book.begin() }
                }
            } label: {
                Image(systemName: capturing ? "stop.fill" : "mic.fill")
                    .font(.title)
                    .contentTransition(.symbolEffect(.replace))
                    .frame(width: 58, height: 58)
            }
            .buttonStyle(.glassProminent)
            .buttonBorderShape(.circle)
            .tint(capturing ? Color.red : Color.accentColor)
            .disabled(book.requestingMic)
            .sensoryFeedback(.impact(weight: .medium), trigger: capturing)
            .accessibilityLabel(capturing ? "Parar" : "Gravar nota de voz")
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
        .animation(.snappy, value: capturing)
    }

    @ViewBuilder
    private var toast: some View {
        if let message = book.toast {
            Text(message)
                .font(.subheadline)
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .glassEffect(.regular, in: .capsule)
                .padding(.bottom, 96)
                .transition(.move(edge: .bottom).combined(with: .opacity))
                .accessibilityAddTraits(.updatesFrequently)
        }
    }
}

private struct NoteRow: View {
    let note: Note
    var time: String?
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
                    Text(verbatim: note.heading).font(.headline).lineLimit(1)
                        .strikethrough(note.isCompleted)
                        .foregroundStyle(note.isCompleted ? .secondary : .primary)
                    Spacer(minLength: 4)
                    if note.category == .tarefa {
                        Image(systemName: note.isCompleted ? "checkmark.circle.fill" : "checklist")
                            .font(.caption)
                            .foregroundStyle(note.isCompleted ? Color.green : Color.secondary)
                            .accessibilityLabel(note.isCompleted ? "Tarefa concluída" : "Tarefa")
                    }
                    if let time {
                        Text(time).font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
                    }
                }
                if let gist = note.gist {
                    Text(verbatim: gist).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            if let state {
                Text(state).font(.footnote).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 4)
        .frame(minHeight: 44, alignment: .leading)
        .animation(.snappy, value: recordingSince)
        .accessibilityElement(children: .combine)
    }
}

private struct TrashView: View {
    @EnvironmentObject private var book: Notebook

    var body: some View {
        List(book.notes.values.filter { $0.isTrashed }.sorted { $0.modified > $1.modified }) { note in
            NavigationLink(value: Screen.edit(note.id)) {
                NoteRow(note: note, time: note.date.formatted(date: .abbreviated, time: .shortened),
                        recordingSince: nil, reviewing: false, summarizing: false)
            }
            .navigationLinkIndicatorVisibility(.hidden)
            .swipeActions(edge: .trailing) {
                Button {
                    withAnimation(.snappy) { book.edit(note.id) { $0.deleted = false } }
                } label: {
                    Label("Restaurar", systemImage: "arrow.uturn.backward")
                }
                .tint(.accentColor)
            }
        }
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
                        Button { withAnimation(.snappy) { player.stop() } } label: {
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
