#!/usr/bin/env bash
# Hold both CPU packages at one power level. The coolers are rated for 205 W. The firmware default lets
# a package draw about 240 W for most of a minute after idle, and this machine freezes at its thermal limit.
set -euo pipefail
export LC_ALL=C

root=/sys/class/powercap
rating=205
default=${Z8_CPU_POWER_WATTS:-165}

usage() {
    cat >&2 <<EOF
Usage: sudo bash $0 [WATTS]   Set the long-term and short-term limit of every package (default $default, at most $rating)
       bash $0 show           Print the current limits
       bash $0 check          Succeed only if no package may burst above its long-term limit or above $rating W
EOF
    exit 2
}

# Print "zone<TAB>name" for each CPU package; subzones such as intel-rapl:0:0 (DRAM) are left alone.
packages() {
    local zone
    for zone in "$root"/intel-rapl:*; do
        [[ -r "$zone/name" && ${zone##*/} != *:*:* && $(<"$zone/name") == package-* ]] || continue
        printf '%s\t%s\n' "$zone" "$(<"$zone/name")"
    done
}

# Print the path prefix of the constraint called $2 (long_term or short_term) in zone $1.
constraint() {
    local name
    for name in "$1"/constraint_*_name; do
        if [[ -r "$name" && $(<"$name") == "$2" ]]; then
            printf '%s\n' "${name%_name}"
            return
        fi
    done
    echo "$1 has no $2 constraint." >&2
    return 1
}

watts() { awk -v uw="$1" 'BEGIN { printf "%.1f", uw / 1000000 }'; }

show() {
    local zone name long short found=0
    while IFS=$'\t' read -r zone name; do
        found=1
        long=$(constraint "$zone" long_term)
        short=$(constraint "$zone" short_term)
        printf '%s: long-term %s W over %s s, short-term %s W\n' "$name" \
            "$(watts "$(<"${long}_power_limit_uw")")" "$(watts "$(<"${long}_time_window_us")")" \
            "$(watts "$(<"${short}_power_limit_uw")")"
    done < <(packages)
    (( found )) || { echo "No CPU package under $root. Load the driver with: sudo modprobe intel_rapl_msr" >&2; return 2; }
}

check() {
    local zone name long short status=0 found=0
    while IFS=$'\t' read -r zone name; do
        found=1
        long=$(<"$(constraint "$zone" long_term)_power_limit_uw")
        short=$(<"$(constraint "$zone" short_term)_power_limit_uw")
        if (( short > long || long > rating * 1000000 )); then
            printf '%s may draw %s W in bursts and %s W sustained; the coolers are rated for %s W.\n' \
                "$name" "$(watts "$short")" "$(watts "$long")" "$rating" >&2
            status=1
        fi
    done < <(packages)
    (( found )) || { echo "No CPU package under $root. Load the driver with: sudo modprobe intel_rapl_msr" >&2; return 2; }
    (( status == 0 )) || echo "Cap them first: bash host/run-step.sh t1-power-limit" >&2
    return "$status"
}

apply() {
    local limit=$1 zone name kind file found=0
    if [[ ! $limit =~ ^[1-9][0-9]{2}$ ]] || (( limit < 100 || limit > rating )); then
        echo "Choose a whole number of watts from 100 to $rating." >&2
        return 2
    fi
    if [[ ! -d "$root/intel-rapl:0" ]]; then modprobe intel_rapl_msr 2>/dev/null || true; fi
    while IFS=$'\t' read -r zone name; do
        found=1
        # Lower the burst limit together with the sustained one: equal limits leave no burst.
        for kind in short_term long_term; do
            file=$(constraint "$zone" "$kind")_power_limit_uw
            printf '%s\n' "$((limit * 1000000))" > "$file"
            [[ $(<"$file") == "$((limit * 1000000))" ]] ||
                { echo "$name kept $(watts "$(<"$file")") W as its $kind limit; the firmware may have locked it." >&2; return 1; }
        done
    done < <(packages)
    (( found )) || { echo "No CPU package under $root. Load the driver with: sudo modprobe intel_rapl_msr" >&2; return 2; }
    show
}

case ${1-$default} in
    show) [[ $# == 1 ]] || usage; show ;;
    check) [[ $# == 1 ]] || usage; check ;;
    -h|--help) usage ;;
    *) (( $# <= 1 )) || usage; apply "${1-$default}" ;;
esac
