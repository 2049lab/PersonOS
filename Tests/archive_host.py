"""Run after Scripts/build.sh. The native browser host uses an isolated, disposable data_dir."""
import base64
import json
import os
from pathlib import Path
import plistlib
import shutil
import sqlite3
import struct
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
APP = Path(sys.argv[1]).resolve() if len(sys.argv) == 2 else ROOT / '.build/PersonOS.app/Contents'
HOST = APP / 'Helpers/PersonOSBridge'
ORIGIN = 'chrome-extension://kcfaekcoilogeijnbcdoimegpgaapcip/'
DEVELOPMENT = 'chrome-extension://fmiijgjgdlcnhfclofbhpmamhhjegbdn/'
sys.path.insert(0, str(APP / 'Resources/Kristal'))
import archive


def messages(home, *requests, origin=ORIGIN, parent=None):
    packaged = bytearray()
    for req in requests:
        data = json.dumps(dict(v=1, **req)).encode()
        packaged += struct.pack('<I', len(data)) + data
    # Using stdin and stdout pipes simultaneously can deadlock on a large reply on macOS.
    # Preload request frames so the parent can drain stdout immediately.
    command = [HOST, origin]
    if parent:
        command = [parent, "-c", '"$@"; exit $?', "test-browser", *command]
    with tempfile.TemporaryFile() as stream:
        stream.write(packaged)
        stream.seek(0)
        result = subprocess.run(command, stdin=stream, check=True, capture_output=True,
                                env=dict(os.environ, PERSONOS_HOME=str(home)), timeout=25)
    remaining = result.stdout
    replies = []
    for _ in requests:
        length, = struct.unpack('<I', remaining[:4])
        replies.append(json.loads(remaining[4:4+length]))
        remaining = remaining[4+length:]
    assert not remaining
    return replies


def check_resources():
    browser = APP / "Resources/Browser"
    manifest = json.loads((browser / "manifest.json").read_bytes())
    info = plistlib.loads((APP / "Info.plist").read_bytes())
    assert ORIGIN == f'chrome-extension://{info["PersonOSBrowserStoreID"]}/'
    assert manifest["version"] == "0.5.3" and manifest["optional_permissions"] == ["bookmarks"]
    assert not manifest.get("host_permissions") and not manifest.get("content_scripts")
    for name in ("i18n.mjs", "_locales/en/messages.json", "_locales/zh_CN/messages.json", "vendor/NOTICES.txt"):
        assert (browser / name).is_file()
    assert not (browser / "visits.mjs").exists() and not (browser / "visit-worker.mjs").exists()
    hub = json.loads((APP / "Resources/Kristal/hub-index.json").read_bytes())
    entry, = [row for row in hub["connectors"] + hub.get("scoped", []) if row["id"] == "browser"]
    assert entry["version"] == manifest["version"] and "访问记录" not in hub["disclosures"]["browser"]["reads"]
    print("PASS  Bilingual browser resources, Hub disclosure and app identity")


def check_connections(home):
    env = dict(os.environ, PERSONOS_HOME=str(home),
               PERSONOS_BROWSER_STORE_ID="a" * 32)
    for origin in ("", ORIGIN + "suffix", ORIGIN[:-1], "https://" + ORIGIN.split("//")[1],
                   "chrome-extension://*/", "chrome-extension://" + "a" * 32 + "/"):
        result = subprocess.run([HOST, origin], input=b"", capture_output=True, env=env, timeout=10)
        assert result.returncode == 64 and not result.stdout
    assert not (home / "PersonOS.sqlite3").exists()
    # Fake parent executables let the real host attribute a ping without opening a browser.
    for name, bundle in [("Chrome", "com.google.Chrome"), ("Dia", "company.thebrowser.dia")]:
        contents = home / (name + ".app") / "Contents"
        parent = contents / "MacOS/test-parent"
        parent.parent.mkdir(parents=True)
        shutil.copy("/bin/bash", parent)
        (contents / "Info.plist").write_bytes(plistlib.dumps(dict(
            CFBundleIdentifier=bundle, CFBundleExecutable=parent.name, CFBundlePackageType="APPL")))
        receipt = home / ("browser-" + name + ".ping")
        assert not receipt.exists()
        ping, = messages(home, dict(action="ping"), parent=parent)
        assert ping["ok"] and ping["enabled"] and receipt.read_bytes() == b"", ping
        receipt.unlink()
        with sqlite3.connect(home / "PersonOS.sqlite3") as db:
            db.create_function("personos_writer_version", 0, lambda: 1)
            db.execute("INSERT OR REPLACE INTO policy VALUES('browser', 'off')")
        ping, denied = messages(home, dict(action="ping"), dict(action="list"), parent=parent, origin=DEVELOPMENT)
        assert ping["ok"] and not ping["enabled"] and not denied["ok"] and not receipt.exists()
        with sqlite3.connect(home / "PersonOS.sqlite3") as db:
            db.create_function("personos_writer_version", 0, lambda: 1)
            db.execute("DELETE FROM policy WHERE key='browser'")
    print("PASS  Origin rejection, per-browser ping and paused access")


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
    listing, = messages(home, dict(action='list'), origin=DEVELOPMENT)
    assert [item['id'] for item in listing['items']] == ['sample']
    rows = archive.request(root, dict(op='page'))['rows']
    assert len(rows) == 2
    browser = next(row for row in rows if row['channel'] == 'browser')
    assert Path(browser['blobPath']).read_bytes() == base64.b64decode(png)
    assert not (home / 'Attachments').exists() and not (home / 'Kristal/records.json').exists()
    with sqlite3.connect(home / 'PersonOS.sqlite3') as db:
        assert not db.execute("SELECT 1 FROM sqlite_master WHERE name IN ('captures','originals')").fetchall()
        # Simulate an independent sync writer throughout a fresh host's entire index build.
        db.create_function('personos_writer_version', 0, lambda: 1)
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
        check_resources()
        # macOS aliases /tmp to /private/tmp. The live registry rejects symlinked paths.
        home = Path(directory).resolve()
        check_connections(home)
        run(home)
