"""Create a new disposable tree. Optionally pass a directory of public Swift files."""
from pathlib import Path
import random
import sys

root = Path(sys.argv[1])
root.mkdir()
rng = random.Random(414)
def put(folder, name, data):
    folder.mkdir(parents=True, exist_ok=True)
    with (folder / name).open('xb') as f:
        f.write(data)

for i in range(16000):
    data = rng.randbytes(4096 + (i % 4000 if i % 2 else 0))
    folder = root / 'Small' / str(i // 100)
    put(folder, f'Orbit-{i}.bin', data)
    if i % 4 == 0:
        put(folder, f'Orbit-{i} copy.bin', data)
for i in range(48):
    data = bytes(65536) + rng.randbytes(16*1024**2 - 131072) + bytes(65536)
    put(root / 'Large' / 'A', f'Dawn-{i}.bin', data)
    if i % 2 == 0:
        put(root / 'Large' / 'B', f'Cloud-{i}.bin', data)
if len(sys.argv) == 3:
    for path in Path(sys.argv[2]).glob('*.swift'):
        for folder in ['First', 'Second']:
            put(root / 'Source' / folder, path.name, path.read_bytes())
for folder in root.iterdir():
    files = [f for f in folder.rglob('*') if f.is_file()]
    print(folder.name, len(files), sum(f.stat().st_size for f in files))
