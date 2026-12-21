#!/usr/bin/env python3
"""data/bin/ztab의 task_shell 실행 전 인수 오류 구분 및 실제 실패 보호 회귀 테스트."""

import json
import os
import stat
import subprocess
import tempfile
import unittest
from pathlib import Path

ZTAB = Path(__file__).resolve().parent.parent / "data/bin/ztab"


def extract_task_shell_bash() -> str:
    """data/bin/ztab에서 task_shell 함수 정의만 안전하게 로드한다."""
    text = ZTAB.read_text(encoding="utf-8")
    start = text.index("task_shell() {")
    end = text.index("\nif [[ $1 == --task-end ]]; then", start)
    return text[start:end]


TASK_SHELL_FN = extract_task_shell_bash()


def run_task_shell(args: list[str], env: dict[str, str] | None = None) -> subprocess.CompletedProcess:
    script = f"set -eu\n{TASK_SHELL_FN}\ntask_shell \"$@\"\n"
    full_env = os.environ.copy()
    if env:
        full_env.update(env)
    return subprocess.run(
        ["bash", "-c", script, "test_ztab", *args],
        capture_output=True,
        text=True,
        env=full_env,
        check=False,
    )


def make_fake_zellij(tmp: Path, panes: list[dict]) -> tuple[Path, Path]:
    closed_log = tmp / "closed_panes.log"
    fake = tmp / "fake_zellij.py"
    panes_json = json.dumps(panes)
    fake.write_text(
        f"""#!/usr/bin/env python3
import sys
from pathlib import Path

args = sys.argv[1:]
if "list-panes" in args:
    print({panes_json!r})
    sys.exit(0)
if "close-pane" in args:
    idx = args.index("-p")
    with open({str(closed_log)!r}, "a", encoding="utf-8") as f:
        f.write(args[idx + 1] + "\\n")
    sys.exit(0)
sys.exit(1)
""",
        encoding="utf-8",
    )
    fake.chmod(fake.stat().st_mode | stat.S_IXUSR)
    return fake, closed_log


class ZtabTaskShellTests(unittest.TestCase):
    def test_ztab_bash_syntax(self):
        res = subprocess.run(["bash", "-n", str(ZTAB)], capture_output=True, text=True, check=False)
        self.assertEqual(res.returncode, 0, res.stderr)

    def test_cargo_test_multi_filter_before_double_dash_does_not_block(self):
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            reg = root / "task" / "ztab"
            runner = str(root / "ztab-shell.1/run.sh")
            log = root / "clean.log"
            log.write_text(
                "error: unexpected argument 'b' found\n\nUsage: cargo test [OPTIONS] [TESTNAME] [-- [ARGS]...]\n",
                encoding="utf-8",
            )
            cmd = ["cargo", "test", "--lib", "-p", "mw", "a", "b", "--", "--exact"]
            self.assertEqual(run_task_shell([str(reg), "start", runner, "s", str(root), "", *cmd]).returncode, 0)
            self.assertEqual(run_task_shell([str(reg), "result", runner, "1", str(log)]).returncode, 0)
            self.assertEqual(json.loads((reg / "runs.json").read_text(encoding="utf-8")), {})
            done = subprocess.run([str(ZTAB), "--task-end", str(root / "task"), "done"], capture_output=True, text=True)
            self.assertEqual(done.returncode, 0, done.stderr)

    def test_unrecognized_option_arg_error_does_not_block(self):
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            reg = root / "task" / "ztab"
            runner = str(root / "ztab-shell.2/run.sh")
            log = root / "clean.log"
            log.write_text(
                "Finished `test` profile\nRunning unittests src/lib.rs\nerror: Unrecognized option: 'bogus'\n",
                encoding="utf-8",
            )
            cmd = ["cargo", "test", "--lib", "--", "--bogus"]
            self.assertEqual(run_task_shell([str(reg), "start", runner, "s", str(root), "", *cmd]).returncode, 0)
            self.assertEqual(run_task_shell([str(reg), "result", runner, "101", str(log)]).returncode, 0)
            self.assertEqual(json.loads((reg / "runs.json").read_text(encoding="utf-8")), {})

    def test_real_test_failure_still_blocks_done(self):
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            reg = root / "task" / "ztab"
            runner = str(root / "ztab-shell.3/run.sh")
            log = root / "clean.log"
            log.write_text(
                "running 1 test\ntest foo ... FAILED\ntest result: FAILED. 0 passed; 1 failed;\n",
                encoding="utf-8",
            )
            cmd = ["cargo", "test", "--lib", "-p", "mw", "a", "--", "--exact", "b"]
            self.assertEqual(run_task_shell([str(reg), "start", runner, "s", str(root), "", *cmd]).returncode, 0)
            self.assertEqual(run_task_shell([str(reg), "result", runner, "101", str(log)]).returncode, 0)
            done = subprocess.run([str(ZTAB), "--task-end", str(root / "task"), "done"], capture_output=True, text=True)
            self.assertEqual(done.returncode, 1)
            self.assertIn("미해결 시험", done.stderr)

    def test_wider_workspace_pass_releases_earlier_failures(self):
        """cargo check --lib·--workspace --lib 실패 뒤 같은 폴더 cargo check --workspace --lib 통과 -> done 통과 / 다른 폴더·시험 이름 제한 통과 -> 해제 안 함."""
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            reg = root / "task" / "ztab"
            fails = [["cargo", "check", "--lib"], ["cargo", "check", "--workspace", "--lib", "--message-format", "short"]]
            for n, cmd in enumerate(fails):
                runner = str(root / f"ztab-shell.f{n}/run.sh")
                self.assertEqual(run_task_shell([str(reg), "start", runner, "", str(root), "", *cmd]).returncode, 0)
                self.assertEqual(run_task_shell([str(reg), "result", runner, "101"]).returncode, 0)
            other = str(root / "ztab-shell.o/run.sh")
            self.assertEqual(run_task_shell([str(reg), "start", other, "", "/tmp", "", "cargo", "check", "--workspace", "--lib"]).returncode, 0)
            self.assertEqual(run_task_shell([str(reg), "result", other, "0"]).returncode, 0)
            blocked = subprocess.run([str(ZTAB), "--task-end", str(root / "task"), "done"], capture_output=True, text=True)
            self.assertEqual(blocked.returncode, 1)
            ok = str(root / "ztab-shell.ok/run.sh")
            self.assertEqual(run_task_shell([str(reg), "start", ok, "", str(root), "", "cargo", "check", "--workspace", "--lib"]).returncode, 0)
            self.assertEqual(run_task_shell([str(reg), "result", ok, "0"]).returncode, 0)
            done = subprocess.run([str(ZTAB), "--task-end", str(root / "task"), "done"], capture_output=True, text=True)
            self.assertEqual(done.returncode, 0, done.stderr)

    def test_compile_error_keyword_miss_and_timeout_still_block(self):
        cases = [
            ("101", "error[E0425]: cannot find value `x`\nerror: could not compile `mw`\n"),
            ("1", "error: unexpected argument 'x' found\n완료 키워드 미검출: 5 passed\n"),
            ("124", "error: unexpected argument 'x' found\n"),
        ]
        for idx, (code, body) in enumerate(cases):
            with tempfile.TemporaryDirectory() as td:
                root = Path(td)
                reg = root / "task" / "ztab"
                runner = str(root / f"ztab-shell.{idx}/run.sh")
                log = root / "clean.log"
                log.write_text(body, encoding="utf-8")
                cmd = ["cargo", "test", "--lib", "-p", "mw", "a"]
                self.assertEqual(run_task_shell([str(reg), "start", runner, "s", str(root), "", *cmd]).returncode, 0)
                self.assertEqual(run_task_shell([str(reg), "result", runner, code, str(log)]).returncode, 0)
                done = subprocess.run([str(ZTAB), "--task-end", str(root / "task"), "done"], capture_output=True, text=True)
                self.assertEqual(done.returncode, 1, f"case {idx} must stay blocked")

    def test_done_resolves_legacy_cargo_multi_filter_and_closes_pane(self):
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            reg = root / "task" / "ztab"
            reg.mkdir(parents=True)
            runner = str(root / "ztab-shell.legacy/run.sh")
            runs = {
                runner: {
                    "session": "profound-platypus",
                    "key": [
                        str(root),
                        "",
                        [
                            "cargo", "test", "--lib", "-p", "mw",
                            "filter_one", "filter_two", "filter_three",
                            "--", "--exact",
                        ],
                    ],
                    "status": "1",
                }
            }
            (reg / "runs.json").write_text(json.dumps(runs), encoding="utf-8")
            fake_zellij, closed_log = make_fake_zellij(
                root,
                [{"id": 178, "is_plugin": False, "terminal_command": f"bash {runner}"}],
            )
            env = os.environ.copy()
            env["ZELLIJ_BIN"] = str(fake_zellij)
            done = subprocess.run(
                [str(ZTAB), "--task-end", str(root / "task"), "done"],
                capture_output=True,
                text=True,
                env=env,
                check=False,
            )
            self.assertEqual(done.returncode, 0, done.stderr)
            self.assertEqual(json.loads((reg / "runs.json").read_text(encoding="utf-8")), {})
            self.assertEqual(closed_log.read_text(encoding="utf-8").strip(), "terminal_178")

    def test_done_keeps_legacy_real_failure_blocked(self):
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            reg = root / "task" / "ztab"
            reg.mkdir(parents=True)
            runner = str(root / "ztab-shell.real/run.sh")
            runs = {
                runner: {
                    "session": "profound-platypus",
                    "key": [
                        str(root),
                        "",
                        ["cargo", "test", "--lib", "-p", "mw", "filter_one", "--", "--exact", "filter_two"],
                    ],
                    "status": "101",
                }
            }
            (reg / "runs.json").write_text(json.dumps(runs), encoding="utf-8")
            fake_zellij, closed_log = make_fake_zellij(
                root,
                [{"id": 179, "is_plugin": False, "terminal_command": f"bash {runner}"}],
            )
            env = os.environ.copy()
            env["ZELLIJ_BIN"] = str(fake_zellij)
            done = subprocess.run(
                [str(ZTAB), "--task-end", str(root / "task"), "done"],
                capture_output=True,
                text=True,
                env=env,
                check=False,
            )
            self.assertEqual(done.returncode, 1)
            self.assertFalse(closed_log.exists())
            self.assertIn(runner, json.loads((reg / "runs.json").read_text(encoding="utf-8")))


if __name__ == "__main__":
    unittest.main(verbosity=2)
