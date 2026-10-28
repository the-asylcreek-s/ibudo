"""Hold a static appearance sample across native renderer reconstruction."""
import json
import os
from pathlib import Path
import select
import termios
import time
import tty

directory = Path(CONFIG['directory'])
old = termios.tcgetattr(0)


def query_colors():
    os.write(1, b'\x1b]10;?\x1b\\\x1b]11;?\x1b\\\x1b]12;?\x1b\\\x1b]4;1;?\x1b\\')
    reply = b''
    deadline = time.monotonic() + 1
    while time.monotonic() < deadline:
        if select.select([0], [], [], max(0, deadline-time.monotonic()))[0]:
            reply += os.read(0, 4096)
    return reply.hex()


def wait_gate(name):
    deadline = time.monotonic() + 30
    while not (directory / name).exists():
        if time.monotonic() > deadline:
            raise RuntimeError('Appearance gate timed out: ' + name)
        time.sleep(.05)


try:
    tty.setraw(0)
    termios.tcflush(0, termios.TCIFLUSH)
    text = '\x1b[0m\x1b[2J\x1b[H\x1b[?25l'
    text += 'Ibudo Terminal Lab | production appearance\r\n\r\n'
    text += 'Maple Mono 13 | Gruvbox | regular glass, tint 30%\r\n\r\n'
    text += 'Normal  \x1b[1mBold\x1b[0m  \x1b[3mItalic\x1b[0m  \x1b[1;3mBold italic\x1b[0m\r\n'
    text += 'Unicode: λ 界 →   Ligatures: != => === <=\r\n\r\n'
    for start in [0, 8]:
        for index in range(start, start+8):
            text += '\x1b[48;5;%dm  %02d  ' % (index, index)
        text += '\x1b[0m\r\n'
    text += '\r\n'
    for index in range(16):
        text += '\x1b[38;5;%dmCOLOR_%02d ' % (index, index)
        if index in [7, 15]:
            text += '\x1b[0m\r\n'
    text += '\x1b[0m\r\nAPPEARANCE_READY\r\n'
    os.write(1, text.encode())
    (directory / 'before.json').write_text(json.dumps({'colorsHex': query_colors()}))
    wait_gate('reconnected')
    (directory / 'after.json').write_text(json.dumps({'colorsHex': query_colors()}))
    wait_gate('captured')
finally:
    os.write(1, b'\x1b[0m\x1b[?25h')
    termios.tcsetattr(0, termios.TCSANOW, old)
