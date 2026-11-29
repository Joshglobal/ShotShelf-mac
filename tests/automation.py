#!/usr/bin/env python3
"""Isolated IPC + synthetic-window workflow; never enumerates/captures the real desktop."""
import concurrent.futures
import json
import os
from pathlib import Path
import shutil
import signal
import subprocess
import sys
import tempfile
import time
import uuid

binary = str(Path(sys.argv[1] if len(sys.argv) > 1 else 'dist/ShotShelf.app/Contents/MacOS/ShotShelf').resolve())
artifact = Path('test-artifacts')
artifact.mkdir(exist_ok=True)
with tempfile.TemporaryDirectory(prefix='shotshelf-automation-test-') as root:
    root = Path(root)
    env = dict(os.environ, SHOTSHELF_DATA_DIR=str(root))
    def command(*args, code=None):
        result = subprocess.run([binary, '--control', *args], env=env, capture_output=True, text=True, timeout=45)
        value = json.loads(result.stdout)
        assert value['schemaVersion'] == 2, value
        assert value['ok'] == (code is None), value
        if code:
            assert value['error']['code'] == code, value
            assert result.returncode == value['error']['exitCode'], result
        else:
            assert result.returncode == 0, result
        return value
    command('status', code='APP_NOT_RUNNING')
    command('capabilities')
    host = subprocess.Popen([binary, '--automation-test-host'], env=env, stdout=subprocess.DEVNULL)
    try:
        setting = root / 'enable-fixture-agent'
        command('capture', 'window', '--window-id', '42', '--target-token', 'unused', code='APP_NOT_RUNNING')
        assert not (root / 'Automation').exists()
        setting.touch()
        for _ in range(100):
            if (root / 'Automation/server.json').exists(): break
            time.sleep(.1)
        else: raise AssertionError('Server did not start')
        descriptor = root / 'Automation/server.json'
        original = descriptor.read_bytes()
        changed = json.loads(original)
        changed['buildVersion'] = '0.0.1'
        descriptor.write_text(json.dumps(changed))
        try:
            command('status', code='VERSION_MISMATCH')
        finally:
            descriptor.write_bytes(original)
        readiness = command('doctor')
        command('windows', code='SCOPE_REQUIRED')
        windows = command('windows', '--app', 'test.shotshelf.fixture', '--title-contains', 'Workshop')
        assert windows['count'] == 1 and 'UNRELATED_PRIVATE_TITLE' not in json.dumps(windows)
        target = windows['windows'][0]
        request = str(uuid.uuid4())
        args = ('capture', 'window', '--window-id', str(target['id']), '--target-token', target['targetToken'], '--format', 'png', '--request-id', request)
        capture = command(*args)
        assert capture['width'] == 1280 and capture['height'] == 720
        assert Path(capture['path']).stat().st_size == capture['fileSize']
        assert Path(capture['path']).read_bytes()[:8] == b'\x89PNG\r\n\x1a\n'
        assert command(*args) == capture
        command('status', '--request-id', request, code='IDEMPOTENCY_CONFLICT')
        assert command('request', request)['captureID'] == capture['captureID']
        shutil.copy(capture['path'], artifact / 'synthetic-window.png')
        (artifact / 'workflow.json').write_text(json.dumps({'readiness': readiness, 'discovery': windows, 'capture': capture}, indent=2))
        assert command('library', 'get', capture['libraryID'])['captures'][0]['path']
        assert command('library', 'search', capture['captureID'])['total'] == 1
        assert command('windows', '--app', 'test.shotshelf.fixture')['selectionRequired']
        command('capture', 'window', '--title-contains', 'preview', code='INVALID_ARGUMENT')
        (root / 'changed-window').touch()
        command(*args[:-2], code='TARGET_CHANGED')
        (root / 'changed-window').unlink()
        (root / 'stale-window').touch()
        command(*args[:-2], code='STALE_TARGET')
        (root / 'stale-window').unlink()
        (root / 'deny-screen').touch()
        command('doctor', code='SCREEN_PERMISSION_MISSING')
        command('windows', '--window-id', '42', code='SCREEN_PERMISSION_MISSING')
        (root / 'deny-screen').unlink()
        command('stop', 'someone-elses-session', code='SESSION_NOT_OWNED')
        command('cancel', 'someone-elses-session', code='SESSION_NOT_OWNED')
        command('start', '42', 'bad-quality', code='INVALID_ARGUMENT')
        assert 'session' not in command('status')
        assert not any(json.loads(p.read_text())['arguments'][0] in ['status', 'windows', 'doctor', 'library'] for p in (root / 'Automation/Requests').glob('*.json'))
        descriptor = root / 'Automation/server.json'
        old = descriptor.read_bytes()
        descriptor.write_text('{"schemaVersion":999,"appVersion":"old"}')
        command('doctor', code='VERSION_MISMATCH')
        descriptor.write_bytes(old)
        mailbox = root / 'Automation'
        mailbox.chmod(0)
        try: command('doctor', code='MAILBOX_INACCESSIBLE')
        finally: mailbox.chmod(0o700)
        host.send_signal(signal.SIGSTOP)
        try: command('doctor', code='APP_UNRESPONSIVE')
        finally: host.send_signal(signal.SIGCONT)
        with concurrent.futures.ThreadPoolExecutor(max_workers=6) as pool:
            assert all(v['phase'] == 'idle' for v in pool.map(lambda _: command('status'), range(12)))
        newkey = str(uuid.uuid4())
        repeated = (*args[:-2], '--request-id', newkey)
        with concurrent.futures.ThreadPoolExecutor(max_workers=6) as pool:
            values = list(pool.map(lambda _: command(*repeated), range(6)))
        assert len(list((root / 'Captures').glob(newkey.upper() + '.png'))) == 1
        final = command(*repeated)
        assert all(v.get('status') == 'running' or v['captureID'] == final['captureID'] for v in values)
        # A durable pending receipt after restart must not execute side effects again.
        interrupted = str(uuid.uuid4()).upper()
        (root / 'Automation/Requests' / (interrupted + '.json')).write_text(json.dumps({'arguments': ['status'], 'instance': 'old'}))
        command('status', '--request-id', interrupted, code='APP_RESTARTED')
        # Malformed requests fail explicitly instead of silently timing out.
        transport = str(uuid.uuid4()).upper()
        (root / 'Automation' / (transport + '.request')).write_text('x' * 17000)
        reply = root / 'Automation' / (transport + '.response')
        for _ in range(100):
            if reply.exists(): break
            time.sleep(.02)
        assert json.loads(reply.read_text())['error']['code'] == 'REQUEST_REJECTED'
        assert not list((root / 'Recordings').rglob('*.mov'))
        setting.unlink()
        for _ in range(100):
            if not descriptor.exists(): break
            time.sleep(.05)
        assert not descriptor.exists()
        count = len(list((root / 'Captures').glob('*.png')))
        command(*args[:-2], code='APP_NOT_RUNNING')
        setting.touch()
        for _ in range(100):
            if descriptor.exists(): break
            time.sleep(.05)
        command(*args[:-2], code='DISCOVERY_REQUIRED')
        assert len(list((root / 'Captures').glob('*.png'))) == count
        print('PASS: off → on → off, old discovery token invalid after re-enabling')
        print('PASS: synthetic discovery → PNG workflow; doctor failure categories; scoped metadata; stale/changed/ambiguous targets; idempotency and concurrency; library IDs; session guards; interrupted requests')
        print('Synthetic image for inspection:', (artifact / 'synthetic-window.png').resolve())
    finally:
        host.send_signal(signal.SIGCONT)
        host.terminate(); host.wait(timeout=10)
