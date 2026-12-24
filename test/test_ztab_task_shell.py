#!/usr/bin/env python3
"""data/bin/ztab의 task_shell 실행 전 인수 오류 구분 및 실제 실패 보호 회귀 테스트."""

import json
import os
import stat
import subprocess
import tempfile
import time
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


# 창 열기 대역도 조회는 실제 bridge_zellij처럼 뒤의 zellij 인자를 그대로 넘긴다.
QUERY = """#!/bin/bash
if [[ $1 == query ]]; then shift 4; exec "$MW_ZELLIJ_BIN" "$@"; fi
"""


def make_bridge(path: Path, body: str = "") -> Path:
    path.write_text(QUERY + body)
    path.chmod(0o700)
    return path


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
    def test_shell_failure_lifetime(self):
        cases = [
            ("pane", [], "close-pane -p terminal_42"),
            ("keep", ["--keep"], None),
            ("tab", ["--tab"], "close-tab-by-id 7"),
            ("fallback", [], "close-tab-by-id 7"),
            ("async", ["--no-wait"], "close-pane -p terminal_42"),
            ("timeout", ["--timeout", "0"], "close-pane -p terminal_42"),
        ]
        for mode, options, close in cases:
            with self.subTest(mode=mode), tempfile.TemporaryDirectory() as td:
                root = Path(td)
                task = root / ".cache/manage_work/tasks/1-1"
                bridge = root / "bridge_zellij"
                make_bridge(bridge, """echo "$*" >> "$TMPDIR/opens"
if [[ $1 == new-pane ]]; then
    [[ $MODE != fallback ]] || exit 1
    echo terminal_42
else
    echo tab_7
fi
# 시간 초과는 호출자 반환 뒤 실행기를 직접 재개한다.
if [[ $MODE != timeout ]]; then
    ZELLIJ_PANE_ID=42 bash "${!#}" >&2
fi
""")
                zellij = root / "zellij"
                zellij.write_text("""#!/bin/bash
echo "$*" >> "$TMPDIR/actions"
if [[ $* == *list-panes* ]]; then echo '[]'; fi
""")
                bridge.chmod(0o700)
                zellij.chmod(0o700)
                env = dict(os.environ, HOME=td, TMPDIR=td, MANAGE_WORK_TASK="1-1",
                           BRIDGE_ZELLIJ_BIN=str(bridge), ZELLIJ_BIN=str(zellij),
                           MODE=mode, ZELLIJ_PANE_ID="42", ZELLIJ_SESSION_NAME="")
                def run(*args):
                    return subprocess.run(args, env=env, capture_output=True, text=True, timeout=10)

                result = run(ZTAB, "--shell", "--report-pane", "9", *options,
                             "--", "bash", "-c", "echo 'error: broken'; exit 17")
                if mode == "timeout":
                    self.assertEqual(result.returncode, 124, result.stderr)
                    self.assertIn("시간 초과", result.stderr)
                    runner = next(root.glob("ztab-shell.*/run.sh"))
                    run("bash", runner)
                    log = Path(result.stderr.split("전체 로그: ")[1].strip())
                    self.assertIn("error: broken", log.read_text())
                elif mode == "async":
                    self.assertEqual(result.returncode, 0, result.stderr)
                    self.assertEqual(result.stdout.strip(), "terminal_42")
                else:
                    self.assertEqual(result.returncode, 17, result.stderr)
                    self.assertIn("[실패] (종료코드 17", result.stderr)
                    self.assertIn("\nerror: broken\n", result.stderr)

                saved, = root.glob("ztab-err-*.log")
                self.assertIn("error: broken", saved.read_text())
                if mode not in ("timeout", "async"):
                    self.assertIn(f"전체 로그: {saved}", result.stderr)
                actions = (root / "actions").read_text()
                self.assertIn("write-chars -p terminal_9 -- [ztab 실패]", actions)
                self.assertIn(f"로그: {saved}", actions)
                done = run(ZTAB, "--task-end", task, "done")
                self.assertEqual(done.returncode, 1)
                self.assertIn("미해결 시험", done.stderr)
                opens = (root / "opens").read_text().splitlines()
                self.assertEqual("--close-on-exit" in opens[0].split(" -- ")[0].split(),
                                 mode not in ("keep", "tab"))
                if close:
                    self.assertIn(close, actions)
                    self.assertLess(actions.index(str(saved)), actions.index(close))
                else:
                    self.assertNotIn("action close-", actions)

    def test_finished_command_returns_while_background_child_holds_output(self):
        print("명령이 끝남 + 배경 프로그램이 출력을 계속 잡음 -> 5초 안에 종료코드와 출력 반환")
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            bridge, zellij = root / "bridge", root / "zellij"
            make_bridge(bridge, 'echo terminal_42\nZELLIJ_PANE_ID=42 setsid bash "${!#}" >/dev/null 2>&1 &\n')
            zellij.write_text("""#!/bin/bash
if [[ $* == *list-panes* ]]; then echo '[{"id":42,"tab_id":7,"is_plugin":false,"exited":false}]'; fi
""")
            bridge.chmod(0o700)
            zellij.chmod(0o700)
            env = dict(os.environ, HOME=td, TMPDIR=td, MANAGE_WORK_TASK="1-1",
                       BRIDGE_ZELLIJ_BIN=str(bridge), ZELLIJ_BIN=str(zellij),
                       ZELLIJ_PANE_ID="42", ZELLIJ_SESSION_NAME="")
            started = time.monotonic()
            result = subprocess.run([ZTAB, "--shell", "--keep", "--", "bash", "-c",
                                     "echo 'error: 끝'; sleep 12 & exit 3"],
                                    env=env, capture_output=True, text=True, timeout=30)
            self.assertEqual(result.returncode, 3, result.stderr)
            self.assertIn("\nerror: 끝\n", result.stderr)
            self.assertLess(time.monotonic() - started, 5)

    def test_same_source_returns_prior_test_result(self):
        print("소스 그대로 같은 시험 2번 -> 실행 1번, 소스 수정 -> 다시 실행, 시험이 돌지 못한 실패 -> 다시 실행")
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            project, bins = root / "project", root / "bin"
            (project / ".git").mkdir(parents=True)
            bins.mkdir()
            source = project / "a.rs"
            source.write_text("1")
            bridge, zellij, cargo = root / "bridge", root / "zellij", bins / "cargo"
            make_bridge(bridge, 'echo terminal_42\nZELLIJ_PANE_ID=42 bash "${!#}" >&2\n')
            zellij.write_text("#!/bin/bash\nif [[ $* == *list-panes* ]]; then echo '[]'; fi\n")
            cargo.write_text('#!/bin/bash\necho run >>"$TMPDIR/runs"\ncat "$TMPDIR/output"\nexit "$(<"$TMPDIR/code")"\n')
            for program in (bridge, zellij, cargo):
                program.chmod(0o700)
            env = dict(os.environ, HOME=td, TMPDIR=td, BRIDGE_ZELLIJ_BIN=str(bridge), ZELLIJ_BIN=str(zellij),
                       PATH=f"{bins}:{os.environ['PATH']}", ZELLIJ_PANE_ID="42", ZELLIJ_SESSION_NAME="")
            env.pop("XDG_CACHE_HOME", None)
            env.pop("MANAGE_WORK_TASK", None)

            def test(output, code):
                (root / "output").write_text(output)
                (root / "code").write_text(str(code))
                result = subprocess.run([ZTAB, "--shell", "--cwd", str(project), "--", "cargo", "test", "--lib", "x"],
                                        env=env, capture_output=True, text=True, timeout=20)
                return result, len((root / "runs").read_text().splitlines())

            passed, failed = "test result: ok. 1 passed\n", "test result: FAILED. 1 failed\n"
            result, runs = test(passed, 0)
            self.assertEqual((result.returncode, runs), (0, 1), result.stderr)
            result, runs = test(passed, 0)
            self.assertEqual((result.returncode, runs), (0, 1), result.stderr)
            self.assertIn("재실행 없음", result.stdout)
            source.write_text("22")
            self.assertEqual(test(failed, 101)[1], 2)
            result, runs = test(passed, 0)
            self.assertEqual((result.returncode, runs), (101, 2), result.stderr)
            source.write_text("333")
            self.assertEqual(test("error: 디스크 부족\n", 101)[1], 3)
            result, runs = test(passed, 0)
            self.assertEqual((result.returncode, runs), (0, 4), result.stderr)

    def test_wait_target_disappears(self):
        print("실행 중 창 강제 종료·창이 명령을 시작하지 못함 -> 종료코드 125, 완료 -> 0, 셋 모두 대기 중 Zellij 조회 0회")
        for mode in ("killed", "never", "done"):
            with self.subTest(mode=mode), tempfile.TemporaryDirectory() as td:
                root = Path(td)
                bridge = make_bridge(root / "bridge", """
if [[ $1 == new-tab ]]; then echo tab_7; else echo terminal_42; fi
[[ $MODE != never ]] || exit 0
ZELLIJ_PANE_ID=42 setsid bash "${!#}" >/dev/null 2>&1 &
if [[ $MODE == killed ]]; then { sleep 1; kill -HUP -- -$!; } >/dev/null 2>&1 & fi
""")
                zellij = root / "zellij"
                zellij.write_text('#!/bin/bash\necho "$*" >> "$TMPDIR/actions"\n[[ $* != *list-panes* ]] || echo "[]"\n')
                zellij.chmod(0o700)
                env = dict(os.environ, HOME=td, TMPDIR=td, MANAGE_WORK_TASK="1-1",
                           BRIDGE_ZELLIJ_BIN=str(bridge), ZELLIJ_BIN=str(zellij),
                           MODE=mode, ZELLIJ_SESSION_NAME="other")
                started = time.monotonic()
                result = subprocess.run([ZTAB, "--shell", "--session", "target", "--timeout", "60",
                                         "--", "sleep", "2" if mode == "done" else "30"],
                                        env=env, capture_output=True, text=True, timeout=20)
                elapsed = time.monotonic() - started
                self.assertEqual(result.returncode, 0 if mode == "done" else 125, result.stderr)
                actions = root / "actions"
                asked = actions.read_text().splitlines() if actions.exists() else []
                registry = root / ".cache/manage_work/tasks/1-1/ztab/runs.json"
                runs = json.loads(registry.read_text())
                if mode == "done":
                    self.assertEqual(asked, ["--session target action close-pane -p terminal_42"])
                    self.assertEqual(runs, {})
                    continue
                self.assertEqual(asked, [])
                self.assertLess(elapsed, 4 if mode == "killed" else 14)
                self.assertIn("target", result.stderr)
                self.assertEqual([run["status"] for run in runs.values()], ["125"])
                self.assertTrue(Path(result.stderr.split("전체 로그: ")[1].strip()).exists())
                closed = run_task_shell([str(registry.parent), "fail"], env)
                self.assertEqual(closed.returncode, 0, closed.stderr)
                self.assertEqual(json.loads(registry.read_text()), {})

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
            env["BRIDGE_ZELLIJ_BIN"] = str(make_bridge(root / "bridge"))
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
            env["BRIDGE_ZELLIJ_BIN"] = str(make_bridge(root / "bridge"))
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
