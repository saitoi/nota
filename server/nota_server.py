#!/usr/bin/env python3
"""Servidor de sincronização e administração do Nota."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import secrets
import sqlite3
import sys
import tempfile
import uuid
from contextlib import closing, contextmanager
from datetime import datetime, timezone
from http import HTTPStatus
from urllib.parse import parse_qs
from wsgiref.simple_server import WSGIRequestHandler, make_server

MAX_REQUEST = 8 * 1024 * 1024
MAX_PAGE = 6 * 1024 * 1024
SCHEMA = """
CREATE TABLE IF NOT EXISTS devices(
    name TEXT PRIMARY KEY, digest BLOB NOT NULL UNIQUE, issued TEXT NOT NULL);
CREATE TABLE IF NOT EXISTS events(
    seq INTEGER PRIMARY KEY AUTOINCREMENT,
    note_id TEXT NOT NULL, rev INTEGER NOT NULL, title TEXT NOT NULL,
    body TEXT NOT NULL, deleted INTEGER NOT NULL, updated TEXT NOT NULL,
    UNIQUE(note_id, rev));
CREATE TABLE IF NOT EXISTS receipts(
    op_id TEXT PRIMARY KEY, fingerprint BLOB NOT NULL,
    status INTEGER NOT NULL, seq INTEGER REFERENCES events(seq), error TEXT);
PRAGMA user_version=1;
"""


def utc():
    return datetime.now(timezone.utc).isoformat(timespec='seconds').replace('+00:00', 'Z')


def digest(text):
    return hashlib.sha256(text.encode('utf-8')).digest()


def encode(value):
    return json.dumps(value, ensure_ascii=False, separators=(',', ':')).encode('utf-8')


def unique_fields(pairs):
    result = dict(pairs)
    if len(result) != len(pairs):
        raise ValueError()
    return result


def normalize(data):
    if type(data) is not dict or set(data) != {'opId', 'id', 'base', 'title', 'body', 'deleted'}:
        raise ValueError()
    data = dict(data)
    for field in ('opId', 'id'):
        val = data[field]
        if not isinstance(val, str) or len(val) != 36:
            raise ValueError()
        ident = uuid.UUID(val)
        if ident.version != 4 or str(ident) != val.lower():
            raise ValueError()
        data[field] = str(ident)
    if type(data['deleted']) is not bool or type(data['base']) is not int or not 0 <= data['base'] < 2**63:
        raise ValueError()
    for field, limit in [('title', 1024), ('body', 1048576)]:
        val = data[field]
        if type(val) is not str or len(val.encode()) > limit:
            raise ValueError()
    return data


def note(row):
    return dict(id=row['note_id'], title=row['title'], body=row['body'], rev=row['rev'],
                deleted=bool(row['deleted']), updatedAt=row['updated'])


def latest(db, ident):
    return db.execute('SELECT * FROM events WHERE note_id=? ORDER BY rev DESC LIMIT 1',
                      (ident,)).fetchone()


class Store:
    def __init__(self, folder):
        self.home = Path(folder).expanduser().resolve()
        self.home.mkdir(mode=0o700, parents=True, exist_ok=True)
        self.path = self.home / 'nota.sqlite3'
        self.mirror = self.home / 'markdown'
        self.mirror.mkdir(mode=0o700, exist_ok=True)
        with self.transaction() as db:
            if db.execute('PRAGMA user_version').fetchone()[0] not in (0, 1):
                raise RuntimeError('Esquema incompatível.')
            db.execute('PRAGMA journal_mode=WAL')
            db.executescript(SCHEMA)

    @contextmanager
    def transaction(self, write=False):
        with closing(sqlite3.connect(self.path, timeout=10)) as db:
            db.row_factory = sqlite3.Row
            db.execute('PRAGMA foreign_keys=ON')
            db.execute('PRAGMA synchronous=FULL')
            with db:
                if write:
                    db.execute('BEGIN IMMEDIATE')
                yield db

    def issue(self, name):
        if not re.fullmatch(r'[a-zA-Z0-9_.-]{1,64}', name):
            raise ValueError('Nome de dispositivo inválido. Use letras ASCII, números, ponto, _ ou -.')
        token = secrets.token_urlsafe(32)
        with self.transaction(True) as db:
            db.execute('INSERT INTO devices VALUES(?,?,?)', (name, digest(token), utc()))
        return token

    def authorized(self, auth):
        if not re.fullmatch('Bearer [A-Za-z0-9_-]{43}', auth):
            return False
        with self.transaction() as db:
            return bool(db.execute('SELECT 1 FROM devices WHERE digest=?',
                                   (digest(auth[7:]),)).fetchone())

    def apply(self, op):
        fingerprint = digest(json.dumps(op, sort_keys=True, separators=(',', ':')))
        with self.transaction(True) as db:
            receipt = db.execute('SELECT * FROM receipts WHERE op_id=?', (op['opId'],)).fetchone()
            if receipt:
                if receipt['fingerprint'] != fingerprint:
                    return 409, {'error': 'op_id_reused'}
                status, error = receipt['status'], receipt['error']
                row = db.execute('SELECT * FROM events WHERE seq=?', (receipt['seq'],)).fetchone()
            else:
                row = latest(db, op['id'])
                if row is None and op['base'] != 0:
                    status, error = 409, 'unknown_note'
                elif row is not None and op['base'] != row['rev']:
                    status, error = 409, 'conflict'
                else:
                    status, error = 200, None
                    db.execute('''INSERT INTO events(note_id,rev,title,body,deleted,updated)
                                  VALUES(?,?,?,?,?,?)''', (op['id'], op['base'] + 1, op['title'],
                                  op['body'], int(op['deleted']), utc()))
                    row = latest(db, op['id'])
                db.execute('INSERT INTO receipts VALUES(?,?,?,?,?)', (op['opId'], fingerprint,
                           status, row['seq'] if row else None, error))
            result = {'note': note(row)} if row else {}
            if error:
                result['error'] = error
        if status == 200:
            try:
                self.export_one(op['id'])
            except (OSError, sqlite3.Error):
                print('Falha ao atualizar o espelho. Execute mirror para reconstruí-lo.', file=sys.stderr)
        return status, result

    def changes(self, cursor, limit):
        rows = []
        used = 0
        with self.transaction() as db:
            db.execute('BEGIN')
            last = db.execute('SELECT coalesce(max(seq),0) FROM events').fetchone()[0]
            if cursor > last:
                return 409, {'error': 'cursor_invalid'}
            for row in db.execute('SELECT * FROM events WHERE seq>? ORDER BY seq LIMIT ?',
                                  (cursor, limit)):
                item = note(row)
                size = len(encode(item))
                if rows and used + size > MAX_PAGE:
                    break
                rows.append(item)
                used += size
                cursor = row['seq']
        return 200, dict(notes=rows, cursor=cursor, hasMore=cursor < last)

    def export_one(self, ident):
        # A trava de escrita impede que uma exportação antiga sobrescreva uma nova.
        with self.transaction(True) as db:
            row = latest(db, ident)
            if not row:
                return
            path = self.mirror / (ident + '.md')
            if row['deleted']:
                path.unlink(missing_ok=True)
                return
            content = ('# ' + ' '.join(row['title'].splitlines()) + '\n\n' if row['title'] else '') + row['body']
            fd, temp = tempfile.mkstemp(dir=self.mirror, prefix='.nota-')
            try:
                with os.fdopen(fd, 'wb') as f:
                    f.write(content.encode())
                    f.flush()
                    os.fsync(f.fileno())
                os.replace(temp, path)
            finally:
                Path(temp).unlink(missing_ok=True)

    def rebuild(self):
        with self.transaction() as db:
            ids = [r[0] for r in db.execute('SELECT DISTINCT note_id FROM events')]
        for ident in ids:
            self.export_one(ident)

    def backup(self, path):
        path = Path(path).expanduser().resolve()
        if path == self.path or self.mirror in path.parents:
            raise ValueError('Selecione um destino fora do espelho Markdown.')
        fd = os.open(path, os.O_CREAT | os.O_EXCL | os.O_WRONLY, 0o600)
        os.close(fd)
        try:
            with self.transaction() as db, closing(sqlite3.connect(path)) as dest:
                db.backup(dest)
                dest.execute('PRAGMA journal_mode=DELETE')
                dest.execute('DELETE FROM devices')
                dest.commit()
                dest.execute('VACUUM')
                verify(dest)
        except BaseException:
            path.unlink(missing_ok=True)
            raise


def verify(db):
    if db.execute('PRAGMA integrity_check').fetchone()[0] != 'ok':
        raise ValueError('Backup inválido.')
    if db.execute('PRAGMA user_version').fetchone()[0] != 1:
        raise ValueError('Versão incompatível.')
    for table in ('events', 'receipts', 'devices'):
        db.execute('SELECT 1 FROM ' + table + ' LIMIT 1')
    if db.execute('PRAGMA foreign_key_check').fetchone():
        raise ValueError('Histórico inconsistente.')


def restore(source, folder):
    folder = Path(folder).expanduser().resolve()
    source = Path(source).expanduser().resolve(strict=True)
    if folder.exists() and any(folder.iterdir()):
        raise ValueError('Restaure em diretório vazio. O diretório atual não foi alterado.')
    folder.mkdir(mode=0o700, parents=True, exist_ok=True)
    with closing(sqlite3.connect(source.as_uri() + '?mode=ro', uri=True)) as src:
        verify(src)
        with closing(sqlite3.connect(folder / 'nota.sqlite3')) as dest:
            src.backup(dest)
            dest.execute('DELETE FROM devices')
            dest.commit()
            verify(dest)
    Store(folder).rebuild()


class Application:
    def __init__(self, store):
        self.store = store

    def route(self, env):
        path, method = env.get('PATH_INFO'), env['REQUEST_METHOD']
        if (method, path) == ('GET', '/healthz'):
            with self.store.transaction() as db:
                db.execute('SELECT 1 FROM events LIMIT 1')
            return 200, {'ok': True}
        if not self.store.authorized(env.get('HTTP_AUTHORIZATION', '')):
            return 401, {'error': 'unauthorized'}
        if (method, path) == ('POST', '/v1/operations'):
            if env.get('CONTENT_TYPE', '').split(';')[0].strip().lower() != 'application/json':
                return 415, {'error': 'expected_json'}
            length = int(env.get('CONTENT_LENGTH') or 0)
            if length > MAX_REQUEST:
                return 413, {'error': 'too_large'}
            if length < 1:
                return 400, {'error': 'invalid_length'}
            raw = env['wsgi.input'].read(length)
            if len(raw) != length:
                raise ValueError()
            data = json.loads(raw.decode(), object_pairs_hook=unique_fields)
            return self.store.apply(normalize(data))
        if (method, path) == ('GET', '/v1/changes'):
            params = parse_qs(env.get('QUERY_STRING', ''), strict_parsing=True, max_num_fields=2)
            if set(params) - {'limit', 'cursor'} or any(len(x) != 1 for x in params.values()):
                raise ValueError()
            cursor = int(params.get('cursor', ['0'])[0])
            limit = int(params.get('limit', ['50'])[0])
            if not 0 <= cursor < 2**63 or not 1 <= limit <= 100:
                raise ValueError()
            return self.store.changes(cursor, limit)
        return 404, {'error': 'not_found'}

    def __call__(self, environ, start_response):
        try:
            status, data = self.route(environ)
        except (ValueError, OverflowError, RecursionError):
            status, data = 400, {'error': 'invalid_request'}
        except (OSError, sqlite3.Error):
            status, data = 503, {'error': 'storage_unavailable'}
        body = encode(data)
        start_response(f'{status} {HTTPStatus(status).phrase}', [
            ('Content-Type', 'application/json; charset=utf-8'),
            ('Content-Length', str(len(body))), ('Cache-Control', 'no-store'),
            ('X-Content-Type-Options', 'nosniff')])
        return [body]


class QuietHandler(WSGIRequestHandler):
    def log_message(self, *args):
        pass


def main():
    os.umask(0o077)
    parser = argparse.ArgumentParser(description='Nota · servidor privado e gestão de dispositivos')
    parser.add_argument('--data', default=os.environ.get('NOTA_DATA', './data'))
    sub = parser.add_subparsers(dest='action', required=True)
    for action in ['issue', 'revoke']:
        sub.add_parser(action).add_argument('name')
    for action in ['devices', 'mirror']:
        sub.add_parser(action)
    for action in ['backup', 'restore']:
        sub.add_parser(action).add_argument('file')
    serve = sub.add_parser('serve')
    serve.add_argument('--port', type=int, default=8787)
    serve.add_argument('--production', action='store_true')
    serve.add_argument('--listen', default='127.0.0.1')
    args = parser.parse_args()
    if args.action == 'restore':
        restore(args.file, args.data)
        print('Backup restaurado. Emita novas credenciais para os aparelhos.')
        return
    store = Store(args.data)
    if args.action == 'issue':
        print(store.issue(args.name))
    elif args.action == 'devices':
        with store.transaction() as db:
            for item in db.execute('SELECT name,issued FROM devices ORDER BY name'):
                print(item['name'], item['issued'])
    elif args.action == 'revoke':
        with store.transaction(True) as db:
            if not db.execute('DELETE FROM devices WHERE name=?', (args.name,)).rowcount:
                raise ValueError('Dispositivo não encontrado.')
    elif args.action == 'backup':
        store.backup(args.file)
    elif args.action == 'mirror':
        store.rebuild()
    elif args.action == 'serve':
        store.rebuild()
        if args.production:
            try:
                from waitress import serve as serve_wsgi
            except ImportError:
                parser.error('Instale server/requirements.txt para o modo de produção.')
            serve_wsgi(Application(store), host=args.listen, port=args.port, threads=4,
                       max_request_body_size=MAX_REQUEST, max_request_header_size=16384,
                       channel_timeout=30, expose_tracebacks=False)
        else:
            if args.listen != '127.0.0.1':
                parser.error('Use --production com um proxy HTTPS para acesso externo.')
            with make_server(args.listen, args.port, Application(store), handler_class=QuietHandler) as http:
                print(f'Nota local em http://127.0.0.1:{http.server_port}', flush=True)
                http.serve_forever()


if __name__ == '__main__':
    try:
        main()
    except sqlite3.IntegrityError:
        sys.exit('Nome já registrado. Use outro nome ou revogue o anterior.')
    except (OSError, sqlite3.Error, ValueError, RuntimeError) as exc:
        sys.exit(f'Falha na operação: {exc}')
    except KeyboardInterrupt:
        pass
