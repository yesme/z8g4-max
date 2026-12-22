#!/usr/bin/env python3
"""Reclaim idle pages from one DDR4 node and show which node receives them.

Run as root in a cgroup of its own, bound to that node; see t3-kmem in run-step.sh.
"""
import os
import sys
import time
from pathlib import Path

NODES = Path("/sys/devices/system/node")
REQUEST_MIB = 256


def anon_mib(numa_stat):
    line = next(line for line in numa_stat.splitlines() if line.startswith("anon "))
    return {int(node[1:]): int(size) >> 20 for node, size in (field.split("=") for field in line.split()[1:])}


def nearest_slow_node(source, distances, cpulists):
    slow = [node for node, cpus in cpulists.items() if not cpus.strip()]
    if not slow:
        sys.exit("No memory node without CPUs. Is the kmem service active?")
    return min(slow, key=lambda node: distances[node])


def verdict(before, after, source, target, swap):
    left = before.get(source, 0) - after.get(source, 0)
    arrived = after.get(target, 0) - before.get(target, 0)
    good = left >= REQUEST_MIB // 2 and arrived >= REQUEST_MIB // 2 and swap == 0
    return good, f"node {source} gave up {left} MiB, node {target} received {arrived} MiB, swap {swap} MiB"


def main():
    source = int(sys.argv[1])
    online = sorted(int(path.name[4:]) for path in NODES.glob("node[0-9]*"))
    distances = dict(zip(online, map(int, (NODES / f"node{source}/distance").read_text().split())))
    target = nearest_slow_node(source, distances, {node: (NODES / f"node{node}/cpulist").read_text() for node in online})
    cgroup = Path("/sys/fs/cgroup") / Path("/proc/self/cgroup").read_text().strip().split("::", 1)[1].lstrip("/")

    pages = bytearray(1 << 30)
    for offset in range(0, len(pages), os.sysconf("SC_PAGE_SIZE")):
        pages[offset] = 1
    time.sleep(2)
    before = anon_mib((cgroup / "memory.numa_stat").read_text())
    try:
        # A plain write: buffered output would repeat the request after a short reclaim.
        reclaim = os.open(cgroup / "memory.reclaim", os.O_WRONLY)
        os.write(reclaim, f"{REQUEST_MIB}M swappiness=max".encode())
    except BlockingIOError:
        print("The kernel reclaimed less than requested; the counts below decide.")
    after = anon_mib((cgroup / "memory.numa_stat").read_text())
    good, text = verdict(before, after, source, target, int((cgroup / "memory.swap.current").read_text()) >> 20)
    print(f"{'PASS' if good else 'FAIL'}: {text}")
    print(f"anon MiB per node before {before}, after {after}")
    return 0 if good else 1


if __name__ == "__main__":
    sys.exit(main())
