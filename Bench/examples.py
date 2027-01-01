"""Make a fresh small test tree with known matches and near misses."""
import math, plistlib, struct, sys, wave, zlib
from pathlib import Path

root = Path(sys.argv[1])
root.mkdir()
for n in range(3):
    app = root / f'Fixture{n}.app' / 'Contents'
    app.mkdir(parents=True)
    (app / 'Info.plist').write_bytes(plistlib.dumps({'CFBundleIdentifier': f'org.example.fixture{n // 2}'}))
    with wave.open(str(root / f'tone{n}.wav'), 'wb') as w:
        w.setparams((1, 2, 44100, 0, 'NONE', ''))
        freq = 440 if n < 2 else 1600
        w.writeframes(b''.join(struct.pack('<h', int((12000 - n*1500)*math.sin(i*freq*math.tau/44100))) for i in range(88200)))
    def chunk(tag, data):
        return struct.pack('>I', len(data)) + tag + data + struct.pack('>I', zlib.crc32(tag + data))
    pixels = b''.join(b'\0' + bytes(((x if n != 2 else y) * 3 + n) for x in range(64)) for y in range(64))
    (root / f'grid{n}.png').write_bytes(b'\x89PNG\r\n\x1a\n' +
        chunk(b'IHDR', struct.pack('>IIBBBBB',64,64,8,0,0,0,0)) + chunk(b'IDAT', zlib.compress(pixels)) + chunk(b'IEND', b''))
(root / 'Cloud map.txt').write_text('red')
(root / 'CLOUD_Map copy 2.txt').write_text('blue')
(root / 'Cloud map (1).txt').write_text('green')
(root / 'Cloud map 2.txt').write_text('orange')
(root / 'Cloud map.pdf').write_text('gray')
for i in range(11):
    (root / f'common{i}.dat').write_bytes(bytes(10000) + bytes([i % 10]) + bytes(12000))
(root / 'linked').hardlink_to(root / 'common1.dat')
(root / 'symlink').symlink_to('common0.dat')
(root / 'loop').symlink_to('.')
