from pathlib import Path
import os
import io
from contextlib import redirect_stdout
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from nota_voice import transcribe
from nota_store import Problem
from nota_store import Store
from nota import execute, parse


class LocalVoiceTests(unittest.TestCase):
    def setUp(self):
        decoding = patch("nota_voice.decode", side_effect=lambda audio, folder: (audio, False))
        decoding.start()
        self.addCleanup(decoding.stop)
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.root = Path(directory.name)
        self.audio = self.root / "original.wav"
        self.model = self.root / "modelo.bin"
        self.audio.write_bytes(b"audio preservado")
        self.model.touch()

    def test_local_transcript_and_private_process(self):
        def inference(command, **kwargs):
            self.assertEqual(command[command.index("-l") + 1], "pt")
            self.assertNotIn("NOTA_TOKEN", kwargs["env"])
            output = Path(command[command.index("-of") + 1]).with_suffix(".txt")
            output.write_text("Não pagar R$ 1.500 antes de sexta.", encoding="utf-8")
            return subprocess.CompletedProcess(command, 0)

        with patch("nota_voice.shutil.which", return_value="/local/whisper-cli"), \
             patch("nota_voice.subprocess.run", side_effect=inference), \
             patch.dict(os.environ, {"NOTA_TOKEN": "segredo-de-teste"}):
            text = transcribe(self.audio, self.model)
        self.assertIn("Não pagar", text)
        self.assertEqual(self.audio.read_bytes(), b"audio preservado")

    def test_timeout_preserves_audio(self):
        with patch("nota_voice.shutil.which", return_value="/local/whisper-cli"), \
             patch("nota_voice.subprocess.run", side_effect=subprocess.TimeoutExpired("whisper", 1)):
            with self.assertRaises(Problem):
                transcribe(self.audio, self.model, timeout=1)
        self.assertEqual(self.audio.read_bytes(), b"audio preservado")

    def test_invalid_timeout_rejected(self):
        with self.assertRaises(Problem):
            transcribe(self.audio, self.model, timeout=float("nan"))

    def test_preview_does_not_enqueue_and_save_is_explicit(self):
        store = Store(self.root / "notas")
        self.addCleanup(store.close)
        arguments = ["transcribe", str(self.audio), "--model", str(self.model), "--json"]
        with patch("nota_voice.transcribe", return_value="Transcrição fictícia"), redirect_stdout(io.StringIO()):
            execute(store, parse(arguments))
            self.assertEqual(store.status()["pending"], 0)
            self.assertEqual(store.status()["active"], 0)
            execute(store, parse(arguments + ["--save"]))
            self.assertEqual(store.status()["pending"], 1)
            self.assertEqual(store.status()["active"], 1)


class SilenceAndCleanupTests(unittest.TestCase):
    def test_whisper_phantoms_are_removed(self):
        from nota_voice import clean
        self.assertEqual(clean("Legenda por Sônia Ruberti"), "")
        self.assertEqual(clean("[Música]\nObrigado por assistir!"), "")
        self.assertEqual(clean("  Comprar   pão \n"), "Comprar pão")

    @unittest.skipUnless(__import__("shutil").which("ffmpeg"), "ffmpeg ausente")
    def test_silence_is_detected_before_whisper(self):
        from nota_voice import decode
        with tempfile.TemporaryDirectory() as folder:
            quiet, loud = Path(folder) / "q.wav", Path(folder) / "l.wav"
            for path, source in ((quiet, "anullsrc=r=16000:cl=mono"), (loud, "sine=f=440:r=16000")):
                subprocess.run(["ffmpeg", "-loglevel", "error", "-f", "lavfi", "-i", source, "-t", "1",
                                str(path)], check=True)
            self.assertTrue(decode(quiet, folder)[1])
            path, silent = decode(loud, folder)
            self.assertFalse(silent)
            self.assertEqual(path.suffix, ".wav")


if __name__ == "__main__":
    unittest.main()
