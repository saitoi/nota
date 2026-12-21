import SwiftUI
import UniformTypeIdentifiers

struct MarkdownFile: FileDocument {
    static var type: UTType { UTType(filenameExtension: "md") ?? .plainText }
    static var readableContentTypes: [UTType] { [type] }
    var text: String

    init(_ note: Note) {
        text = (note.title.isEmpty ? "" : "# " + note.title + "\n\n") + note.body
    }

    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents,
              let value = String(data: data, encoding: .utf8) else { throw CocoaError(.fileReadCorruptFile) }
        text = value
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: Data(text.utf8))
    }
}

private enum Panel: Int, Identifiable {
    case original, suggestion, history, conflict
    var id: Int { rawValue }
}

private enum Confirm: Int, Identifiable {
    case audio, trash, voice
    var id: Int { rawValue }
}

struct Editor: View {
    let id: String
    @EnvironmentObject private var book: Notebook
    @Environment(\.dismiss) private var dismiss
    @StateObject private var player = Playback()
    @State private var panel: Panel?
    @State private var confirm: Confirm?
    @State private var export = false
    @State private var firstEdit = true
    @State private var showTranscript = false
    @FocusState private var focus: Bool

    private func value(_ field: WritableKeyPath<Note, String>) -> Binding<String> {
        Binding(get: { book.notes[id]?[keyPath: field] ?? "" }, set: { newValue in
            book.setField(field, in: id, to: newValue, archive: firstEdit)
            firstEdit = false
        })
    }

    /// Edita só o resumo ou só a transcrição de uma nota resumida, recompondo o Markdown.
    private func part(transcript: Bool) -> Binding<String> {
        Binding(get: {
            guard let parts = SummarizedBody(book.notes[id]?.body ?? "") else { return "" }
            return transcript ? parts.transcript : parts.summary
        }, set: { newValue in
            guard var parts = SummarizedBody(book.notes[id]?.body ?? "") else { return }
            if transcript { parts.transcript = newValue } else { parts.summary = newValue }
            book.setField(\.body, in: id, to: parts.markdown, archive: firstEdit)
            firstEdit = false
        })
    }

    private func bodyEditor(_ text: Binding<String>, label: String, deleted: Bool) -> some View {
        TextEditor(text: text)
            .accessibilityLabel(label)
            .focused($focus)
            .disabled(deleted)
            .scrollDisabled(true)
            .frame(minHeight: 260)
            .padding(.horizontal, -4)
    }

    var body: some View {
        Group {
            if let note = book.notes[id] {
                contents(note)
                    .toolbar {
                        ToolbarItem(placement: .topBarTrailing) { menu(note) }
                        ToolbarItemGroup(placement: .keyboard) {
                            Spacer()
                            Button("OK") { focus = false }
                        }
                    }
                    .fileExporter(isPresented: $export, document: MarkdownFile(note),
                                  contentType: MarkdownFile.type, defaultFilename: "Nota.md") { result in
                        if case .failure = result { book.alert = "Não foi possível exportar o Markdown." }
                    }
                    .sheet(item: $panel) { selection in
                        NavigationStack {
                            Group {
                                switch selection {
                                case .original: Comparison(id: id, original: true)
                                case .suggestion: Comparison(id: id, original: false)
                                case .history: HistoryView(id: id)
                                case .conflict:
                                    if let remote = note.conflict {
                                        ConflictView(id: id, remote: remote, local: note)
                                    }
                                }
                            }
                            .navigationBarTitleDisplayMode(.inline)
                            .toolbar {
                                ToolbarItem(placement: .cancellationAction) {
                                    Button("Fechar") { panel = nil }
                                }
                            }
                        }
                    }
                    .alert(item: $confirm) { choice in confirmation(choice) }
            }
        }
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            if let note = book.notes[id], note.isEmpty, !note.deleted, note.voice == nil { focus = true }
        }
        .onDisappear { player.stop() }
    }

    private func contents(_ note: Note) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text(note.isSynced ? "Sincronizado" : "Salvo no aparelho")
                    .font(.caption).foregroundStyle(.secondary)
                if note.hasChanges, let issue = book.syncIssue {
                    Text(issue).font(.footnote).foregroundStyle(.secondary)
                }
                if note.conflict != nil {
                    Button("Comparar conflito", systemImage: "arrow.triangle.branch") { panel = .conflict }
                        .buttonStyle(.bordered)
                } else if note.deleted {
                    Button("Restaurar nota", systemImage: "arrow.uturn.backward") {
                        book.edit(id) { $0.deleted = false }
                    }.buttonStyle(.bordered)
                }
                if let voice = note.voice {
                    voiceActions(note, voice)
                }
                if note.review != nil && !note.deleted {
                    Button("Comparar revisão", systemImage: "text.badge.checkmark") { panel = .suggestion }
                        .buttonStyle(.bordered)
                } else if book.reviewing.contains(id) {
                    ProgressView("Revisando no aparelho")
                } else if let issue = book.reviewIssues[id] {
                    Text(issue).font(.footnote).foregroundStyle(.secondary)
                }
                TextField("Título opcional", text: value(\.title))
                    .font(.title2.weight(.semibold)).disabled(note.deleted)
                if let summary = note.summary {
                    Text("Resumo sugerido").font(.headline)
                    Text(summary.title).font(.subheadline.weight(.semibold))
                    Text(summary.text).textSelection(.enabled)
                    Text("Confira o resumo antes de aceitar. A transcrição integral será mantida abaixo dele.")
                        .font(.caption).foregroundStyle(.secondary)
                    if summary.version != note.version {
                        Text("A nota mudou desde a geração deste resumo.").font(.caption)
                    }
                    HStack {
                        Button("Aceitar resumo") { book.acceptSummary(id) }
                            .disabled(note.deleted || summary.version != note.version)
                        Button("Descartar") {
                            book.perform { db in try db.update(id) { $0.summary = nil } }
                        }
                    }.buttonStyle(.bordered)
                    Divider()
                }
                if book.summarizing.contains(id) { ProgressView("Resumindo no aparelho") }
                if let issue = book.summaryIssues[id] {
                    Text(issue).font(.footnote).foregroundStyle(.secondary)
                }
                if SummarizedBody(note.body) != nil {
                    Picker("Conteúdo", selection: $showTranscript) {
                        Text("Resumo").tag(false)
                        Text("Transcrição").tag(true)
                    }
                    .pickerStyle(.segmented)
                    bodyEditor(part(transcript: showTranscript),
                               label: showTranscript ? "Transcrição" : "Resumo", deleted: note.deleted)
                        .id(showTranscript)
                } else {
                    bodyEditor(value(\.body), label: "Texto da nota", deleted: note.deleted)
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
        }
        .scrollDismissesKeyboard(.interactively)
        .safeAreaInset(edge: .bottom) {
            if note.unconfirmed && !note.deleted && note.conflict == nil {
                Button("Confirmar texto") { confirm = .voice }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .disabled(note.isEmpty || note.voice?.state == .processing)
                    .padding(.vertical, 8)
            }
        }
    }

    @ViewBuilder
    private func voiceActions(_ note: Note, _ voice: Voice) -> some View {
        if voice.state == .processing { ProgressView("Transcrevendo em pt-BR") }
        if let issue = voice.issue { Text(issue).font(.footnote).foregroundStyle(.secondary) }
        if voice.state != .removed, let directory = book.ledger?.audioDirectory(id) {
            HStack {
                Button(player.playing ? "Parar" : "Ouvir", systemImage: player.playing ? "stop.fill" : "play.fill") {
                    if player.playing { player.stop() }
                    else { player.play(directory) }
                }
                if voice.original == nil && voice.state != .processing && !note.deleted {
                    Button("Transcrever de novo", systemImage: "arrow.clockwise") {
                        player.stop()
                        book.transcribe(id)
                    }
                }
            }
            .buttonStyle(.bordered)
            if let issue = player.issue { Text(issue).font(.footnote).foregroundStyle(.secondary) }
        }
        if voice.original != nil {
            Button("Ver original", systemImage: "waveform") { panel = .original }.frame(minHeight: 44)
        }
    }

    private func menu(_ note: Note) -> some View {
        Menu {
            Button("Gerar título e resumo", systemImage: "text.alignleft") { book.summarize(id) }
                .disabled(note.deleted || note.body.isEmpty || book.summarizing.contains(id))
            if !note.deleted && note.review == nil {
                Button("Revisar no aparelho", systemImage: "text.badge.checkmark") { book.review(id) }
                    .disabled(book.reviewing.contains(id) || note.body.isEmpty)
            }
            if note.voice?.original != nil {
                Button("Recuperar original", systemImage: "arrow.uturn.backward") { panel = .original }
            }
            Button("Versões anteriores", systemImage: "clock.arrow.circlepath") { panel = .history }
            Button("Exportar Markdown", systemImage: "square.and.arrow.up") { export = true }
                .disabled(note.unconfirmed)
            if let voice = note.voice, voice.state != .removed && voice.state != .processing {
                Button("Apagar áudio", systemImage: "waveform.slash", role: .destructive) { confirm = .audio }
            }
            if !note.deleted && note.conflict == nil {
                Button("Excluir nota", systemImage: "trash", role: .destructive) { confirm = .trash }
            }
        } label: {
            Image(systemName: "ellipsis").frame(minWidth: 44, minHeight: 44)
        }
        .accessibilityLabel("Ações da nota")
    }

    private func confirmation(_ choice: Confirm) -> Alert {
        switch choice {
        case .audio:
            return Alert(title: Text("Apagar o áudio deste iPhone?"),
                         message: Text("A gravação pode ser o único registro da sua fala. Esta ação não pode ser desfeita. O texto será mantido."),
                         primaryButton: .destructive(Text("Apagar áudio")) {
                player.stop()
                book.discardAudio(id)
            }, secondaryButton: .cancel())
        case .trash:
            return Alert(title: Text("Mover para Excluídas?"),
                         message: Text("Você poderá recuperar a nota. O áudio local será mantido."),
                         primaryButton: .destructive(Text("Excluir")) {
                if book.edit(id, { $0.deleted = true }) { dismiss() }
            }, secondaryButton: .cancel())
        case .voice:
            return Alert(title: Text("Confirmar este texto?"),
                         message: Text("O título, o texto atual e as próximas edições entrarão na sincronização quando ativada. Áudio, original separado e sugestões ficam no iPhone."),
                         primaryButton: .default(Text("Confirmar")) {
                book.edit(id) { $0.voice?.confirmed = true }
            }, secondaryButton: .cancel())
        }
    }
}

private struct Comparison: View {
    let id: String
    let original: Bool
    @EnvironmentObject private var book: Notebook
    @Environment(\.dismiss) private var dismiss
    @State private var overwrite = false

    var body: some View {
        ScrollView {
            if let note = book.notes[id], let text = original ? note.voice?.original : note.review?.suggestion {
                let stale = !original && (note.review?.version != note.version || note.review?.source != note.body)
                VStack(alignment: .leading, spacing: 16) {
                    if stale {
                        Label("A nota mudou depois que a revisão começou. Confira o texto atual antes de substituir.",
                              systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                        section("Entrada da revisão", note.review?.source ?? "")
                    }
                    section("Texto atual", note.body)
                    section(original ? "Transcrição original" : "Sugestão completa", text)
                    if !note.deleted {
                        Button(original ? "Recuperar original" : "Aceitar revisão") {
                            if stale || original { overwrite = true }
                            else { replace(text) }
                        }.buttonStyle(.borderedProminent)
                    }
                    if !original {
                        Button("Descartar sugestão", role: .destructive) {
                            if book.perform({ db in try db.update(id) { $0.review = nil } }) { dismiss() }
                        }.frame(minHeight: 44)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading).padding()
                .confirmationDialog("Substituir o texto atual? Uma cópia ficará no histórico.",
                                    isPresented: $overwrite, titleVisibility: .visible) {
                    Button("Substituir texto", role: .destructive) { replace(text) }
                }
            }
        }
        .navigationTitle(original ? "Original" : "Revisão")
    }

    private func replace(_ text: String) {
        if book.edit(id, { note in
            note.body = text
            if !original { note.review = nil }
        }) { dismiss() }
    }
}

@ViewBuilder
private func section(_ title: String, _ text: String) -> some View {
    VStack(alignment: .leading, spacing: 6) {
        Text(title).font(.headline)
        Text(verbatim: text.isEmpty ? "Sem texto" : text).textSelection(.enabled)
    }
}

private struct HistoryView: View {
    let id: String
    @EnvironmentObject private var book: Notebook
    @Environment(\.dismiss) private var dismiss
    @State private var versions = [Snapshot]()
    @State private var selected: Snapshot?

    var body: some View {
        List(versions) { snapshot in
            VStack(alignment: .leading, spacing: 8) {
                Text(snapshot.date.formatted(date: .numeric, time: .standard))
                    .font(.footnote).foregroundStyle(.secondary)
                section(snapshot.title.isEmpty ? "Sem título" : snapshot.title, snapshot.body)
                if book.notes[id]?.deleted == false {
                    Button("Usar esta versão") { selected = snapshot }.buttonStyle(.bordered)
                }
            }
        }
        .overlay {
            if versions.isEmpty { ContentUnavailableView("Sem versões anteriores", systemImage: "clock") }
        }
        .navigationTitle("Histórico local")
        .onAppear { book.perform { db in versions = try db.history(id) } }
        .alert(item: $selected) { snapshot in
            Alert(title: Text("Restaurar esta versão?"), primaryButton: .default(Text("Restaurar")) {
                if book.edit(id, { $0.title = snapshot.title; $0.body = snapshot.body }) { dismiss() }
            }, secondaryButton: .cancel())
        }
    }
}

private struct ConflictView: View {
    let id: String
    let remote: RemoteNote
    let local: Note
    @EnvironmentObject private var book: Notebook
    @Environment(\.dismiss) private var dismiss
    @State private var combined = ""
    @State private var merging = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                section(local.deleted ? "Exclusão no iPhone" : "iPhone", local.title + "\n" + local.body)
                section(remote.deleted ? "Exclusão no servidor" : "Servidor", remote.title + "\n" + remote.body)
                if merging {
                    Text("Combinação com o título do iPhone").font(.headline)
                    TextEditor(text: $combined).frame(minHeight: 210).scrollDisabled(true)
                        .accessibilityLabel("Texto combinado")
                    Button("Salvar combinação") {
                        if book.resolve(id, remote: remote, acceptRemote: false, merged: combined) { dismiss() }
                    }.buttonStyle(.borderedProminent)
                } else {
                    Button(local.deleted ? "Manter exclusão do iPhone" : "Manter versão do iPhone") {
                        if book.resolve(id, remote: remote, acceptRemote: false) { dismiss() }
                    }
                    Button(remote.deleted ? "Aceitar exclusão do servidor" : "Usar versão do servidor") {
                        if book.resolve(id, remote: remote, acceptRemote: true) { dismiss() }
                    }
                    Button("Combinar textos") {
                        combined = local.body + "\n\n" + remote.body
                        merging = true
                    }
                }
            }
            .buttonStyle(.bordered)
            .frame(maxWidth: .infinity, alignment: .leading).padding()
        }
        .navigationTitle("Conflito")
    }
}
