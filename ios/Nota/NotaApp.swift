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
        }
    }
}

enum Screen: Hashable {
    case edit(String)
    case settings
    case trash
}

struct Home: View {
    @EnvironmentObject private var book: Notebook
    @Environment(\.scenePhase) private var phase
    @Environment(\.openURL) private var openURL
    @Environment(\.calendar) private var calendar
    @Environment(\.timeZone) private var timeZone
    @Environment(\.locale) private var locale
    @State private var path = [Screen]()
    @State private var search = ""

    private var capturing: Bool { book.recordingID != nil }
    private var notes: [Note] {
        book.notes.values.filter {
            !$0.isTrashed && (search.isEmpty || $0.title.localizedStandardContains(search)
                               || $0.body.localizedStandardContains(search))
        }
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
        NavigationStack(path: $path) {
            Group {
                if book.ledger == nil {
                    ContentUnavailableView {
                        Label("Banco indisponível", systemImage: "lock")
                    } actions: {
                        Button("Tentar novamente") { book.open() }
                    }
                } else if notes.count > 4 || !search.isEmpty {
                    list.searchable(text: $search, placement: .navigationBarDrawer(displayMode: .automatic),
                                    prompt: "Buscar notas")
                } else {
                    list
                }
            }
            .navigationBarTitleDisplayMode(.inline)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if book.ledger != nil { controls }
            }
            .navigationDestination(for: Screen.self) { screen in
                switch screen {
                case .edit(let id): Editor(id: id)
                case .settings: SettingsView()
                case .trash: TrashView()
                }
            }
        }
        .overlay(alignment: .bottom) { toast }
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
            Text("O áudio fica no aparelho. Você pode continuar escrevendo pelo teclado.")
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
                            NavigationLink(value: Screen.edit(note.id)) {
                                NoteRow(note: note,
                                        recordingSince: book.recordingID == note.id ? book.started : nil,
                                        reviewing: book.reviewing.contains(note.id),
                                        summarizing: book.summarizing.contains(note.id))
                            }
                            .navigationLinkIndicatorVisibility(.hidden)
                            .id(note.id)
                            .swipeActions(edge: .leading, allowsFullSwipe: true) { trashButton(note) }
                            .swipeActions(edge: .trailing, allowsFullSwipe: true) { trashButton(note) }
                        }
                    } header: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(dayName(day.id))
                                .font(.headline).foregroundStyle(.primary)
                            Text(day.latest.formatted(timeFormat))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        .padding(.top, 6)
                        .textCase(nil)
                        .accessibilityElement(children: .combine)
                        .accessibilityAddTraits(.isHeader)
                    }
                }
            }
            .listStyle(.plain)
            .scrollDismissesKeyboard(.interactively)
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
            Button("Sincronizar agora", systemImage: "arrow.triangle.2.circlepath") {
                if book.settings.enabled { book.sync(manual: true) }
                else { path.append(.settings) }
            }.disabled(book.syncing)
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
                Text(verbatim: note.heading).font(.headline).lineLimit(1)
                if let preview = note.preview {
                    Text(verbatim: preview).font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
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
                NoteRow(note: note, recordingSince: nil, reviewing: false, summarizing: false)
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
