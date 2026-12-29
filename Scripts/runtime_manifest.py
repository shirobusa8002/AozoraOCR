#!/usr/bin/env python3
"""Create runtime identity after signing, or refresh file digests without changing provenance."""
import argparse
import datetime
import hashlib
import json
import re
from pathlib import Path
import subprocess

FILES = ('llama-server', 'inference-supervisor', 'llama.cpp-LICENSE.txt', 'llama.cpp-NOTICES.txt', 'llama.cpp-revision.txt')


def digest(path):
    result = hashlib.sha256()
    with path.open('rb') as stream:
        for block in iter(lambda: stream.read(1024 * 1024), b''):
            result.update(block)
    return result.hexdigest()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('directory', type=Path)
    parser.add_argument('--tag')
    parser.add_argument('--revision')
    parser.add_argument('--source-sha256')
    parser.add_argument('--refresh', action='store_true')
    args = parser.parse_args()
    destination = args.directory / 'runtime-manifest.json'
    if args.refresh:
        data = json.loads(destination.read_text())
    else:
        if not args.tag or not args.revision or not args.source_sha256:
            parser.error('--tag, --revision and --source-sha256 are required')
        data = dict(schemaVersion=1, id=args.tag + '-' + args.revision[:12], tag=args.tag, commit=args.revision,
                    sourceURL='https://github.com/ggml-org/llama.cpp/archive/' + args.revision + '.tar.gz',
                    sourceSHA256=args.source_sha256, minimumMacOS='15.0',
                    builtAt=datetime.datetime.now(datetime.timezone.utc).isoformat(),
                    buildOS=subprocess.check_output(['/usr/bin/sw_vers', '-productVersion'], text=True).strip())
    data['architectures'] = subprocess.check_output(['/usr/bin/lipo', '-archs', str(args.directory / 'llama-server')], text=True).split()
    data['files'] = {name: digest(args.directory / name) for name in FILES}
    help_text = subprocess.check_output([str((args.directory / 'llama-server').resolve()), '--help'], text=True, stderr=subprocess.DEVNULL, timeout=15)
    data['supportedOptions'] = sorted(set(re.findall(r'(?<![\w-])--[a-z][a-z0-9-]*', help_text)))
    identity = {key: data[key] for key in ('commit', 'tag', 'files', 'architectures', 'minimumMacOS', 'supportedOptions', 'sourceSHA256')}
    data['id'] = data['tag'] + '-' + data['commit'][:12] + '-' + hashlib.sha256(json.dumps(identity, sort_keys=True).encode()).hexdigest()[:12]
    temporary = destination.with_suffix('.tmp')
    temporary.write_text(json.dumps(data, ensure_ascii=False, indent=2, sort_keys=True) + '\n')
    temporary.replace(destination)


if __name__ == '__main__':
    main()
