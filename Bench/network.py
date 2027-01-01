"""Create a unique disposable comparison folder on a mounted volume."""
from pathlib import Path
import random, sys, tempfile

parent = Path(sys.argv[1])
assert parent.is_dir() and not parent.is_symlink()
root = Path(tempfile.mkdtemp(prefix="Dupebot-benchmark-", dir=parent))
print(root, flush=True)
rng = random.Random(431)
for section, count, length in [('Small', 96, 4096), ('Large', 16, 8*1024**2)]:
    folder = root / section
    folder.mkdir()
    for i in range(count):
        data = rng.randbytes(length)
        if section == 'Large' and i < 8:
            data = bytes(65536) + data[65536:-65536] + bytes(65536)
        for suffix in (['', ' copy'] if i % 2 == 0 else ['']):
            with (folder / f'Meadow-{i}{suffix}.bin').open('xb') as f:
                f.write(data)
