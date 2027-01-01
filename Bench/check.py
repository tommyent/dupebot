from pathlib import Path
from collections import defaultdict
import hashlib
import subprocess
import sys

root = Path(sys.argv[1]).resolve()
expected = defaultdict(set)
for path in root.rglob('*'):
    if path.is_file() and not path.name.startswith('.'):
        with path.open('rb') as f:
            expected[hashlib.file_digest(f, 'sha256').digest()].add(str(path))
truth = {frozenset(v) for v in expected.values() if len(v) > 1}
for command in sys.argv[2:]:
    output = subprocess.check_output([*command.split(), str(root)], text=True)
    # /tmp and /private/tmp are the same folder.
    groups = [frozenset(str(Path(p).resolve()) for p in g.splitlines()) for g in output.strip().split('\n\n') if g]
    assert len(groups) == len(truth) and set(groups) == truth, (command, len(groups), len(truth))
    print(command, len(groups), 'groups match SHA-256 reference')
