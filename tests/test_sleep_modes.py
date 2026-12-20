"""macOS: /usr/bin/python3 -B -m unittest discover -s tests"""
import importlib.util
import io
import os
from pathlib import Path
import signal
import subprocess
import unittest
from contextlib import redirect_stdout
from unittest.mock import patch

ZSH = Path(__file__).resolve().parents[1] / "zsh/.config/zsh"
AWAKE = "☕ awake：已开启（caffeinate 正在阻止空闲睡眠）"
IDLE = "💤 awake：未开启（caffeinate 未阻止空闲睡眠）"
LOCKED = "🔒 禁止休眠：已开启（合盖不睡，出门前记得 rest）"
SLEEP = "💤 禁止休眠：未开启（合盖会睡眠）"


class ShellTests(unittest.TestCase):
    def test_new_shell_and_reloading_old_config(self):
        result = subprocess.check_output(["/bin/zsh", "-fc", """
            alias awake=old awake1=old awake2=old
            function highawake { :; }
            source "$1"
            source "$1"
            for name in awake superawake rest sleepstat highawake awake1 awake2 wake; do
                whence -w "$name" || :
            done
        """, "zsh", str(ZSH / "aliases.zsh")], text=True)
        self.assertEqual(result.splitlines(), [
            "awake: function", "superawake: function", "rest: function", "sleepstat: function",
            "highawake: none", "awake1: none", "awake2: none", "wake: none",
        ])


class ModeTests(unittest.TestCase):
    """Use real, uniquely tagged caffeinate processes, never sudo or change the Mac."""

    def setUp(self):
        spec = importlib.util.spec_from_file_location("power", ZSH / "sleep_modes.py")
        self.p = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(self.p)
        self.p.TAG = "test-dotfiles-awake-" + str(os.getpid())
        self.locked = False
        self.deny = False
        self.changes = []
        self.p.disabled = lambda: self.locked
        run = subprocess.run

        def safe_run(cmd, *args, **kwargs):
            if cmd[0] == "/usr/bin/sudo":
                self.assertEqual(cmd[1:-1], ["/usr/bin/pmset", "-a", "disablesleep"])
                self.assertIn(cmd[-1], ("0", "1"))
                if self.deny:
                    raise subprocess.CalledProcessError(1, cmd)
                self.locked = cmd[-1] == "1"
                self.changes.append(self.locked)
                return subprocess.CompletedProcess(cmd, 0)
            return run(cmd, *args, **kwargs)

        stub = patch.object(subprocess, "run", safe_run)
        stub.start()
        self.addCleanup(stub.stop)
        self.addCleanup(self.stop_workers)

    def workers(self):
        result = subprocess.run(["/usr/bin/pgrep", "-fl", "-u", str(os.getuid()),
                                 "^" + self.p.TAG + "([: ]|$)"], capture_output=True, text=True)
        self.assertIn(result.returncode, (0, 1), result.stderr)
        return {int(row.split()[0]): row.split()[2:] for row in result.stdout.splitlines()}

    def stop_workers(self):
        for pid in self.workers():
            try:
                os.kill(pid, signal.SIGTERM)
            except ProcessLookupError:
                pass

    def call(self, command, *args):
        out = io.StringIO()
        with redirect_stdout(out):
            self.p.main([command, *args])
        return out.getvalue().splitlines()

    def test_ordinary_rest_is_unprivileged_and_preserves_other_apps(self):
        with subprocess.Popen(["/usr/bin/caffeinate", "-di", "-t", "10"]) as other:
            try:
                self.assertEqual(self.call("awake"), [AWAKE, SLEEP])
                first = self.workers()
                self.assertEqual(list(first.values()), [["-di"]])
                self.assertEqual(self.call("awake"), [AWAKE, SLEEP])
                self.assertEqual(self.workers(), first)
                self.assertEqual(self.call("rest"), [IDLE, SLEEP])
                self.assertEqual(self.workers(), {})
                self.assertEqual(self.call("rest"), [IDLE, SLEEP])
                self.assertEqual(self.changes, [])
                self.assertIsNone(other.poll())
            finally:
                other.terminate()

    def test_superawake_starts_caffeinate_and_rest_releases_both(self):
        self.assertEqual(self.call("superawake"), [AWAKE, LOCKED])
        first = self.workers()
        self.assertEqual(list(first.values()), [["-di"]])
        self.assertEqual(self.call("superawake"), [AWAKE, LOCKED])
        self.assertEqual(self.call("sleepstat"), [AWAKE, LOCKED])
        self.assertEqual(self.workers(), first)
        self.assertEqual(self.call("rest"), [IDLE, SLEEP])
        self.assertEqual(self.workers(), {})
        self.assertEqual(self.changes, [True, False])

    def test_switches_reuse_the_worker(self):
        self.call("awake")
        first = self.workers()
        self.assertEqual(self.call("superawake"), [AWAKE, LOCKED])
        self.assertEqual(self.workers(), first)
        self.assertEqual(self.call("awake"), [AWAKE, SLEEP])
        self.assertEqual(self.workers(), first)
        self.assertEqual(self.changes, [True, False])

    def test_already_locked_without_caffeinate(self):
        self.locked = True
        self.call("superawake")
        self.assertEqual(list(self.workers().values()), [["-di"]])
        self.assertEqual(self.changes, [])

    def test_no_timer_or_extra_modes(self):
        for command in ("awake", "superawake", "sleepstat", "rest"):
            with self.assertRaises(ValueError):
                self.call(command, "1h")
        with self.assertRaises(ValueError):
            self.call("highawake")
        self.assertEqual(self.changes, [])
        self.assertEqual(self.workers(), {})

    def test_cancelled_auth_keeps_previous_state(self):
        self.deny = True
        with self.assertRaises(subprocess.CalledProcessError):
            self.call("superawake")
        self.assertEqual(self.workers(), {})
        self.call("awake")
        first = self.workers()
        with self.assertRaises(subprocess.CalledProcessError):
            self.call("superawake")
        self.assertEqual(self.workers(), first)
        self.locked = True
        with self.assertRaises(subprocess.CalledProcessError):
            self.call("rest")
        self.assertEqual(self.workers(), first)
        self.assertEqual(self.changes, [])

    def test_unverified_start_does_not_leave_a_background_process(self):
        with patch.object(self.p, "workers", return_value=set()):
            with self.assertRaises(RuntimeError):
                self.call("superawake")
        self.assertEqual(self.workers(), {})
        self.assertEqual(self.changes, [])
