"""Run a command on a terminal of its own that answers like a real one.

usage: run-editor.py SECONDS OWNER COMMAND...
Exits with the status of the command, or 124 after SECONDS. After these, on a signal,
and when the process OWNER ends, it stops the command with all processes below it.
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
    # In a session of its own, it does not get the signals that end this process.
    listing = subprocess.run(
        ["ps", "-A", "-o", "pid=,ppid="], stdout=subprocess.PIPE, start_new_session=True
    )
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


def is_alive(pid):
    try:
        os.kill(pid, 0)
    except ProcessLookupError:
        return False
    except PermissionError:
        pass
    return True


def answer(terminal, text):
    """Read once from the terminal and answer. Return its last output, or None at its end."""
    try:
        read = os.read(terminal, 65536)
    except OSError:  # Linux reports the end of the other side like this.
        return None
    if not read:
        return None
    for question, reply in ANSWERS:
        for _ in question.finditer(read):
            os.write(terminal, reply)
    text = (text + read)[-4000:]
    if b"Press ENTER" in text:
        os.write(terminal, b"\r")
        return b""
    return text


def collect(pid):
    """Return the status of the command if it has ended.

    From then on its number can belong to a stranger, so no signal may lead to stop().
    """
    signal.pthread_sigmask(signal.SIG_BLOCK, SIGNALS)
    ended, status = os.waitpid(pid, os.WNOHANG)
    if ended:
        ignore_signals()
    signal.pthread_sigmask(signal.SIG_UNBLOCK, SIGNALS)
    return os.waitstatus_to_exitcode(status) if ended else None


def attend(pid, terminal, limit, owner):
    """Answer the command until it ends.

    Return its last output and its status, which is None if it still runs at the limit
    or when `owner` is gone.
    """
    end, text, is_open = time.monotonic() + limit, b"", True
    while time.monotonic() < end and is_alive(owner):
        if not is_open:
            time.sleep(0.05)
        elif select.select([terminal], [], [], 0.2)[0]:
            read = answer(terminal, text)
            is_open = read is not None
            text = read if is_open else text
            # Its status can only be known after its last output.
            continue
        status = collect(pid)
        if status is not None:
            return text, status
    return text, None


def main():
    limit, owner, command = float(sys.argv[1]), int(sys.argv[2]), sys.argv[3:]
    # Also SIGINT, which a shell takes from its background jobs.
    for number in SIGNALS:
        signal.signal(number, on_signal)
    pid, terminal = pty.fork()
    if pid == 0:
        for number in SIGNALS:
            signal.signal(number, signal.SIG_DFL)
        os.execvp(command[0], command)
    text, status, reason = b"", None, 124
    try:
        fcntl.ioctl(terminal, termios.TIOCSWINSZ, struct.pack("HHHH", 50, 160, 0, 0))
        text, status = attend(pid, terminal, limit, owner)
    except Stopped as stopped:
        reason = 128 + stopped.args[0]
    finally:
        if status is None:
            ignore_signals()
            stop(pid)
            status = reason
    if status:
        show(text)
    return status


if __name__ == "__main__":
    sys.exit(main())
