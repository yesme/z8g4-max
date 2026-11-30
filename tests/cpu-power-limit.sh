#!/usr/bin/env bash
set -euo pipefail

tmp=$(mktemp -d)
trap 'rm -r -- "$tmp"' EXIT
# Only the disposable copy of the script knows the fixture path.
sed -e "s@/sys/class/powercap@$tmp/powercap@" z8-kit/host/cpu-power-limit.sh > "$tmp/limit.sh"
mkdir -p "$tmp/bin"
printf '#!/bin/sh\necho "modprobe $*" >> "%s/modprobe.log"\n' "$tmp" > "$tmp/bin/modprobe"
chmod +x "$tmp/bin/modprobe"
export PATH="$tmp/bin:$PATH"
limit() { bash "$tmp/limit.sh" "$@"; }

# The firmware state of this machine: 205 W sustained over 32 s, 266.5 W in bursts.
zone() {  # directory, name
    mkdir -p "$tmp/powercap/$1"
    echo "$2" > "$tmp/powercap/$1/name"
}
package() {  # directory, name
    zone "$1" "$2"
    (
        cd "$tmp/powercap/$1"
        echo long_term > constraint_0_name
        echo 205000000 > constraint_0_power_limit_uw
        echo 31981568 > constraint_0_time_window_us
        echo short_term > constraint_1_name
        echo 266500000 > constraint_1_power_limit_uw
        echo 999424 > constraint_1_time_window_us
    )
}
values() { cat "$tmp"/powercap/intel-rapl:[01]/constraint_[01]_power_limit_uw | xargs; }

# Without the driver nothing can be read or checked, and setting tries to load it once.
for action in show check; do
    if limit "$action" 2> "$tmp/err"; then exit 1; fi
    grep -q 'sudo modprobe intel_rapl_msr' "$tmp/err"
done
if limit 195 2> /dev/null; then exit 1; fi
[[ $(< "$tmp/modprobe.log") == 'modprobe intel_rapl_msr' ]]

package intel-rapl:0 package-0
package intel-rapl:1 package-1
# A DRAM subzone and an unrelated zone keep their own limits.
package intel-rapl:0:0 dram
package intel-rapl-mmio:0 package-0
echo 50000000 > "$tmp/powercap/intel-rapl:0:0/constraint_0_power_limit_uw"

[[ $(limit show) == "package-0: long-term 205.0 W over 32.0 s, short-term 266.5 W
package-1: long-term 205.0 W over 32.0 s, short-term 266.5 W" ]]
if limit check 2> "$tmp/err"; then exit 1; fi
[[ $(grep -c 'may draw 266.5 W in bursts and 205.0 W sustained' "$tmp/err") == 2 ]]
grep -q 'bash host/run-step.sh t1-power-limit' "$tmp/err"

# Values that are not a plain number of watts within the cooler rating change nothing.
for bad in 99 206 240 195.5 0195 abc -1 ''; do
    if limit "$bad" 2> /dev/null; then exit 1; fi
    [[ $(values) == '205000000 266500000 205000000 266500000' ]]
done
if limit 195 show 2> /dev/null; then exit 1; fi

# The default caps both limits of both packages at 190 W and leaves the windows and other zones alone.
output=$(limit)
[[ $output == "package-0: long-term 190.0 W over 32.0 s, short-term 190.0 W
package-1: long-term 190.0 W over 32.0 s, short-term 190.0 W" ]]
[[ $(values) == '190000000 190000000 190000000 190000000' ]]
# The installed settings file names the same level as the built-in default, and the unit can read it.
[[ $(grep -v '^#' z8-kit/host/z8-cpu-power.env.example) == 'Z8_CPU_POWER_WATTS=190' ]]
grep -qx 'EnvironmentFile=-/etc/z8-cpu-power.env' z8-kit/host/systemd/z8-cpu-power-limit.service
[[ $(< "$tmp/powercap/intel-rapl:0:0/constraint_0_power_limit_uw") == 50000000 ]]
[[ $(< "$tmp/powercap/intel-rapl-mmio:0/constraint_1_power_limit_uw") == 266500000 ]]
[[ $(cat "$tmp"/powercap/intel-rapl:[01]/constraint_0_time_window_us | xargs) == '31981568 31981568' ]]
limit check
[[ $(wc -l < "$tmp/modprobe.log") == 1 ]]

limit 205 > /dev/null && limit check
[[ $(Z8_CPU_POWER_WATTS=180 limit | head -n 1) == 'package-0: long-term 180.0 W over 32.0 s, short-term 180.0 W' ]]

# A burst limit that crept back up on one package fails the check and names that package.
echo 240000000 > "$tmp/powercap/intel-rapl:1/constraint_1_power_limit_uw"
if limit check 2> "$tmp/err"; then exit 1; fi
[[ $(grep -c 'may draw' "$tmp/err") == 1 ]] && grep -q '^package-1 may draw 240.0 W in bursts' "$tmp/err"
# So does a sustained limit above the rating, even without a burst.
echo 230000000 | tee "$tmp"/powercap/intel-rapl:1/constraint_[01]_power_limit_uw > /dev/null
if limit check 2> /dev/null; then exit 1; fi

# A limit the firmware refuses to change is reported instead of being taken as set.
rm "$tmp/powercap/intel-rapl:1/constraint_1_power_limit_uw"
ln -s /dev/null "$tmp/powercap/intel-rapl:1/constraint_1_power_limit_uw"
if limit 195 2> "$tmp/err" > /dev/null; then exit 1; fi
grep -q 'package-1 kept .* W as its short_term limit; the firmware may have locked it' "$tmp/err"
echo 'CPU power limit tests passed.'
