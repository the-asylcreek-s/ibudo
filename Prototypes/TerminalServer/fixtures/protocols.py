"""Child-observed protocol bytes. CONFIG is supplied by the native lab runner."""
import json
import os
from pathlib import Path
import re
import select
import termios
import time
import tty

base = Path(CONFIG['directory'])
stem = CONFIG['stem']


def path(suffix):
    return base / (stem + '-' + suffix)


def write_json(suffix, value):
    dest = path(suffix)
    temp = dest.with_suffix('.pending')
    temp.write_text(json.dumps(value, indent=2))
    temp.replace(dest)


def await_gate(name):
    deadline = time.monotonic() + 20
    while not path(name).exists():
        if time.monotonic() > deadline:
            raise TimeoutError(name)
        time.sleep(.02)


def collect(duration=.35):
    end = time.monotonic() + duration
    data = b''
    while time.monotonic() < end:
        if select.select([0], [], [], max(0, end-time.monotonic()))[0]:
            data += os.read(0, 65536)
    return data


def probe(name, setup, query, pattern):
    termios.tcflush(0, termios.TCIFLUSH)
    os.write(1, setup + query)
    data = collect()
    return dict(name=name, requestHex=(setup+query).hex(), responseHex=data.hex(),
                responseText=data.decode('ascii', errors='backslashreplace'),
                passed=re.fullmatch(pattern, data) is not None,
                outcome='no-response' if not data else 'response',
                expectation=pattern.decode('ascii'))


def query_matrix():
    probes = [
        ('status', b'', b'\x1b[5n', rb'\x1b\[0n'),
        ('cursor', b'\x1b[?6l\x1b[7;13H', b'\x1b[6n', rb'\x1b\[7;13R'),
        ('primaryDA', b'', b'\x1b[c', rb'\x1b\[\?[0-9;]+c'),
        ('secondaryDA', b'', b'\x1b[>c', rb'\x1b\[>[0-9;]+c'),
        ('pasteOff', b'\x1b[?2004l', b'\x1b[?2004$p', rb'\x1b\[\?2004;2\$y'),
        ('pasteOn', b'\x1b[?2004h', b'\x1b[?2004$p', rb'\x1b\[\?2004;1\$y'),
        ('mouseOn', b'\x1b[?1000h', b'\x1b[?1000$p', rb'\x1b\[\?1000;1\$y'),
        ('mouseOff', b'\x1b[?1000l', b'\x1b[?1000$p', rb'\x1b\[\?1000;2\$y'),
        ('sgrStatus', b'\x1b[0m', b'\x1bP$qm\x1b\\', rb'\x1bP1\$r0m\x1b\\'),
        ('foregroundColor', b'\x1b]10;#112233\x1b\\', b'\x1b]10;?\x1b\\',
         rb'\x1b\]10;rgb:1111/2222/3333(?:\x07|\x1b\\)'),
        ('paletteColor', b'\x1b]4;1;#112233\x1b\\', b'\x1b]4;1;?\x1b\\',
         rb'\x1b\]4;1;rgb:1111/2222/3333(?:\x07|\x1b\\)'),
        ('keyboardFlags', b'\x1b[>5u', b'\x1b[?u', rb'\x1b\[\?5u'),
        ('keyboardPop', b'\x1b[<u', b'\x1b[?u', rb'\x1b\[\?0u'),
        ('version', b'', b'\x1b[>q', rb'\x1bP>\|[^\x1b]+\x1b\\'),
    ]
    size = os.get_terminal_size(0)
    probes.append(('characterSize', b'', b'\x1b[18t',
                   ('\x1b\\[8;%d;%dt' % (size.lines, size.columns)).encode()))
    return [probe(*args) for args in probes]


old = termios.tcgetattr(0)
try:
    tty.setraw(0)
    termios.tcflush(0, termios.TCIFLUSH)
    write_json('ready.json', {'pid': os.getpid()})
    await_gate('go')
    if CONFIG['mode'] == 'queries':
        results = query_matrix()
        write_json('result.json', {'pid': os.getpid(), 'results': results,
                                  'passed': all(r['passed'] for r in results)})
    else:
        # These modes change native-generated input. The child records actual bytes.
        os.write(1, b'\x1b[?1h\x1b[?2004h\x1b[2J\x1b[HINPUT_CAPTURE_READY')
        write_json('input-ready.json', {'pid': os.getpid()})
        inputs = {}
        for phase in ['before', 'after']:
            await_gate(phase+'-go')
            write_json(phase+'-listening.json', {'pid': os.getpid()})
            inputs[phase] = collect(1.0).hex()
            write_json(phase+'-done.json', {'inputHex': inputs[phase]})
        # A later stream write must follow the restored cursor without another CUP.
        os.write(1, b'\x1b[2J\x1b[7;13HREPLAY_ANCHOR')
        write_json('cursor-ready.json', {'pid': os.getpid()})
        await_gate('cursor-go')
        os.write(1, b'_TAIL')
        expected = b'\x1bOA\x1b[200~PASTE_TOKEN\x1b[201~'
        checks = {}
        for phase, encoded in inputs.items():
            received = bytes.fromhex(encoded)
            checks[phase+'ApplicationCursor'] = received.startswith(b'\x1bOA')
            checks[phase+'BracketedPaste'] = received.endswith(b'\x1b[200~PASTE_TOKEN\x1b[201~')
        write_json('result.json', {'pid': os.getpid(), 'inputs': inputs,
                                  'expectedHex': expected.hex(),
                                  'checks': checks,
                                  'passed': all(v == expected.hex() for v in inputs.values())})
        await_gate('cursor-captured')
except Exception as error:
    write_json('result.json', {'passed': False, 'error': repr(error)})
finally:
    os.write(1, b'\x1b[?1l\x1b[?2004l\x1b[?1000l\x1b[0m\x1b]110\x1b\\\x1b]104;1\x1b\\')
    termios.tcsetattr(0, termios.TCSANOW, old)
