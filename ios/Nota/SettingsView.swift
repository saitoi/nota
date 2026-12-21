import SwiftUI

struct SettingsView: View {
    @EnvironmentObject private var book: Notebook
    @Environment(\.dismiss) private var dismiss
    @State private var address = ""
    @State private var token = ""
    @State private var enabled = false
    @State private var review = false
    @State private var voiceStatus = "Verificando recursos locais…"
    @State private var preparing = false
    @State private var forget = false
    @State private var authorize = false

    var body: some View {
        Form {
            Section {
                Text(voiceStatus)
                if preparing {
                    ProgressView("Preparando o idioma")
                } else {
                    Button("Preparar português do Brasil") { Task { await check(install: true) } }
                }
            } header: {
                Text("Transcrição no aparelho")
            } footer: {
                Text("A preparação pode baixar recursos da Apple. A transcrição acontece no iPhone; a gravação fica aqui até você usar Apagar áudio.")
            }

            Section {
                Toggle("Revisar automaticamente após o ditado", isOn: $review)
            } header: {
                Text("Revisão local")
            } footer: {
                Text(Reviewer.unavailable ?? "O Apple Intelligence pode sugerir uma revisão. Confira os nomes, valores e o sentido antes de aceitar.")
            }

            Section {
                Toggle("Sincronizar com o VPS", isOn: $enabled)
                TextField("https://notas.exemplo.com", text: $address)
                    .accessibilityLabel("Endereço do servidor")
                    .keyboardType(.URL)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .disabled(!book.settings.origin.isEmpty)
                SecureField(book.settings.origin.isEmpty ? "Token do iPhone" : "Novo token, se necessário", text: $token)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                if !book.settings.origin.isEmpty {
                    Toggle("Enviar áudio e imagens", isOn: Binding(get: { book.settings.uploadsMedia },
                                                                    set: { book.setSendMedia($0) }))
                    Button("Remover token deste iPhone", role: .destructive) { forget = true }
                        .disabled(book.syncing)
                }
            } header: {
                Text("Servidor pessoal")
            } footer: {
                Text("A origem fica vinculada ao banco. O administrador do VPS poderá ler títulos, textos confirmados, exclusões e histórico. Com o envio de mídia ativo, o áudio (em .m4a) e as imagens vão para a pasta de cada nota no VPS; fora do Modo de Dados Reduzido. A transcrição e o resumo continuam no aparelho.")
            }

            if !book.settings.origin.isEmpty || book.syncing {
                Section("Estado da sincronização") {
                    if book.syncing { ProgressView("Sincronizando") }
                    if let issue = book.syncIssue { Text(issue).foregroundStyle(.secondary) }
                    if let date = book.settings.lastSuccess {
                        LabeledContent("Último sucesso", value: date.formatted(date: .abbreviated, time: .shortened))
                    }
                    LabeledContent("Na fila", value: "\(book.notes.values.filter { $0.hasChanges }.count)")
                    LabeledContent("Conflitos", value: "\(book.notes.values.filter { $0.conflict != nil }.count)")
                    LabeledContent("Aguardando confirmação", value: "\(book.notes.values.filter { $0.unconfirmed && !$0.deleted }.count)")
                }
            }
        }
        .navigationTitle("Ajustes")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Salvar") {
                    if enabled && !book.settings.enabled { authorize = true }
                    else { save() }
                }.disabled(book.syncing)
            }
        }
        .onAppear {
            address = book.settings.origin
            enabled = book.settings.enabled
            review = book.settings.automaticReview
        }
        .task { await check(install: false) }
        .confirmationDialog("Enviar notas para \(address)?", isPresented: $authorize, titleVisibility: .visible) {
            Button("Ativar sincronização") { save() }
        } message: {
            Text("O servidor receberá as notas de texto e as notas de voz que você confirmar. Confira o endereço antes de prosseguir.")
        }
        .confirmationDialog("Parar a sincronização e remover o token?", isPresented: $forget, titleVisibility: .visible) {
            Button("Remover token", role: .destructive) {
                enabled = false
                token = ""
                book.forgetToken()
            }
        }
    }

    private func check(install: Bool) async {
        preparing = true
        defer { preparing = false }
        do { voiceStatus = try await LocalSpeech.prepare(install: install) }
        catch { voiceStatus = (error as? Notice)?.message ?? "Não foi possível preparar o idioma. Confira o espaço disponível e a conexão." }
    }

    private func save() {
        if book.configure(origin: address, token: token, enabled: enabled, review: review) { dismiss() }
    }
}
