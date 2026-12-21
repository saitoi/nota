import json
import os
from pathlib import Path
import subprocess
import shutil
import ssl
import unittest
from unittest.mock import patch
import sys
from test_server import BASE, Integration, operation


class EndToEnd(Integration):
    def setUp(self):
        super().setUp()
        self.bin = self.root/'pasta com espaços'/'bin'
        self.cli = self.bin / ('nota.pyz' if os.name == 'nt' else 'nota')
        self.tokens = {k: self.store.issue(k) for k in ['mac', 'outro']}
        self.install()

    def install(self):
        subprocess.run([sys.executable, str(BASE/'instalar_cli.py'), '--bin', str(self.bin)],
                       check=True, capture_output=True, timeout=10)

    def cmd(self, client, *args, stdin=None, code=0, raw=False, url=None, token=None):
        env = dict(os.environ, NOTA_HOME=str(self.root/client), NOTA_URL=url or self.url,
                   NOTA_TOKEN=token or self.tokens[client], NOTA_AUTO_SYNC='0',
                   PYTHONUTF8='1', PYTHONDONTWRITEBYTECODE='1')
        command = [sys.executable, str(self.cli)] + ([] if raw else ['--json']) + list(args)
        result = subprocess.run(command, input=stdin or '', text=True, capture_output=True,
                                env=env, cwd=self.root, timeout=15)
        self.assertEqual(result.returncode, code, (args, result.stdout, result.stderr))
        self.assertNotIn(env['NOTA_TOKEN'], result.stdout+result.stderr)
        if raw or (code and not result.stdout):
            return result.stdout
        return json.loads(result.stdout)

    def test_cross_device(self):
        op = operation(title='Ideia falada', body='Não remover 1.500 nem kvm02.')
        self.assertEqual(self.send(op)[0], 200)
        self.cmd('mac', 'sync')
        self.assertEqual(self.cmd('mac','show',op['id'])['body'], op['body'])
        added = op['body']+'\nComplemento do terminal.'
        self.cmd('mac','edit',op['id'],'--stdin',stdin=added)
        self.assertEqual(self.cmd('mac','status')['pending'], 1)
        self.cmd('mac','sync')
        changes = self.request('/v1/changes?cursor=1')[1]
        self.assertEqual(changes['notes'][0]['body'], added)
        self.assertEqual(changes['notes'][0]['rev'], 2)
        self.cmd('outro','sync')
        self.assertEqual(self.cmd('outro','show',op['id'])['body'], added)
        self.assertEqual(self.cmd('outro','export',op['id'],raw=True), '# Ideia falada\n\n'+added)
        self.install()
        self.assertEqual(self.cmd('mac','search','falada')[0]['id'], op['id'])

    def test_cli_sends_local_audio_to_note_folder(self):
        note = self.cmd('mac', 'new', '--stdin', stdin='Nota com áudio do Mac')
        audio = self.root/'mac'/'audio'
        audio.mkdir(parents=True, exist_ok=True)
        (audio/(note['id']+'.wav')).write_bytes(b'RIFF-1')
        (audio/(note['id']+'-1700000000.m4a')).write_bytes(b'acrescimo')
        first = self.cmd('mac', 'sync')
        folder = self.store.mirror_path(note['id'])
        self.assertEqual((folder/'audio.wav').read_bytes(), b'RIFF-1')
        self.assertEqual((folder/'audio-2.m4a').read_bytes(), b'acrescimo')
        # Nada muda, nada é reenviado.
        self.assertNotIn('mediaError', first)
        self.assertEqual(first['media'], 2)
        out = self.cmd('mac', 'sync', raw=True)
        self.assertNotIn('Áudios enviados', out)

    def test_offline_delete_and_restore(self):
        item=self.cmd('mac','new','--title','Teste',stdin='Rascunho A')
        ident=item['id']
        self.cmd('mac','sync',token='invalido',code=4)
        self.assertEqual(self.cmd('mac','status')['pending'], 1)
        self.cmd('mac','sync')
        self.cmd('outro','sync')
        self.cmd('mac','delete',ident,'--yes')
        self.cmd('mac','sync')
        self.cmd('outro','sync')
        self.assertEqual(self.cmd('outro','list'), [])
        self.assertEqual(self.cmd('outro','list','--trash')[0]['id'], ident)
        self.cmd('outro','restore',ident)
        self.cmd('outro','sync')
        self.cmd('mac','sync')
        self.assertEqual(self.cmd('mac','show',ident)['body'], 'Rascunho A')
        self.assertEqual(self.request('/v1/changes')[1]['cursor'], 3)

    def test_concurrent_edits(self):
        ident = self.cmd('mac','new',stdin='Versão original')['id']
        self.cmd('mac','sync')
        self.cmd('outro','sync')
        self.cmd('mac','edit',ident,'--stdin',stdin='Uma ideia')
        self.cmd('outro','edit',ident,'--stdin',stdin='Outra ideia')
        self.cmd('mac','sync')
        self.cmd('outro','sync',code=3)
        self.cmd('outro','sync',code=3)
        notes = self.cmd('outro','list')
        self.assertEqual(len(notes), 2)
        self.assertEqual({item['body'] for item in notes}, {'Uma ideia','Outra ideia'})
        copy = next(item for item in notes if item['id'] != ident)
        self.assertEqual(copy['conflictOf'],ident)
        self.cmd('outro','resolve',copy['id'],'--use','both')
        self.cmd('outro','sync')
        self.cmd('mac','sync')
        self.assertEqual(len(self.cmd('mac','list')), 2)

    def test_lost_response(self):
        entry = self.cmd('mac','new',stdin='Uma só cópia')
        sync = self.http.get_app()
        class Failed:
            lost = False
            def __call__(self, env, start):
                if env['PATH_INFO'] == '/v1/operations' and not self.lost:
                    self.lost = True
                    status, _ = sync.route(env)
                    assert status == 200
                    start('503 Service Unavailable', [('Content-Type','application/json')])
                    return [b'{}']
                return sync(env,start)
        self.http.set_app(Failed())
        self.cmd('mac','sync', code=4)
        self.assertEqual(self.cmd('mac','status')['pending'], 1)
        self.cmd('mac','sync')
        self.assertEqual(self.cmd('mac','status')['pending'], 0)
        self.assertEqual(self.request('/v1/changes')[1]['cursor'], 1)
        self.assertEqual(self.cmd('mac','show',entry['id'])['rev'], 1)

    def test_disconnected_edit_after_a_delete(self):
        ident = self.cmd('mac','new',stdin='Texto original')['id']
        self.cmd('mac','sync')
        self.cmd('outro','sync')
        self.cmd('mac','delete',ident,'--yes')
        self.cmd('mac','sync')
        self.cmd('outro','edit',ident,'--stdin',stdin='Versão durante a viagem')
        self.cmd('outro','sync',code=3)
        self.assertEqual(self.cmd('outro','list','--trash')[0]['id'],ident)
        copy = self.cmd('outro','conflicts')[0]
        self.assertEqual(copy['body'],'Versão durante a viagem')
        self.assertEqual(copy['conflictOf'],ident)
        self.assertEqual(self.request('/v1/changes')[1]['cursor'],2)
        self.cmd('outro','resolve',copy['id'],'--use','local')
        self.cmd('outro','sync')
        self.cmd('mac','sync')
        self.assertEqual(self.cmd('mac','show',ident)['body'],copy['body'])

    def test_edits_during_delayed_confirmation(self):
        note = self.cmd('mac','new',stdin='Versão A')
        application = self.http.get_app()
        outer = self
        class Delayed:
            changed = False
            def __call__(self, env, start):
                if env['PATH_INFO'] == '/v1/operations' and not self.changed:
                    self.changed = True
                    response = application(env,start)
                    outer.cmd('mac','edit',note['id'],'--stdin',stdin='Versão B')
                    return response
                return application(env,start)
        self.http.set_app(Delayed())
        self.cmd('mac','sync')
        self.assertEqual(self.cmd('mac','status')['pending'],0)
        self.assertEqual([n['body'] for n in self.request('/v1/changes')[1]['notes']],
                         ['Versão A','Versão B'])
        self.cmd('outro','sync')
        self.assertEqual(self.cmd('outro','show',note['id'])['body'],'Versão B')

    def test_initial_full_load_across_pages(self):
        for i in range(108):
            self.assertEqual(self.send(operation(body=f'Registro {i}'))[0],200)
        self.cmd('mac','sync')
        self.assertEqual(self.cmd('mac','status')['cursor'],108)
        self.assertEqual(len(self.cmd('mac','list')),108)
        again=self.cmd('mac','sync')
        self.assertEqual(again['received'],0)
        self.assertEqual(again['sent'],0)

    @unittest.skipUnless(shutil.which('openssl'), 'Requer o comando openssl para gerar certificado de teste')
    def test_tls_certificate_validation(self):
        key=self.root/'teste.key'
        cert=self.root/'teste.pem'
        cfg=self.root/'test.cnf'
        cfg.write_text('[req]\nprompt=no\ndistinguished_name=dn\nx509_extensions=ext\n'
                       '[dn]\nCN=127.0.0.1\n[ext]\nsubjectAltName=IP:127.0.0.1\n'
                       'basicConstraints=critical,CA:TRUE\n')
        subprocess.run(['openssl','req','-x509','-newkey','rsa:2048','-nodes','-days','1',
                        '-keyout',str(key),'-out',str(cert),'-config',str(cfg)],
                       check=True,capture_output=True,timeout=15)
        context=ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        context.load_cert_chain(str(cert),str(key))
        self.http.socket=context.wrap_socket(self.http.socket,server_side=True)
        self.url=self.url.replace('http:', 'https:')
        ident=self.cmd('mac','new',stdin='Nota privada')['id']
        self.cmd('mac','sync',code=4)
        self.assertEqual(self.cmd('mac','status')['pending'],1)
        with patch.dict(os.environ,{'SSL_CERT_FILE':str(cert)}):
            self.cmd('mac','sync')
            self.cmd('outro','sync')
        self.assertEqual(self.cmd('outro','show',ident)['body'],'Nota privada')
