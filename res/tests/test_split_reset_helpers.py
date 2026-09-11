import subprocess
import sys
import tempfile
import textwrap
import unittest
from pathlib import Path


TOOL = Path(__file__).parents[1] / "split_reset_helpers.py"


def fixture_source(reset_lines, *, before="INST_top.before();", after="INST_top.after();"):
    calls = "\n".join(f"    {line}" for line in reset_lines)
    return textwrap.dedent(
        f"""\
        #include "fixture.h"

        void schedule_part_7(tSimStateHdl simHdl, MOD_Fixture &INST_top, ScheduleLocals &DEF)
        {{
          {before}
          if (do_reset_ticks(simHdl))
          {{
        {calls}
          }}
          {after}
        }}
        """
    )


class SplitResetHelpersTest(unittest.TestCase):
    def run_tool(self, source_path, max_calls=2):
        return subprocess.run(
            [sys.executable, str(TOOL), str(source_path), "--max-calls", str(max_calls)],
            text=True,
            capture_output=True,
        )

    def test_splits_in_order_with_a_nonmultiple_tail_and_writes_manifest(self):
        calls = [
            f"INST_top.reset_{index}.rst_tick_clk((tUInt8)1u);"
            for index in range(5)
        ]
        with tempfile.TemporaryDirectory() as temp_dir:
            source_path = Path(temp_dir) / "schedule_part_7.cxx"
            original = fixture_source(calls)
            source_path.write_text(original)

            result = self.run_tool(source_path)

            self.assertEqual(result.returncode, 0, result.stderr)
            rewritten = source_path.read_text()
            self.assertEqual(rewritten.count("do_reset_ticks(simHdl)"), 1)
            self.assertIn("  INST_top.before();", rewritten)
            self.assertIn("  INST_top.after();", rewritten)
            expected_calls = [
                f"schedule_part_7_reset_helper_{index:04d}(INST_top);"
                for index in range(3)
            ]
            positions = [rewritten.index(call) for call in expected_calls]
            self.assertEqual(positions, sorted(positions))
            self.assertNotIn(".rst_tick_clk", rewritten)
            self.assertEqual(
                (source_path.with_suffix(source_path.suffix + ".reset_helpers.orig")).read_text(),
                original,
            )

            helpers = sorted(Path(temp_dir).glob("schedule_part_7_reset_helper_*.cxx"))
            self.assertEqual([path.name for path in helpers], [
                "schedule_part_7_reset_helper_0000.cxx",
                "schedule_part_7_reset_helper_0001.cxx",
                "schedule_part_7_reset_helper_0002.cxx",
            ])
            emitted_calls = []
            for helper in helpers:
                text = helper.read_text()
                helper_calls = [line.strip() for line in text.splitlines() if ".rst_tick" in line]
                self.assertLessEqual(len(helper_calls), 2)
                emitted_calls.extend(helper_calls)
            self.assertEqual(emitted_calls, calls)

            manifest = (Path(temp_dir) / "schedule_part_7_reset_helpers.mk").read_text()
            self.assertIn("SCHEDULE_PART_7_RESET_HELPER_COUNT := 3", manifest)
            self.assertIn(
                "$(B_SIM_BUILD_DIR)/schedule_part_7_reset_helper_0002.cxx",
                manifest,
            )
            self.assertIn(
                "$(B_SIM_BUILD_DIR)/schedule_part_7_reset_helper_0002.o",
                manifest,
            )

    def test_compiled_fixture_evaluates_guard_once_and_preserves_call_behavior(self):
        calls = [
            f"INST_top.reset_{index}.rst_tick_clk((tUInt8)1u);"
            for index in range(3)
        ]
        header = textwrap.dedent(
            """\
            #pragma once
            #include <vector>
            using tUInt8 = unsigned char;
            struct State {
              explicit State(bool initial_guard) : guard(initial_guard) {}
              bool guard;
              int guard_checks = 0;
              std::vector<int> events;
            };
            using tSimStateHdl = State*;
            inline bool do_reset_ticks(tSimStateHdl state) {
              ++state->guard_checks;
              return state->guard;
            }
            struct Reset {
              State *state;
              int id;
              void rst_tick_clk(tUInt8) {
                state->events.push_back(id);
                state->guard = false;
              }
            };
            struct MOD_Fixture {
              explicit MOD_Fixture(State *state)
                : state(state), reset_0{state, 0}, reset_1{state, 1}, reset_2{state, 2} {}
              void before() { state->events.push_back(10); }
              void after() { state->events.push_back(20); }
              State *state;
              Reset reset_0;
              Reset reset_1;
              Reset reset_2;
            };
            struct ScheduleLocals {};
            """
        )
        harness = textwrap.dedent(
            """\
            #include "fixture.h"
            void schedule_part_7(tSimStateHdl, MOD_Fixture&, ScheduleLocals&);
            int main() {
              ScheduleLocals locals;
              State enabled{true};
              MOD_Fixture enabled_top(&enabled);
              schedule_part_7(&enabled, enabled_top, locals);
              if (enabled.guard_checks != 1 || enabled.events != std::vector<int>({10, 0, 1, 2, 20})) return 1;

              State disabled{false};
              MOD_Fixture disabled_top(&disabled);
              schedule_part_7(&disabled, disabled_top, locals);
              if (disabled.guard_checks != 1 || disabled.events != std::vector<int>({10, 20})) return 2;
              return 0;
            }
            """
        )
        with tempfile.TemporaryDirectory() as temp_dir:
            directory = Path(temp_dir)
            source_path = directory / "schedule_part_7.cxx"
            source_path.write_text(fixture_source(calls))
            (directory / "fixture.h").write_text(header)
            (directory / "main.cxx").write_text(harness)

            result = self.run_tool(source_path)
            self.assertEqual(result.returncode, 0, result.stderr)

            executable = directory / "fixture"
            compile_result = subprocess.run(
                [
                    "c++",
                    "-std=c++11",
                    "-I",
                    str(directory),
                    str(source_path),
                    *map(str, sorted(directory.glob("schedule_part_7_reset_helper_*.cxx"))),
                    str(directory / "main.cxx"),
                    "-o",
                    str(executable),
                ],
                text=True,
                capture_output=True,
            )
            self.assertEqual(compile_result.returncode, 0, compile_result.stderr)
            run_result = subprocess.run([str(executable)], capture_output=True, text=True)
            self.assertEqual(run_result.returncode, 0, run_result.stderr)

    def test_rejects_unexpected_statements_declarations_and_nesting_without_mutation(self):
        invalid_bodies = [
            ["int local = 0;"],
            ["INST_top.not_a_reset_call();"],
            ["if (INST_top.condition) {", "INST_top.reset_0.rst_tick_clk((tUInt8)1u);", "}"],
        ]
        with tempfile.TemporaryDirectory() as temp_dir:
            directory = Path(temp_dir)
            for index, body in enumerate(invalid_bodies):
                case_dir = directory / str(index)
                case_dir.mkdir()
                source_path = case_dir / "schedule_part_7.cxx"
                original = fixture_source(body)
                source_path.write_text(original)

                result = self.run_tool(source_path)

                self.assertNotEqual(result.returncode, 0)
                self.assertEqual(source_path.read_text(), original)
                self.assertFalse(list(case_dir.glob("*reset_helper*")))
                self.assertFalse(source_path.with_suffix(source_path.suffix + ".reset_helpers.orig").exists())

    def test_rerun_refuses_without_changing_any_output(self):
        calls = ["INST_top.reset_0.rst_tick_clk((tUInt8)1u);"]
        with tempfile.TemporaryDirectory() as temp_dir:
            directory = Path(temp_dir)
            source_path = directory / "schedule_part_7.cxx"
            source_path.write_text(fixture_source(calls))
            first = self.run_tool(source_path)
            self.assertEqual(first.returncode, 0, first.stderr)
            snapshots = {path.name: path.read_bytes() for path in directory.iterdir()}

            second = self.run_tool(source_path)

            self.assertNotEqual(second.returncode, 0)
            self.assertIn("already transformed", second.stderr)
            self.assertEqual(
                {path.name: path.read_bytes() for path in directory.iterdir()},
                snapshots,
            )


if __name__ == "__main__":
    unittest.main()
