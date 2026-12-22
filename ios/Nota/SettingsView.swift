import FoundationModels
import SwiftUI

/// Aba de Ajustes: grupos com ícones, uma página para cada assunto e a busca embaixo.
/// Tudo vale na hora, como nos Ajustes do iPhone. Só conectar ao servidor pede um toque.
struct SettingsView: View {
    @EnvironmentObject private var book: Notebook
    @Environment(\.dismiss) private var dismiss
    @State private var search = ""
    @State private var hasKey = false
    @AppStorage(NoteFinder.modeKey) private var hybridSearch = true
    @AppStorage(SpeechModel.key) private var speechModel = SpeechModel.whisper.rawValue

    private enum Page: String, CaseIterable, Hashable {
        case transcription, review, search, server, sync

        var title: String {
            switch self {
            case .transcription: "Transcrição"
            case .review: "Revisão"
            case .search: "Busca"
            case .server: "Servidor pessoal"
            case .sync: "Sincronização"
            }
        }

        var symbol: String {
            switch self {
            case .transcription: "waveform"
            case .review: "text.badge.checkmark"
            case .search: "magnifyingglass"
            case .server: "globe"
            case .sync: "arrow.triangle.2.circlepath"
            }
        }

        var color: Color {
            switch self {
            case .transcription: .orange
            case .review: .indigo
            case .search: .gray
            case .server: .purple
            case .sync: .green
            }
        }

        /// O que há dentro da página, para a busca encontrar.
        var words: String {
            switch self {
            case .transcription: "áudio voz modelo whisper cohere idioma português ditado"
            case .review: "apple intelligence modelo inteligência correção texto ditado"
            case .search: "assunto palavras apple intelligence"
            case .server: "endereço chave de acesso conectar desconectar"
            case .sync: "enviar áudio imagens conflitos última vez"
            }
        }
    }

    private var connected: Bool { !book.settings.origin.isEmpty && hasKey }

    private func value(_ page: Page) -> String {
        switch page {
        case .transcription: speechModel == SpeechModel.cohere.rawValue ? "Cohere Nano" : "Whisper"
        case .review: book.settings.automaticReview && Reviewer.unavailable == nil ? "Automática" : "Desligada"
        case .search: hybridSearch && Reviewer.unavailable == nil ? "Por assunto" : "Por palavras"
        case .server: connected ? "Conectado" : "Desconectado"
        case .sync:
            if !book.settings.enabled { "Desligada" } else if book.syncing { "Sincronizando" }
            else if book.syncIssue != nil { "Com problema" } else { "Ligada" }
        }
    }

    private var groups: [[Page]] {
        let all: [[Page]] = [[.transcription, .review, .search], connected ? [.server, .sync] : [.server]]
        let wanted = search.trimmingCharacters(in: .whitespaces)
        guard !wanted.isEmpty else { return all }
        return all.map { $0.filter { ($0.title + " " + $0.words).localizedStandardContains(wanted) } }.filter { !$0.isEmpty }
    }

    var body: some View {
        NavigationStack {
            List {
                ForEach(groups, id: \.self) { pages in
                    Section {
                        ForEach(pages, id: \.self) { page in
                            NavigationLink(value: page) {
                                LabeledContent {
                                    Text(value(page)).lineLimit(1)
                                } label: {
                                    SettingsLabel(title: page.title, symbol: page.symbol, color: page.color)
                                }
                            }
                        }
                    }
                }
                if search.isEmpty {
                    Section {
                        LabeledContent {
                            Text(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "")
                        } label: {
                            SettingsLabel(title: "Versão", symbol: "info", color: .blue)
                        }
                    }
                }
            }
            .overlay { if groups.isEmpty { ContentUnavailableView.search(text: search) } }
            .searchable(text: $search, prompt: "Buscar nos Ajustes")
            .navigationTitle("Ajustes")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Fechar", systemImage: "xmark") { dismiss() }
                }
            }
            .navigationDestination(for: Page.self) { page in
                Group {
                    switch page {
                    case .transcription: TranscriptionSettings()
                    case .review: ReviewSettings()
                    case .search: SearchSettings()
                    case .server: ServerSettings(hasKey: $hasKey)
                    case .sync: SyncSettings()
                    }
                }
                .navigationTitle(page.title)
                .navigationBarTitleDisplayMode(.inline)
            }
        }
        .onAppear {
            let origin = book.settings.origin
            hasKey = !origin.isEmpty && (try? TokenVault.read(origin)) != nil
        }
        .overlay(alignment: .bottom) { ToastView().padding(.bottom, 80) }
        .modifier(BookAlert())
    }
}

/// Nome do ajuste com o ícone num quadrado colorido.
private struct SettingsLabel: View {
    let title: String
    let symbol: String
    let color: Color
    @ScaledMetric(relativeTo: .body) private var side: CGFloat = 29

    var body: some View {
        HStack(spacing: 16) {
            Image(systemName: symbol)
                .font(.system(size: side * 0.52, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: side, height: side)
                .background(color.gradient, in: .rect(cornerRadius: side * 0.26))
                .accessibilityHidden(true)
            Text(title).foregroundStyle(Color.primary)
        }
        .padding(.vertical, 4)
    }
}

private struct TranscriptionSettings: View {
    @EnvironmentObject private var book: Notebook
    @State private var voiceStatus = "Verificando…"
    @State private var voiceReady = false
    @State private var preparing = false
    @AppStorage(SpeechModel.key) private var speechModel = SpeechModel.whisper.rawValue
    @State private var fetching: Double?
    @State private var cohereReady = false

    var body: some View {
        Form {
            Section {
                Label {
                    Text(voiceStatus)
                } icon: {
                    Image(systemName: voiceReady ? "checkmark.circle.fill" : "arrow.down.circle")
                        .foregroundStyle(voiceReady ? Color.green : Color.secondary)
                }
                if preparing {
                    ProgressView("Baixando o português do Brasil")
                } else if !voiceReady {
                    Button("Baixar português do Brasil") { Task { await check(install: true) } }
                }
                #if canImport(FluidAudio)
                Picker("Modelo", selection: $speechModel) {
                    Text("Whisper").tag(SpeechModel.whisper.rawValue)
                    Text("Cohere Nano (teste)").tag(SpeechModel.cohere.rawValue)
                }
                if speechModel == SpeechModel.cohere.rawValue && !cohereReady {
                    if let fetching {
                        ProgressView("Baixando o Cohere Nano", value: fetching)
                    } else {
                        Button("Baixar o Cohere Nano (cerca de 435 MB)") { Task { await fetchCohere() } }
                    }
                }
                #endif
            } footer: {
                Text(speechModel == SpeechModel.cohere.rawValue
                     ? "O Cohere Nano está em teste: é mais rápido, mas leva uns 20 s para se preparar na primeira transcrição depois que o app abre. Se ele falhar, o Whisper transcreve. Funciona sem internet."
                     : "O áudio é transcrito no próprio iPhone, sem internet.")
            }
        }
        .task { await check(install: false) }
        .onChange(of: speechModel) { Task { await check(install: false) } }
    }

    #if canImport(FluidAudio)
    private func fetchCohere() async {
        fetching = 0
        defer { fetching = nil }
        do {
            try await EmbeddedCohere.download { value in Task { @MainActor in fetching = value } }
            await check(install: false)
        } catch {
            book.show((error as? Notice)?.message ?? "Não foi possível baixar o modelo. Confira a internet e o espaço livre.")
        }
    }
    #endif

    private func check(install: Bool) async {
        #if canImport(FluidAudio)
        cohereReady = EmbeddedCohere.downloaded
        #endif
        preparing = install
        defer { preparing = false }
        do {
            voiceStatus = try await LocalSpeech.prepare(install: install)
            voiceReady = true
        } catch {
            voiceStatus = (error as? Notice)?.message ?? "Não foi possível baixar o idioma. Confira o espaço livre e a internet."
            voiceReady = false
        }
    }
}

private struct ReviewSettings: View {
    @EnvironmentObject private var book: Notebook

    var body: some View {
        Form {
            Section {
                Toggle("Revisar o texto após o ditado", isOn: Binding(get: { book.settings.automaticReview },
                                                                      set: { book.setReview($0) }))
                    .disabled(Reviewer.unavailable != nil)
            } footer: {
                Text(Reviewer.unavailable ?? "O Apple Intelligence sugere correções; você confere antes de aceitar.")
            }
            Section {
                LabeledContent("Modelo", value: "Apple, no iPhone")
                LabeledContent("Situação", value: Reviewer.unavailable == nil ? "Disponível" : "Indisponível")
                if SystemLanguageModel.default.contextSize > 0 {
                    LabeledContent("Texto por vez", value: "\(SystemLanguageModel.default.contextSize.formatted()) tokens")
                }
            } header: {
                Text("Inteligência")
            } footer: {
                Text("Faz os resumos, os acréscimos, a busca por assunto e o assistente. O iOS não informa a versão do modelo. Suas notas não saem do iPhone para isso.")
            }
        }
    }
}

private struct SearchSettings: View {
    @AppStorage(NoteFinder.modeKey) private var hybridSearch = true

    var body: some View {
        Form {
            Section {
                Toggle("Buscar também por assunto", isOn: $hybridSearch)
                    .disabled(Reviewer.unavailable != nil)
            } footer: {
                Text("Encontra notas ligadas ao que você buscou, mesmo sem as mesmas palavras. Usa o Apple Intelligence no iPhone.")
            }
        }
    }
}

private struct ServerSettings: View {
    @EnvironmentObject private var book: Notebook
    @Binding var hasKey: Bool
    @State private var address = ""
    @State private var key = ""
    @State private var newKey = ""
    @State private var disconnect = false
    @State private var authorize = false

    private var origin: String { book.settings.origin }
    private var connected: Bool { !origin.isEmpty && hasKey }

    var body: some View {
        Form {
            Section {
                if connected {
                    LabeledContent("Servidor", value: URL(string: origin)?.host() ?? origin)
                    SecureField("Nova chave de acesso", text: $newKey)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    if !newKey.isEmpty {
                        Button("Trocar a chave") {
                            if book.configure(origin: origin, token: newKey, enabled: book.settings.enabled,
                                              review: book.settings.automaticReview) {
                                newKey = ""
                                book.show("Chave de acesso trocada")
                            }
                        }
                    }
                } else {
                    TextField("https://notas.exemplo.com", text: $address)
                        .accessibilityLabel("Endereço do servidor")
                        .keyboardType(.URL)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .disabled(!origin.isEmpty)
                    SecureField("Chave de acesso", text: $key)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    Button("Conectar") { authorize = true }
                        .disabled(address.isEmpty || key.isEmpty || book.syncing)
                }
            } footer: {
                Text(connected
                     ? "O servidor guarda uma cópia das notas, e quem o administra pode lê-las."
                     : "Opcional: guarda uma cópia das notas num servidor seu.")
            }
            if connected {
                Section {
                    Button("Desconectar este iPhone", role: .destructive) { disconnect = true }
                        .disabled(book.syncing)
                }
            }
        }
        .onAppear { if address.isEmpty { address = origin } }
        .confirmationDialog("Enviar notas para \(address)?", isPresented: $authorize, titleVisibility: .visible) {
            Button("Conectar e sincronizar") {
                if book.configure(origin: address, token: key, enabled: true, review: book.settings.automaticReview) {
                    key = ""
                    hasKey = true
                }
            }
        } message: {
            Text("O servidor recebe as notas de texto e as notas de voz que você confirmar.")
        }
        .confirmationDialog("Desconectar este iPhone do servidor?", isPresented: $disconnect, titleVisibility: .visible) {
            Button("Desconectar", role: .destructive) {
                book.forgetToken()
                hasKey = false
                address = origin
            }
        } message: {
            Text("As notas continuam no iPhone. Para conectar de novo, use a chave de acesso.")
        }
    }
}

private struct SyncSettings: View {
    @EnvironmentObject private var book: Notebook

    var body: some View {
        Form {
            Section {
                Toggle("Sincronizar", isOn: Binding(get: { book.settings.enabled }, set: { book.setSyncing($0) }))
                Toggle("Enviar áudio e imagens", isOn: Binding(get: { book.settings.uploadsMedia },
                                                                set: { book.setSendMedia($0) }))
            }
            if book.settings.enabled {
                Section {
                    if book.syncing { ProgressView("Sincronizando") }
                    if let issue = book.syncIssue { Text(issue).foregroundStyle(.secondary) }
                    if let date = book.settings.lastSuccess {
                        LabeledContent("Última vez", value: date.formatted(date: .abbreviated, time: .shortened))
                    }
                    count("Aguardando envio", book.notes.values.filter { $0.hasChanges }.count)
                    count("Conflitos", book.notes.values.filter { $0.conflict != nil }.count)
                    count("Notas de voz a confirmar", book.notes.values.filter { $0.unconfirmed && !$0.deleted }.count)
                    Button("Sincronizar agora") { book.sync(manual: true) }
                        .disabled(book.syncing)
                }
            }
        }
    }

    @ViewBuilder
    private func count(_ title: String, _ value: Int) -> some View {
        if value > 0 { LabeledContent(title, value: "\(value)") }
    }
}
