import concurrent.futures
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import threading
import unittest
import urllib.error
import urllib.request
import uuid
from wsgiref.simple_server import make_server

BASE = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(BASE / 'server'))
from nota_server import Application, Store, QuietHandler, restore


def operation(**overrides):
    op = {'id': str(uuid.uuid4()), 'opId': str(uuid.uuid4()), 'base': 0, 'deleted': False,
          'title': 'À tarde', 'body': 'Não pagar os R$ 1.500 antes de sexta.\n# ação'}
    op.update(overrides)
    return op


class Integration(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.store = Store(self.root / 'vps')
        self.token = self.store.issue('test-client')
        self.http = make_server('127.0.0.1', 0, Application(self.store), handler_class=QuietHandler)
        self.url = f'http://127.0.0.1:{self.http.server_port}'
        self.addCleanup(self.http.server_close)
        thread = threading.Thread(target=self.http.serve_forever, args=(0.02,), daemon=True)
        thread.start()
        self.addCleanup(thread.join, 3)
        self.addCleanup(self.http.shutdown)

    def request(self, path, payload=None, token=None, mime='application/json'):
        headers = {'Content-Type': mime, 'Authorization': 'Bearer ' + (self.token if token is None else token)}
        data = payload if isinstance(payload, bytes) else json.dumps(payload).encode() if payload else None
        req = urllib.request.Request(self.url + path, data=data, headers=headers)
        try:
            res = urllib.request.urlopen(req, timeout=5)
        except urllib.error.HTTPError as ex:
            res = ex
        with res:
            self.assertIn('no-store', res.headers['Cache-Control'])
            return res.status, json.load(res)

    def send(self, op):
        return self.request('/v1/operations', op)

    def admin(self, *args):
        return subprocess.run([sys.executable, str(BASE/'server'/'nota_server.py'), '--data',
                              str(self.store.home), *args], capture_output=True, text=True, timeout=10)


class ServerTests(Integration):
    def test_device_isolation(self):
        self.assertEqual(self.request('/healthz', token='wrong'), (200, {'ok': True}))
        self.assertEqual(self.request('/v1/changes', token='wrong')[0], 401)
        other = self.admin('issue', 'mac').stdout.strip()
        self.assertEqual(len(other), 43)
        self.assertNotIn(other, self.admin('devices').stdout)
        self.assertNotEqual(self.admin('issue', 'mac').returncode, 0)
        self.assertEqual(self.request('/v1/changes', token=other)[0], 200)
        self.assertEqual(self.admin('revoke', 'mac').returncode, 0)
        self.assertEqual(self.request('/v1/changes', token=other)[0], 401)
        self.assertEqual(self.request('/v1/changes')[0], 200)

    def test_fields_and_limits(self):
        for op in [operation(id='../foo'), operation(opId='invalid'), operation(base=-1),
                   operation(base=True), operation(body=None), operation(audio='no'), operation(original=''),
                   operation(deleted='true'), operation(body='á'*524289), operation(title='z'*1025),
                   b'invalid', b'{"id":"x","id":"y"}']:
            self.assertEqual(self.send(op)[0], 400)
        self.assertEqual(self.request('/v1/operations', operation(), mime='text/plain')[0], 415)
        self.assertEqual(self.request('/v1/changes?limit=0')[0], 400)
        self.assertEqual(self.request('/v1/changes?cursor=10'), (409, {'error':'cursor_invalid'}))
        self.assertEqual(self.request('/v1/changes')[1]['notes'], [])

    def test_create_conflict_and_replay(self):
        op = operation()
        first = self.send(op)
        self.assertEqual(first[0], 200)
        self.assertEqual(first[1]['note']['rev'], 1)
        update = operation(id=op['id'], base=1, body='Edição nova')
        self.assertEqual(self.send(update)[1]['note']['rev'], 2)
        self.assertEqual(self.send(op), first)
        self.assertEqual(self.send(dict(op, body='x')), (409, {'error':'op_id_reused'}))
        folder = self.store.mirror_path(op['id'])
        self.assertRegex(str(folder.relative_to(self.store.mirror)), r'^\d{4}-\d{2}/\d{4}-\d{2}-\d{2} \d{2}h\d{2} - À tarde$')
        text = (folder / 'nota.md').read_text()
        self.assertIn('titulo: À tarde\n', text)
        self.assertIn('id: ' + op['id'], text)
        self.assertTrue(text.endswith('# À tarde\n\nEdição nova\n'))
        (folder / 'audio.m4a').write_bytes(b'x')
        old = operation(id=op['id'], base=1, body='outra')
        conflict = self.send(old)
        self.assertEqual(conflict[0], 409)
        self.assertEqual(conflict[1]['note']['body'], 'Edição nova')
        self.assertEqual(self.send(operation(base=4)), (409, {'error':'unknown_note'}))
        self.assertEqual(self.send(operation(id=op['id'], base=2, deleted=True))[0], 200)
        trashed = self.store.mirror_path(op['id'])
        self.assertEqual(trashed.parent.name, 'lixeira')
        self.assertFalse(folder.exists())
        # A pasta inteira acompanha a nota, com o que houver além do nota.md.
        self.assertTrue((trashed / 'audio.m4a').exists())
        self.assertEqual(self.send(old), conflict)
        self.assertEqual(self.send(update)[0], 200)
        self.assertEqual(self.store.mirror_path(op['id']), trashed)
        self.assertEqual(self.send(operation(id=op['id'], base=3, title='',
                                             body='---\ncategoria: tarefa\ncriada: 2025-01-02T03:04:00Z\n---\n\nComprar pão'))[0], 200)
        restored = self.store.mirror_path(op['id'])
        self.assertEqual(restored.relative_to(self.store.mirror).as_posix(), '2025-01/2025-01-02 03h04 - Comprar pão')
        text = (restored / 'nota.md').read_text()
        self.assertIn('categoria: tarefa\n', text)
        self.assertIn('criada: 2025-01-02T03:04:00Z\n', text)
        self.assertTrue(text.endswith('---\n\nComprar pão\n'))
        self.assertFalse(trashed.exists())

    def test_paging(self):
        op = operation(id=str(uuid.uuid4()).upper())
        self.assertEqual(self.send(op)[1]['note']['id'], op['id'].lower())
        for rev in range(1,5):
            self.assertEqual(self.send(operation(id=op['id'], base=rev, deleted=rev==4))[0], 200)
        cursor = 0
        for expected in ([1,2], [3,4], [5]):
            page = self.request(f'/v1/changes?limit=2&cursor={cursor}')[1]
            self.assertEqual([x['rev'] for x in page['notes']], expected)
            self.assertEqual(page['hasMore'], expected[-1] < 5)
            cursor = page['cursor']
        self.assertTrue(page['notes'][0]['deleted'])
        self.assertEqual(self.request('/v1/changes?cursor=5')[1], {'notes':[], 'cursor':5, 'hasMore':False})

    def test_simultaneous(self):
        op = operation()
        self.send(op)
        requests = [operation(id=op['id'],base=1,body=str(i)) for i in range(8)]
        with concurrent.futures.ThreadPoolExecutor(max_workers=8) as pool:
            results = list(pool.map(self.store.apply, requests))
        self.assertEqual(sum(code==200 for code,_ in results), 1)
        self.assertEqual(sum(code==409 for code,_ in results), 7)
        self.assertEqual(len({value['note']['body'] for _,value in results}), 1)
        self.assertEqual(self.request('/v1/changes')[1]['cursor'], 2)

    def test_restart_backup_restore(self):
        op = operation()
        result = self.send(op)
        self.assertEqual(Store(self.store.home).apply(op), result)
        backup = self.root / 'backup.sqlite3'
        self.assertEqual(self.admin('backup', str(backup)).returncode, 0)
        self.assertNotEqual(self.admin('backup', str(backup)).returncode, 0)
        if os.name != 'nt':
            self.assertEqual(backup.stat().st_mode & 0o777, 0o600)
        dest = self.root / 'restore'
        restore(backup, dest)
        with self.assertRaises(ValueError):
            restore(backup, dest)
        loaded = Store(dest)
        self.assertFalse(loaded.authorized('Bearer ' + self.token))
        self.assertEqual(loaded.apply(op), result)
        self.assertEqual(loaded.changes(0,5), self.store.changes(0,5))
        self.assertTrue((loaded.mirror_path(op['id']) / 'nota.md').read_text().endswith('# À tarde\n\n'+op['body']+'\n'))
        other = operation(title='À tarde')
        self.assertEqual(loaded.apply(other)[0], 200)
        # Mesmo título no mesmo minuto: a segunda pasta ganha o início do id.
        self.assertNotEqual(loaded.mirror_path(other['id']), loaded.mirror_path(op['id']))


class MediaTests(Integration):
    def put(self, ident, name, data, digest=None, token=None):
        import hashlib
        headers = {'Authorization': 'Bearer ' + (token or self.token), 'Content-Type': 'application/octet-stream',
                   'X-Content-SHA256': digest or hashlib.sha256(data).hexdigest()}
        req = urllib.request.Request(f'{self.url}/v1/media/{ident}/{name}', data=data, headers=headers, method='PUT')
        try:
            res = urllib.request.urlopen(req, timeout=5)
        except urllib.error.HTTPError as ex:
            res = ex
        with res:
            return res.status, json.load(res)

    def test_media_lands_in_note_folder_and_follows_it(self):
        op = operation()
        self.assertEqual(self.put(op['id'], 'audio.m4a', b'som'), (409, {'error': 'unknown_note'}))
        self.send(op)
        status, reply = self.put(op['id'], 'audio.m4a', b'som')
        self.assertEqual(status, 200)
        self.assertEqual(self.put(op['id'], 'imagens/abc123.jpg', b'foto')[0], 200)
        self.assertEqual(self.put(op['id'], 'audio.m4a', b'som', digest='0' * 64), (422, {'error': 'checksum_mismatch'}))
        self.assertEqual(self.put(op['id'], '../fora.m4a', b'x')[0], 404)
        self.assertEqual(self.put(op['id'], 'nota.md', b'x')[0], 404)
        self.assertEqual(self.put(op['id'], 'audio.m4a', b'x', token='x' * 43)[0], 401)
        folder = self.store.mirror_path(op['id'])
        self.assertEqual((folder / 'audio.m4a').read_bytes(), b'som')
        self.assertEqual((folder / 'imagens' / 'abc123.jpg').read_bytes(), b'foto')
        listing = self.request(f"/v1/media/{op['id']}")[1]['files']
        self.assertEqual([f['name'] for f in listing], ['audio.m4a', 'imagens/abc123.jpg'])
        self.assertEqual(listing[0]['sha256'], reply['sha256'])
        # Áudio regravado substitui o anterior; a pasta acompanha a exclusão e a reconstrução.
        self.assertEqual(self.put(op['id'], 'audio.m4a', b'som maior')[0], 200)
        self.assertEqual((folder / 'audio.m4a').read_bytes(), b'som maior')
        self.send(operation(id=op['id'], base=1, deleted=True))
        trashed = self.store.mirror_path(op['id'])
        self.assertEqual((trashed / 'audio.m4a').read_bytes(), b'som maior')
        import shutil
        shutil.rmtree(self.store.mirror)
        Store(self.store.home).rebuild()
        self.assertEqual((self.store.mirror_path(op['id']) / 'imagens' / 'abc123.jpg').read_bytes(), b'foto')
