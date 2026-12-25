#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
bash -n "$ROOT"/Scripts/*.sh
python3 - "$ROOT" <<'PYCODE'
import pathlib,plistlib,sys
r=pathlib.Path(sys.argv[1])
for p in (r/'Resources').glob('*.plist'):plistlib.loads(p.read_bytes())
for p in r.rglob('*'):
    if p.is_file() and p.suffix in ('.swift','.c','.h','.sh'):
        data=p.read_text()
        assert ('/Users/' + 'florian') not in data, p
print('Static checks passed')
PYCODE
