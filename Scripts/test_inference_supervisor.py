#!/usr/bin/env python3
"""Exercise lifetime EOF and escalation using only this test's own processes."""
import os
from pathlib import Path
import signal
import subprocess
import sys
import tempfile
import time
import unittest

RUNTIME = Path(__file__).resolve().parents[1] / '.build/inference/runtime'


def wait_until(predicate, timeout=6):
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        if predicate():
            return
        time.sleep(.05)
    raise AssertionError('Timed out waiting for process cleanup')


def exited(pid):
    state = subprocess.run(['ps', '-p', str(pid), '-o', 'state='], capture_output=True, text=True)
    return state.returncode != 0 or state.stdout.strip().startswith('Z')


class SupervisorTests(unittest.TestCase):
    def test_eof_stops_child(self):
        self.exercise(False, False)

    def test_eof_kills_child_ignoring_term(self):
        self.exercise(True, False)

    def test_app_crash_closes_lifetime_pipe(self):
        self.exercise(False, True)

    def exercise(self, ignore_term, crash):
        with tempfile.TemporaryDirectory() as directory:
            pid_path = Path(directory) / 'child.pid'
            supervisor_path = Path(directory) / 'supervisor.pid'
            script = ('trap "" TERM; ' if ignore_term else '') + 'echo $$ > "$1"; exec /bin/sleep 60'
            command = [str(RUNTIME / 'inference-supervisor'), '/bin/sh', '-c', script, 'test-child', str(pid_path)]
            app = None
            if crash:
                code = ('import subprocess,sys,time,pathlib; '
                        'p=subprocess.Popen(sys.argv[2:],stdin=subprocess.PIPE,stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL); '
                        'pathlib.Path(sys.argv[1]).write_text(str(p.pid)); time.sleep(60)')
                app = subprocess.Popen([sys.executable, '-c', code, str(supervisor_path), *command])
                process = None
            else:
                process = subprocess.Popen(command, stdin=subprocess.PIPE, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
            child = None
            try:
                wait_until(pid_path.exists)
                child = int(pid_path.read_text())
                if app:
                    wait_until(supervisor_path.exists)
                    app.kill(); app.wait(timeout=5)
                else:
                    process.stdin.close()
                wait_until(lambda: exited(child))
                if process:
                    self.assertEqual(process.wait(timeout=5), 0)
                else:
                    wait_until(lambda: exited(int(supervisor_path.read_text())))
            finally:
                if app and app.poll() is None:
                    app.kill(); app.wait()
                if process and process.poll() is None:
                    process.stdin.close(); process.wait(timeout=6)
                if child and not exited(child):
                    os.kill(child, signal.SIGKILL)


if __name__ == '__main__':
    unittest.main()
