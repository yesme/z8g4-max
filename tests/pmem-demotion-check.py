#!/usr/bin/env python3
"""The demotion check must name the nearest slow node and judge both ends of the move."""
import runpy
from pathlib import Path

check = runpy.run_path(str(Path(__file__).parents[1] / "z8-kit/host/pmem-demotion-check.py"))
stat = "anon N0=1077936128 N1=0 N2=1048576 N3=0\nfile N0=0 N1=0 N2=0 N3=0\npgdemote_proactive N0=1 N1=0 N2=0 N3=0\n"
before = check["anon_mib"](stat)
assert before == {0: 1028, 1: 0, 2: 1, 3: 0}
cpus = {0: "0-25,52-77\n", 1: "26-51,78-103\n", 2: "\n", 3: "\n"}
assert check["nearest_slow_node"](0, {0: 10, 1: 21, 2: 17, 3: 28}, cpus) == 2
assert check["nearest_slow_node"](1, {0: 21, 1: 10, 2: 28, 3: 17}, cpus) == 3
verdict = check["verdict"]
assert verdict(before, {0: 772, 1: 0, 2: 257, 3: 0}, 0, 2, 0)[0]
assert not verdict(before, {0: 772, 1: 0, 2: 1, 3: 256}, 0, 2, 0)[0], "The far node received the pages"
assert not verdict(before, {0: 772, 1: 0, 2: 257, 3: 0}, 0, 2, 10)[0], "Pages went to swap"
assert not verdict(before, before, 0, 2, 0)[0], "Nothing moved"
print("Demotion check tests passed.")
