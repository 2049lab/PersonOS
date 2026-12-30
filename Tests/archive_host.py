"""Run after Scripts/build.sh. The native browser host uses an isolated, disposable data_dir."""
import base64
import json
import os
from pathlib import Path
import sqlite3
import struct
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
APP = Path(sys.argv[1]) if len(sys.argv) == 2 else ROOT / '.build/PersonOS.app/Contents'
HOST = APP / 'Helpers/PersonOSBridge'
ORIGIN = 'chrome-extension://fmiijgjgdlcnhfclofbhpmamhhjegbdn/'
sys.path.insert(0, str(APP / 'Resources/Kristal'))
import archive


def messages(home, *requests):
    packaged = bytearray()
    for req in requests:
        data = json.dumps(dict(v=1, **req)).encode()
        packaged += struct.pack('<I', len(data)) + data
    # A large reply can fill stdout while macOS blocks the test writer on
    # the next request. Preload the frames so replies can drain immediately.
    with tempfile.TemporaryFile() as stream:
        stream.write(packaged)
        stream.seek(0)
        result = subprocess.run([HOST, ORIGIN], stdin=stream, check=True, capture_output=True,
                                env=dict(os.environ, PERSONOS_HOME=str(home)), timeout=25)
    remaining = result.stdout
    replies = []
    for _ in requests:
        length, = struct.unpack('<I', remaining[:4])
        replies.append(json.loads(remaining[4:4+length]))
        remaining = remaining[4+length:]
    assert not remaining
    return replies


def run(home):
    root = home / '.kristal'
    note = dict(id='private', kind='journal', url='', title='Private', text='Personal', source='Notes',
                created=1780201012.7, updated=1780201013.2, attachment='', tags=[], note='', html='', anchor='')
    archive.request(root, dict(op='put', capture=note, channel='manual'))
    png = 'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII='
    clip = dict(action='save', id='sample', url='https://example.invalid/a', title='Page',
                kind='page', text='Sample' * 15000, image='data:image/png;base64,' + png)
    saved, read, denied, collision = messages(home, clip, dict(action='get', id='sample'),
                                            dict(action='get', id='private'), dict(clip, id='private'))
    assert saved['ok'] and read['item']['text'] == clip['text']
    assert not denied['ok'] and not collision['ok']
    listing, = messages(home, dict(action='list'))
    assert [item['id'] for item in listing['items']] == ['sample']
    rows = archive.request(root, dict(op='page'))['rows']
    assert len(rows) == 2
    browser = next(row for row in rows if row['channel'] == 'browser')
    assert Path(browser['blobPath']).read_bytes() == base64.b64decode(png)
    assert not (home / 'Attachments').exists() and not (home / 'Kristal/records.json').exists()
    with sqlite3.connect(home / 'PersonOS.sqlite3') as db:
        assert not db.execute("SELECT 1 FROM sqlite_master WHERE name IN ('captures','originals')").fetchall()
        # Simulate an independent sync writer throughout a fresh host's entire index build.
        db.execute('BEGIN IMMEDIATE')
        db.execute("INSERT OR REPLACE INTO policy VALUES('browser', 'off')")
        try:
            ping, = messages(home, dict(action='ping'))
            assert ping.get('ok') and ping['enabled'], ping
        finally:
            db.rollback()
        print('PASS  existing library opens and reads committed policy while another process writes')
    archive.request(root, dict(op='remove', id='sample', channel='browser'))
    empty, = messages(home, dict(action='list'))
    assert empty['items'] == [] and not Path(browser['blobPath']).exists()
    print('PASS  packaged native host, large clip, screenshot, channel isolation, reopen and deletion')


if __name__ == '__main__':
    with tempfile.TemporaryDirectory() as directory:
        run(Path(directory))
