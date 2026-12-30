"""Exercise the native wire protocol in a disposable library. Pass a PersonOSBridge path."""
import base64
from concurrent.futures import ThreadPoolExecutor
import json
import os
from pathlib import Path
import struct
import subprocess
import sys
import tempfile


ORIGIN = 'chrome-extension://fmiijgjgdlcnhfclofbhpmamhhjegbdn/'
PIXEL = 'data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII='
SOURCE = 'https://sample.invalid/image.png'
IDENTIFIER = 'selection-sample'


def messages(home, *requests):
    packets = bytearray()
    for request in requests:
        data = json.dumps({'v': 1, 'id': IDENTIFIER, **request}, ensure_ascii=False).encode()
        packets += struct.pack('<I', len(data)) + data
    with tempfile.TemporaryFile(dir=home) as stream:
        stream.write(packets)
        stream.seek(0)
        output = subprocess.run([sys.argv[1], ORIGIN], stdin=stream, capture_output=True, check=True,
                                timeout=45, env=dict(os.environ, PERSONOS_HOME=str(home))).stdout
    replies = []
    for _ in requests:
        length, = struct.unpack('<I', output[:4])
        assert 0 < length < 1_000_000, length
        replies.append(json.loads(output[4:4 + length]))
        output = output[4 + length:]
    assert not output
    return replies


def run(home):
    selector = json.dumps(dict(type='TextQuoteSelector', exact='One', prefix='a', suffix='b'))
    body = 'One\n\n![][pos-1]\n\n![][pos-2]\n\n![][pos-3]\n\n[pos-2]: <' + SOURCE + '>'
    save = dict(action='saveArticle', anchor=selector, kind='page', title='Example', text=body,
                note='注' * 700, tags=['One'], url='https://sample.invalid/',
                article=dict(images=[dict(data=PIXEL), dict(url=SOURCE), dict(url='http://sample.invalid/')]))
    get = dict(action='get')
    saved, read = messages(home, save, get)
    assert saved.get('offline') == 1, saved
    before = read['item']
    assert before['note'] == save['note'] and before['article'].get('selector') == selector
    version = before['version']
    chunk = dict(action='articleChunk', offset=0, version=version)
    repair = dict(action='repairArticle', version=version, images=[dict(index=1, data=PIXEL)])
    bad = [[], repair['images'] * 2, [dict(index=1, data='data:image/png;base64,ZmFrZQ==')],
           [dict(index=1, data=PIXEL.replace('png', 'jpeg'))], [dict(index=1, data=PIXEL[:-12])],
           [dict(index=1, data=PIXEL), dict(index=2, data=PIXEL)]]
    bad += [[dict(index=i, data=PIXEL)] for i in (-1, 0, 2, 3, True, 1.25)]
    initial, *denied = messages(home, chunk, *(dict(repair, images=images) for images in bad),
                                dict(repair, version=version+1), dict(repair, id='missing'),
                                dict(save, id='selection-invalid', anchor='{"type":"wrong"}'))
    assert all(not r['ok'] for r in denied), denied
    with ThreadPoolExecutor(max_workers=2) as executor:
        results = list(executor.map(lambda _: messages(home, repair)[0], range(2)))
    assert [r for r in results if r['ok']] == [dict(ok=True, id=IDENTIFIER, offline=2)], results
    stale, stale_chunk, fresh, listing = messages(home, repair, chunk, get, dict(action='list'))
    assert not stale['ok'] and not stale_chunk['ok'] and len(listing['items']) == 1
    after = fresh['item']
    assert after['version'] > version and after['article'] == dict(before['article'], offline=2)
    for field in ('id', 'url', 'title', 'source', 'created', 'note', 'text', 'tags', 'kind'):
        assert before[field] == after[field], field
    new_chunk, = messages(home, dict(chunk, version=after['version']))
    document = base64.b64decode(initial['data']).decode()
    prefix, _, suffix = document.rpartition('[pos-2]: <' + SOURCE + '>')
    expected = prefix + '[pos-2]: ' + PIXEL + suffix
    assert base64.b64decode(new_chunk['data']).decode() == expected
    print('PASS  concurrent HTTPS image repair, stale versions, selector and archive invariants')

    long_save = dict(save, anchor='', text='🐾"\n' * 130_000, note='注' * 20_000)
    long_save['id'] = 'selection-long'
    check = dict(get, id=long_save['id'])
    saved, read = messages(home, long_save, check)
    assert saved['ok'] and read['ok'], saved
    item = read['item']
    assert item['textTruncated'] and long_save['text'].startswith(item['text']) and item['note'] == long_save['note']
    assert 'selector' not in item['article']
    parts = messages(home, *(dict(chunk, id=long_save['id'], offset=offset, version=item['version'])
                             for offset in (0, 600_000)))
    assert [part['more'] for part in parts] == [True, False]
    assert long_save['text'] in b''.join(base64.b64decode(part['data']) for part in parts).decode()
    print('PASS  complete annotations and bounded Unicode text preview')


if __name__ == '__main__':
    with tempfile.TemporaryDirectory() as directory:
        run(Path(directory))
