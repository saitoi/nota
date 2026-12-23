import PhotosUI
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
    case audio
    var id: Int { rawValue }
}

struct Editor: View {
    let id: String
    @EnvironmentObject private var book: Notebook
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var player: Playback
    @State private var photo: PhotosPickerItem?
    @State private var choosingPhoto = false
    @State private var panel: Panel?
    @State private var confirm: Confirm?
    @State private var export = false
    @State private var revising = false
    @State private var firstEdit = true
    @State private var showTranscript = false
    @State private var editing = false
    @FocusState private var focus: Bool
    /// O que está sendo digitado no resuminho: o cabeçalho guarda a linha sem espaços nas pontas.
    @State private var line = ""
    @FocusState private var editingLine: Bool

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

    /// Texto da nota sem o cabeçalho YAML, que é preservado ao salvar.
    private var content: Binding<String> {
        Binding(get: { book.notes[id]?.content ?? "" }, set: { newValue in
            guard let note = book.notes[id] else { return }
            book.setField(\.body, in: id, to: note.meta.join(newValue), archive: firstEdit)
            firstEdit = false
        })
    }

    /// A linha que aparece embaixo do título na lista de notas.
    private func gist(_ note: Note) -> some View {
        TextField("Resuminho", text: $line, axis: .vertical)
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .submitLabel(.done)
            .focused($editingLine)
            .disabled(note.deleted)
            .accessibilityLabel("Resuminho")
            .accessibilityHint("A linha que aparece na lista de notas.")
            .onChange(of: note.meta.line, initial: true) { _, saved in
                if !editingLine { line = saved ?? "" }
            }
            .onChange(of: line) { _, typed in
                guard editingLine else { return }
                // É uma linha só: Retorno conclui a edição.
                if typed.contains(where: \.isNewline) {
                    line = typed.split(whereSeparator: \.isNewline).joined(separator: " ")
                    editingLine = false
                    return
                }
                saveLine(typed)
            }
            .onChange(of: editingLine) { _, focused in
                guard !focused else { return }
                saveLine(line)
                line = book.notes[id]?.meta.line ?? ""
            }
    }

    private func saveLine(_ typed: String) {
        guard let note = book.notes[id] else { return }
        let body = note.body(line: typed)
        guard body != note.body else { return }
        book.setField(\.body, in: id, to: body, archive: firstEdit)
        firstEdit = false
    }

    private func text(_ note: Note) -> Binding<String> {
        SummarizedBody(note.body) != nil ? part(transcript: showTranscript) : content
    }

    private var appendingHere: Bool { book.appending && book.recordingID == id }

    var body: some View {
        Group {
            if let note = book.notes[id] {
                contents(note)
                    .toolbar {
                        ToolbarItem(placement: .topBarTrailing) { menu(note) }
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
                    .sheet(isPresented: $revising) {
                        ReviseSheet { book.reviseSummary(id, request: $0) }
                    }
            }
        }
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            if let note = book.notes[id], note.isEmpty, !note.deleted, note.voice == nil { editing = true }
        }
        .onDisappear { book.flush() }
        .onChange(of: focus) { _, focused in
            if !focused { withAnimation(.agile) { editing = false } }
        }
        .photosPicker(isPresented: $choosingPhoto, selection: $photo, matching: .images)
        .onChange(of: photo) { _, item in
            guard let item else { return }
            photo = nil
            let transcript = showTranscript
            Task {
                if let data = try? await item.loadTransferable(type: Data.self) {
                    book.addImage(data, to: id, inTranscript: transcript)
                } else {
                    book.alert = "Não foi possível abrir a imagem."
                }
            }
        }
    }

    private func contents(_ note: Note) -> some View {
        let summarized = SummarizedBody(note.body) != nil
        let processing = note.voice?.state == .processing
        return ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                notices(note)
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    if note.isCompletable {
                        Button {
                            withAnimation(.agile) { book.setCompleted(!note.isCompleted, of: id) }
                        } label: {
                            Image(systemName: note.isCompleted ? "checkmark.circle.fill" : "circle")
                                .font(.title2)
                                .foregroundStyle(note.isCompleted ? Color.accentColor : Color.secondary)
                                .contentTransition(.symbolEffect(.replace))
                        }
                        .buttonStyle(.plain)
                        .disabled(note.deleted)
                        .sensoryFeedback(.success, trigger: note.isCompleted) { _, done in done }
                        .accessibilityLabel(note.isCompleted ? "Nota concluída" : "Concluir nota")
                    }
                    TextField("Título", text: value(\.title), axis: .vertical)
                        .font(.title2.weight(.bold))
                        .strikethrough(note.isCompleted)
                        .foregroundStyle(note.isCompleted ? .secondary : .primary)
                        .disabled(note.deleted)
                }
                if !note.content.isEmpty || note.meta.line != nil { gist(note).padding(.top, -8) }
                if summarized {
                    Text(showTranscript ? "Transcrição" : "Resumo")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .textCase(.uppercase)
                        .contentTransition(.opacity)
                }
                Group {
                    if editing && !note.deleted {
                        TextEditor(text: text(note))
                            .accessibilityLabel(summarized ? (showTranscript ? "Transcrição" : "Resumo") : "Texto da nota")
                            .focused($focus)
                            .scrollDisabled(true)
                            .scrollContentBackground(.hidden)
                            .frame(minHeight: 240)
                            .padding(.horizontal, -5)
                            .padding(.top, -8)
                            .onAppear { focus = true }
                    } else if processing && note.body.isEmpty {
                        HStack(spacing: 10) {
                            ProgressView()
                            Text("Transcrevendo no aparelho…").foregroundStyle(.secondary)
                        }
                    } else {
                        let inTranscript = SummarizedBody(note.body) != nil && showTranscript
                        MarkdownView(text: text(note).wrappedValue, base: book.ledger?.audioDirectory(id), onToggle: { line in
                            guard !note.deleted else { return }
                            withAnimation(.agile) { book.toggleTask(id, line: line, inTranscript: inTranscript) }
                        }, onDelete: note.deleted ? nil : { line in
                            withAnimation(Swipe.motion) { book.deleteTask(id, line: line, inTranscript: inTranscript) }
                        })
                        .frame(maxWidth: .infinity, minHeight: 240, alignment: .topLeading)
                        .contentShape(Rectangle())
                        .onTapGesture {
                            guard !note.deleted else { return }
                            withAnimation(.agile) { editing = true }
                        }
                        .accessibilityAction(named: "Editar") { editing = true }
                    }
                }
                .id(showTranscript)
                .transition(.opacity)
            }
            .padding(.horizontal, 20)
            .padding(.top, 4)
            .padding(.bottom, 90)
        }
        .scrollDismissesKeyboard(.interactively)
        .overlay(alignment: .bottom) {
            if !focus && !editingLine {
                HStack(spacing: 10) {
                    if summarized {
                        Button {
                            withAnimation(.agile) { showTranscript.toggle() }
                        } label: {
                            Label(showTranscript ? "Resumo" : "Transcrição",
                                  systemImage: showTranscript ? "text.alignleft" : "waveform")
                                .font(.subheadline.weight(.semibold))
                                .contentTransition(.symbolEffect(.replace))
                                .padding(.horizontal, 18)
                                .frame(height: BarIcon.size)
                                .contentShape(.capsule)
                                .glassEffect(.regular, in: .capsule)
                        }
                        .buttonStyle(BarButtonStyle())
                        .accessibilityHint(showTranscript ? "Mostra o resumo." : "Mostra a transcrição completa.")
                    }
                    Spacer(minLength: 0)
                    if appendingHere {
                        Text(book.started, style: .timer)
                            .font(.body.monospacedDigit().weight(.medium))
                            .foregroundStyle(.red)
                            .fixedSize()
                            .padding(.horizontal, 4)
                            .onReceive(Timer.publish(every: 1, on: .main, in: .common).autoconnect()) { _ in
                                book.checkRecording()
                            }
                        Button(role: .destructive) {
                            withAnimation(.agile) { book.stop(cancel: true) }
                        } label: {
                            BarIcon(name: "trash")
                        }
                        .buttonStyle(BarButtonStyle())
                        .accessibilityLabel("Descartar acréscimo")
                    } else if let directory = audio(note) {
                        let current = player.noteID == id
                        Button {
                            if current { player.toggle() }
                            else { player.play(directory, note: id, title: note.heading) }
                        } label: {
                            BarIcon(name: current && player.playing ? "pause.fill" : "play.fill")
                        }
                        .buttonStyle(BarButtonStyle())
                        .accessibilityLabel(current && player.playing ? "Pausar áudio" : "Ouvir gravação")
                    }
                    if appendingHere {
                        Button {
                            withAnimation(.agile) { book.stop() }
                        } label: {
                            BarIcon(name: "stop.fill", tint: .red)
                        }
                        .buttonStyle(BarButtonStyle())
                        .accessibilityLabel("Parar e acrescentar")
                    } else if canAppend(note) {
                        Button {
                            Task { await book.begin(appendingTo: id) }
                        } label: {
                            BarIcon(name: "mic.badge.plus")
                        }
                        .buttonStyle(BarButtonStyle())
                        .disabled(book.requestingMic)
                        .accessibilityLabel("Acrescentar por voz")
                        .accessibilityHint("Grava mais um trecho e soma ao fim desta nota.")
                    }
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 12)
                .transition(.opacity)
            }
        }
        .animation(.agile, value: focus)
        .animation(.agile, value: editingLine)
        .animation(.agile, value: appendingHere)
    }

    private func canAppend(_ note: Note) -> Bool {
        !note.deleted && note.conflict == nil && book.recordingID == nil && !book.adding.contains(id) &&
            note.voice?.state != .processing && note.voice?.state != .recording
    }

    /// Pasta do áudio local, quando a gravação ainda existe e pode ser ouvida.
    private func audio(_ note: Note) -> URL? {
        guard let voice = note.voice, voice.state != .removed, voice.state != .recording,
              let directory = book.ledger?.audioDirectory(id),
              (try? Clips.files(in: directory).isEmpty) == false else { return nil }
        return directory
    }

    /// Só o que pede atenção aparece acima do texto.
    @ViewBuilder
    private func notices(_ note: Note) -> some View {
        if note.hasChanges, let issue = book.syncIssue {
            Label(issue, systemImage: "exclamationmark.icloud").font(.footnote).foregroundStyle(.secondary)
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
            if let issue = voice.issue { Text(issue).font(.footnote).foregroundStyle(.secondary) }
            if voice.original == nil, voice.state == .failed || voice.state == .interrupted, !note.deleted {
                Button("Transcrever de novo", systemImage: "arrow.clockwise") {
                    if player.noteID == id { player.stop() }
                    book.transcribe(id)
                }.buttonStyle(.bordered)
            }
        }
        if let issue = player.issue { Text(issue).font(.footnote).foregroundStyle(.secondary) }
        if note.review != nil && !note.deleted {
            Button("Comparar revisão", systemImage: "text.badge.checkmark") { panel = .suggestion }
                .buttonStyle(.bordered)
        } else if book.reviewing.contains(id) {
            ProgressView("Revisando no aparelho").font(.footnote)
        } else if let issue = book.reviewIssues[id] {
            Text(issue).font(.footnote).foregroundStyle(.secondary)
        }
        if book.adding.contains(id) {
            HStack(spacing: 8) {
                ProgressView()
                Text("Transcrevendo o acréscimo…").font(.footnote).foregroundStyle(.secondary)
            }
        }
        if book.summarizing.contains(id) {
            HStack(spacing: 8) {
                ProgressView()
                Text("Resumindo no aparelho…").font(.footnote).foregroundStyle(.secondary)
            }
        }
        if let issue = book.summaryIssues[id] {
            Text(issue).font(.footnote).foregroundStyle(.secondary)
        }
        if let summary = note.summary {
            // Só aparece quando a nota mudou enquanto o resumo era gerado.
            VStack(alignment: .leading, spacing: 8) {
                Text("Resumo sugerido").font(.headline)
                Text(summary.title).font(.subheadline.weight(.semibold))
                MarkdownView(text: summary.text)
                HStack {
                    Button("Aplicar") { book.acceptSummary(id) }
                        .disabled(note.deleted || summary.version != note.version)
                    Button("Descartar", role: .destructive) {
                        book.perform { db in try db.update(id) { $0.summary = nil } }
                    }
                }.buttonStyle(.bordered)
                if summary.version != note.version {
                    Text("A nota mudou desde a geração. Gere de novo pelo menu.").font(.caption).foregroundStyle(.secondary)
                }
            }
            .padding(12)
            .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 14))
        }
    }

    private func menu(_ note: Note) -> some View {
        Menu {
            Button("Gerar título e resumo", systemImage: "text.alignleft") { book.summarize(id) }
                .disabled(note.deleted || note.summarySource.isEmpty || book.summarizing.contains(id))
            if !note.deleted, SummarizedBody(note.body) != nil {
                Button("Revisar resumo", systemImage: "text.magnifyingglass") { revising = true }
                    .disabled(book.reviewing.contains(id))
            }
            if !note.deleted {
                Button("Categoria", systemImage: "tag") { book.categorizing = CategoryChoice(ids: [id]) }
                Button(note.isCompleted ? "Reabrir nota" : "Concluir nota",
                       systemImage: note.isCompleted ? "circle" : "checkmark.circle") {
                    withAnimation(.agile) { book.setCompleted(!note.isCompleted, of: id) }
                }
                Button("Adicionar imagem", systemImage: "photo") { choosingPhoto = true }
            }
            if !note.deleted && note.review == nil {
                Button("Revisar no aparelho", systemImage: "text.badge.checkmark") { book.review(id) }
                    .disabled(book.reviewing.contains(id) || note.body.isEmpty)
            }
            if note.voice?.original != nil {
                Button("Recuperar original", systemImage: "arrow.uturn.backward") { panel = .original }
            }
            Button("Versões anteriores", systemImage: "clock.arrow.circlepath") { panel = .history }
            Button("Exportar Markdown", systemImage: "square.and.arrow.up") { export = true }
            if let voice = note.voice, voice.state != .removed && voice.state != .processing {
                Button("Apagar áudio", systemImage: "waveform.slash", role: .destructive) { confirm = .audio }
            }
            if !note.deleted && note.conflict == nil {
                Button("Excluir nota", systemImage: "trash", role: .destructive) {
                    // Sem pergunta: a lista mostra "Movida para Excluídas · Desfazer".
                    book.trashOffering([id])
                    dismiss()
                }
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
                if player.noteID == id { player.stop() }
                book.discardAudio(id)
            }, secondaryButton: .cancel())
        }
    }
}

/// O que corrigir no resumo. O comentário é opcional: sem ele, a revisão é a geral.
private struct ReviseSheet: View {
    let revise: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var request = ""
    @FocusState private var focus: Bool

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 10) {
                TextField("O que corrigir? (opcional)", text: $request, axis: .vertical)
                    .lineLimit(2...5)
                    .focused($focus)
                    .padding(14)
                    .background(Color(.secondarySystemFill), in: .rect(cornerRadius: 16))
                Text("Sem comentário, corrige a escrita e o que não bate com a transcrição. O título acompanha, se precisar.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 20)
            .padding(.top, 8)
            .navigationTitle("Revisar resumo")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancelar", systemImage: "xmark") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Revisar", systemImage: "checkmark") {
                        revise(String(request.prefix(500)))
                        dismiss()
                    }
                }
            }
        }
        .presentationDetents([.height(230)])
        .onAppear { focus = true }
    }
}

/// Markdown simples e nativo: títulos, listas, tarefas marcáveis, numeração e ênfase em linha.
struct MarkdownView: View {
    let text: String
    /// Pasta da nota, de onde vêm as imagens referenciadas por caminho relativo.
    var base: URL?
    var onToggle: ((Int) -> Void)?
    /// Com ela, arrastar uma tarefa para a esquerda a apaga.
    var onDelete: ((Int) -> Void)?
    /// A tarefa com o botão de apagar à mostra.
    @State private var swiped: String?
    @ScaledMetric(relativeTo: .body) private var dot: CGFloat = 5
    /// Coluna única para bolinhas e caixas de marcar, para o texto começar sempre no mesmo ponto.
    @ScaledMetric(relativeTo: .body) private var column: CGFloat = 22

    var body: some View {
        let blocks = MarkdownBlock.parse(text)
        VStack(alignment: .leading, spacing: 6) {
            if blocks.isEmpty {
                Text("Toque para escrever").foregroundStyle(.tertiary)
            }
            ForEach(MarkdownBlock.identified(blocks), id: \.id) { id, block in
                if case .task(_, _, _, let line) = block, let onDelete {
                    row(block)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(.rect)
                        .modifier(SwipeActions(id: id, open: $swiped, trailing: SwipeAction(
                            label: "Apagar", symbol: "trash", color: .red) { onDelete(line) }, shape: .item))
                        .transition(.move(edge: .leading).combined(with: .opacity))
                } else {
                    row(block)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .textSelection(.enabled)
    }

    private func inline(_ value: String) -> Text {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        if let attributed = try? AttributedString(markdown: value, options: options) { return Text(attributed) }
        return Text(verbatim: value)
    }

    @ViewBuilder
    private func row(_ block: MarkdownBlock) -> some View {
        switch block {
        case .heading(let level, let value):
            inline(value)
                .font(level <= 1 ? .title3.weight(.bold) : .headline)
                .padding(.top, 6)
        case .bullet(let level, let value):
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Group {
                    if level == 0 { Circle() } else { Circle().strokeBorder(lineWidth: 1.5) }
                }
                .frame(width: dot, height: dot)
                .foregroundStyle(.secondary)
                // Centro da bolinha na altura das minúsculas.
                .alignmentGuide(.firstTextBaseline) { $0[.bottom] + dot * 0.35 }
                .frame(width: column)
                inline(value)
            }
            .padding(.leading, CGFloat(level) * 20)
        case .numbered(let level, let marker, let value):
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(marker).monospacedDigit().foregroundStyle(.secondary)
                inline(value)
            }
            .padding(.leading, CGFloat(level) * 18)
        case .task(let level, let done, let value, let line):
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Button { onToggle?(line) } label: {
                    Image(systemName: done ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle(done ? Color.accentColor : Color.secondary)
                        .contentTransition(.symbolEffect(.replace))
                        .frame(width: column)
                        // Área de toque de ~44 pt sem afastar as linhas.
                        .padding(11).contentShape(.rect).padding(-11)
                }
                .buttonStyle(.plain)
                inline(value)
                    .strikethrough(done)
                    .foregroundStyle(done ? .secondary : .primary)
            }
            .padding(.leading, CGFloat(level) * 20)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: value))
            .accessibilityValue(done ? "Concluída" : "Pendente")
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { onToggle?(line) }
        case .paragraph(let value):
            inline(value)
        case .image(let description, let path):
            if let base, !path.contains(".."),
               let image = UIImage(contentsOfFile: base.appendingPathComponent(path).path) {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: .infinity, maxHeight: 420)
                    .clipShape(.rect(cornerRadius: 14))
                    .accessibilityLabel(description.isEmpty ? "Imagem" : description)
                    .padding(.vertical, 4)
            } else {
                Label("Imagem não disponível neste aparelho", systemImage: "photo")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        case .space:
            Color.clear.frame(height: 4)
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
                let stale = !original && (note.review?.version != note.version || note.review?.source != note.content)
                VStack(alignment: .leading, spacing: 16) {
                    if stale {
                        Label("A nota mudou depois que a revisão começou. Confira o texto atual antes de substituir.",
                              systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                        section("Entrada da revisão", note.review?.source ?? "")
                    }
                    section("Texto atual", note.content)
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
            // O cabeçalho (categoria, linha-resumo, data) continua como estava.
            note.body = note.meta.join(text)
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
