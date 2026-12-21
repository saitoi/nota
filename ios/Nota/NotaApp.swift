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

private enum Screen: Hashable {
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
    @State private var cancel = false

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
                if book.ledger != nil { microphone }
            }
            .navigationDestination(for: Screen.self) { screen in
                switch screen {
                case .edit(let id): Editor(id: id)
                case .settings: SettingsView()
                case .trash: TrashView()
                }
            }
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
                book.stop(interruption: "A gravação foi interrompida. Confira os trechos salvos.")
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.routeChangeNotification)) { event in
            if let value = event.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt,
               AVAudioSession.RouteChangeReason(rawValue: value) == .oldDeviceUnavailable {
                book.stop(interruption: "O microfone foi desconectado. Os trechos salvos foram mantidos.")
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

    private var options: some View {
        Menu {
            Button("Nova nota de texto", systemImage: "square.and.pencil") {
                if let id = book.newText() {
                    search = ""
                    path.append(.edit(id))
                }
            }
            Button("Sincronizar agora", systemImage: "arrow.triangle.2.circlepath") {
                if book.settings.enabled { book.sync(manual: true) }
                else { path.append(.settings) }
            }.disabled(book.syncing)
            if book.notes.values.contains(where: { $0.isTrashed }) {
                Button("Excluídas", systemImage: "trash") { path.append(.trash) }
            }
            Button("Ajustes", systemImage: "gear") { path.append(.settings) }
        } label: {
            Image(systemName: "line.3.horizontal")
                .font(.title2)
                .frame(width: 50, height: 50)
        }
        .buttonStyle(.glass)
        .buttonBorderShape(.circle)
        .foregroundStyle(.primary)
        .accessibilityLabel("Opções")
        .disabled(capturing || book.requestingMic || book.ledger == nil)
    }

    private var list: some View {
        List {
            ForEach(NoteDay.grouped(notes, calendar: localCalendar)) { day in
                Section {
                    ForEach(day.notes) { note in
                        NavigationLink(value: Screen.edit(note.id)) {
                            NoteRow(note: note, reviewing: book.reviewing.contains(note.id),
                                    summarizing: book.summarizing.contains(note.id))
                        }
                    }
                } header: {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(dayName(day.id))
                            .font(.headline).foregroundStyle(.primary)
                        Text("Última alteração · \(day.latest.formatted(timeFormat))")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 8)
                    .textCase(nil)
                    .accessibilityElement(children: .combine)
                    .accessibilityAddTraits(.isHeader)
                }
            }
        }
        .listStyle(.plain)
        .scrollDismissesKeyboard(.interactively)
        .disabled(capturing || book.requestingMic)
        .overlay {
            if notes.isEmpty && !search.isEmpty {
                ContentUnavailableView.search(text: search)
            }
        }
    }

    private var microphone: some View {
        HStack(spacing: 14) {
            if capturing {
                Button("Cancelar", role: .destructive) { cancel = true }
                    .frame(minHeight: 44)
                    .confirmationDialog("Cancelar a gravação?", isPresented: $cancel, titleVisibility: .visible) {
                        Button("Mover para Excluídas", role: .destructive) { book.stop(cancel: true) }
                        Button("Continuar gravando", role: .cancel) {}
                    } message: {
                        Text("Você ainda poderá recuperar e ouvir os trechos salvos.")
                    }
            } else {
                options
            }
            Spacer(minLength: 0)
            if capturing {
                Text(book.started, style: .timer)
                    .monospacedDigit().fixedSize()
                    .accessibilityLabel("Tempo de gravação")
                    .onReceive(Timer.publish(every: 1, on: .main, in: .common).autoconnect()) { _ in
                        book.checkRecording()
                    }
            }
            Button {
                if capturing { book.stop() }
                else {
                    search = ""
                    Task { await book.begin() }
                }
            } label: {
                Image(systemName: capturing ? "stop.fill" : "mic.fill")
                    .font(.title)
                    .frame(width: 50, height: 50)
            }
            .buttonStyle(.glassProminent)
            .buttonBorderShape(.circle)
            .tint(capturing ? Color.red : Color.accentColor)
            .disabled(book.requestingMic)
            .accessibilityLabel(capturing ? "Parar" : "Gravar nota de voz")
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
    }
}

private struct NoteRow: View {
    let note: Note
    let reviewing: Bool
    let summarizing: Bool

    private var state: String? {
        if note.conflict != nil { return "Conflito para comparar" }
        switch note.voice?.state {
        case .recording: return "Gravando"
        case .processing: return "Transcrevendo"
        case .failed, .interrupted: return "Confira a gravação"
        default: break
        }
        if summarizing { return "Resumindo" }
        if reviewing { return "Revisando" }
        if note.summary != nil { return "Resumo para conferir" }
        if note.review != nil { return "Revisão disponível" }
        return note.unconfirmed ? "Aguardando confirmação" : nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(verbatim: note.heading).font(.headline).lineLimit(1)
            if let preview = note.preview {
                Text(verbatim: preview).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
            }
            if let state { Text(state).font(.footnote).foregroundStyle(Color.accentColor) }
        }
        .padding(.vertical, 5)
        .frame(minHeight: 44, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

private struct TrashView: View {
    @EnvironmentObject private var book: Notebook

    var body: some View {
        List(book.notes.values.filter { $0.isTrashed }.sorted { $0.modified > $1.modified }) { note in
            NavigationLink(value: Screen.edit(note.id)) {
                NoteRow(note: note, reviewing: false, summarizing: false)
            }
        }
        .navigationTitle("Excluídas")
        .navigationBarTitleDisplayMode(.inline)
    }
}
