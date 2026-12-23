"""Check the unsigned IPA before Windows installation."""
from zipfile import ZipFile
from pathlib import Path
import json, hashlib, plistlib, sys, struct
p = Path(sys.argv[1])
root = 'Payload/SesKopru.app/'
with ZipFile(p) as z:
    assert z.testzip() is None
    info = plistlib.loads(z.read(root+'Info.plist'))
    assert info['CFBundleIdentifier'] == 'com.kagan.seskopru'
    assert (info['CFBundleShortVersionString'], info['CFBundleVersion']) == ('2.3','8')
    assert json.loads(z.read(root+'Models.json')) == json.loads((Path(__file__).resolve().parents[1]/'App'/'Models.json').read_bytes())
    assert 'NSMicrophoneUsageDescription' in info and 'NSCameraUsageDescription' in info
    assert info['CFBundleSupportedPlatforms'] == ['iPhoneOS']
    exe = z.read(root+info['CFBundleExecutable'])
    assert struct.unpack('<II',exe[:8]) == (0xfeedfacf,0x0100000c)
    for font in info['UIAppFonts']:
        assert z.getinfo(root+font).file_size > 0
    assert any(f.endswith('.metallib') for f in z.namelist())
    assert any(f.endswith('Assets.car') for f in z.namelist())
    print(info['CFBundleDisplayName'], info['MinimumOSVersion'], p.stat().st_size, 'arm64')
    print('SHA256',hashlib.sha256(p.read_bytes()).hexdigest())
