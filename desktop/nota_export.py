"""Exportação em ZIP: uma pasta por nota com nota.md e o áudio, como no iPhone e no VPS."""

import re
import zipfile

import nota_meta

FORBIDDEN = re.compile(r'[\\/:*?"<>|\x00-\x1f\x7f]')


def folder_name(title, moment):
    """Nome legível e seguro em qualquer sistema: "2026-12-21 08h55 - Título"."""
    stamp = moment.astimezone().strftime("%Y-%m-%d %Hh%M")
    clean = " ".join(FORBIDDEN.sub(" ", title).split())[:60].strip(" .")
    return f"{stamp} - {clean}" if clean else stamp


def document(note):
    pairs, rest = nota_meta.split(note["body"])
    known = dict(pairs)
    lines = ["titulo: " + " ".join(note["displayTitle"].split())]
    for key in ("categoria", "linha"):
        if known.get(key):
            lines.append(f"{key}: {known[key]}")
    lines += ["criada: " + nota_meta.stamp(nota_meta.created(note)), "modificada: " + note["updatedAt"],
              "id: " + note["id"]]
    lines += [f"{k}: {v}" for k, v in pairs if k not in ("categoria", "linha", "criada")]
    heading = "# " + " ".join(note["title"].split()) + "\n\n" if note["title"].strip() else ""
    return "---\n" + "\n".join(lines) + "\n---\n\n" + heading + rest.strip() + "\n"


def archive(notes, output, audio_files):
    """Grava o ZIP em `output` (que não pode existir). Devolve o número de notas."""
    used = set()
    root = "Notas " + nota_meta.created(notes[0]).astimezone().strftime("%Y-%m-%d") if notes else "Notas"
    with zipfile.ZipFile(output, "x", zipfile.ZIP_DEFLATED) as package:
        for note in notes:
            name = folder_name(note["displayTitle"], nota_meta.created(note))
            if name in used:
                name += f" ({note['id'][:8]})"
            used.add(name)
            package.writestr(f"{root}/{name}/nota.md", document(note))
            for index, path in enumerate(audio_files(note["id"])):
                suffix = "" if index == 0 else f"-{index + 1}"
                package.write(path, f"{root}/{name}/audio{suffix}{path.suffix}")
    return len(notes)
