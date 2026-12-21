from pathlib import Path
import tempfile
import os
import sys
import shutil
import subprocess
import unittest

ROOT = Path(__file__).resolve().parents[1]


class InstallTests(unittest.TestCase):
    def test_keeps_unrelated_program(self):
        with tempfile.TemporaryDirectory() as root:
            target = Path(root)/('nota.pyz' if os.name=='nt' else 'nota')
            target.write_text('não sobrescreva', encoding='utf-8')
            result = subprocess.run([sys.executable,str(ROOT/'instalar_cli.py'),'--bin',root],
                                    capture_output=True, timeout=10)
            self.assertNotEqual(result.returncode,0)
            self.assertEqual(target.read_text(encoding='utf-8'),'não sobrescreva')

    @unittest.skipUnless(shutil.which('bash') and sys.platform.startswith('linux'),
                         'Teste simulado do empacotamento em Linux')
    def test_mac_handoff_with_simulated_commands(self):
        with tempfile.TemporaryDirectory() as root:
            temp = Path(root)
            dev = temp/'SDK fictício'
            (dev/'Platforms/iPhoneOS.platform').mkdir(parents=True)
            mock = temp/'bin'
            mock.mkdir()
            for command,body in [('open','exit 0'),('uname','echo Darwin'),
                                 ('codex','printf "%s\\0" "$@" > "$HOME/args"')]:
                stub = mock/command
                stub.write_text('#!/bin/sh\n'+body+'\n')
                stub.chmod(0o755)
            script=(ROOT/'Iniciar no Mac.command').read_text().replace(
                '/opt/homebrew/bin:/usr/local/bin:',str(mock)+':')
            script=script.replace('cd "$(dirname "$0")"','cd "$SANDBOX"')
            env={'HOME':root,'PATH':str(mock)+':'+os.environ['PATH'],'SANDBOX':str(ROOT),
                 'DEVELOPER_DIR':str(dev),'NOTA_HOME':str(temp/'notes')}
            result=subprocess.run(['bash','-c',script],env=env,capture_output=True,timeout=10)
            self.assertEqual(result.returncode,0,result.stderr)
            args=(temp/'args').read_bytes().decode().split('\x00')
            image = ROOT/'docs/tela-inicial-ios.png'
            self.assertTrue(image.read_bytes().startswith(b'\x89PNG\r\n\x1a\n'))
            prompt = (ROOT/'docs/Retomar-no-Mac.md').read_text() + '\n\n' + (ROOT/'docs/Prompt-Codex-Nota.md').read_text()
            self.assertEqual(args, ['-C', str(ROOT), '-i', str(image), '--', prompt.rstrip('\n'), ''])
            self.assertTrue((temp/'.local/bin/nota').is_file())
