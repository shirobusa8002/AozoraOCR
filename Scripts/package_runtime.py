#!/usr/bin/env python3
"""Package a prepared runtime for manual registration on another Mac."""
import argparse
import hashlib
import json
from pathlib import Path
import re
import subprocess
import zipfile


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('directory', type=Path)
    parser.add_argument('output', type=Path)
    args = parser.parse_args()
    manifest_path = args.directory / 'runtime-manifest.json'
    manifest = json.loads(manifest_path.read_text())
    identity = manifest['id']
    if not re.fullmatch(r'[A-Za-z0-9][A-Za-z0-9._-]{0,98}', identity):
        parser.error('Invalid runtime ID')
    required = {'llama-server', 'inference-supervisor', 'llama.cpp-LICENSE.txt', 'llama.cpp-NOTICES.txt', 'llama.cpp-revision.txt'}
    if set(manifest['files']) != required:
        parser.error('Unexpected runtime files')
    for name, expected in manifest['files'].items():
        path = args.directory / name
        if path.is_symlink() or not path.is_file():
            parser.error('Not a regular file: ' + name)
        with path.open('rb') as stream:
            digest = hashlib.sha256()
            for block in iter(lambda: stream.read(1024 * 1024), b''):
                digest.update(block)
        if digest.hexdigest() != expected:
            parser.error('Digest mismatch: ' + name)
    for name in ('llama-server', 'inference-supervisor'):
        subprocess.run(['/usr/bin/codesign', '--verify', '--strict', str(args.directory / name)], check=True)
    args.output.parent.mkdir(parents=True, exist_ok=True)
    temporary = args.output.with_suffix(args.output.suffix + '.tmp')
    try:
        with zipfile.ZipFile(temporary, 'w', compression=zipfile.ZIP_DEFLATED) as archive:
            for name in sorted(required | {'runtime-manifest.json'}):
                archive.write(args.directory / name, identity + '/' + name)
        temporary.replace(args.output)
    finally:
        temporary.unlink(missing_ok=True)
    print(args.output)


if __name__ == '__main__':
    main()
