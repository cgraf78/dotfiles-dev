"""Run a command on a terminal of its own that answers like a real one.

usage: run-editor.py SECONDS COMMAND...
Exits with the status of the command, or 124 after SECONDS. After these, on a signal,
and when its parent ends, it stops the command with all processes below it.
"""

import fcntl
import os
import pty
import re
import select
import signal
import struct
import subprocess
import sys
import termios
import time

# What Neovim asks a terminal, and what a common one answers. Without an answer,
# Neovim waits for a second when it starts and when it ends.
ANSWERS = [
    (re.compile(rb"\x1b\[0?c"), b"\x1b[?62;22c"),
    (re.compile(rb"\x1b\[5n"), b"\x1b[0n"),
    (re.compile(rb"\x1b\[6n"), b"\x1b[1;1R"),
    (re.compile(rb"\x1b\]11;\?(\x07|\x1b\\)"), b"\x1b]11;rgb:0000/0000/0000\x1b\\"),
]

SIGNALS = (signal.SIGHUP, signal.SIGINT, signal.SIGTERM)


def show(text):
    """Print the last output of the terminal without its commands."""
    sys.stderr.write(re.sub(rb"\x1b[^a-zA-Z]*[a-zA-Z]", b"", text).decode(errors="replace"))


def tree(root):
    """Return the process `root` and all below it."""
    children = {}
    listing = subprocess.run(["ps", "-A", "-o", "pid=,ppid="], stdout=subprocess.PIPE, check=True)
    for line in listing.stdout.splitlines():
        pid, parent = map(int, line.split())
        children.setdefault(parent, []).append(pid)
    found, new = set(), [root]
    while new:
        pid = new.pop()
        found.add(pid)
        new += children.get(pid, [])
    return found


def signal_all(pids, number):
    for pid in pids:
        try:
            os.kill(pid, number)
        except (ProcessLookupError, PermissionError):
            pass


def stop(root):
    """Stop `root` and all below it.

    The editor is below the process of its terminal, and each language server has a
    session of its own, so no process group holds them all. Halt them first: a halted
    process starts no other one, and its number cannot go to a stranger.
    """
    halted = set()
    while True:
        new = tree(root) - halted
        if not new:
            break
        signal_all(new, signal.SIGSTOP)
        halted |= new
    signal_all(halted, signal.SIGKILL)
    os.waitpid(root, 0)


class Stopped(Exception):
    """A signal asked for the end."""


def on_signal(number, _frame):
    # Once is enough: Ctrl-C reaches the suite too, and its signal would end the cleanup.
    ignore_signals()
    raise Stopped(number)


def ignore_signals():
    for number in SIGNALS:
        signal.signal(number, signal.SIG_IGN)


def talk(terminal, limit):
    """Answer the command until it ends. Return its last output, and whether it ended."""
    end, parent, text = time.monotonic() + limit, os.getppid(), b""
    while time.monotonic() < end and os.getppid() == parent:
        if not select.select([terminal], [], [], 0.2)[0]:
            continue
        try:
            read = os.read(terminal, 65536)
        except OSError:  # Linux reports the end of the other side like this.
            return text, True
        if not read:
            return text, True
        for question, answer in ANSWERS:
            for _ in question.finditer(read):
                os.write(terminal, answer)
        text = (text + read)[-4000:]
        if b"Press ENTER" in text:
            os.write(terminal, b"\r")
            text = b""
    return text, False


def main():
    limit, command = float(sys.argv[1]), sys.argv[2:]
    # Also SIGINT, which a shell takes from its background jobs.
    for number in SIGNALS:
        signal.signal(number, on_signal)
    pid, terminal = pty.fork()
    if pid == 0:
        for number in SIGNALS:
            signal.signal(number, signal.SIG_DFL)
        os.execvp(command[0], command)
    text, ended, status = b"", False, 124
    try:
        fcntl.ioctl(terminal, termios.TIOCSWINSZ, struct.pack("HHHH", 50, 160, 0, 0))
        text, ended = talk(terminal, limit)
        if ended:
            status = os.waitstatus_to_exitcode(os.waitpid(pid, 0)[1])
    except Stopped as reason:
        status = 128 + reason.args[0]
    finally:
        if not ended:
            ignore_signals()
            stop(pid)
    if status:
        show(text)
    return status


if __name__ == "__main__":
    sys.exit(main())
