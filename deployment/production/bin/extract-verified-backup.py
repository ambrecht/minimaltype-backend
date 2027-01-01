#!/usr/bin/env python3
# Explicit allowlist of backup files; no tar extraction shortcuts.
import hashlib
from pathlib import Path
import shutil
import sys
import tarfile
archive, output = Path(sys.argv[1]), Path(sys.argv[2])
expected = {'database.dump', 'roles.sql', 'originals.csv', 'SHA256SUMS'}
try:
    seen = set()
    with tarfile.open(archive, 'r:') as tar:
        for member in tar:
            if member.name not in expected or member.name in seen or not member.isfile() or member.issparse():
                raise ValueError('Invalid member')
            seen.add(member.name)
            with tar.extractfile(member) as original, (output / member.name).open('xb') as new:
                shutil.copyfileobj(original, new)
    if seen != expected:
        raise ValueError('Incomplete archive')
    seen = set()
    for line in (output / 'SHA256SUMS').read_text(encoding='ascii').splitlines():
        digest, name = line.split('  ')
        if name not in expected - {'SHA256SUMS'} or name in seen or len(digest) != 64:
            raise ValueError('Invalid manifest')
        seen.add(name)
        h = hashlib.sha256()
        with (output / name).open('rb') as f:
            for block in iter(lambda: f.read(1024 * 1024), b''):
                h.update(block)
        if h.hexdigest() != digest:
            raise ValueError('Checksum mismatch')
    if seen != expected - {'SHA256SUMS'}:
        raise ValueError('Incomplete manifest')
except (OSError, ValueError, UnicodeError, tarfile.TarError):
    raise SystemExit('Invalid or incomplete encrypted backup archive.')
