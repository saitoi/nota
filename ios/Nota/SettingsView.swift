import SwiftUI

/// Ajustes que valem na hora, como nos Ajustes do iPhone. Só conectar ao servidor pede um toque.
struct SettingsView: View {
    @EnvironmentObject private var book: Notebook
    @State private var address = ""
    @State private var key = ""
    @State private var newKey = ""
    @State private var hasKey = false
    @State private var voiceStatus = "Verificando…"
    @State private var voiceReady = false
    @State private var preparing = false
    @State private var disconnect = false
    @State private var authorize = false
    @AppStorage(NoteFinder.modeKey) private var hybridSearch = true
    @AppStorage(SpeechModel.key) private var speechModel = SpeechModel.whisper.rawValue
    @State private var fetching: Double?
    @State private var cohereReady = false

    private var origin: String { book.settings.origin }
    private var connected: Bool { !origin.isEmpty && hasKey }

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
            } header: {
                Text("Transcrição")
            } footer: {
                Text(speechModel == SpeechModel.cohere.rawValue
                     ? "O Cohere Nano está em teste: é mais rápido, mas leva uns 20 s para se preparar na primeira transcrição depois que o app abre. Se ele falhar, o Whisper transcreve. Funciona sem internet."
                     : "O áudio é transcrito no próprio iPhone, sem internet.")
            }

            Section {
                Toggle("Revisar o texto após o ditado", isOn: Binding(get: { book.settings.automaticReview },
                                                                      set: { book.setReview($0) }))
                    .disabled(Reviewer.unavailable != nil)
            } footer: {
                Text(Reviewer.unavailable ?? "O Apple Intelligence sugere correções; você confere antes de aceitar.")
            }

            Section {
                Toggle("Buscar também por assunto", isOn: $hybridSearch)
                    .disabled(Reviewer.unavailable != nil)
            } footer: {
                Text("Encontra notas ligadas ao que você buscou, mesmo sem as mesmas palavras. Usa o Apple Intelligence no iPhone.")
            }

            Section {
                if connected {
                    LabeledContent("Servidor", value: URL(string: origin)?.host() ?? origin)
                    Toggle("Sincronizar", isOn: Binding(get: { book.settings.enabled },
                                                        set: { book.setSyncing($0) }))
                    Toggle("Enviar áudio e imagens", isOn: Binding(get: { book.settings.uploadsMedia },
                                                                    set: { book.setSendMedia($0) }))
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
                    Button("Desconectar este iPhone", role: .destructive) { disconnect = true }
                        .disabled(book.syncing)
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
            } header: {
                Text("Servidor pessoal")
            } footer: {
                Text(connected
                     ? "O servidor guarda uma cópia das notas, e quem o administra pode lê-las."
                     : "Opcional: guarda uma cópia das notas num servidor seu.")
            }

            if connected && book.settings.enabled {
                Section("Sincronização") {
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
        .navigationTitle("Ajustes")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            address = origin
            hasKey = !origin.isEmpty && (try? TokenVault.read(origin)) != nil
        }
        .task { await check(install: false) }
        .onChange(of: speechModel) { Task { await check(install: false) } }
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
            }
        } message: {
            Text("As notas continuam no iPhone. Para conectar de novo, use a chave de acesso.")
        }
    }

    @ViewBuilder
    private func count(_ title: String, _ value: Int) -> some View {
        if value > 0 { LabeledContent(title, value: "\(value)") }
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
