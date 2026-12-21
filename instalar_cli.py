#!/usr/bin/env python3
"""Instalador pessoal da CLI, sem privilégios administrativos."""
import argparse
import os
from pathlib import Path
import shutil
import sys
from tempfile import TemporaryDirectory
import zipapp
import zipfile

ROOT = Path(__file__).resolve().parent
MARKER = 'nota-personal-cli-v1'


def ours(path):
    try:
        with zipfile.ZipFile(path) as z:
            return z.read('identity.txt').decode() == MARKER
    except (KeyError, OSError, zipfile.BadZipFile):
        return False


def main():
    if sys.version_info < (3, 9):
        sys.exit('Requer Python 3.9 ou superior com SQLite.')
    import sqlite3
    parser = argparse.ArgumentParser(description='Instala o comando nota para o usuário atual')
    parser.add_argument('--bin', type=Path, default=Path.home()/'.local'/'bin')
    args = parser.parse_args()
    destination = args.bin.expanduser().resolve()
    destination.mkdir(mode=0o755, parents=True, exist_ok=True)
    is_win = os.name == 'nt'
    target = destination / ('nota.pyz' if is_win else 'nota')
    wrapper = destination / 'nota.cmd'
    if target.is_symlink() or (target.exists() and not ours(target)):
        sys.exit(f'Já existe outro arquivo em {target}. Escolha outro destino com --bin.')
    if is_win and (wrapper.is_symlink() or (wrapper.exists() and MARKER not in wrapper.read_text())):
        sys.exit('Já existe outro nota.cmd. Selecione outro destino com --bin.')
    with TemporaryDirectory(dir=destination) as work:
        bundle = Path(work)/'src'
        bundle.mkdir()
        for item in (ROOT/'desktop').glob('*.py'):
            if not item.name.startswith('test_'):
                shutil.copyfile(item, bundle/item.name)
        if not (bundle/'nota.py').is_file():
            sys.exit('Pasta desktop incompleta. Extraia o pacote antes de instalar.')
        (bundle/'identity.txt').write_text(MARKER)
        (bundle/'__main__.py').write_text("""import runpy,sys
worker = sys.argv[1:2] == ['__nota_sync_worker__']
if worker:
    del sys.argv[1]
runpy.run_module('nota_sync' if worker else 'nota', run_name='__main__')
""")
        staged = Path(work)/'new.pyz'
        zipapp.create_archive(bundle, staged, interpreter='/usr/bin/env python3', compressed=True)
        staged.chmod(0o755)
        os.replace(staged, target)
        if is_win:
            cmd = Path(work)/'new.cmd'
            cmd.write_text('@echo off\nrem '+MARKER+'\npy -3 "%~dp0nota.pyz" %*\n', encoding='ascii')
            os.replace(cmd, wrapper)
    print(f'CLI instalada em {wrapper if is_win else target}.')
    if str(destination) not in os.get_exec_path():
        print(f'Inclua {destination} no PATH para usar o nome curto nota.')


if __name__ == '__main__':
    main()
