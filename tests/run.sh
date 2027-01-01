#!/usr/bin/env bash
set -euo pipefail
cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.."

shellcheck -x z8-kit/*/*.sh z8-kit/storage/z8-storage z8-kit/buildbarn/z8-buildbarn-check tests/*.sh
python3 -B tests/root-xfs.py
bash tests/storage.sh
bash tests/partition-optane.sh
bash tests/buildbarn-layout.sh
python3 -B tests/cold-layout.py
python3 -B tests/cold-scan.py
python3 -B tests/cold-health.py
python3 -B tests/cold-cas-smoke.py --help >/dev/null
python3 -B tests/cold-sequential-fill.py
python3 -B tests/scheduler-image.py
bash tests/cas-aging.sh
bash tests/buildbarn-jsonnet.sh
bash tests/pmem.sh
bash tests/numa-report.sh
bash tests/serve-llama.sh
python3 tests/cpu-layout.py
bash tests/cpu-power-limit.sh
python3 -B tests/inference-probe.py
python3 -B tests/macos-launch-agents.py
python3 -B tests/run-step.py
bash tests/mesh-allreduce.sh
python3 -B tests/pmem-demotion-check.py
python3 -B tests/recovery-backup.py
