#!/usr/bin/env python3
"""Baixa trechos de fala real em pt-BR de bases públicas para comparar modelos de transcrição.

- MLS (Multilingual LibriSpeech, português): audiolivros lidos, CC-BY 4.0.
- CORAA-MUPE: entrevistas espontâneas com sotaques de várias regiões (uso acadêmico).

Os áudios ficam em NotaTests/Fixtures/asr-real (fora do git) e não têm relação com as notas do app.
Uso: python3 -I ios/tools/baixar-audios-teste.py
"""
import json
import os
import random
import shutil
import subprocess
import sys
import tempfile
import time
import urllib.error
import urllib.request

ROOT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "NotaTests", "Fixtures", "asr-real")
API = "https://datasets-server.huggingface.co/rows?dataset={}&config={}&split=test&offset={}&length={}"


def rows(dataset, config, offset, length):
    for attempt in range(6):
        try:
            with urllib.request.urlopen(API.format(dataset, config, offset, length), timeout=60) as response:
                return [item["row"] for item in json.load(response)["rows"]]
        except urllib.error.HTTPError as error:
            if error.code != 429:
                raise
            time.sleep(10 * (attempt + 1))
    raise RuntimeError("limite de pedidos do Hugging Face")


def save(name, url, text, scratch, references):
    folder = os.path.join(ROOT, name)
    os.makedirs(folder, exist_ok=True)
    raw = os.path.join(scratch, name)
    for attempt in range(6):
        try:
            urllib.request.urlretrieve(url, raw)
            break
        except urllib.error.HTTPError as error:
            if error.code != 429:
                raise
            time.sleep(10 * (attempt + 1))
    subprocess.run(["afconvert", "-f", "caff", "-d", "LEI16@16000", "-c", "1", raw,
                    os.path.join(folder, "parte-0001.caf")], check=True, capture_output=True)
    references[name] = text


def main():
    random.seed(21)
    shutil.rmtree(ROOT, ignore_errors=True)
    os.makedirs(ROOT)
    references = {}
    with tempfile.TemporaryDirectory() as scratch:
        # MLS: um trecho por leitor, espalhados pelo conjunto de teste (871 linhas).
        speakers = set()
        page = rows("facebook/multilingual_librispeech", "portuguese", 0, 100)
        page += rows("facebook/multilingual_librispeech", "portuguese", 400, 100)
        page += rows("facebook/multilingual_librispeech", "portuguese", 760, 100)
        random.shuffle(page)
        for row in page:
            if row["speaker_id"] in speakers:
                continue
            speakers.add(row["speaker_id"])
            save(f"mls-{row['id']}", row["audio"][0]["src"], row["transcript"], scratch, references)
            if len(speakers) == 12:
                break
        # CORAA-MUPE: um trecho por entrevista, áudio de boa qualidade, de 4 a 20 s.
        interviews = set()
        for offset in random.sample(range(0, 30800), 60):
            for row in rows("nilc-nlp/CORAA-MUPE-ASR", "default", offset, 100):
                text = (row["normalized_text"] or "").strip()
                if (row["audio_quality"] != "high" or not 4 <= row["duration"] <= 20
                        or row["audio_name"] in interviews or len(text.split()) < 6):
                    continue
                interviews.add(row["audio_name"])
                save(f"coraa-{row['audio_name']}", row["audio"][0]["src"], text, scratch, references)
                break
            if len(interviews) == 18:
                break
    with open(os.path.join(ROOT, "referencias.json"), "w") as file:
        json.dump(references, file, ensure_ascii=False, indent=1, sort_keys=True)
    print(f"{len(references)} trechos em {os.path.abspath(ROOT)}")


if __name__ == "__main__":
    sys.exit(main())
