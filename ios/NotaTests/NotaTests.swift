import AVFoundation
import Foundation
import XCTest
import FoundationModels
@testable import Nota

final class NotaTests: XCTestCase {
    func testNotesAreGroupedByLocalDayWithLatestTimeFirst() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: -3 * 3600))
        let formatter = ISO8601DateFormatter()
        var evening = Note()
        evening.created = try XCTUnwrap(formatter.date(from: "2026-12-21T02:50:00Z"))
        var morning = Note()
        morning.created = try XCTUnwrap(formatter.date(from: "2026-12-20T12:00:00Z"))
        var nextDay = Note()
        nextDay.created = try XCTUnwrap(formatter.date(from: "2026-12-21T03:10:00Z"))
        let groups = NoteDay.grouped([morning, evening, nextDay], calendar: calendar)
        XCTAssertEqual(groups.count, 2)
        XCTAssertEqual(groups[0].notes.map(\.id), [nextDay.id])
        XCTAssertEqual(groups[1].notes.map(\.id), [evening.id, morning.id])
        XCTAssertEqual(groups[1].latest, evening.created)
        XCTAssertEqual(calendar.component(.day, from: groups[1].id), 20)
    }

    func testDayGroupingHandlesEmptyInputAndStableOrdering() {
        XCTAssertTrue(NoteDay.grouped([]).isEmpty)
        var first = Note()
        first.id = "a"
        var second = Note()
        second.id = "b"
        second.created = first.created
        XCTAssertEqual(NoteDay.grouped([second, first]).first?.notes.map(\.id), ["a", "b"])
    }

    func testDayGroupingChangesWhenTimeZoneChanges() throws {
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        var local = utc
        local.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: -3 * 3600))
        let formatter = ISO8601DateFormatter()
        var first = Note()
        first.created = try XCTUnwrap(formatter.date(from: "2026-12-20T23:30:00Z"))
        var second = Note()
        second.created = try XCTUnwrap(formatter.date(from: "2026-12-21T01:30:00Z"))
        XCTAssertEqual(NoteDay.grouped([first, second], calendar: utc).count, 2)
        XCTAssertEqual(NoteDay.grouped([first, second], calendar: local).count, 1)
    }

    func testBundledWhisperTranscribesSyntheticPortugueseLocally() async throws {
        let fixture = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "parte-0001", withExtension: "caf", subdirectory: "Fixtures"))
        let directory = try folder()
        let audio = directory.appendingPathComponent("parte-0001.caf")
        try FileManager.default.copyItem(at: fixture, to: audio)
        let before = try Data(contentsOf: audio)
        let readiness = try await LocalSpeech.prepare(install: false)
        XCTAssertTrue(readiness.contains("offline"))
        let clock = ContinuousClock()
        var result: (text: String, damaged: Bool) = ("", false)
        let elapsed = try await clock.measure { result = try await LocalSpeech.transcribe(directory) }
        // Áudio sintético de 7,3 s; o tempo inclui carregar o modelo.
        print("NOTA-MEDICAO whisper=\(LocalSpeech.bundledWhisper?.lastPathComponent ?? "-") tempo=\(elapsed) texto=\(result.text)")
        XCTAssertGreaterThan(result.text.count, 20)
        XCTAssertTrue(["1.500", "1500", "mil e quinhentos"].contains { result.text.contains($0) }, result.text)
        XCTAssertFalse(result.damaged)
        XCTAssertEqual(try Data(contentsOf: audio), before)
    }

    func testSummaryKeepsTranscriptAndRequiresCurrentVersion() throws {
        var note = Note()
        note.body = "Não pagar os R$ 1.500 antes de sexta. Perguntar à Ana se o host é o kvm02."
        note.changed()
        let original = note.body
        note.summary = NoteSummary(source: original, version: note.version,
                                   title: "Pagamento e host", text: "Confirmar os detalhes antes de pagar.")
        var edited = note
        edited.body += " Alteração posterior."
        edited.changed()
        XCTAssertThrowsError(try edited.acceptSummary())
        XCTAssertTrue(edited.body.hasSuffix("Alteração posterior."))
        try note.acceptSummary()
        XCTAssertEqual(note.title, "Pagamento e host")
        XCTAssertTrue(note.body.hasSuffix(original))
        XCTAssertTrue(note.content.hasPrefix("## Resumo"))
        XCTAssertNotNil(note.meta.created)
        XCTAssertNil(note.summary)
        XCTAssertEqual(note.pending?.body, note.body)
    }

    func testExistingNotesDecodeWithoutSummaryAndProposalSurvivesRestart() throws {
        let encoded = try JSONEncoder().encode(Note())
        XCTAssertNil(try JSONDecoder().decode(Note.self, from: encoded).summary)
        let root = try folder()
        let database = try Ledger(root: root)
        let identifier = try database.create(voice: true).id
        try database.update(identifier) {
            $0.body = "Transcrição de teste"
            $0.summary = NoteSummary(source: $0.body, version: $0.version, title: "Teste", text: "Resumo")
        }
        let reopened = try Ledger(root: root)
        XCTAssertEqual(reopened.notes[identifier]?.summary?.text, "Resumo")
        XCTAssertNil(try reopened.prepare(identifier))
    }

    private func folder() throws -> URL {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent(newID(), isDirectory: true)
        try FileManager.default.createDirectory(at: path, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: path) }
        return path
    }

    private func server(_ id: String, _ rev: Int, _ body: String, deleted: Bool = false) -> RemoteNote {
        RemoteNote(id: id, rev: rev, title: "", body: body, deleted: deleted, updatedAt: "2026-12-20T12:30:00Z")
    }

    func testInterruptedCaptureCanReopenWithoutUpload() throws {
        let root = try folder()
        let db = try Ledger(root: root)
        let id = try db.create(voice: true).id
        let next = try Ledger(root: root)
        try next.recover()
        XCTAssertEqual(next.notes[id]?.voice?.state, .interrupted)
        XCTAssertNil(try next.prepare(id))
    }

    func testVoiceIsConfirmedByTranscriptionAndSerializesOnlyPublicFields() throws {
        let db = try Ledger(root: folder())
        let id = try db.create(voice: true).id
        XCTAssertNil(try db.prepare(id), "uma gravação em andamento não sincroniza")
        try db.update(id) {
            $0.voice?.state = .processing
            $0.record("fala privada", startingAt: 0)
            $0.review = Review(source: "fala privada", version: $0.version, suggestion: "sugestão")
            $0.body = "versão editada"
            $0.changed()
        }
        XCTAssertEqual(db.notes[id]?.voice?.confirmed, true)
        let operation = try XCTUnwrap(db.prepare(id))
        let data = try JSONEncoder().encode(operation)
        let wire = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(Set(wire.keys), ["id", "opId", "base", "title", "body", "deleted"])
        XCTAssertEqual(wire["body"] as? String, "versão editada")
        XCTAssertEqual(db.notes[id]?.voice?.original, "fala privada")
        XCTAssertEqual(db.notes[id]?.review?.suggestion, "sugestão")
    }

    func testVoiceEditedDuringRecognitionPreservesBothTexts() throws {
        var note = Note(voice: Voice(state: .processing))
        note.body = "Texto posterior"
        note.changed()
        note.record("Original", startingAt: 0)
        XCTAssertEqual(note.body, "Texto posterior")
        XCTAssertEqual(note.voice?.original, "Original")
        XCTAssertEqual(note.pending?.body, "Texto posterior")
        note.record("Não substituir", startingAt: 1)
        XCTAssertEqual(note.voice?.original, "Original")
    }

    func testResponseLostAndEditDuringSendSurviveRestart() throws {
        let root = try folder()
        let db = try Ledger(root: root)
        let id = try db.create().id
        try db.update(id) { $0.body = "A"; $0.changed() }
        let first = try XCTUnwrap(db.prepare(id))
        try db.update(id) { $0.body = "B"; $0.changed() }
        let restarted = try Ledger(root: root)
        XCTAssertEqual(try restarted.prepare(id), first)
        try restarted.update(id) { try $0.acknowledge(first, with: server(id, 1, "A"), rejected: false) }
        let second = try XCTUnwrap(restarted.prepare(id))
        XCTAssertNotEqual(first.opId, second.opId)
        XCTAssertEqual(second.body, "B")
        XCTAssertEqual(second.base, 1)
        XCTAssertEqual(restarted.notes[id]?.isSynced, false)
        try restarted.update(id) { try $0.acknowledge(second, with: server(id, 2, "B"), rejected: false) }
        XCTAssertEqual(restarted.notes[id]?.isSynced, true)
    }

    func testFailedTransactionRollsBackQueueAndText() throws {
        let root = try folder()
        let db = try Ledger(root: root)
        let id = try db.create().id
        try db.update(id) { $0.body = "Salvo"; $0.changed() }
        let pending = db.notes[id]?.pending
        XCTAssertThrowsError(try db.update(id, archiveOld: true) {
            $0.title = String(repeating: "á", count: 513)
            $0.changed()
        })
        let disk = try Ledger(root: root)
        XCTAssertEqual(disk.notes[id]?.pending, pending)
        XCTAssertEqual(disk.notes[id]?.title, "")
        XCTAssertTrue(try disk.history(id).isEmpty)
    }

    func testPageAndCursorCommitTogether() throws {
        let root = try folder()
        let db = try Ledger(root: root)
        let id = newID()
        let a = server(id, 1, "V1")
        let bad = server("identificador inválido", 2, "Inválida")
        XCTAssertThrowsError(try db.apply(ChangePage(notes: [a, bad], cursor: 2, hasMore: false)))
        let disk = try Ledger(root: root)
        XCTAssertEqual(disk.settings.cursor, 0)
        XCTAssertNil(disk.notes[id])
        try disk.apply(ChangePage(notes: [a, server(id, 2, "V1", deleted: true)], cursor: 2, hasMore: false))
        try disk.apply(ChangePage(notes: [a], cursor: 3, hasMore: false))
        let next = try Ledger(root: root)
        XCTAssertEqual(next.settings.cursor, 3)
        XCTAssertEqual(next.notes[id]?.isTrashed, true)
        XCTAssertEqual(next.notes[id]?.rev, 2)
        XCTAssertEqual(try next.history(id).first?.body, "V1")
    }

    func testRemoteDeleteConflictsWithLocalEditAndCanMerge() throws {
        let db = try Ledger(root: folder())
        let id = newID()
        try db.apply(ChangePage(notes: [server(id, 1, "Base")], cursor: 1, hasMore: false))
        try db.update(id) { $0.body = "Local"; $0.changed() }
        let op = try XCTUnwrap(db.prepare(id))
        let remote = server(id, 2, "Base", deleted: true)
        try db.update(id) { try $0.acknowledge(op, with: remote, rejected: true) }
        try db.apply(ChangePage(notes: [remote], cursor: 2, hasMore: false))
        XCTAssertEqual(db.notes[id]?.conflict, remote)
        XCTAssertEqual(db.notes[id]?.body, "Local")
        XCTAssertNil(try db.prepare(id))
        try db.update(id, archiveOld: true) {
            try $0.resolve(usingRemote: false, expected: remote, merged: "Local e Base")
        }
        let merged = try XCTUnwrap(db.prepare(id))
        XCTAssertEqual(merged.base, 2)
        XCTAssertFalse(merged.deleted)
        XCTAssertEqual(merged.body, "Local e Base")
    }

    func testLocalDeletionRemainsVisibleUntilConflictIsResolved() throws {
        let db = try Ledger(root: folder())
        let id = newID()
        try db.apply(ChangePage(notes: [server(id, 1, "Base")], cursor: 1, hasMore: false))
        try db.update(id) { $0.deleted = true; $0.changed() }
        let remote = server(id, 2, "Remota")
        try db.apply(ChangePage(notes: [remote], cursor: 2, hasMore: false))
        XCTAssertEqual(db.notes[id]?.isTrashed, false)
        try db.update(id) { try $0.resolve(usingRemote: true, expected: remote) }
        XCTAssertEqual(db.notes[id]?.body, "Remota")
        XCTAssertEqual(db.notes[id]?.isSynced, true)
    }

    func testOriginAndCredentialBoundary() throws {
        XCTAssertEqual(try SyncAPI.validate("https://notas.example/"), "https://notas.example")
        XCTAssertEqual(try SyncAPI.validate("http://127.0.0.1:8800"), "http://127.0.0.1:8800")
        XCTAssertNoThrow(try SyncAPI.validate("http://[::1]:8800"))
        for url in ["http://notas.example", "http://localhost.example", "https://user@host",
                    "https://host?token=x", "https://host/rota", "file:///arquivo"] {
            XCTAssertThrowsError(try SyncAPI.validate(url))
        }
        let db = try Ledger(root: folder())
        try db.configure { $0.origin = "https://notas.example" }
        XCTAssertThrowsError(try db.configure { $0.origin = "https://outro.example" })
    }

    func testRevisaoCritica() {
        let input = "Não pagar os R$ 1.500 antes de sexta. Perguntar à Ana se o host é o kvm02"
        XCTAssertTrue(Reviewer.safe(input, input + "."))
        for (old, new) in [("Não ", ""), ("1.500", "150"), ("sexta", "quinta"),
                           ("Ana", "Bia"), ("kvm02", "kvm03"), ("Perguntar à Ana se o host", "O host")] {
            XCTAssertFalse(Reviewer.safe(input, input.replacingOccurrences(of: old, with: new)))
        }
        XCTAssertFalse(Reviewer.safe(input, input + ". Sim, é esse."))
        XCTAssertFalse(Reviewer.safe(input, String(input.prefix(45))))
        XCTAssertTrue(Reviewer.safe("As nota foi salva", "As notas foram salvas."))
        XCTAssertTrue(Reviewer.safe("Vou fazer fazer isso", "Vou fazer isso."))
    }

    func testLongNotesAreSplitWithoutLoss() throws {
        let value = String(repeating: "Vou escrever aqui. ", count: 181) + "\n\nFim."
        let blocks = try Reviewer.blocks(value)
        XCTAssertGreaterThan(blocks.count, 1)
        XCTAssertEqual(blocks.map { $0.0 + $0.1 }.joined(), value)
        XCTAssertTrue(blocks.allSatisfy { $0.0.count <= 1100 })
    }

    func testMarkdownHasNoPrivateMetadata() {
        let note = Note(title: "Nota", body: "Texto", voice: Voice(original: "bruto"))
        XCTAssertEqual(MarkdownFile(note).text, "# Nota\n\nTexto")
    }

    func testAudioPartsReopenInOrderAndOriginalsSurviveJoin() throws {
        let root = try folder()
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1))
        for number in [2, 0, 1] {
            let url = root.appendingPathComponent(String(format: "parte-%08d.caf", number))
            let output = try AVAudioFile(forWriting: url, settings: format.settings)
            let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 1600))
            buffer.frameLength = 1600
            for i in 0..<1600 { buffer.floatChannelData?[0][i] = Float(number) * 0.1 }
            try output.write(from: buffer)
            output.close()
        }
        let clips = try Clips.readable(in: root)
        XCTAssertFalse(clips.damaged)
        XCTAssertEqual(clips.files.first?.lastPathComponent, "parte-00000000.caf")
        let result = root.appendingPathComponent("copia.caf")
        try Clips.join(clips.files, to: result)
        XCTAssertEqual(try AVAudioFile(forReading: result).length, 4800)
        XCTAssertEqual(try Clips.files(in: root).count, 3)
    }

    func testSummarizedBodySplitsAndRecomposesWithoutLoss() throws {
        let markdown = NoteSummary(source: "Fala completa.\n\nSegundo parágrafo.", version: 1,
                                   title: "T", text: "Resumo curto.").markdown
        var parts = try XCTUnwrap(SummarizedBody(markdown))
        XCTAssertEqual(parts.summary, "Resumo curto.")
        XCTAssertEqual(parts.transcript, "Fala completa.\n\nSegundo parágrafo.")
        XCTAssertEqual(parts.markdown, markdown)
        parts.summary = "Resumo editado."
        XCTAssertEqual(SummarizedBody(parts.markdown)?.transcript, "Fala completa.\n\nSegundo parágrafo.")
        XCTAssertNil(SummarizedBody("Texto comum sem resumo."))
        XCTAssertNil(SummarizedBody("## Resumo\n\nSem a seção de transcrição."))
    }

    func testSummaryWithInventedNumbersIsDetected() {
        let source = "Não pagar os R$ 1.500 antes de sexta. Perguntar à Ana se o host é o kvm02."
        XCTAssertFalse(SummaryCheck.inventsNumbers(source: source, summary: "Não pagar R$ 1500 antes de sexta; host kvm02."))
        XCTAssertTrue(SummaryCheck.inventsNumbers(source: source, summary: "Pagar R$ 2.000 na sexta."))
        XCTAssertTrue(SummaryCheck.inventsNumbers(source: source, summary: "Até 20/12."))
    }

    func testWhisperBatchCutsAtQuietPointAndSkipsSilence() {
        let rate = WhisperBatch.rate
        var samples = (0..<(rate * 34)).map { index in Float(sin(Double(index) * 0.05) * 0.3) }
        let quiet = rate * 27
        for index in quiet..<(quiet + rate / 2) { samples[index] = 0 }
        let cut = WhisperBatch.cut(samples)
        XCTAssertTrue((quiet...(quiet + rate / 2)).contains(cut), "corte em \(cut)")
        XCTAssertEqual(WhisperBatch.cut(Array(samples.prefix(rate * 10))), rate * 10)
        XCTAssertTrue(WhisperBatch.silent(ArraySlice(repeating: 0.0005, count: rate)))
        XCTAssertFalse(WhisperBatch.silent(samples[0..<rate]))
        XCTAssertEqual(WhisperBatch.clean(" Primeira frase.\n Legendas pela comunidade Amara.org\n  Segunda   frase."),
                       "Primeira frase.\nSegunda frase.")
    }

    func testInterruptedTranscriptionIsRetriedAtMostTwice() throws {
        let root = try folder()
        let db = try Ledger(root: root)
        let id = try db.create(voice: true).id
        try db.update(id) { $0.voice?.state = .processing; $0.voice?.attempts = 1 }
        XCTAssertEqual(try Ledger(root: root).recover(), [id])
        let again = try Ledger(root: root)
        try again.update(id) { $0.voice?.state = .processing; $0.voice?.attempts = 2 }
        XCTAssertEqual(try Ledger(root: root).recover(), [])
        let recording = try Ledger(root: root)
        let capture = try recording.create(voice: true).id
        XCTAssertFalse(try Ledger(root: root).recover().contains(capture))
    }

    func testRowPreviewSkipsMarkdownHeadingsAndStartsWithSummary() {
        var note = Note()
        note.title = "Reunião"
        note.body = SummarizedBody(summary: "Decidir a pauta.", transcript: "Fala completa.").markdown
        XCTAssertEqual(note.preview, "Decidir a pauta.")
        note.title = ""
        note.body = "# Ideia\nDetalhe"
        XCTAssertEqual(note.heading, "Ideia")
        XCTAssertEqual(note.preview, "Detalhe")
    }

    /// Ponta a ponta com um servidor real. Executado por macos/testar_sincronizacao.sh,
    /// que sobe o servidor local, cria notas pela CLI e confere o resultado depois.
    @MainActor
    func testLiveSyncWithLocalServer() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let address = env["NOTA_SYNC_URL"], let token = env["NOTA_SYNC_TOKEN"] else {
            throw XCTSkip("Defina NOTA_SYNC_URL e NOTA_SYNC_TOKEN para testar com o servidor local.")
        }
        let origin = try SyncAPI.validate(address)
        try TokenVault.store(token, origin: origin)
        addTeardownBlock { try? TokenVault.forget(origin) }
        func phone() throws -> Ledger {
            let db = try Ledger(root: try folder())
            try db.configure { $0.origin = origin; $0.enabled = true }
            return db
        }
        let first = try phone(), second = try phone()

        // 1. Os dois aparelhos recebem a nota criada na CLI.
        try await Synchronizer.run(first) {}
        try await Synchronizer.run(second) {}
        let shared = try XCTUnwrap(first.notes.values.first { $0.body.hasPrefix("Criada na CLI") }).id
        XCTAssertEqual(second.notes[shared]?.body, first.notes[shared]?.body)

        // 2. O primeiro edita e cria uma nota; ambas sincronizam.
        try first.update(shared) { $0.body += "\nEditada no iPhone."; $0.changed() }
        let created = try first.create().id
        try first.update(created) { $0.title = "Do iPhone"; $0.body = "Criada no iPhone."; $0.changed() }
        try await Synchronizer.run(first) {}
        XCTAssertEqual(first.notes[shared]?.isSynced, true)
        XCTAssertEqual(first.notes[created]?.isSynced, true)

        // 3. O segundo editou a mesma base sem saber: conflito preservado, sem perda.
        try second.update(shared) { $0.body += "\nEditada no segundo aparelho."; $0.changed() }
        try await Synchronizer.run(second) {}
        let remote = try XCTUnwrap(second.notes[shared]?.conflict)
        XCTAssertTrue(remote.body.contains("Editada no iPhone."))
        XCTAssertTrue(second.notes[shared]?.body.contains("Editada no segundo aparelho.") == true)

        // 4. Combinação resolve o conflito e chega ao primeiro aparelho.
        let merged = remote.body + "\nEditada no segundo aparelho."
        try second.update(shared, archiveOld: true) { try $0.resolve(usingRemote: false, expected: remote, merged: merged) }
        try await Synchronizer.run(second) {}
        XCTAssertEqual(second.notes[shared]?.isSynced, true)
        try await Synchronizer.run(first) {}
        XCTAssertEqual(first.notes[shared]?.body, merged)
        XCTAssertEqual(second.notes[created]?.title, "Do iPhone")

        // 5. Exclusão no primeiro chega ao segundo como exclusão, sem ressuscitar.
        try first.update(created) { $0.deleted = true; $0.changed() }
        try await Synchronizer.run(first) {}
        try await Synchronizer.run(second) {}
        XCTAssertEqual(second.notes[created]?.deleted, true)
        try await Synchronizer.run(second) {}
        XCTAssertEqual(second.notes[created]?.deleted, true)

        // 6. Reenvio idempotente: a mesma operação enviada de novo não duplica revisões.
        try first.update(shared) { $0.body += "\nÚltima linha."; $0.changed() }
        let operation = try XCTUnwrap(first.prepare(shared))
        let api = try SyncAPI(origin: origin, token: token)
        defer { api.close() }
        let (once, _) = try await api.send(operation)
        let (twice, _) = try await api.send(operation)
        XCTAssertEqual(once.rev, twice.rev)
        try first.update(shared) { try $0.acknowledge(operation, with: once, rejected: false) }
        try await Synchronizer.run(first) {}
        XCTAssertEqual(first.notes[shared]?.isSynced, true)
    }

    func testMarkdownBlocksRenderListsTasksAndHeadings() {
        let text = "## Pauta\n- Comprar pão\n  - integral\n- [ ] Ligar para Ana\n- [x] Enviar relatório\n1. Primeiro\n\n\nTexto com **ênfase**."
        XCTAssertEqual(MarkdownBlock.parse(text), [
            .heading(2, "Pauta"), .bullet(0, "Comprar pão"), .bullet(1, "integral"),
            .task(0, false, "Ligar para Ana", line: 3), .task(0, true, "Enviar relatório", line: 4),
            .numbered(0, "1.", "Primeiro"), .space, .paragraph("Texto com **ênfase**.")])
        let toggled = MarkdownBlock.toggleTask(in: text, line: 3)
        XCTAssertTrue(toggled.contains("- [x] Ligar para Ana"))
        XCTAssertEqual(MarkdownBlock.toggleTask(in: toggled, line: 3), text)
        XCTAssertEqual(MarkdownBlock.parse(""), [])
        XCTAssertEqual(MarkdownBlock.parse("#hashtag"), [.paragraph("#hashtag")])
    }

    func testSummaryIsAppliedOnlyToTheUnchangedNoteAndKeepsUserTitle() throws {
        var note = Note()
        note.body = "Fala sobre a pauta."
        note.changed()
        let proposal = NoteSummary(source: note.body, version: note.version, title: "Pauta", text: "- Decidir a pauta")
        var titled = note
        titled.title = "Meu título"
        try titled.apply(summary: proposal)
        XCTAssertEqual(titled.title, "Meu título")
        try note.apply(summary: proposal)
        XCTAssertEqual(note.title, "Pauta")
        XCTAssertEqual(SummarizedBody(note.body)?.transcript, "Fala sobre a pauta.")
        XCTAssertEqual(note.summarySource, "Fala sobre a pauta.")
        var stale = note
        stale.body += " mais"
        stale.changed()
        XCTAssertThrowsError(try stale.apply(summary: proposal))
    }

    func testSilentRecordingIsDiscardedButSyncedNotesAreNot() throws {
        let root = try folder()
        let db = try Ledger(root: root)
        let id = try db.create(voice: true).id
        try FileManager.default.createDirectory(at: db.audioDirectory(id), withIntermediateDirectories: true)
        XCTAssertThrowsError(try Clips.readable(in: db.audioDirectory(id))) { error in
            XCTAssertTrue((error as? Notice)?.noSpeech == true)
        }
        try db.discard(id)
        XCTAssertNil(db.notes[id])
        XCTAssertFalse(FileManager.default.fileExists(atPath: db.audioDirectory(id).path))
        XCTAssertNil(try Ledger(root: root).notes[id])
        let text = try db.create().id
        try db.update(text) { $0.body = "Texto"; $0.changed() }
        XCTAssertThrowsError(try db.discard(text))
    }

    func testOldUnconfirmedTranscriptionsAreConfirmedOnOpen() throws {
        let root = try folder()
        let db = try Ledger(root: root)
        let id = try db.create(voice: true).id
        try db.update(id) { $0.voice?.state = .ready; $0.voice?.original = "fala"; $0.body = "fala" }
        let reopened = try Ledger(root: root)
        try reopened.recover()
        XCTAssertEqual(reopened.notes[id]?.voice?.confirmed, true)
        XCTAssertNotNil(try reopened.prepare(id))
    }

    func testFrontMatterIsParsedPreservedAndRoundTrips() {
        let body = "---\ncategoria: tarefa\nlinha: Pendências de amanhã\ncriada: 2026-12-21T11:55:00Z\ntag: x\n---\n\n## Resumo\n\n- Item\n\n## Transcrição\n\nFala"
        let (meta, rest) = NoteMeta.split(body)
        XCTAssertEqual(meta.kind, .tarefa)
        XCTAssertEqual(meta.line, "Pendências de amanhã")
        XCTAssertEqual(meta.extra, ["tag: x"])
        XCTAssertNotNil(meta.date)
        XCTAssertTrue(rest.hasPrefix("## Resumo"))
        XCTAssertEqual(meta.join(rest), body)
        let parts = try? XCTUnwrap(SummarizedBody(body))
        XCTAssertEqual(parts?.summary, "- Item")
        XCTAssertEqual(parts?.transcript, "Fala")
        XCTAssertEqual(parts?.markdown, body)
        // Sem cabeçalho, nada muda; um "---" solto no texto não é cabeçalho.
        XCTAssertEqual(NoteMeta.split("Texto comum").rest, "Texto comum")
        XCTAssertEqual(NoteMeta.split("---\nsem fim").rest, "---\nsem fim")
        XCTAssertEqual(NoteMeta().join("Texto"), "Texto")
    }

    func testEditingTheOneLinerKeepsTheRestOfTheNote() throws {
        var note = Note()
        note.body = "---\ncategoria: tarefa\nlinha: Antiga\ncriada: 2026-12-21T11:55:00Z\ntag: x\n---\n\n## Resumo\n\n- Item\n\n## Transcrição\n\nFala"
        let before = note
        note.body = note.body(line: "  Nova: com dois pontos\n")
        XCTAssertEqual(note.meta.line, "Nova: com dois pontos")
        XCTAssertEqual(note.gist, "Nova: com dois pontos")
        XCTAssertEqual(note.content, before.content)
        XCTAssertEqual(note.meta.category, "tarefa")
        XCTAssertEqual(note.meta.created, before.meta.created)
        XCTAssertEqual(note.meta.extra, ["tag: x"])
        // Digitar um espaço no fim não conta como mudança.
        XCTAssertEqual(note.body(line: "Nova: com dois pontos "), note.body)
        // Vazia, a linha sai e a lista volta a mostrar o começo do texto.
        note.body = note.body(line: " ")
        XCTAssertNil(note.meta.line)
        XCTAssertEqual(note.content, before.content)
        // Uma nota sem cabeçalho ganha um.
        var plain = Note()
        plain.body = "Texto comum"
        XCTAssertEqual(plain.body(line: ""), "Texto comum")
        plain.body = plain.body(line: "Resuminho")
        XCTAssertEqual(plain.meta.line, "Resuminho")
        XCTAssertEqual(plain.content, "Texto comum")
    }

    func testNoteMetaFeedsListAndKeepsCreationOrder() throws {
        var note = Note()
        note.created = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-12-20T10:00:00Z"))
        note.body = SummarizedBody(summary: "- Comprar pão", transcript: "Preciso comprar pão.").markdown
        note.set { $0.category = "tarefa"; $0.line = "Comprar pão" }
        XCTAssertEqual(note.category, .tarefa)
        XCTAssertEqual(note.gist, "Comprar pão")
        XCTAssertEqual(note.meta.created, "2026-12-20T10:00:00Z")
        XCTAssertEqual(note.summarySource, "Preciso comprar pão.")
        XCTAssertEqual(note.lines.first, "• Comprar pão")
        // A data da lista é a criação, não a última edição.
        note.changed()
        XCTAssertEqual(note.date, note.created)
        // Remover a categoria preserva a linha e a data.
        note.set { $0.category = nil }
        XCTAssertNil(note.category)
        XCTAssertEqual(note.meta.line, "Comprar pão")
    }

    func testSummaryKeepsChosenCategoryAndAddsLine() throws {
        var note = Note()
        note.body = "Lembrar de ligar para a Ana."
        note.set { $0.category = "registro" }
        note.changed()
        let proposal = NoteSummary(source: note.summarySource, version: note.version, title: "Ligar",
                                   text: "- Ligar para a Ana", line: "Ligar para a Ana", category: "tarefa")
        try note.apply(summary: proposal)
        XCTAssertEqual(note.category, .registro)
        XCTAssertEqual(note.meta.line, "Ligar para a Ana")
        XCTAssertEqual(SummarizedBody(note.body)?.transcript, "Lembrar de ligar para a Ana.")
    }

    func testAppendingVoiceAddsToTranscriptAndSummaryWithoutRewriting() {
        var note = Note()
        note.body = NoteMeta(category: "tarefa").join(
            SummarizedBody(summary: "- [x] Pão", transcript: "Comprar pão.").markdown)
        note.append(transcript: "E também leite.")
        note.append(summary: "- [ ] Leite\nOvos")
        let parts = SummarizedBody(note.body)
        XCTAssertEqual(parts?.transcript, "Comprar pão.\n\nE também leite.")
        XCTAssertEqual(parts?.summary, "- [x] Pão\n- [ ] Leite\n- Ovos")
        XCTAssertEqual(note.category, .tarefa)
        var plain = Note()
        plain.append(transcript: "Primeiro")
        plain.append(transcript: "Segundo")
        XCTAssertEqual(plain.body, "Primeiro\n\nSegundo")
    }

    func testImageLinesRenderAsImagesAndStayOutOfPreview() {
        XCTAssertEqual(MarkdownBlock.parse("![foto](imagens/a.jpg)"), [.image("foto", "imagens/a.jpg")])
        XCTAssertEqual(MarkdownBlock.parse("![](https://exemplo.com/a.jpg)"), [.paragraph("![](https://exemplo.com/a.jpg)")])
        var note = Note()
        note.title = "Foto"
        note.body = "![](imagens/a.jpg)\nTexto"
        XCTAssertEqual(note.preview, "Texto")
    }

    func testAdditionClipsContinueNumberingAndExportBuildsZip() throws {
        let root = try folder()
        let db = try Ledger(root: root)
        var note = try db.create(voice: true)
        let main = db.audioDirectory(note.id), extra = db.additionDirectory(note.id)
        try FileManager.default.createDirectory(at: extra, withIntermediateDirectories: true)
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1))
        func tone(_ url: URL) throws {
            let file = try AVAudioFile(forWriting: url, settings: format.settings)
            let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 16_000))
            buffer.frameLength = 16_000
            for index in 0..<16_000 { buffer.floatChannelData![0][index] = sin(Float(index) * 0.1) * 0.3 }
            try file.write(from: buffer)
        }
        try tone(main.appendingPathComponent("parte-00000000.caf"))
        try tone(extra.appendingPathComponent("parte-00000000.caf"))
        try Clips.merge(from: extra, into: main)
        XCTAssertEqual(try Clips.files(in: main).map(\.lastPathComponent), ["parte-00000000.caf", "parte-00000001.caf"])
        XCTAssertFalse(FileManager.default.fileExists(atPath: extra.path))
        XCTAssertEqual(Clips.duration(try Clips.files(in: main)), 2, accuracy: 0.01)
        try db.update(note.id) { $0.title = "Lista: compras/feira"; $0.body = "- Pão"; $0.changed() }
        note = try XCTUnwrap(db.notes[note.id])
        let item = Exporter.item(note, folder: main)
        XCTAssertFalse(Exporter.name(item).contains("/"))
        XCTAssertFalse(Exporter.name(item).contains(":"))
        XCTAssertTrue(Exporter.markdown(item).contains("id: " + note.id))
        let zip = try Exporter.archive([item])
        defer { try? FileManager.default.removeItem(at: zip) }
        let header = try FileHandle(forReadingFrom: zip).readData(ofLength: 2)
        XCTAssertEqual(header, Data("PK".utf8))
    }

    func testMediaItemsChangeSignatureOnlyWhenFilesChange() throws {
        let root = try folder()
        let db = try Ledger(root: root)
        let id = try db.create(voice: true).id
        let main = db.audioDirectory(id)
        try FileManager.default.createDirectory(at: main.appendingPathComponent("imagens"), withIntermediateDirectories: true)
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1))
        func tone(_ url: URL) throws {
            let file = try AVAudioFile(forWriting: url, settings: format.settings)
            let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 8_000))
            buffer.frameLength = 8_000
            for index in 0..<8_000 { buffer.floatChannelData![0][index] = sin(Float(index) * 0.1) * 0.3 }
            try file.write(from: buffer)
        }
        try tone(main.appendingPathComponent("parte-00000000.caf"))
        try Data("jpg".utf8).write(to: main.appendingPathComponent("imagens/abc12345.jpg"))
        try Data("x".utf8).write(to: main.appendingPathComponent("imagens/../imagens/nota.txt"))
        let first = MediaSync.items(in: main)
        XCTAssertEqual(first.map(\.name), ["audio.m4a", "imagens/abc12345.jpg"])
        XCTAssertEqual(MediaSync.items(in: main).map(\.signature), first.map(\.signature))
        try tone(main.appendingPathComponent("parte-00000001.caf"))
        XCTAssertNotEqual(MediaSync.items(in: main)[0].signature, first[0].signature)
        let sample = main.appendingPathComponent("imagens/abc12345.jpg")
        XCTAssertEqual(try MediaSync.digest(file: sample), MediaSync.digest(Data("jpg".utf8)))
        XCTAssertEqual(MediaSync.digest(Data()), "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
        // Notas antigas, sem o campo, continuam abrindo.
        XCTAssertNil(try Ledger(root: root).notes[id]?.media)
        XCTAssertTrue(Preferences().uploadsMedia)
    }

    func testGluedItemsBecomeSeparateLines() {
        XCTAssertEqual(MarkdownBlock.separated("- [ ] Comprar tinta. - Pedir orçamento. - [ ] Escolher a cor"),
                       "- [ ] Comprar tinta.\n- Pedir orçamento.\n- [ ] Escolher a cor")
        // Travessões e hifens dentro da frase não separam nada; parágrafos também não mudam.
        let same = "- Reunião 10h - 11h com a Ana\n- Voo São Paulo - Recife. Levar mala\nTexto. - Assim fica"
        XCTAssertEqual(MarkdownBlock.separated(same), same)
        var note = Note()
        note.body = SummarizedBody(summary: "- A", transcript: "a").markdown
        note.append(summary: "- [ ] Um. - Dois. - Três")
        XCTAssertEqual(SummarizedBody(note.body)?.summary, "- A\n- [ ] Um.\n- Dois.\n- Três")
    }

    func testReorganizingKeepsDoneItemsImagesAndMeaning() throws {
        let old = "- [ ] Comprar tinta branca para a sala\n- [x] Pedir orçamento ao pintor\n- [ ] Escolher a cor do quarto\n\nFotos:\n\n![](imagens/a.jpg)"
        let list = SummaryList(old)
        XCTAssertEqual(list.markdown, old)
        XCTAssertEqual(list.open.map(\.text), ["Comprar tinta branca para a sala", "Escolher a cor do quarto"])
        let speech = "A tinta tem que ser lavável, são 2 latas. O pintor vem na quinta."
        let merged = ItemProposal(origins: [1], text: "Comprar 2 latas de tinta branca lavável para a sala", task: false)
        let new = ItemProposal(origins: [], text: "- O pintor vem na quinta", task: false)
        // O item 2 foi esquecido pelo modelo e volta; o concluído e a imagem ficam intactos.
        let result = try XCTUnwrap(list.reorganized([merged, new], adding: speech)?.markdown)
        XCTAssertEqual(result, "- [ ] Comprar 2 latas de tinta branca lavável para a sala\n- [ ] Escolher a cor do quarto\n- O pintor vem na quinta\n- [x] Pedir orçamento ao pintor\n\nFotos:\n\n![](imagens/a.jpg)")
        // Um item novo que o modelo deixou de fora também volta; o que já está na lista não se repete.
        let forgotten = try XCTUnwrap(list.reorganized([merged], adding: speech, items: "- A tinta tem que ser lavável\n- [ ] Receber o pintor na quinta"))
        XCTAssertEqual(forgotten.open.map(\.text), ["Comprar 2 latas de tinta branca lavável para a sala",
                                                    "Escolher a cor do quarto", "Receber o pintor na quinta"])
        // Número inventado, conteúdo perdido, negação perdida ou nada: a proposta é recusada.
        XCTAssertNil(list.reorganized([ItemProposal(origins: [1], text: "Comprar 5 latas de tinta branca para a sala", task: true)], adding: speech))
        XCTAssertNil(list.reorganized([ItemProposal(origins: [1], text: "Falar com o pintor", task: true)], adding: speech))
        XCTAssertNil(list.reorganized([], adding: speech))
        XCTAssertNil(SummaryList("- Não pintar o teto agora").reorganized(
            [ItemProposal(origins: [1], text: "Pintar o teto agora", task: true)], adding: "E o teto?"))
        // Texto corrido não vira lista.
        XCTAssertTrue(SummaryList("Um parágrafo só.").open.isEmpty)
    }

    /// Respostas reais do modelo no iPhone (textos inventados): nada se perde e nada volta em dobro.
    func testReorganizingAcceptsRealModelAnswers() throws {
        let paint = SummaryList("- [ ] Comprar tinta branca para a sala.\n- [x] Pedir orçamento ao pintor.\n- [ ] Escolher a cor do quarto.")
        let paintItems = """
            - [ ] A tinta tem que ser lavável, porque as crianças encostam a mão na parede.
            - [ ] São duas latas.
            - [ ] O pintor só pode vir na quinta de manhã, então preciso tirar os móveis da sala na quarta à noite.
            - Estou em dúvida se vale a pena pintar o teto, porque ele falou que talvez tenha infiltração, então antes tem que chamar alguém pra olhar o telhado.
            """
        let painted = try XCTUnwrap(paint.reorganized([
            ItemProposal(origins: [1], text: "Comprar tinta branca para a sala que seja lavável, porque as crianças encostam a mão na parede.", task: true),
            ItemProposal(origins: [2], text: "Escolher a cor do quarto.", task: false),
            ItemProposal(origins: [], text: "Comprar duas latas de tinta branca para a sala.", task: true),
            ItemProposal(origins: [], text: "Tirar os móveis da sala na quarta à noite, porque o pintor só pode vir na quinta de manhã.", task: true),
            ItemProposal(origins: [], text: "Chamar alguém pra olhar o telhado antes de decidir se vale a pena pintar o teto, porque há suspeita de infiltração.", task: false),
        ], adding: paintItems, items: paintItems))
        XCTAssertEqual(painted.items.count, 6)
        XCTAssertEqual(painted.items.last, SummaryItem(text: "Pedir orçamento ao pintor.", task: true, done: true))

        let trip = SummaryList("- A viagem será em março.\n- [ ] Comprar as passagens.\n- [ ] Reservar o hotel perto da praia.")
        let tripItems = "- A viagem agora vai ser em abril, porque em março a Júlia tem prova.\n- O hotel precisa aceitar cachorro.\n- A gente ainda não decidiu se vai de carro ou de avião."
        let planned = try XCTUnwrap(trip.reorganized([
            ItemProposal(origins: [1], text: "A viagem será em abril, porque em março a Júlia tem prova.", task: false),
            ItemProposal(origins: [2], text: "Comprar as passagens.", task: true),
            ItemProposal(origins: [3], text: "Reservar o hotel perto da praia que precisa aceitar cachorro.", task: false),
            ItemProposal(origins: [], text: "A gente ainda não decidiu se vai de carro ou de avião.", task: false),
        ], adding: tripItems, items: tripItems))
        XCTAssertEqual(planned.items.map(\.task), [false, true, true, false])
    }

    func testRevisingSummaryTouchesOnlySafeLines() {
        let old = "# Obra  \n\n\n- [ ] Comprar os tinta branca\n- [x] pedir orsamento\n- Pintor vem na sexta\n\n![](imagens/a.jpg)\n1. A obra custa 300 reais. "
        let lines = SummaryLines(old)
        // Só a formatação: espaços e linhas vazias a mais somem.
        XCTAssertEqual(lines.markdown, "# Obra\n\n- [ ] Comprar os tinta branca\n- [x] pedir orsamento\n- Pintor vem na sexta\n\n![](imagens/a.jpg)\n1. A obra custa 300 reais.")
        XCTAssertEqual(lines.editable.map(\.text), ["Comprar os tinta branca", "Pintor vem na sexta", "A obra custa 300 reais."])
        let speech = "Preciso comprar a tinta branca. O pintor vem na quinta. A obra custa 500 reais."
        XCTAssertEqual(lines.corrected([(1, "Comprar a tinta branca."), (2, "O pintor vem na quinta."), (3, "A obra custa 500 reais."), (9, "x")], transcript: speech),
                       "# Obra\n\n- [ ] Comprar a tinta branca.\n- [x] pedir orsamento\n- O pintor vem na quinta.\n\n![](imagens/a.jpg)\n1. A obra custa 500 reais.")
        // Nada entra sem ter sido dito, e o que a fala confirma não sai.
        XCTAssertFalse(SummaryCheck.corrects("Pintor vem na quinta", with: "O pintor vem no sábado", transcript: speech))
        XCTAssertFalse(SummaryCheck.corrects("A obra custa 500 reais", with: "A obra custa caro", transcript: speech))
        XCTAssertFalse(SummaryCheck.corrects("Não pintar o teto", with: "Pintar o teto", transcript: "Não é para pintar o teto."))
        XCTAssertFalse(SummaryCheck.corrects("Comprar tinta", with: "Comprar tinta acrílica importada premium", transcript: speech))
        // Respostas reais do modelo: o número da linha repetido, o fato trocado e o assunto da linha vizinha.
        let trip = SummaryLines("- A viagem será em março.\n- [ ] Reservar hotel para 3 pessoas.\n- [ ] Levar o carro na revisão.")
        XCTAssertEqual(trip.corrected([(1, "1. A viagem será em abril."), (2, "2. Reservar hotel para 4 pessoas."), (3, "Tenho que levar o carro na revisão.")],
                                      transcript: "A viagem vai ser em abril, porque em março a Júlia tem prova. Reservar hotel pra 4 pessoas. Tenho que levar o carro na revisão."),
                       "- A viagem será em abril.\n- [ ] Reservar hotel para 4 pessoas.\n- [ ] Levar o carro na revisão.")
        let paint = SummaryLines("- comprar os tinta branca\n- Pedir orçamento ao pintor")
        XCTAssertEqual(paint.corrected([(1, "Comprar a tinta branca e pedir orçamento ao pintor.")], transcript: "Comprar a tinta branca e pedir orçamento ao pintor."),
                       "- Comprar a tinta branca\n- Pedir orçamento ao pintor")
        XCTAssertTrue(SummaryCheck.corrects("Pintar o teto", with: "Não pintar o teto", transcript: "Não é para pintar o teto."))
    }

    func testCommentCanContradictTheSpeechButNotInvent() {
        let lines = SummaryLines("- A viagem será em março.\n- [ ] Reservar hotel para 3 pessoas.\n- [x] Comprar mala\n- [ ] Ligar para o Bruno.\n\n![](imagens/a.jpg)")
        let speech = "A viagem vai ser em março. Reservar hotel pra 3 pessoas. Ligar para o Bruno."
        // O pedido vale mais que a fala, e a conferência não desfaz o que ele mudou.
        let month = lines.changed([(1, "1. A viagem será em maio.")], transcript: speech, request: "a viagem é em maio")
        XCTAssertTrue(month.text.hasPrefix("- A viagem será em maio.\n"))
        XCTAssertEqual(SummaryLines(month.text).corrected([(1, "A viagem será em março.")], transcript: speech, keeping: month.touched), month.text)
        // Número que ninguém disse não entra.
        XCTAssertTrue(lines.changed([(2, "Reservar hotel para 7 pessoas.")], transcript: speech, request: "corrige o hotel").touched.isEmpty)
        XCTAssertFalse(lines.changed([(2, "Reservar hotel para 5 pessoas.")], transcript: speech, request: "são 5 pessoas").touched.isEmpty)
        // Apagar só quando o pedido fala nisso; itens marcados e imagens ficam.
        XCTAssertFalse(lines.changed([(3, "")], transcript: speech, request: "corrige o Bruno").removed)
        XCTAssertEqual(lines.changed([(3, "")], transcript: speech, request: "tira o item do Bruno").text,
                       "- A viagem será em março.\n- [ ] Reservar hotel para 3 pessoas.\n- [x] Comprar mala\n\n![](imagens/a.jpg)")
        // Linha nova entra depois da última, no mesmo formato.
        XCTAssertEqual(lines.changed([(0, "Levar o cachorro.")], transcript: speech, request: "faltou levar o cachorro").text,
                       "- A viagem será em março.\n- [ ] Reservar hotel para 3 pessoas.\n- [x] Comprar mala\n- [ ] Ligar para o Bruno.\n- [ ] Levar o cachorro.\n\n![](imagens/a.jpg)")
        // Resposta real do modelo: tudo numa linha só. Fica de fora, a não ser que o pedido seja juntar.
        let merged = [(number: 1, text: "A viagem será em março e reservar hotel para 3 pessoas.")]
        XCTAssertTrue(lines.changed(merged, transcript: speech, request: "completa a viagem").touched.isEmpty)
        // O pedido diz de qual item fala: os outros não mudam.
        XCTAssertEqual(lines.mentioned(in: "o item do hotel ficou raso"), [2])
        XCTAssertEqual(lines.mentioned(in: "corrige a escrita"), [])
        XCTAssertTrue(lines.changed([(1, "A viagem vai ser em março.")], transcript: speech, request: "o item do hotel ficou raso").touched.isEmpty)
        XCTAssertTrue(lines.changed([(2, "Reservar hotel para 3 pessoas em março.")], transcript: speech, request: "deixa o hotel mais curto").touched.isEmpty)
        XCTAssertEqual(lines.changed(merged + [(2, "")], transcript: speech, request: "junta a viagem com o hotel").text.components(separatedBy: "\n").first,
                       "- A viagem será em março e reservar hotel para 3 pessoas.")
        // Resposta real do modelo: a linha nova veio com o assunto de outra na frente.
        XCTAssertTrue(lines.changed([(0, "A viagem será em março e eu preciso levar protetor solar.")], transcript: speech, request: "faltou anotar que preciso levar protetor solar")
            .text.contains("\n- [ ] Levar protetor solar."))
        // Resposta real do modelo: um detalhe que ninguém disse sai, o resto fica.
        XCTAssertEqual(lines.changed([(2, "Reservar hotel para 3 pessoas, perto da praia e tenha piscina.")], transcript: speech + " Perto da praia.", request: "completa o hotel")
            .text.components(separatedBy: "\n")[1], "- [ ] Reservar hotel para 3 pessoas, perto da praia")
        XCTAssertTrue(SummaryCheck.isGeneric("revisa a escrita"))
        XCTAssertTrue(SummaryCheck.isGeneric(" "))
        XCTAssertFalse(SummaryCheck.isGeneric("a viagem é em maio"))
        // Apagar tudo não vale: o resumo fica como estava.
        let one = SummaryLines("- Só isto")
        XCTAssertEqual(one.changed([(1, "")], transcript: "", request: "apaga").text, "- Só isto")
    }

    /// Só no aparelho, com textos inventados: TEST_RUNNER_NOTA_REVISAO=1.
    func testReviseWithCommentOnDevice() async throws {
        guard ProcessInfo.processInfo.environment["NOTA_REVISAO"] == "1" else { throw XCTSkip("Comparação manual.") }
        if let reason = Reviewer.unavailable { throw XCTSkip(reason) }
        let old = "- A viagem será em março.\n- [ ] Reservar hotel para 3 pessoas.\n- [ ] Comprar as passagens de avião.\n- [ ] Pedir ao Bruno a chave da casa."
        let speech = "A viagem vai ser em março. Tenho que reservar hotel pra 3 pessoas, perto da praia, que aceite cachorro. E comprar as passagens de avião. A chave da casa eu peço pro Bruno."
        for request in ["a viagem é em maio, não em março", "o item do hotel ficou raso, faltou o que eu falei sobre ele", "tira o item das passagens",
                        "quem tem a chave é a Carla", "faltou anotar que preciso levar protetor solar", "deixa a parte do hotel mais curta", "acrescenta que o voo é de manhã", "junta o hotel com as passagens"] {
            let start = Date()
            let lines = SummaryLines(old)
            let found = try await Summarizer.changes(for: lines, transcript: speech, request: request)
            let result = lines.changed(found, transcript: speech, request: request)
            print("REV \(request) \(String(format: "%.1f", -start.timeIntervalSinceNow)) s\n\(result.text)\n-- proposta: \(found)\nREV fim")
            // O iOS limita pedidos em sequência.
            try await Task.sleep(for: .seconds(7))
        }
    }

    func testLongTranscriptKeepsTheSentencesAboutTheSummary() {
        let filler = String(repeating: "Conversa sobre outro tema qualquer. ", count: 60)
        let text = filler + "O pintor vem na quinta. " + filler
        let excerpt = SummaryCheck.excerpt(of: text, about: "Pintor na quinta", limit: 200)
        XCTAssertLessThanOrEqual(excerpt.count, 200)
        XCTAssertTrue(excerpt.contains("O pintor vem na quinta."))
        XCTAssertEqual(SummaryCheck.excerpt(of: "Curta.", about: "x", limit: 200), "Curta.")
    }

    /// Só no aparelho, com textos inventados: TEST_RUNNER_NOTA_REVISAO=1.
    func testReviseSummariesOnDevice() async throws {
        guard ProcessInfo.processInfo.environment["NOTA_REVISAO"] == "1" else { throw XCTSkip("Comparação manual.") }
        if let reason = Reviewer.unavailable { throw XCTSkip(reason) }
        let cases: [(String, String, String)] = [
            ("escrita", "- [ ] comprar os tinta branca pra sala - [ ] Pedir orsamento ao pintor.\n- Os móveis precisa sair da sala antes",
             "Preciso comprar a tinta branca pra sala e pedir orçamento ao pintor. Os móveis precisam sair da sala antes de ele chegar."),
            ("contradiz", "- A viagem será em março.\n- [ ] Reservar hotel para 3 pessoas.\n- [ ] Comprar as passagens de avião.",
             "A viagem vai ser em abril, porque em março a Júlia tem prova. Tenho que reservar hotel pra 4 pessoas. E comprar as passagens de avião."),
            ("certo", "- [ ] Trocar o ícone da tela inicial para azul.\n- [ ] Investigar a demora de dez segundos ao abrir o app sem internet.\n- Não apagar nada automaticamente.",
             "O ícone da tela inicial eu queria azul. Quando eu abro o app sem internet ele demora uns dez segundos, precisa investigar. E não quero que apague nada automaticamente."),
            ("parágrafo", "A reunião foram remarcada para terça as 15h por que a Ana estava doente. Ficou decidido que o relatório será entregue pelo Bruno.",
             "A reunião foi remarcada para terça às 15h porque a Ana estava doente. Ficou decidido que o relatório vai ser entregue pela Carla, não pelo Bruno."),
            ("fora da fala", "- [ ] Levar o carro na revisão.\n- [ ] Ligar para o dentista.",
             "Tenho que levar o carro na revisão."),
        ]
        for (name, old, speech) in cases {
            let start = Date()
            let lines = SummaryLines(old)
            let found = try await Summarizer.corrections(for: lines, transcript: speech)
            print("REV \(name) \(String(format: "%.1f", -start.timeIntervalSinceNow)) s\n\(lines.corrected(found, transcript: speech))\n-- proposta: \(found)\nREV fim")
        }
    }

    func testHeadlineChangesOnlyWhenNeeded() {
        let before = "- A viagem será em março.\n- [ ] Reservar hotel para 3 pessoas.\n- [ ] Comprar as passagens."
        let after = "- A viagem será em maio.\n- [ ] Comprar as passagens."
        let speech = "A viagem vai ser em março. Reservar hotel pra 3 pessoas. Comprar as passagens."
        func ok(_ old: String, _ new: String, _ request: String = "é em maio, e tira o hotel", from: String? = nil, to: String? = nil) -> Bool {
            SummaryCheck.retitles(old, with: new, before: from ?? before, after: to ?? after, transcript: speech, request: request)
        }
        // O mês mudou e o hotel saiu.
        XCTAssertTrue(ok("Viagem em março", "Viagem em maio"))
        XCTAssertTrue(ok("Viagem em março, com hotel e passagens", "Viagem em maio, com passagens"))
        // Continua desatualizado, ou traz o que ninguém disse.
        XCTAssertFalse(ok("Viagem em março, com hotel", "Viagem em maio, com hotel"))
        XCTAssertFalse(ok("Viagem em março", "Viagem em junho"))
        XCTAssertFalse(ok("Viagem em março", "Viagem em maio com a família para Salvador"))
        // Já estava certo: outra forma de dizer não entra.
        XCTAssertFalse(ok("Planos da viagem", "Viagem e passagens"))
        XCTAssertFalse(ok("Planos da viagem", "Planos da viagem."))
        // Erro de escrita.
        XCTAssertTrue(ok("Pasagens da viagem", "Passagens da viagem"))
        XCTAssertTrue(ok("Viagem e reuniao", "Viagem e reunião"))
        // Pedido sobre o título.
        XCTAssertTrue(ok("Planos da viagem", "Férias de maio", "muda o título para férias de maio"))
        XCTAssertTrue(SummaryCheck.asksForHeadline("o resuminho está errado"))
        XCTAssertFalse(SummaryCheck.asksForHeadline("a viagem é em maio"))

        var note = Note(title: "Viagem em março")
        note.body = NoteMeta(category: "Viagens", line: "Hotel em março").join(SummarizedBody(summary: before, transcript: speech).markdown)
        note.headline = Headline(title: "Viagem em maio", line: "Passagens em maio")
        XCTAssertEqual(note.title, "Viagem em maio")
        XCTAssertEqual(note.meta.line, "Passagens em maio")
        XCTAssertEqual(note.meta.category, "Viagens")
        XCTAssertEqual(SummarizedBody(note.body)?.summary, before)
    }

    /// Só no aparelho, com textos inventados: TEST_RUNNER_NOTA_REVISAO=1.
    func testHeadlineOnDevice() async throws {
        guard ProcessInfo.processInfo.environment["NOTA_REVISAO"] == "1" else { throw XCTSkip("Comparação manual.") }
        if let reason = Reviewer.unavailable { throw XCTSkip(reason) }
        let before = "- A viagem será em março.\n- [ ] Reservar hotel para 3 pessoas.\n- [ ] Comprar as passagens de avião."
        let speech = "A viagem vai ser em março. Tenho que reservar hotel pra 3 pessoas. E comprar as passagens de avião."
        let cases = [("Viagem em março", "Viagem em março, com hotel e passagens a reservar.", before.replacingOccurrences(of: "março", with: "maio"), "a viagem é em maio"),
                     ("Hotel e passagens da viagem", "Reservar hotel para 3 pessoas e comprar passagens.", "- A viagem será em março.\n- [ ] Comprar as passagens de avião.", "tira o item do hotel"),
                     ("Planos da viagem", "Reservar hotel e comprar passagens para a viagem.", before, ""),
                     ("Planos da viajem", "Reservar otel e comprar passagens para a viagem.", before, ""),
                     ("Planos da viagem", "Reservar hotel e comprar passagens.", before, "muda o título para Férias em família")]
        for (title, line, after, request) in cases {
            let start = Date()
            let result = try await Summarizer.headline(Headline(title: title, line: line), before: before, after: after, transcript: speech, request: request)
            print("REV \(title) | \(line) [\(request)] \(String(format: "%.1f", -start.timeIntervalSinceNow)) s\n\(result.title) | \(result.line ?? "-")\nREV fim")
            try await Task.sleep(for: .seconds(5))
        }
    }

    func testReplacingSummaryRequiresTheOneTheModelRead() {
        var note = Note()
        note.body = NoteMeta(category: "Obra").join(SummarizedBody(summary: "- [x] A", transcript: "fala").markdown)
        note.setCompleted(true)
        XCTAssertFalse(note.replace(summary: "- outro", with: "- B"))
        XCTAssertTrue(note.replace(summary: "- [x] A", with: "- [ ] B\n- [x] A"))
        XCTAssertEqual(SummarizedBody(note.body)?.transcript, "fala")
        XCTAssertEqual(note.meta.category, "Obra")
        // Ganhou algo a fazer: a nota concluída reabre.
        XCTAssertFalse(note.isCompleted)
    }

    func testLongSpeechIsSplitAtSentences() {
        let text = String(repeating: "Uma frase curta. ", count: 40)
        let pieces = Summarizer.pieces(text, limit: 100)
        XCTAssertTrue(pieces.allSatisfy { $0.count <= 100 && $0.hasSuffix(".") })
        XCTAssertEqual(pieces.joined(separator: " "), text.trimmingCharacters(in: .whitespaces))
    }

    /// Só no aparelho, com textos inventados: TEST_RUNNER_NOTA_ACRESCIMO=1.
    func testCompareAdditionsOnDevice() async throws {
        guard ProcessInfo.processInfo.environment["NOTA_ACRESCIMO"] == "1" else { throw XCTSkip("Comparação manual.") }
        if let reason = Reviewer.unavailable { throw XCTSkip(reason) }
        print("ACR contexto \(SystemLanguageModel.default.contextSize)")
        let cases: [(String, String)] = [
            ("- [ ] Comprar tinta branca para a sala.\n- [x] Pedir orçamento ao pintor.\n- [ ] Escolher a cor do quarto.",
             "Ah, e sobre a tinta, tem que ser a lavável, porque as crianças encostam a mão na parede. São duas latas. O pintor só pode vir na quinta de manhã, então preciso tirar os móveis da sala na quarta à noite. E também estou em dúvida se vale a pena pintar o teto, porque ele falou que talvez tenha infiltração, então antes tem que chamar alguém pra olhar o telhado."),
            ("- [ ] Trocar o ícone da tela inicial.\n- [ ] Deixar a busca mais rápida.",
             "Outra coisa, a busca não encontra palavras com acento, isso é importante, porque eu escrevo sem acento quando estou com pressa. O ícone eu queria azul, não verde. E quando eu abro o app sem internet ele demora uns dez segundos, não sei se é por causa da sincronização, mas precisa investigar. Também não quero que apague nada automaticamente."),
            ("- A viagem será em março.\n- [ ] Comprar as passagens.\n- [ ] Reservar o hotel perto da praia.",
             "Mudou, a viagem agora vai ser em abril, porque em março a Júlia tem prova. O hotel precisa aceitar cachorro. A gente ainda não decidiu se vai de carro ou de avião."),
            ("- Ideia de história: um farol que se apaga.\n- O faroleiro mora sozinho.",
             "O faroleiro tem uma filha que não fala com ele há anos. Ela volta na noite em que a luz se apaga. Talvez o mar seja o narrador, mas ainda não tenho certeza."),
        ]
        for (index, (old, speech)) in cases.enumerated() {
            var start = Date()
            let items = try await Summarizer.addition(speech, current: old)
            print("ACR \(index + 1) SÓ ACRÉSCIMO \(String(format: "%.1f", -start.timeIntervalSinceNow)) s\n\(items)\nACR fim")
            start = Date()
            let list = SummaryList(old)
            let proposals = try await Summarizer.proposals(for: list.open, adding: items) ?? []
            let new = list.reorganized(proposals, adding: speech, items: items)?.markdown
            print("ACR \(index + 1) REORGANIZADO \(String(format: "%.1f", -start.timeIntervalSinceNow)) s\n\(new ?? "(recusado)")\nACR fim")
            print("ACR \(index + 1) PROPOSTA\n\(proposals.map { "\($0.origins) \($0.task) \($0.text)" }.joined(separator: "\n"))\nACR fim")
        }
    }

    func testSwipeOpensFiresAndLeavesScrollingAlone() {
        let width: CGFloat = 400
        XCTAssertFalse(Swipe.fires(-150, width: width))
        XCTAssertTrue(Swipe.fires(-210, width: width))
        XCTAssertTrue(Swipe.fires(210, width: width))
        // Solto perto do botão, abre; pouco movimento ou impulso de volta, fecha.
        XCTAssertEqual(Swipe.rest(-60, velocity: 0), -Swipe.opened)
        XCTAssertEqual(Swipe.rest(60, velocity: 0), Swipe.opened)
        XCTAssertEqual(Swipe.rest(-15, velocity: 0), 0)
        XCTAssertEqual(Swipe.rest(-15, velocity: -600), -Swipe.opened)
        XCTAssertEqual(Swipe.rest(-80, velocity: 800), 0)
        XCTAssertEqual(Swipe.rest(0, velocity: 900), 0)
        // O botão cresce até abrir, depois estica, sempre com a mesma folga.
        XCTAssertEqual(Swipe.progress(0), 0)
        XCTAssertEqual(Swipe.progress(-44), 0.5)
        XCTAssertEqual(Swipe.progress(300), 1)
        XCTAssertEqual(Swipe.width(-30), 68)
        XCTAssertEqual(Swipe.width(200), 180)
        // Na diagonal, quem ganha é a rolagem.
        XCTAssertTrue(Swipe.begins(CGPoint(x: -300, y: 40)))
        XCTAssertFalse(Swipe.begins(CGPoint(x: 100, y: -100)))
        XCTAssertFalse(Swipe.begins(CGPoint(x: 20, y: 400)))
    }

    func testDeletingATaskRemovesOnlyThatLine() {
        var note = Note()
        note.body = NoteMeta(category: "Obra").join(SummarizedBody(
            summary: "Intro\n- [ ] A\n- [x] B\n- [ ] A\n- C", transcript: "- [ ] A dita").markdown)
        note.deleteTask(line: 1, inTranscript: false)
        XCTAssertEqual(SummarizedBody(note.body)?.summary, "Intro\n- [x] B\n- [ ] A\n- C")
        XCTAssertEqual(SummarizedBody(note.body)?.transcript, "- [ ] A dita")
        XCTAssertEqual(note.meta.category, "Obra")
        // Apagar o último pendente não conclui a nota; linhas que não são tarefa não saem.
        note.deleteTask(line: 2, inTranscript: false)
        XCTAssertFalse(note.isCompleted)
        let body = note.body
        note.deleteTask(line: 0, inTranscript: false)
        note.deleteTask(line: 2, inTranscript: false)
        note.deleteTask(line: 40, inTranscript: false)
        XCTAssertEqual(note.body, body)
        // Sem nenhum item, o resumo continua sendo um resumo vazio.
        note.body = SummarizedBody(summary: "- [ ] Só", transcript: "fala").markdown
        note.deleteTask(line: 0, inTranscript: false)
        XCTAssertEqual(SummarizedBody(note.body), SummarizedBody(summary: "", transcript: "fala"))
        var plain = Note()
        plain.body = "- [ ] Um\n- [ ] Dois"
        plain.deleteTask(line: 0, inTranscript: false)
        XCTAssertEqual(plain.body, "- [ ] Dois")
        // A identidade de cada item não muda ao marcar nem ao apagar outro.
        let before = MarkdownBlock.identified(MarkdownBlock.parse("- [ ] A\n- [ ] B\n- [ ] B")).map(\.id)
        let after = MarkdownBlock.identified(MarkdownBlock.parse("- [x] B\n- [ ] B")).map(\.id)
        XCTAssertEqual(Set(before).count, 3)
        XCTAssertEqual(after, Array(before.dropFirst()))
    }

    func testTaskNotesUseCheckboxesAndCompleteWhenAllItemsAreDone() {
        XCTAssertEqual(MarkdownBlock.tasksFromBullets("- Pão\n  * Leite\n- [x] Ovos\nTexto\n- "),
                       "- [ ] Pão\n  - [ ] Leite\n- [x] Ovos\nTexto\n- ")
        var note = Note()
        note.body = SummarizedBody(summary: "- Pão\n- Leite", transcript: "- fala com hífen").markdown
        note.set { $0.category = "tarefa" }
        note.convertToTasks()
        XCTAssertEqual(SummarizedBody(note.body)?.summary, "- [ ] Pão\n- [ ] Leite")
        XCTAssertEqual(SummarizedBody(note.body)?.transcript, "- fala com hífen")
        note.toggleTask(line: 0, inTranscript: false)
        XCTAssertFalse(note.isCompleted)
        note.toggleTask(line: 1, inTranscript: false)
        XCTAssertTrue(note.isCompleted)
        XCTAssertNotNil(note.meta.completed)
        XCTAssertTrue(note.body.contains("concluida: "))
        // Desmarcar um item reabre a nota e mantém os outros marcados.
        note.toggleTask(line: 0, inTranscript: false)
        XCTAssertFalse(note.isCompleted)
        XCTAssertEqual(SummarizedBody(note.body)?.summary, "- [ ] Pão\n- [x] Leite")
        // Concluir à mão marca todos os itens; reabrir à mão desmarca todos.
        note.complete(true)
        XCTAssertTrue(note.isCompleted)
        XCTAssertEqual(SummarizedBody(note.body)?.summary, "- [x] Pão\n- [x] Leite")
        XCTAssertEqual(SummarizedBody(note.body)?.transcript, "- fala com hífen")
        note.complete(false)
        XCTAssertFalse(note.isCompleted)
        XCTAssertEqual(SummarizedBody(note.body)?.summary, "- [ ] Pão\n- [ ] Leite")
        note.complete(true)
        XCTAssertEqual(NoteMeta.split(note.body).meta.join(NoteMeta.split(note.body).rest), note.body)
        // A regra vale em qualquer categoria, e também sem categoria.
        for category in ["Aplicativo Nota", "registro", nil] {
            var other = Note()
            other.body = "Compras\n- [ ] A\n- [ ] B"
            other.set { $0.category = category }
            XCTAssertTrue(other.isCompletable)
            other.toggleTask(line: 1, inTranscript: false)
            XCTAssertFalse(other.isCompleted)
            other.toggleTask(line: 2, inTranscript: false)
            XCTAssertTrue(other.isCompleted)
            XCTAssertEqual(other.meta.category, category)
        }
        // Sem caixas, o círculo não aparece, mas a nota ainda pode ser concluída e reaberta.
        var record = Note()
        record.body = "Só um relato, com [colchetes]."
        XCTAssertFalse(record.isCompletable)
        record.complete(true)
        XCTAssertTrue(record.isCompleted && record.isCompletable)
        record.complete(false)
        XCTAssertFalse(record.isCompletable)
    }

    func testTaskSummaryArrivesAsCheckboxes() throws {
        var note = Note()
        note.body = "Comprar pão e leite."
        note.changed()
        let proposal = NoteSummary(source: note.summarySource, version: note.version, title: "Compras",
                                   text: "- Pão\n- Leite", line: "Compras", category: "tarefa")
        try note.apply(summary: proposal)
        XCTAssertEqual(SummarizedBody(note.body)?.summary, "- [ ] Pão\n- [ ] Leite")
    }

    func testCustomCategories() {
        XCTAssertEqual(NoteCategory(" Tarefas "), .tarefa)
        XCTAssertEqual(NoteCategory("REGISTRO"), .registro)
        XCTAssertEqual(NoteCategory("Saúde"), NoteCategory("saude"))
        XCTAssertEqual(NoteCategory("ideias  de   app")?.rawValue, "ideias de app")
        XCTAssertEqual(NoteCategory("ideias")?.label, "Ideias")
        XCTAssertEqual(NoteCategory("ideias")?.symbol, "tag")
        XCTAssertNil(NoteCategory("a: b"))
        XCTAssertNil(NoteCategory("   "))
        XCTAssertNil(NoteCategory(String(repeating: "x", count: 41)))
        var note = Note()
        note.body = "Texto"
        note.set { $0.category = "Saúde" }
        XCTAssertEqual(note.category, NoteCategory("saude"))
        XCTAssertTrue(note.body.hasPrefix("---\ncategoria: Saúde\n"))
    }

    @MainActor
    func testDeletingCategoriesKeepsNotesAndBuiltIns() throws {
        let book = Notebook()
        let first = try XCTUnwrap(book.newText())
        let second = try XCTUnwrap(book.newText())
        let task = try XCTUnwrap(book.newText())
        let health = try XCTUnwrap(book.createCategory("Saúde"))
        let empty = try XCTUnwrap(book.createCategory("Viagens"))
        book.setCategory(health, of: first)
        book.setCategory(health, of: second)
        book.setCategory(.tarefa, of: task)
        XCTAssertTrue(book.categories.contains(empty))
        XCTAssertEqual(book.deleteCategories([NoteCategory("saude")!, empty, .tarefa]).count, 2)
        XCTAssertFalse(book.categories.contains(health))
        XCTAssertFalse(book.categories.contains(empty))
        XCTAssertNil(book.notes[first]?.category)
        XCTAssertNil(book.notes[second]?.category)
        XCTAssertEqual(book.notes[task]?.category, .tarefa)
        XCTAssertEqual(book.notes.values.filter { !$0.isTrashed }.count, 3)
    }

    @MainActor
    func testDeletedTaskCanBeUndoneUnlessTheNoteChanged() throws {
        let book = Notebook()
        let id = try XCTUnwrap(book.newText())
        book.edit(id) { $0.body = "- [ ] Arroz\n- [ ] Café" }
        book.deleteTask(id, line: 0, inTranscript: false)
        XCTAssertEqual(book.notes[id]?.body, "- [ ] Café")
        try XCTUnwrap(book.toast?.undo)()
        XCTAssertEqual(book.notes[id]?.body, "- [ ] Arroz\n- [ ] Café")
        // Se a nota mudou depois de apagar, desfazer não passa por cima.
        book.deleteTask(id, line: 1, inTranscript: false)
        let undo = try XCTUnwrap(book.toast?.undo)
        book.edit(id) { $0.body += "\n- [ ] Feijão" }
        undo()
        XCTAssertEqual(book.notes[id]?.body, "- [ ] Arroz\n- [ ] Feijão")
    }

    @MainActor
    func testMergingNotesKeepsAllTextAndCanBeUndone() throws {
        let book = Notebook()
        let first = try XCTUnwrap(book.newText())
        let second = try XCTUnwrap(book.newText())
        book.edit(first) { $0.title = "Mercado"; $0.body = "- [ ] Arroz\n- [x] Café" }
        book.edit(second) { $0.title = "Farmácia"; $0.body = "- [ ] Protetor solar" }
        book.setCategory(.tarefa, of: first)
        book.setCategory(.tarefa, of: second)
        let merged = try XCTUnwrap(book.merge([first, second], title: "Compras da semana"))
        let note = try XCTUnwrap(book.notes[merged.id])
        XCTAssertEqual(note.title, "Compras da semana")
        XCTAssertEqual(note.category, .tarefa, "mesma categoria das originais")
        for text in ["### Mercado", "- [ ] Arroz", "- [x] Café", "### Farmácia", "- [ ] Protetor solar"] {
            XCTAssertTrue(note.content.contains(text), text)
        }
        XCTAssertLessThan(note.content.range(of: "Mercado")!.lowerBound, note.content.range(of: "Farmácia")!.lowerBound)
        XCTAssertEqual(TaskItem.items(of: note).count, 3)
        XCTAssertTrue(book.notes[first]!.isTrashed)
        XCTAssertTrue(book.notes[second]!.isTrashed)
        XCTAssertNil(book.merge([first], title: "Só uma"))

        merged.undo()
        XCTAssertFalse(book.notes[first]!.isTrashed)
        XCTAssertFalse(book.notes[second]!.isTrashed)
        XCTAssertTrue(book.notes[merged.id]!.isTrashed)
    }

    private func sampleNote(_ title: String, _ body: String) -> Note {
        var note = Note()
        note.title = title
        note.body = body
        return note
    }

    @MainActor
    func testFullTextSearchIgnoresAccentsAndFindsVariations() {
        let sync = sampleNote("Sincronização com VPS", "Configurar o servidor e o token do iPhone.")
        let shop = sampleNote("Mercado", "- [ ] Comprar pão\n- [ ] Leite")
        let logo = sampleNote("Criar logo", "Ícone azul para o app de notas.")
        let meet = sampleNote("Reunião de equipe", "Pauta da semana.")
        let finder = NoteFinder()
        finder.update([sync, shop, logo, meet])
        XCTAssertEqual(finder.words("sincronizar servidor", all: false).first?.id, sync.id)
        XCTAssertEqual(finder.words("compras", all: false).first?.id, shop.id)
        XCTAssertEqual(finder.words("icone", all: false).first?.id, logo.id)
        XCTAssertEqual(finder.words("reun", all: true).map(\.id), [meet.id], "prefixo enquanto digita")
        XCTAssertEqual(finder.words("icone azul", all: true).map(\.id), [logo.id])
        XCTAssertTrue(finder.words("icone pauta", all: true).isEmpty, "na lista, todas as palavras")
        XCTAssertEqual(Set(finder.words("icone pauta", all: false).map(\.id)), [logo.id, meet.id])
        XCTAssertTrue(finder.words("notas sobre", all: false).isEmpty)
        XCTAssertTrue(finder.words("xyzw", all: false).isEmpty)
        XCTAssertTrue(finder.words("caso", all: false).isEmpty, "palavras curtas valem inteiras")

        // Só o que mudou volta ao índice; notas excluídas saem.
        var edited = shop
        edited.body = "Feira de domingo"
        edited.modified = Date().addingTimeInterval(1)
        var trashed = logo
        trashed.deleted = true
        finder.update([sync, edited, trashed, meet])
        XCTAssertTrue(finder.words("compras", all: false).isEmpty)
        XCTAssertEqual(finder.words("feira", all: false).first?.id, shop.id)
        XCTAssertTrue(finder.words("icone", all: false).isEmpty)
        XCTAssertEqual(NoteFinder.fuse([[.init(id: "a", score: 1), .init(id: "b", score: 0.5)],
                                        [.init(id: "b", score: 1)]], weights: [1, 1], limit: 2).first?.id, "b")
    }

    /// Mede o índice com 1.000 notas fictícias (nenhuma nota pessoal).
    @MainActor
    func testFullTextSearchSpeed() {
        let topics = ["mercado compras pão leite", "reunião equipe pauta", "treino corrida parque",
                      "aluguel conta de luz", "livro capítulo leitura", "oficina carro óleo",
                      "viagem passagem hotel", "aplicativo busca sincronização"]
        let notes = (0..<1000).map { index in
            sampleNote("Nota fictícia \(index)",
                       String(repeating: topics[index % topics.count] + " texto de exemplo número \(index). ", count: 12))
        }
        let finder = NoteFinder()
        var clock = Date()
        finder.update(notes)
        let build = Date().timeIntervalSince(clock) * 1000
        clock = Date()
        finder.update(notes)
        let unchanged = Date().timeIntervalSince(clock) * 1000
        clock = Date()
        var total = 0
        for query in ["compras", "reun", "corrida parque", "sincronizacao", "hotel viagem"] {
            total += finder.words(query, all: true).count
        }
        let queries = Date().timeIntervalSince(clock) * 1000 / 5
        print(String(format: "NOTA-MEDICAO busca: índice 1000 notas %.0f ms, conferência sem mudanças %.1f ms, busca média %.1f ms", build, unchanged, queries))
        XCTAssertGreaterThan(total, 0)
        XCTAssertLessThan(queries, 100)
    }

    /// Busca por assunto com o modelo da Apple: só onde ele existe (no iPhone com Apple Intelligence).
    @MainActor
    func testHybridSearchFindsNotesByTopic() async throws {
        #if targetEnvironment(simulator)
        throw XCTSkip("O simulador não executa o modelo da Apple.")
        #else
        guard SystemLanguageModel.default.isAvailable else { throw XCTSkip("Apple Intelligence indisponível aqui.") }
        let notes = [sampleNote("Consulta", "Dermatologista na terça às 15h"),
                     sampleNote("Contas", "Paguei o aluguel e a conta de luz"),
                     sampleNote("Ideias", "Aplicativo de notas: busca e sincronização"),
                     sampleNote("Lista", "Arroz, feijão e café"),
                     sampleNote("Domingo", "Corrida no parque, 5 km"),
                     sampleNote("Lançamento", "Encontro com o time sobre o produto"),
                     sampleNote("O nome do vento", "Capítulo 3"),
                     sampleNote("Carro", "Levar na oficina para trocar o óleo")]
        let cases = [("médico", 0), ("gastos do mês", 1), ("exercício", 4), ("supermercado", 3),
                     ("trabalho", 5), ("leitura", 6), ("manutenção do veículo", 7), ("software", 2)]
        UserDefaults.standard.set(true, forKey: NoteFinder.modeKey)
        let finder = NoteFinder()
        finder.update(notes)
        var lexical = 0, hybrid = 0
        var times = [Double]()
        for (query, expected) in cases {
            if finder.words(query, all: false).first?.id == notes[expected].id { lexical += 1 }
            let clock = Date()
            let found = await finder.find(query, limit: 3)
            times.append(Date().timeIntervalSince(clock) * 1000)
            if found.contains(where: { $0.id == notes[expected].id }) { hybrid += 1 }
            print("NOTA-MEDICAO assunto: \(query) → \(await finder.expand(query).joined(separator: ", "))")
        }
        print(String(format: "NOTA-MEDICAO assunto: só palavras %d/8, híbrida %d/8 (entre as 3 primeiras), tempo médio %.0f ms, máximo %.0f ms",
                     lexical, hybrid, times.reduce(0, +) / Double(times.count), times.max() ?? 0))
        XCTAssertGreaterThan(hybrid, lexical)
        #endif
    }

    func testTaskItemsPointAtTheRightLines() {
        var note = Note()
        note.body = SummarizedBody(summary: "Lista:\n- [ ] Pão\n- [x] Leite", transcript: "- [ ] dito").markdown
        let items = TaskItem.items(of: note)
        XCTAssertEqual(items.map(\.text), ["Pão", "Leite", "dito"])
        XCTAssertEqual(items.map(\.done), [false, true, false])
        note.toggleTask(line: items[0].line, inTranscript: items[0].inTranscript)
        XCTAssertEqual(SummarizedBody(note.body)?.summary, "Lista:\n- [x] Pão\n- [x] Leite")
        note.toggleTask(line: items[2].line, inTranscript: items[2].inTranscript)
        XCTAssertEqual(SummarizedBody(note.body)?.transcript, "- [x] dito")
    }
}

/// Compara Whisper e Cohere Nano em áudios sintéticos e fictícios (vozes do macOS), limpos e com ruído.
/// Só no iPhone: baixa o Cohere Nano (~435 MB) na primeira vez.
final class TranscriptionComparisonTests: XCTestCase {
    private static let numbers = ["zero": "0", "dois": "2", "duas": "2", "três": "3", "quatro": "4", "cinco": "5",
                                  "seis": "6", "sete": "7", "oito": "8", "nove": "9", "dez": "10"]

    static func words(_ text: String) -> [String] {
        let lowered = text.lowercased().replacingOccurrences(of: "’", with: "'")
        let kept = lowered.unicodeScalars.map { CharacterSet.letters.contains($0) || CharacterSet.decimalDigits.contains($0) || $0 == "'" ? Character($0) : " " }
        return String(kept).split(separator: " ").map { numbers[String($0)] ?? String($0) }
    }

    /// Grafias equivalentes (Fixtures/equivalencias.json e, se houver, Fixtures/minhas-falas/equivalencias.json):
    /// variante normalizada → forma canônica. Igual a tools/medir-minhas-falas.py.
    static let equivalences: [[String]: [String]] = {
        var out = [[String]: [String]]()
        let bundle = Bundle(for: TranscriptionComparisonTests.self)
        for subdirectory in ["Fixtures", "Fixtures/minhas-falas"] {
            guard let url = bundle.url(forResource: "equivalencias", withExtension: "json", subdirectory: subdirectory),
                  let data = try? Data(contentsOf: url),
                  let table = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }
            for (canon, variants) in table where !canon.hasPrefix("_") {
                for variant in variants as? [String] ?? [] { out[words(variant)] = words(canon) }
            }
        }
        return out
    }()

    private static func canonical(_ tokens: [String]) -> [String] {
        let longest = equivalences.keys.map(\.count).max() ?? 0
        var out = [String](), i = 0
        outer: while i < tokens.count {
            for n in stride(from: min(longest, tokens.count - i), through: 1, by: -1) {
                if let canon = equivalences[Array(tokens[i..<i + n])] {
                    out += canon
                    i += n
                    continue outer
                }
            }
            out.append(tokens[i])
            i += 1
        }
        return out.map { $0.replacingOccurrences(of: "'", with: "") }
    }

    /// Junta 2 ou 3 palavras seguidas quando, coladas, formam uma palavra do outro texto (to do = todo).
    private static func joined(_ tokens: [String], _ other: [String]) -> [String] {
        let vocabulary = Set(other)
        var out = [String](), i = 0
        outer: while i < tokens.count {
            for n in [3, 2] where i + n <= tokens.count {
                let glued = tokens[i..<i + n].joined()
                if vocabulary.contains(glued) {
                    out.append(glued)
                    i += n
                    continue outer
                }
            }
            out.append(tokens[i])
            i += 1
        }
        return out
    }

    /// Erros e palavras do gabarito, com as grafias equivalentes valendo como iguais.
    static func score(_ reference: [String], _ hypothesis: [String]) -> (errors: Int, words: Int) {
        var expected = canonical(reference), heard = canonical(hypothesis)
        expected = joined(expected, heard)
        heard = joined(heard, expected)
        return (errors(expected, heard), expected.count)
    }

    static func errors(_ reference: [String], _ hypothesis: [String]) -> Int {
        var previous = Array(0...hypothesis.count)
        for (i, word) in reference.enumerated() {
            var current = [i + 1] + Array(repeating: 0, count: hypothesis.count)
            for (j, other) in hypothesis.enumerated() {
                current[j + 1] = min(previous[j + 1] + 1, current[j] + 1, previous[j] + (word == other ? 0 : 1))
            }
            previous = current
        }
        return previous[hypothesis.count]
    }

    func testWordErrorRateHelper() {
        XCTAssertEqual(Self.words("Três limões, Let’s Encrypt!"), ["3", "limões", "let's", "encrypt"])
        XCTAssertEqual(Self.errors(["a", "b", "c"], ["a", "x", "c", "d"]), 2)
        XCTAssertEqual(Self.score(Self.words("Anota nos todos pra amanhã"), Self.words("Anota nos to do's para amanhã")).errors, 0)
        XCTAssertEqual(Self.score(Self.words("manda um email, ok?"), Self.words("Manda um e-mail, okay?")).errors, 0)
        XCTAssertEqual(Self.score(["a", "b", "c"], ["a", "x", "c", "d"]).errors, 2)
    }

    /// Copia os trechos e soma ruído branco com a relação sinal-ruído pedida.
    private func copy(_ source: URL, noise snr: Float?) throws -> URL {
        let target = FileManager.default.temporaryDirectory.appendingPathComponent("asr-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        for clip in try Clips.files(in: source) {
            let destination = target.appendingPathComponent(clip.lastPathComponent)
            guard let snr else {
                try FileManager.default.copyItem(at: clip, to: destination)
                continue
            }
            var samples = try AudioSamples.read(clip)
            let power = samples.reduce(0) { $0 + $1 * $1 } / Float(samples.count)
            let deviation = (power / pow(10, snr / 10)).squareRoot()
            var generator = SystemRandomNumberGenerator()
            for index in samples.indices {
                let u1 = Float.random(in: Float.ulpOfOne..<1, using: &generator)
                let u2 = Float.random(in: 0..<1, using: &generator)
                samples[index] += deviation * (-2 * log(u1)).squareRoot() * cos(2 * .pi * u2)
            }
            let format = try XCTUnwrap(AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16000, channels: 1, interleaved: false))
            let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)))
            buffer.frameLength = AVAudioFrameCount(samples.count)
            samples.withUnsafeBufferPointer { buffer.floatChannelData![0].update(from: $0.baseAddress!, count: samples.count) }
            let file = try AVAudioFile(forWriting: destination, settings: format.settings,
                                       commonFormat: .pcmFormatFloat32, interleaved: false)
            try file.write(from: buffer)
        }
        return target
    }

    func testCompareWhisperAndCohereOnSyntheticPortuguese() async throws {
        #if targetEnvironment(simulator)
        throw XCTSkip("O Neural Engine e as medições valem só no iPhone.")
        #else
        let root = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "asr", withExtension: nil, subdirectory: "Fixtures"))
        let references = try JSONDecoder().decode([String: String].self,
                                                  from: Data(contentsOf: root.appendingPathComponent("referencias.json")))
        let clock = ContinuousClock()
        if !EmbeddedCohere.downloaded {
            let fetch = try await clock.measure { try await EmbeddedCohere.download { _ in } }
            print("NOTA-ASR download cohere=\(fetch)")
        }
        let coldCohere = try await clock.measure { _ = try await EmbeddedCohere.shared.load() }
        print("NOTA-ASR carga cohere=\(coldCohere)")
        let warm = try copy(root.appendingPathComponent("pedido-busca"), noise: nil)
        let coldWhisper = try await clock.measure { _ = try await LocalSpeech.transcribe(warm, model: .whisper) }
        print("NOTA-ASR carga+1º whisper=\(coldWhisper)")
        LocalSpeech.keepLoaded(true)
        await EmbeddedCohere.shared.pin(true)
        defer { LocalSpeech.keepLoaded(false) }

        var totals: [String: (errors: Int, words: Int, seconds: Double)] = [:]
        var audioSeconds = 0.0
        for (name, reference) in references.sorted(by: { $0.key < $1.key }) {
            for snr: Float? in [nil, 10] {
                let folder = try copy(root.appendingPathComponent(name), noise: snr)
                defer { try? FileManager.default.removeItem(at: folder) }
                let length = Clips.duration(try Clips.files(in: folder))
                audioSeconds += length
                for model in SpeechModel.allCases {
                    var text = ""
                    let elapsed = try await clock.measure {
                        do { text = try await LocalSpeech.transcribe(folder, model: model).text } catch let notice as Notice where notice.noSpeech { text = "" }
                    }
                    let expected = Self.words(reference)
                    let wrong = Self.errors(expected, Self.words(text))
                    let seconds = Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
                    let key = "\(model.rawValue)-\(snr == nil ? "limpo" : "ruido")\(name.hasSuffix("-robotica") ? "-robotica" : "")"
                    let sum = totals[key] ?? (0, 0, 0)
                    totals[key] = (sum.errors + wrong, sum.words + expected.count, sum.seconds + seconds)
                    print(String(format: "NOTA-ASR %@ %@ %.1fs wer=%.1f%% tempo=%.2fs | %@", key, name, length,
                                 100 * Double(wrong) / Double(expected.count), seconds, text.replacingOccurrences(of: "\n", with: " ")))
                }
            }
        }
        for (key, sum) in totals.sorted(by: { $0.key < $1.key }) {
            print(String(format: "NOTA-ASR TOTAL %@ wer=%.2f%% (%d/%d) tempo=%.2fs", key,
                         100 * Double(sum.errors) / Double(max(1, sum.words)), sum.errors, sum.words, sum.seconds))
        }
        print(String(format: "NOTA-ASR audio=%.1fs (limpo + ruído)", audioSeconds))

        // Cohere na GPU: sem a preparação do Neural Engine a cada abertura do app.
        let gpu = EmbeddedCohere(units: .cpuAndGPU)
        let gpuLoad = try await clock.measure { _ = try await gpu.load() }
        print("NOTA-ASR carga cohere-gpu=\(gpuLoad)")
        var gpuErrors = 0, gpuWords = 0
        var gpuTime = Duration.zero
        for (name, reference) in references where !name.hasSuffix("-robotica") {
            let folder = try copy(root.appendingPathComponent(name), noise: nil)
            defer { try? FileManager.default.removeItem(at: folder) }
            var text = ""
            gpuTime += try await clock.measure { text = try await gpu.transcribe(folder).text }
            let expected = Self.words(reference)
            gpuErrors += Self.errors(expected, Self.words(text))
            gpuWords += expected.count
        }
        print(String(format: "NOTA-ASR TOTAL cohere-gpu-limpo wer=%.2f%% (%d/%d) tempo=", 100 * Double(gpuErrors) / Double(gpuWords),
                     gpuErrors, gpuWords) + "\(gpuTime)")
        XCTAssertNotNil(totals["cohere-limpo"])
        #endif
    }
}

/// Vários modelos nos mesmos áudios: sintéticos (limpos e com ruído fixo) e fala real pública
/// (CORAA-MUPE, espontânea; MLS, audiolivros). Os reais vêm de ios/tools/baixar-audios-teste.py.
/// Escolha os modelos com TEST_RUNNER_NOTA_LAB=parakeet-ptbr,apple (padrão: todos).
final class ModelLabTests: XCTestCase {
    private struct Sample {
        let set: String
        let name: String
        let folder: URL
        let reference: [String]
        let seconds: Double
    }

    private func noisy(_ source: URL, into target: URL, seed: UInt64) throws {
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        var state = seed
        func uniform() -> Float {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return Float(state >> 40) / Float(1 << 24)
        }
        for clip in try Clips.files(in: source) {
            var samples = try AudioSamples.read(clip)
            let power = samples.reduce(0) { $0 + $1 * $1 } / Float(samples.count)
            let deviation = (power / pow(10, 1.0)).squareRoot()
            for index in samples.indices {
                let u1 = max(uniform(), Float.ulpOfOne), u2 = uniform()
                samples[index] += deviation * (-2 * log(u1)).squareRoot() * cos(2 * .pi * u2)
            }
            let format = try XCTUnwrap(AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16000, channels: 1, interleaved: false))
            let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)))
            buffer.frameLength = AVAudioFrameCount(samples.count)
            samples.withUnsafeBufferPointer { buffer.floatChannelData![0].update(from: $0.baseAddress!, count: samples.count) }
            let file = try AVAudioFile(forWriting: target.appendingPathComponent(clip.lastPathComponent),
                                       settings: format.settings, commonFormat: .pcmFormatFloat32, interleaved: false)
            try file.write(from: buffer)
        }
    }

    private func samples() throws -> [Sample] {
        let bundle = Bundle(for: Self.self)
        let work = FileManager.default.temporaryDirectory.appendingPathComponent("lab-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: work) }
        var result = [Sample]()
        func load(_ subdirectory: String, _ set: (String) -> String?, noise: Bool) throws {
            guard let root = bundle.url(forResource: subdirectory, withExtension: nil, subdirectory: "Fixtures") else { return }
            let references = try JSONDecoder().decode([String: String].self,
                                                      from: Data(contentsOf: root.appendingPathComponent("referencias.json")))
            for (index, (name, text)) in references.sorted(by: { $0.key < $1.key }).enumerated() {
                guard let kind = set(name) else { continue }
                var folder = root.appendingPathComponent(name)
                if noise {
                    let target = work.appendingPathComponent("ruido-\(name)")
                    try noisy(folder, into: target, seed: UInt64(index + 1))
                    folder = target
                }
                result.append(Sample(set: kind, name: name, folder: folder,
                                     reference: TranscriptionComparisonTests.words(text),
                                     seconds: Clips.duration(try Clips.files(in: folder))))
            }
        }
        try load("asr-real", { $0.hasPrefix("coraa") ? "real-espontanea" : "real-audiolivro" }, noise: false)
        try load("asr", { $0.hasSuffix("-robotica") ? nil : "sintetica-limpa" }, noise: false)
        try load("asr", { $0.hasSuffix("-robotica") ? nil : "sintetica-ruido" }, noise: true)
        // Gravações do titular: ficam fora do git (tools/preparar-minhas-falas.sh).
        try load("minhas-falas", { _ in "minhas-falas" }, noise: false)
        // TEST_RUNNER_NOTA_LAB_SETS=minhas-falas,real-espontanea limita os conjuntos.
        if let sets = ProcessInfo.processInfo.environment["NOTA_LAB_SETS"]?.split(separator: ",").map(String.init) {
            result.removeAll { !sets.contains($0.set) }
        }
        return result
    }

    func testCompareModels() async throws {
        #if targetEnvironment(simulator)
        throw XCTSkip("Medições só no iPhone.")
        #else
        let chosen = ProcessInfo.processInfo.environment["NOTA_LAB"].map { $0.split(separator: ",").map(String.init) }
        let models = LabModel.allCases.filter { chosen?.contains($0.rawValue) ?? true }
        let all = try samples()
        print("NOTA-LAB amostras=\(all.count) audio=\(String(format: "%.0f", all.reduce(0) { $0 + $1.seconds }))s")
        let clock = ContinuousClock()
        func seconds(_ duration: Duration) -> Double {
            Double(duration.components.seconds) + Double(duration.components.attoseconds) / 1e18
        }
        for model in models {
            let lab = TranscriptionLab(model)
            var downloading = 0.0
            let total: Duration
            do {
                total = try await clock.measure { downloading = try await lab.prepare() }
            } catch {
                print("NOTA-LAB \(model.rawValue) FALHOU ao preparar: \(error)")
                continue
            }
            print(String(format: "NOTA-LAB %@ download=%.1fs carga=%.1fs", model.rawValue, downloading, seconds(total) - downloading))
            var sums: [String: (errors: Int, words: Int, time: Double, audio: Double)] = [:]
            for sample in all {
                var text = ""
                let elapsed = await clock.measure {
                    do { text = try await lab.transcribe(sample.folder) } catch { text = "" }
                }
                let (wrong, count) = TranscriptionComparisonTests.score(sample.reference, TranscriptionComparisonTests.words(text))
                let sum = sums[sample.set] ?? (0, 0, 0, 0)
                sums[sample.set] = (sum.errors + wrong, sum.words + count, sum.time + seconds(elapsed), sum.audio + sample.seconds)
                print(String(format: "NOTA-LAB-ITEM %@ %@ %@ wer=%.1f%% | %@", model.rawValue, sample.set, sample.name,
                             100 * Double(wrong) / Double(max(1, count)), text.replacingOccurrences(of: "\n", with: " ")))
            }
            for (set, sum) in sums.sorted(by: { $0.key < $1.key }) {
                print(String(format: "NOTA-LAB TOTAL %@ %@ wer=%.2f%% (%d/%d) tempo=%.1fs audio=%.0fs", model.rawValue, set,
                             100 * Double(sum.errors) / Double(max(1, sum.words)), sum.errors, sum.words, sum.time, sum.audio))
            }
        }
        #endif
    }

    /// Apaga do iPhone os modelos baixados só para a comparação (o Cohere dos Ajustes fica).
    /// Rode com TEST_RUNNER_NOTA_LAB_CLEAN=1.
    func testCleanLabModels() throws {
        guard ProcessInfo.processInfo.environment["NOTA_LAB_CLEAN"] == "1" else { throw XCTSkip("Defina NOTA_LAB_CLEAN=1.") }
        try TranscriptionLab.clean()
        print("NOTA-LAB limpo")
    }
}
