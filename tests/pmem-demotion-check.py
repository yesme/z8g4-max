#!/usr/bin/env python3
"""The demotion check must name the nearest slow node and judge both ends of the move."""
import runpy
import subprocess
import sys
import tempfile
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

# The whole check against a stand-in for sysfs and the cgroup, whose reclaim moves the pages.
with tempfile.TemporaryDirectory() as tmp:
    root = Path(tmp)
    for node, (cpulist, distance) in enumerate((("0-25", "10 21 17 28"), ("26-51", "21 10 28 17"), ("", "17 28 10 28"), ("", "28 17 28 10"))):
        (root / f"nodes/node{node}").mkdir(parents=True)
        (root / f"nodes/node{node}/cpulist").write_text(cpulist + "\n")
        (root / f"nodes/node{node}/distance").write_text(distance + "\n")
    cgroup = root / "cgroup/system.slice/test.service"
    cgroup.mkdir(parents=True)
    (root / "self").write_text("0::/system.slice/test.service\n")
    (cgroup / "memory.swap.current").write_text("0\n")
    (cgroup / "memory.reclaim").touch()
    (cgroup / "memory.numa_stat").write_text(f"anon N0=0 N1={1 << 30} N2=0 N3=0\n")
    source = (Path(__file__).parents[1] / "z8-kit/host/pmem-demotion-check.py").read_text()
    for old, new in (("/sys/devices/system/node", f"{root}/nodes"), ("/sys/fs/cgroup", f"{root}/cgroup"),
                     ("/proc/self/cgroup", f"{root}/self"), ("1 << 30", "1 << 20"), ("time.sleep(2)", "pass")):
        assert old in source, old
        source = source.replace(old, new)
    # O_WRONLY on a regular file stands in for the kernel; the counts change after the request.
    moved = f"anon N0=0 N1={768 << 20} N2=0 N3={256 << 20}\n"
    source = source.replace("os.write(reclaim,", f"(cgroup / 'memory.numa_stat').write_text({moved!r}); os.write(reclaim,")
    (root / "check.py").write_text(source)
    result = subprocess.run([sys.executable, str(root / "check.py"), "1"], text=True, capture_output=True)
    assert result.returncode == 0, result.stdout + result.stderr
    assert result.stdout.startswith("PASS: node 1 gave up 256 MiB, node 3 received 256 MiB, swap 0 MiB"), result.stdout
    assert (cgroup / "memory.reclaim").read_text() == "256M swappiness=max"
print("Demotion check tests passed.")
