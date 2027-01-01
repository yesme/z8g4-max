#!/usr/bin/env bash
# The all-reduce that z8-kit/inference/maya-mesh-allreduce.patch adds to Maya, run without a GPU: the header with
# what a GPU thread does is taken out of the patch, and host threads run it in place of the cards.
set -euo pipefail
cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.."

patch=$PWD/z8-kit/inference/maya-mesh-allreduce.patch
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

(cd "$work" && git apply --include=src/ds4/ds4_mesh_ar.cuh "$patch")
[[ -s "$work/src/ds4/ds4_mesh_ar.cuh" ]] || { echo 'The patch did not give the header.'; exit 1; }
g++ -std=c++17 -O2 -Wall -Wextra -Werror -pthread -I "$work/src/ds4" tests/mesh-allreduce.cpp -o "$work/mesh-allreduce"
"$work/mesh-allreduce"
