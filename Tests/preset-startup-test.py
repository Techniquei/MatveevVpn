"""Exercise the packaged sing-box on loopback with an initially failing rule server."""
import contextlib
import http.client
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
from pathlib import Path
import socket
import subprocess
import sys
import tempfile
import threading
import time

payload = Path(sys.argv[1]).resolve()
engine = payload / 'sing-box'
presets = payload / 'presets'
seeds = {file.stem: file.read_bytes() for file in presets.glob('*.srs')}
assert len(seeds) == 16

with tempfile.TemporaryDirectory() as temp:
    work = Path(temp)
    subscription = work / 'subscription'
    subscription.write_text('vless://11111111-1111-1111-1111-111111111111@example.invalid:443?security=tls#Test')
    settings = work / 'rules.json'
    settings.write_text('{}')
    config_path = work / 'config.json'
    subprocess.run(['/usr/bin/ruby', payload / 'tools/build-config.rb', subscription, config_path, '1', settings], check=True)
    rule_sets = json.loads(config_path.read_text())['route']['rule_set']
    assert {rule['tag'] for rule in rule_sets} == set(seeds)
    source = work / 'updated.json'
    source.write_text(json.dumps({'version': 2, 'rules': [{'domain': ['updated.example.invalid']}]}))
    replacement = work / 'updated.srs'
    subprocess.run([engine, 'rule-set', 'compile', source, '-o', replacement], check=True)

    online = threading.Event()
    first_failure = threading.Event()

    class Handler(BaseHTTPRequestHandler):
        def do_GET(self):
            if self.path == '/probe':
                self.send_response(200)
                self.end_headers()
                self.wfile.write(b'routed')
                return
            tag = self.path.lstrip('/')
            if not online.is_set():
                self.send_error(500)
                first_failure.set()
                return
            body = replacement.read_bytes() if tag == 'preset-cursor' else seeds[tag]
            self.send_response(200)
            self.end_headers()
            self.wfile.write(body)

        def log_message(self, *args):
            pass

    with ThreadingHTTPServer(('127.0.0.1', 0), Handler) as server:
        server_port = server.server_port
        threading.Thread(target=server.serve_forever, daemon=True).start()
        with socket.socket() as sock:
            sock.bind(('127.0.0.1', 0))
            proxy_port = sock.getsockname()[1]
        for rule in rule_sets:
            relative = Path(rule['initial_path']).relative_to('/Library/Application Support/matveevVpn/bin')
            rule['initial_path'] = str(payload / relative)
            rule['url'] = f"http://127.0.0.1:{server_port}/{rule['tag']}"
            rule['update_interval'] = '1s'
        config = {
            'log': {'level': 'info'},
            'http_clients': [{'tag': 'rules-download'}],
            'inbounds': [{'type': 'http', 'listen': '127.0.0.1', 'listen_port': proxy_port}],
            'outbounds': [{'type': 'direct', 'tag': 'local'}],
            'route': {
                'rule_set': rule_sets,
                'rules': [
                    {'rule_set': ['preset-cursor'], 'action': 'route', 'outbound': 'local',
                     'override_address': '127.0.0.1', 'override_port': server_port},
                    {'action': 'reject'},
                ],
            },
            'experimental': {'cache_file': {'enabled': True, 'path': str(work / 'cache.db')}},
        }
        config_path.write_text(json.dumps(config))

        def routed(host):
            conn = http.client.HTTPConnection('127.0.0.1', proxy_port, timeout=1)
            try:
                conn.request('GET', f'http://{host}/probe')
                return conn.getresponse().read() == b'routed'
            except (OSError, http.client.HTTPException):
                return False
            finally:
                conn.close()

        log_path = work / 'engine.log'

        def wait_for(process, predicate, description):
            end = time.monotonic() + 10
            while process.poll() is None and time.monotonic() < end:
                if predicate():
                    return
                time.sleep(0.05)
            raise AssertionError(f'{description}: ' + log_path.read_text()[-4000:])

        @contextlib.contextmanager
        def running():
            with log_path.open('w') as log:
                process = subprocess.Popen([engine, 'run', '-c', config_path], cwd=work, stdout=log, stderr=log)
                try:
                    yield process
                finally:
                    process.terminate()
                    process.wait(timeout=5)

        try:
            with running() as process:
                wait_for(process, lambda: routed('cursor.com'), 'No route for cursor.com')
                assert first_failure.wait(5), 'Rule server did not receive a background request'
                assert not routed('updated.example.invalid')
                online.set()
                wait_for(process, lambda: routed('updated.example.invalid'), 'No route for updated.example.invalid')
                # The engine publishes the live rule before its cache transaction completes.
                wait_for(process, lambda: 'updated rule-set preset-cursor' in log_path.read_text(),
                         'The update was not saved to the cache')
                assert not routed('cursor.com'), 'The initial rule still overrides its remote replacement'
            online.clear()
            with running() as process:
                wait_for(process, lambda: routed('updated.example.invalid'), 'No route for updated.example.invalid')
                assert not routed('cursor.com'), 'Restart discarded the cached update'
        finally:
            server.shutdown()

print('preset startup: cold cache with HTTP 500, live refresh and offline restart passed')
