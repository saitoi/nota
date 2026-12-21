"""Cliente HTTP v1. A execução isolada impõe prazo inclusive a DNS e Keychain."""

import http.client
import ipaddress
import json
import os
import re
import sqlite3
import ssl
import subprocess
import sys
import uuid
from contextlib import closing
from datetime import datetime
from pathlib import Path
from urllib.parse import urlsplit

from nota_store import MAX_INT, Problem, Store, check_text, home

MAX_RESPONSE = 8 * 1024 * 1024
LOCAL = ("localhost", "127.0.0.1", "::1")
INVALID_ORIGIN = "Use a origem HTTPS sem caminho, usuário ou parâmetros. HTTP só em localhost."
NETWORK_ERROR = "Falha de conexão. Confira o endereço e a rede e tente ‘nota sync’."
INVALID_REPLY = "Resposta incompatível com o protocolo v1. A operação não foi confirmada."


def origin(value):
    try:
        if not value or not value.isascii() or re.search(r"[\x00-\x20\x7f?#@%\\]", value):
            raise ValueError
        parts = urlsplit(value)
        host = parts.hostname
        port = parts.port
        if not host or parts.path not in ("", "/") or port == 0 or parts.netloc.endswith(":"):
            raise ValueError
        if parts.scheme != "https" and not (parts.scheme == "http" and host in LOCAL):
            raise ValueError
        expected = "[" + host + "]" if ":" in host else host
        if parts.netloc.lower() != expected + (f":{port}" if port else ""):
            raise ValueError
        if ":" in host:
            host = "[" + str(ipaddress.IPv6Address(host)) + "]"
        elif len(host) > 253 or not all(
                re.fullmatch(r"[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?", label)
                for label in host.split(".")):
            raise ValueError
        default_port = 443 if parts.scheme == "https" else 80
        suffix = f":{port}" if port and port != default_port else ""
        return f"{parts.scheme}://{host}{suffix}"
    except ValueError:
        raise Problem(INVALID_ORIGIN, 2) from None


def endpoint(store, requested=None):
    pinned = store.get("url")
    value = requested or os.environ.get("NOTA_URL") or pinned
    if not value:
        return None
    url = origin(value)
    if pinned and url != pinned:
        raise Problem("Este banco já está vinculado a outro servidor. Use outro NOTA_HOME.", 4)
    return url


def automatic(store):
    value = os.environ.get("NOTA_AUTO_SYNC", store.get("auto", "on")).lower()
    if value not in ("on", "off", "1", "0", "true", "false"):
        raise Problem("Use NOTA_AUTO_SYNC=0 ou 1.", 2)
    return value in ("on", "1", "true")


def validate_token(token):
    if not isinstance(token, str) or not re.fullmatch(r"[A-Za-z0-9._~+/-]{1,2048}={0,2}", token):
        raise Problem("Token ausente ou inválido. Configure a credencial deste dispositivo.", 4)
    return token


def keychain(store, action="read", token=None):
    if sys.platform != "darwin":
        raise Problem("Fora do macOS, forneça o token pela variável NOTA_TOKEN.", 2)
    service = "br.nota.cli." + str(uuid.UUID(store.get("credential")))
    command = ["/usr/bin/security"]
    payload = None
    if action == "save":
        # O segredo entra por stdin para não aparecer nos argumentos do processo.
        validate_token(token)
        command.append("-i")
        payload = f"add-generic-password -a nota -s {service} -U -w {token}\n".encode()
    elif action == "remove":
        command.extend(["delete-generic-password", "-a", "nota", "-s", service])
    else:
        command.extend(["find-generic-password", "-a", "nota", "-s", service, "-w"])
    try:
        result = subprocess.run(command, input=payload, timeout=25, capture_output=True)
        if not result.returncode:
            if action == "read":
                return validate_token(result.stdout.decode("ascii").strip())
            if action == "remove" or keychain(store) == token:
                return None
    except (OSError, UnicodeError, subprocess.TimeoutExpired):
        pass
    raise Problem("Não foi possível acessar a credencial. Verifique o Acesso às Chaves "
                  "ou use NOTA_TOKEN.", 4)


def authorize(store):
    url = endpoint(store)
    if not url:
        raise Problem("Configure a origem com ‘nota config --url URL’ ou NOTA_URL.", 4)
    if "NOTA_TOKEN" in os.environ:
        token = validate_token(os.environ["NOTA_TOKEN"])
    elif store.get("keychain") == "1":
        token = keychain(store)
    else:
        raise Problem("Falta o token. Use NOTA_TOKEN ou ‘nota config --token’ no macOS.", 4)
    with store.write():
        store.set("url", endpoint(store, url))
    return url, token


class TooLarge(Problem):
    def __init__(self):
        super().__init__("Resposta do servidor acima de 8 MiB.", 4)


class Client:
    def __init__(self, url, token, timeout):
        self.url = urlsplit(url)
        self.token = token
        self.timeout = min(timeout, 12)
        self.tls = ssl.create_default_context() if self.url.scheme == "https" else None

    def request(self, path, data=None):
        host = self.url.hostname
        if self.tls:
            conn = http.client.HTTPSConnection(host, self.url.port, timeout=self.timeout,
                                               context=self.tls)
        else:
            conn = http.client.HTTPConnection("127.0.0.1" if host == "localhost" else host,
                                              self.url.port, timeout=self.timeout)
        headers = {"Accept": "application/json", "Authorization": "Bearer " + self.token}
        body = None
        if data is not None:
            body = json.dumps(data, ensure_ascii=False, separators=(",", ":")).encode()
            headers["Content-Type"] = "application/json"
        with closing(conn):
            conn.request("GET" if data is None else "POST", path, body=body, headers=headers)
            with conn.getresponse() as response:
                status = response.status
                if 300 <= status < 400:
                    raise Problem("Redirecionamento recusado. Confira a origem do servidor.", 4)
                if status in (401, 403):
                    raise Problem("Acesso negado. Verifique o token deste dispositivo.", 4)
                if status == 413 and data is None:
                    raise TooLarge()
                if status not in (200, 409):
                    raise Problem(f"O servidor respondeu HTTP {status}. Tente ‘nota sync’.", 4)
                raw = response.read(MAX_RESPONSE + 1)
        if len(raw) > MAX_RESPONSE:
            raise TooLarge()
        try:
            result = json.loads(raw.decode("utf-8"))
        except (ValueError, RecursionError):
            raise Problem(INVALID_REPLY, 4) from None
        if not isinstance(result, dict):
            raise Problem(INVALID_REPLY, 4)
        if status == 409:
            error = result.get("error")
            messages = {
                "unknown_note": "A nota não existe no servidor. Verifique a restauração do VPS.",
                "op_id_reused": "O servidor detectou reutilização de operação. Confira o banco.",
                "cursor_invalid": "Cursor à frente do servidor. Confira o backup do VPS. "
                                  "O cursor local foi preservado.",
            }
            if error != "conflict" or data is None:
                raise Problem(messages.get(error, INVALID_REPLY) if type(error) is str
                              else INVALID_REPLY, 4)
        return status, result


    def upload(self, ident, name, path, digest):
        """PUT de um arquivo de mídia, transmitido do disco, com o SHA-256 conferido pelo servidor."""
        host = self.url.hostname
        if self.tls:
            conn = http.client.HTTPSConnection(host, self.url.port, timeout=120, context=self.tls)
        else:
            conn = http.client.HTTPConnection("127.0.0.1" if host == "localhost" else host,
                                              self.url.port, timeout=120)
        headers = {"Accept": "application/json", "Authorization": "Bearer " + self.token,
                   "Content-Type": "application/octet-stream", "X-Content-SHA256": digest,
                   "Content-Length": str(path.stat().st_size)}
        with closing(conn), path.open("rb") as body:
            conn.request("PUT", f"/v1/media/{ident}/{name}", body=body, headers=headers)
            with conn.getresponse() as response:
                response.read(65536)
                if response.status in (401, 403):
                    raise Problem("Acesso negado. Verifique o token deste dispositivo.", 4)
                if response.status != 200:
                    raise Problem(f"O envio do áudio falhou (HTTP {response.status}).", 4)


MEDIA_SUFFIXES = (".m4a", ".wav", ".mp3", ".ogg", ".opus", ".flac", ".caf", ".aac")


def media_names(paths):
    """Nomes no servidor para os áudios locais de uma nota: audio.wav, audio-2.m4a, …"""
    names, index = [], 0
    for path in paths:
        suffix = path.suffix.lower()
        if suffix not in MEDIA_SUFFIXES:
            continue
        index += 1
        names.append(("audio" + ("" if index == 1 else f"-{index}") + suffix, path))
    return names


def push_media(store, client):
    """Envia os áudios gravados neste computador para a pasta da nota no VPS. Devolve quantos."""
    import hashlib
    from nota_quick import audio_files
    sent = 0
    for note in list(store.listing()) + list(store.listing(True)):
        if note["rev"] < 1 or note["conflictOf"]:
            continue
        key = "media." + note["id"]
        done = json.loads(store.get(key) or "{}")
        for name, path in media_names(audio_files(note["id"])):
            info = path.stat()
            signature = f"{path.name}:{info.st_size}:{int(info.st_mtime)}"
            if done.get(name) == signature:
                continue
            hasher = hashlib.sha256()
            with path.open("rb") as file:
                for chunk in iter(lambda: file.read(1 << 20), b""):
                    hasher.update(chunk)
            client.upload(note["id"], name, path, hasher.hexdigest())
            done[name] = signature
            with store.write():
                store.set(key, json.dumps(done))
            sent += 1
    return sent


def validate_note(raw):
    try:
        identifier = uuid.UUID(raw["id"])
        if identifier.version != 4 or str(identifier) != raw["id"].lower():
            raise ValueError
        if type(raw["rev"]) is not int or not 1 <= raw["rev"] <= MAX_INT:
            raise ValueError
        if type(raw["deleted"]) is not bool:
            raise ValueError
        if not re.fullmatch(r"[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z",
                            raw["updatedAt"]):
            raise ValueError
        datetime.strptime(raw["updatedAt"], "%Y-%m-%dT%H:%M:%SZ")
        check_text(raw["title"], raw["body"], 4)
        return dict(id=str(identifier), title=raw["title"], body=raw["body"], rev=raw["rev"],
                    deleted=raw["deleted"], updatedAt=raw["updatedAt"])
    except (AttributeError, TypeError, KeyError, ValueError):
        raise Problem(INVALID_REPLY, 4) from None


def push(store, client):
    sent = 0
    while True:
        op = store.head()
        if not op:
            return sent
        status, data = client.request("/v1/operations", op)
        remote = validate_note(data.get("note"))
        conflict = status == 409
        if remote["id"] != op["id"]:
            raise Problem(INVALID_REPLY, 4)
        if conflict:
            if remote["rev"] <= op["base"]:
                raise Problem("A revisão do servidor regrediu. Pendências preservadas.", 4)
        elif (remote["rev"] != op["base"] + 1
              or any(op[key] != remote[key] for key in ("title", "body", "deleted"))):
            raise Problem(INVALID_REPLY, 4)
        if store.finish(op, remote, conflict) and not conflict:
            sent += 1


def synchronize(store, client):
    sent = received = 0
    limit = 50
    while True:
        sent += push(store, client)
        start = int(store.get("cursor", 0))
        try:
            _, page = client.request(f"/v1/changes?cursor={start}&limit={limit}")
        except TooLarge:
            if limit == 1:
                raise
            limit = max(1, limit // 2)
            continue
        notes = page.get("notes")
        cursor, more = page.get("cursor"), page.get("hasMore")
        if (type(notes) is not list or len(notes) > limit or type(more) is not bool
                or type(cursor) is not int or not start <= cursor <= MAX_INT
                or (notes and cursor == start) or (not notes and (more or cursor != start))):
            raise Problem(INVALID_REPLY, 4)
        validated = [validate_note(item) for item in notes]
        if store.apply_page(start, validated, cursor, more):
            received += len(notes)
            if not more:
                result = dict(sent=sent, received=received)
                # Áudio só nas sincronizações explícitas; a oportunista é curta demais para arquivos.
                if isinstance(getattr(client, "timeout", None), (int, float)) and client.timeout >= 10 \
                        and store.get("media", "1") == "1":
                    try:
                        result["media"] = push_media(store, client)
                    except (Problem, OSError) as exc:
                        result["mediaError"] = str(exc) or "Falha no envio do áudio."
                return result


def run_sync(timeout):
    archive = getattr(globals().get("__loader__"), "archive", None)
    target = [archive, "__nota_sync_worker__"] if archive else [str(Path(__file__).resolve())]
    try:
        worker = subprocess.run(
            [sys.executable, "-B", *target, str(timeout)],
            stdin=subprocess.DEVNULL, capture_output=True, timeout=timeout)
        if worker.returncode == 0:
            result = json.loads(worker.stdout)
            if "error" in result:
                raise Problem(result["error"], 4)
            return result
    except subprocess.TimeoutExpired:
        raise Problem("Tempo de sincronização esgotado. Retome com ‘nota sync’.", 4) from None
    except (OSError, ValueError):
        pass
    raise Problem("Sincronização interrompida. Retome com ‘nota sync’.", 4)


def worker_main():
    os.umask(0o077)
    try:
        with closing(Store(home())) as store:
            url, token = authorize(store)
            return synchronize(store, Client(url, token, float(sys.argv[1])))
    except Problem as exc:
        return {"error": str(exc)}
    except ssl.SSLCertVerificationError:
        return {"error": "Certificado TLS inválido. Verifique o endereço e o certificado."}
    except (sqlite3.Error, OverflowError):
        return {"error": "Falha ao gravar a sincronização. Confira o banco e o espaço livre."}
    except (OSError, http.client.HTTPException):
        return {"error": NETWORK_ERROR}


if __name__ == "__main__":
    print(json.dumps(worker_main()))
