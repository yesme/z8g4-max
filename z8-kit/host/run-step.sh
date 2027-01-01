#!/usr/bin/env bash
set -euo pipefail

usage() {
    cat <<'EOF'
Usage: bash host/run-step.sh STEP [ARGS...]

  t1-network                   Check Ethernet or transitional Wi-Fi, DNS and APT
  t1-cpu-prepare               Install microcode and CPU diagnostics before reboot
  t1-power-limit [WATTS]       Hold both CPU packages at WATTS, now and after every boot; without WATTS, at the saved level
  t1-cpu                       Run the 30-minute general CPU stress test
  t1-avx                       Run the VNNI preflight and the 30-minute AVX-512 stress test
  t1-avx-temperature           Stream per-core AVX temperature, frequency and power
  t2-memory                    Show memory, NUMA topology and ECC counters
  t2-temperature               Stream CPU temperature and throttle counts (Ctrl+C to stop)
  t2-ddr4 NODE0,NODE1          Run the two-hour 144 GiB DDR4 stress test
  t2-ddr4 NODE                Run the two-hour 70 GiB single-node diagnostic
  t3-tools                     Install the PMem tools, with ipmctl from the Ubuntu archive
  t3-before                    Record the PMem modules, regions and goal before the App Direct goal
  t3-fw-check                  Fetch HP's PMem image 5446 and ask every module whether it accepts it; writes nothing
  t3-fw-load [DIMM_ID,...]     Stage that image on the named modules, or on all; a power cycle activates it
  t3-goal                      Request App Direct on all PMem; it asks before it commits
  t3-after                     After the reboot, check that the goal took effect and list the regions
  t3-namespaces REGION REGION  Cut each socket's region into the model and the tier namespace
  t3-volume                    Make the model volume from the two empty fsdax namespaces and mount it
  t3-verify                    Write and read back 400 GiB on that volume and both tier namespaces, erasing the latter
  t3-persist                   After a power cycle, check the test file, delete it and let systemd mount the volume
  t3-kmem-setup                After t3-verify, turn both tier namespaces into slow memory from the next boot on
  t3-kmem                      After that boot, check the slow memory, page demotion on each socket and the timing
  t3-kmem-stress               Stress 128 GiB on each slow node for two hours
  t3-pmem                      Collect PMem inventory and run built-in diagnostics
  t4-inventory                 Capture the complete host baseline
  t4-nvme                      List the NVMe drives with their PCIe links, firmware and health
  t4-nvme-read                 Read both P4618 halves and the D4800X for five minutes each
  t4-hdd-status [BY_ID...]      Print the SMART reports of the seven HC620 drives and a self-test summary
  t4-hdd-start [BY_ID...]       Start background Extended SMART tests on those drives; without BY_ID, on the seven found
  t5-cuda-build                Build the CUDA test utilities on the SanDisk system
  t5-gpu-burn [GPU-UUID,...]    Burn one or two V100s for 15 min, or four for 60 min; without UUIDs, all connected
  t5-pinned [NODE0,NODE1 GPU-UUID,...]   Run interleaved DDR4 H-to-D on four V100s, by default from nodes 0,1
  i1-prepare                   With the FIT and the Ventoy disk plugged in, write the filled autoinstall.yaml and this kit to Ventoy
  i1-install                   In the Live session, run from Ventoy: install mdadm, check the imported file and release the installer
  i1-setup                     After the first boot, install the base packages, set the mount options and rebuild the initramfs
  i1-boot                      Collect FIT, md, XFS and Dracut boot evidence
  i1-recovery                  With Ventoy attached: Live system, GRUB entry and first metadata backup on the FIT
  i2-xrdp                      Set up a separate remote Xfce desktop on port 3389
  i2-remote                    Check active networking and local SSH/xrdp listeners
  i3-sunshine                  Set up Sunshine, which streams the desktop on the P1000 to Moonlight
  i3-cuda [GPU-UUID,...]        Run P2P and all-reduce on the four V100s (also used at T5)
  i4-pmem                      Take over the PMem that T3 set up: model volume now, slow memory from the next boot on
  i4-disks                     Erase the D4800X and the seven HC620: partitions, dm-zoned pairs, ZFS pool and cold slices
  i4-status                    Collect pool, cold slices and boot journal, including failed units
  i4-cold-aging LOG_DIRECTORY  Test four empty cold disks with 72 GiB each and three overwrites
  i4-cold-interleaved LOG_DIRECTORY  Compare serial and 24-way overwrites of the same seeded windows, including reclaim
  i5-setup                     Install Docker and Buildbarn, split the CPUs, and start the cache and the Linux worker
  i5-buck2                     Install Buck2 and build a small program on the worker, then once more from the cache
  i5-cold-watermark           Watch cold cache watermarks; Ctrl+C prints the minima (also used at I7)
  i5-worker tiered|xfs         Inspect the selected Buildbarn runner and CPU assignment
  i6-maya-setup                Install CUDA 12 and Maya, build its DeepSeek engine, download 1214 Maya-M (338 GB)
  i6-maya-bench                Run Maya's own speed test on the four V100s and show where the model's memory lies
  i6-maya-calibrate            Let Maya try its card groupings and CPU thread counts and keep the fastest
  i6-maya-load [SLOTS...]      15 minutes of four scripted agents on 4 request slots, then on 4 that keep conversations (4k)
  i6-maya-read ['SETTINGS'...] Speed test with each set of Maya's settings for reading prompts on cards in relay, then the load test with the fastest
  i6-maya-layout [LAYOUT...]   Speed test of ways to share the work between the cards, with the engine's account of a prompt's time
                               pipeline pipeline-direct together together-direct mesh-push mesh-pull; a mesh layout also with -flow, -one
  i6-maya-mesh [on|off]        Put the patch for an all-reduce between every pair of cards into Maya, or take it out, and compile
  i6-crash-report              After a freeze: the kernel's last lines before it, the cards now, and the layout run that was cut short
  i6-nvlink                    Every V100 reads rows straight from the other cards' memory, then stores rows into it, all at once, each sum checked
  i6-maya-all                  Setup, speed test, calibration, speed test and the load test in one go; a lost connection does not stop it
  i6-probe [PROBE_ARGS...]      Run the inference probe and print GPU/error evidence
  i7-snapshot [PID]            Capture NUMA, memory, CPU and hardware counter evidence

Default logs: ~/z8-burnin/steps. Override the directory with Z8_LOG_DIR.
The stress steps end their load when a CPU package reaches its stop line (87 °C here). Z8_THERMAL_GATE=off disables that.
Z8_POWER_CHECK=off lets a stress step start although the CPU packages may burst above the cooler rating.
EOF
}

fail() {
    printf "%s\n" "$*" >&2
    exit 2
}

kernel_events() {
    sudo journalctl -k -b --no-pager -g 'mce|MCE|EDAC|thermal|throttl|Xid|AER' || true
}

ras() {
    local status=0
    sudo ras-mc-ctl --status || true
    sudo ras-mc-ctl --errors || status=$?
    sudo ras-mc-ctl --error-count || printf "ECC counters unavailable; check EDAC and the kernel log.\n"
    return "$status"
}

# One "label<TAB>temperature<TAB>stop line" row per CPU package, in whole degrees Celsius. The stop line
# is 6 °C below the critical temperature: 87 °C on this machine, which freezes at 93 °C.
package_temperatures() {
    local label sensor input crit
    for label in /sys/class/hwmon/hwmon*/temp*_label; do
        [[ -r "$label" && $(<"$label") == Package\ id\ * ]] || continue
        sensor=${label%_label}
        read -r input < "${sensor}_input" || continue
        read -r crit < "${sensor}_crit" || continue
        [[ $input =~ ^[0-9]+$ && $crit =~ ^[1-9][0-9]*$ ]] || continue
        printf '%s\t%s\t%s\n' "$(<"$label")" "$((input / 1000))" "$(((crit - 6000) / 1000))"
    done
}

# This machine freezes when a package reaches its critical temperature; it does not throttle. Sample the
# packages every second under load. At the stop line, end the load of shell $2 once, and keep sampling
# until the caller ends this job, so that the log shows how far the temperature went. $1 collects the
# samples, and "$1.stop" the reading that ended the load.
thermal_watchdog() {
    local samples=$1 parent=$2 readings label temperature stop pid
    set +x
    while sleep 1; do
        readings=$(package_temperatures)
        [[ -n "$readings" ]] || continue
        printf '%s\n' "$readings" >> "$samples"
        [[ ! -e "$samples.stop" ]] || continue
        while IFS=$'\t' read -r label temperature stop; do
            (( temperature >= stop )) || continue
            printf '%s reached %s °C, stop line %s °C' "$label" "$temperature" "$stop" > "$samples.stop"
            for pid in $(pgrep -P "$parent"); do
                if [[ $pid != "$BASHPID" ]]; then kill -TERM "$pid" 2>/dev/null || true; fi
            done
            break
        done <<< "$readings"
    done
}

# Every online package needs a reading before the load starts, or the watchdog could not protect it.
thermal_readings() {
    local package missing=0 readings
    readings=$(package_temperatures)
    while read -r package; do
        if ! grep -q "^Package id $package"$'\t' <<< "$readings"; then
            echo "Stress skipped: no temperature reading for Package id $package." >&2
            missing=1
        fi
    done < <(LC_ALL=C lscpu --online --parse=SOCKET | awk '/^[0-9]+$/' | sort -nu)
    (( !missing )) || echo 'Load the sensor driver with: sudo modprobe coretemp. Z8_THERMAL_GATE=off runs without the automatic stop.' >&2
    return "$missing"
}

# Mount the fsdax volume on the namespaces with UUIDs $1 and $2, now and at every boot.
install_model_volume() {
    sed -e "s/^Z8_PMEM_FS0=.*/Z8_PMEM_FS0=$1/" -e "s/^Z8_PMEM_FS1=.*/Z8_PMEM_FS1=$2/" \
        host/pmem-model.env.example > "$HOME/z8-burnin/pmem-model.env"
    sudo install -d -m 0755 /etc/z8-storage /srv/pmem-model
    sudo install -m 0600 "$HOME/z8-burnin/pmem-model.env" /etc/z8-storage/
    sudo install -m 0755 host/pmem-dax-stripe.sh host/pmem-device-wait.sh /usr/local/sbin/
    sudo install -m 0644 host/systemd/z8-pmem-model.service /etc/systemd/system/
    sudo systemctl daemon-reload
    sudo systemctl enable --now z8-pmem-model.service
}

# Turn the devdax namespaces with UUIDs $1 and $2 into slow memory from the next boot on.
install_slow_memory() {
    grep -x CONFIG_MHP_MEMMAP_ON_MEMORY=y "/boot/config-$(uname -r)" ||
        fail 'This kernel cannot keep the page descriptors of the slow memory on PMem.'
    sed -e "s/^Z8_DAX0_UUID=.*/Z8_DAX0_UUID=$1/" -e "s/^Z8_DAX1_UUID=.*/Z8_DAX1_UUID=$2/" \
        host/pmem-kmem.env.example > "$HOME/z8-burnin/pmem-kmem.env"
    sudo install -d -m 0755 /etc/z8-storage /etc/default/grub.d
    sudo install -m 0600 "$HOME/z8-burnin/pmem-kmem.env" /etc/z8-storage/
    sudo install -m 0755 host/pmem-kmem.sh host/pmem-device-wait.sh /usr/local/sbin/
    sudo install -m 0644 host/systemd/z8-pmem-kmem.service /etc/systemd/system/
    sudo install -m 0644 host/90-z8-tiering.conf.example /etc/sysctl.d/90-z8-tiering.conf
    sudo install -m 0644 host/60-z8-pmem.cfg.example /etc/default/grub.d/60-z8-pmem.cfg
    sudo update-grub
    sudo systemctl daemon-reload
    # Not --now: the conversion needs the boot parameters above.
    sudo systemctl enable z8-pmem-kmem.service
}

# Ventoy's second partition carries this label; the first one holds the ISO files.
ventoy_disk() {
    local -a found=()
    mapfile -t found < <(lsblk -nro PKNAME,LABEL | awk '$2 == "VTOYEFI" { print "/dev/" $1 }')
    [[ ${#found[@]} == 1 ]] || fail "Expected one Ventoy disk, found ${#found[@]}."
    printf '%s\n' "${found[0]}"
}

# Print where the first partition of Ventoy disk $1 is mounted, and mount it if it is not.
ventoy_mount() {
    local data mount
    data=$(lsblk -nro PATH,PARTN "$1" | awk '$2 == 1 { print $1 }')
    [[ -b "$data" ]] || fail "Cannot find the first partition of $1."
    mount=$(findmnt -nro TARGET --source "$data" | head -n 1 || true)
    if [[ -z "$mount" ]]; then
        mount=/mnt/z8-ventoy
        # set -e does not reach into a command substitution.
        { sudo install -d "$mount" && sudo mount -o "uid=$(id -u),gid=$(id -g),umask=077" "$data" "$mount"; } ||
            fail "Cannot mount $data."
    fi
    printf '%b\n' "$mount"
}

# Print /etc/fstab with the options, dump and pass fields that host/fstab-boot.example gives the boot file
# systems. Their devices and every other line stay as the installer wrote them.
boot_fstab() {
    awk '
        NR == FNR { if ($1 ~ /^UUID=/) { fields[$2] = $3 " " $4 " " $5 " " $6; wanted++ }; next }
        /^[[:space:]]*#/ || !($2 in fields) { print; next }
        { print $1, $2, fields[$2]; found[$2]++ }
        END { for (path in fields) if (found[path] != 1) exit 1; if (wanted != 3) exit 1 }
    ' host/fstab-boot.example /etc/fstab
}

# Hold the CPU packages at one power level, now and after every boot. Without a level the saved one is
# applied again, or the kit default on a system that has none saved.
hold_cpu_power() {
    local settings=/etc/z8-cpu-power.env saved
    if (( $# == 0 )) && [[ -r "$settings" ]]; then
        saved=$(sed -n 's/^Z8_CPU_POWER_WATTS=//p' "$settings" | tail -n 1)
        if [[ -n "$saved" ]]; then set -- "$saved"; fi
    fi
    # This checks the level and applies it at once.
    sudo bash host/cpu-power-limit.sh "$@"
    sudo install -Dm0755 host/cpu-power-limit.sh /usr/local/libexec/z8-cpu-power-limit
    sudo install -m 0644 host/systemd/z8-cpu-power-limit.service /etc/systemd/system/z8-cpu-power-limit.service
    if (( $# == 1 )); then
        sed "s/^Z8_CPU_POWER_WATTS=.*/Z8_CPU_POWER_WATTS=$1/" host/z8-cpu-power.env.example | sudo tee "$settings" > /dev/null
    elif [[ ! -e "$settings" ]]; then
        sudo install -m 0644 host/z8-cpu-power.env.example "$settings"
    fi
    sudo systemctl daemon-reload
    # The level is already applied. Restarting the unit would also restart the services that require it.
    sudo systemctl enable z8-cpu-power-limit.service
    bash host/cpu-power-limit.sh show
}

# A long load outlasts the credentials that sudo caches. Without them the RAS queries after the load wait
# for a password that nobody is there to type, and the step ends as a failure.
keep_sudo() {
    set +x
    while sleep 60; do sudo -n -v 2>/dev/null || true; done
}

# Should the machine lock up as it did on 2027-01-01, the kernel restarts it after half a minute in place of staying
# dead. A freeze that the kernel does not notice still needs the power button. lockup_restart_off puts the settings
# back, and so does a restart.
lockup_settings=
lockup_restart_on() {
    lockup_settings=$(sysctl -n kernel.hardlockup_panic kernel.softlockup_panic kernel.panic | paste -sd' ' || true)
    sudo sysctl -w kernel.hardlockup_panic=1 kernel.softlockup_panic=1 kernel.panic=30 ||
        echo 'The kernel did not take the lockup settings: after a freeze the machine needs the power button.'
}
lockup_restart_off() {
    local -a old
    read -r -a old <<< "$lockup_settings"
    if (( ${#old[@]} == 3 )); then
        sudo sysctl -w "kernel.hardlockup_panic=${old[0]}" "kernel.softlockup_panic=${old[1]}" "kernel.panic=${old[2]}" || true
    fi
}

# Waits until the Maya server started as process $1 answers a short request at $2, for half an hour at most.
maya_ready() (
    set +x
    for (( tries = 0; tries < 360; tries++ )); do
        kill -0 "$1" 2>/dev/null || exit 1
        if id=$(curl -fsS -m 10 "$2/v1/models" 2>/dev/null | jq -er '.data[0].id') &&
            curl -fsS -m 900 -o /dev/null -H 'Content-Type: application/json' -d "$(jq -nc --arg model "$id" \
                '{model: $model, messages: [{role: "user", content: "Say hi."}], max_tokens: 8}')" "$2/v1/chat/completions"; then
            exit 0
        fi
        sleep 5
    done
    exit 1
)

# The same for a step without a stress load, until the shell of that step ends.
hold_sudo() {
    keep_sudo > /dev/null 2>&1 &
    sudo_keeper=$!
    trap 'kill "$sudo_keeper" 2> /dev/null || true' EXIT
}

stress_with_ras() {
    # The watchdog ends the children of this shell; inside a background job BASHPID would be its own.
    local result=0 interrupted=0 samples='' watchdog='' keeper shell=$BASHPID
    # At the firmware default a package draws about 240 W for most of a minute after idle. The coolers
    # are rated for 205 W, and this machine freezes when a package reaches its thermal limit.
    if [[ ${Z8_POWER_CHECK:-on} != off ]]; then bash host/cpu-power-limit.sh check; fi
    if [[ ${Z8_THERMAL_GATE:-on} != off ]]; then
        thermal_readings
        samples=$(mktemp)
    fi
    sudo systemctl enable --now rasdaemon
    printf '\n[RAS before stress]\n'
    ras
    # Keep collecting evidence when the terminal interrupts the load.
    trap 'interrupted=1' INT
    if [[ -n "$samples" ]]; then
        thermal_watchdog "$samples" "$shell" &
        watchdog=$!
    fi
    # Away from the log pipe, so that a sleep left behind does not hold the step open.
    keep_sudo > /dev/null 2>&1 &
    keeper=$!
    "$@" || result=$?
    trap - INT
    kill "$keeper" 2>/dev/null || true
    wait "$keeper" 2>/dev/null || true
    if [[ -n "$watchdog" ]]; then
        kill "$watchdog" 2>/dev/null || true
        wait "$watchdog" 2>/dev/null || true
        printf '\n[Peak package temperature under load]\n'
        awk -F'\t' '{ if (!($1 in peak) || $2 > peak[$1]) peak[$1] = $2; stop[$1] = $3 }
            END { for (label in peak) printf "%s: peak %s °C, stop line %s °C\n", label, peak[label], stop[label] }' \
            "$samples" | sort
        # The last minute shows whether the temperature had settled, and how it moved around a stop.
        printf '\n[Last package readings in °C, one second apart]\n'
        awk -F'\t' '{ count[$1]++; reading[$1, count[$1]] = $2 }
            END { for (label in count) {
                      printf "%s:", label
                      for (i = count[label] > 60 ? count[label] - 59 : 1; i <= count[label]; i++) printf " %s", reading[label, i]
                      printf "\n" } }' "$samples" | sort
        if [[ -s "$samples.stop" ]]; then
            printf 'Stopped the load: %s. Check the fan setting, the power limit and the coolers.\n' "$(<"$samples.stop")" >&2
            result=1
        fi
        rm -f -- "$samples" "$samples.stop"
    fi
    if (( interrupted )); then result=130; fi
    printf '\n[RAS after stress]\n'
    if ! ras && (( result == 0 )); then result=1; fi
    kernel_events
    return "$result"
}

gpu_snapshot() {
    nvidia-smi -q -d ECC,POWER,TEMPERATURE,PAGE_RETIREMENT
    nvidia-smi --query-gpu=uuid,pci.bus_id,pcie.link.gen.current,pcie.link.width.current --format=csv
}

all_v100s() {
    nvidia-smi --query-gpu=name,uuid --format=csv,noheader | sed -n 's/^.*V100.*, //p' | paste -sd,
}

# The link of a device and of each port above it. This firmware keeps PCIe error reporting to itself, so
# the kernel's error counters stay at zero; the status flags in the devices are set all the same.
pcie_path() {
    local device
    device=$(readlink -f -- "$1")
    while [[ -r "$device/current_link_width" ]]; do
        printf '  %s  %s x%s (max x%s), %s\n' "${device##*/}" "$(<"$device/current_link_speed")" \
            "$(<"$device/current_link_width")" "$(<"$device/max_link_width")" \
            "$(sudo lspci -s "${device##*/}" -vv | awk '
                $1 == "CESta:" { found = 1; for (i = 2; i <= 6; i++) if (sub(/\+$/, "", $i)) flags = flags " " $i }
                END { print !found ? "error flags unavailable" : flags ? "error flags:" flags : "no error flags" }')"
        device=${device%/*}
    done
}

# GPU Burn's control process ends the load, but its workers keep the GPUs busy when that process dies, or
# hangs because the terminal takes no more output. This ends them in both cases, after $1 seconds at the
# latest, and also when the step's shell $2 is gone. It prints the reason if it had to step in.
burn_guard() {
    local limit=$1 shell=$2 program=$3 began=$SECONDS control='' reason='the step ended'
    set +x
    trap '' INT HUP
    while kill -0 "$shell"; do
        if (( SECONDS - began >= limit )); then reason="it was still running after $limit s"; break; fi
        [[ -n "$control" ]] || control=$(pgrep -o -f "^$program ") || true
        if [[ -n "$control" ]] && ! kill -0 "$control"; then reason='its control process died'; break; fi
        sleep 1
    done
    pgrep -f "^$program " > /dev/null || return 0
    printf 'Killed GPU Burn: %s.\n' "$reason"
    pkill -KILL -f "^$program " || true
}

gpu_sample() {
    nvidia-smi --format=csv,noheader,nounits \
        --query-gpu=name,pci.bus_id,temperature.gpu,temperature.memory,power.draw,pcie.link.gen.current,pcie.link.width.current,ecc.errors.uncorrected.volatile.total
}

# One line per V100 from the samples in $1. GPU Burn's own temperatures also count the display card.
gpu_peaks() {
    local bus readings
    set +x
    printf '\n[Each V100: narrowest link, peaks under load, ECC errors]\n'
    awk -F', ' '$1 ~ /V100/ {
            if ($3 > gpu[$2]) gpu[$2] = $3
            if ($4 > memory[$2]) memory[$2] = $4
            if ($5 > power[$2]) power[$2] = $5
            if ($6 > gen[$2]) gen[$2] = $6
            if (!($2 in width) || $7 < width[$2]) width[$2] = $7
            errors[$2] = $8 }
        END { for (bus in gpu) printf "%s Gen%s x%s  GPU %s C  HBM %s C  %s W  %s uncorrected\n",
                  bus, gen[bus], width[bus], gpu[bus], memory[bus], power[bus], errors[bus] }' "$1" | sort |
        while read -r bus readings; do
            bus=${bus,,}
            printf '%s  NUMA node %s  %s\n' "${bus:4}" "$(cat "/sys/bus/pci/devices/${bus:4}/numa_node" 2>/dev/null || echo unknown)" "$readings"
            pcie_path "/sys/bus/pci/devices/${bus:4}" < /dev/null
        done
}

driver_status() {
    uname -r
    modinfo -F version nvidia
    modinfo -F license nvidia
    nvidia-smi -L
    nvidia-smi topo -m
    nvidia-smi nvlink -s || true
}

select_v100s() {
    local requested=$1 count=$2 id
    local -a ids
    local -A seen=()
    [[ "$requested" =~ ^GPU-[0-9a-fA-F-]+(,GPU-[0-9a-fA-F-]+)*$ ]] || fail 'Use comma-separated GPU UUIDs from nvidia-smi -L.'
    IFS=, read -ra ids <<< "$requested"
    [[ ${#ids[@]} == "$count" ]] || fail "Expected $count V100 UUIDs."
    for id in "${ids[@]}"; do
        [[ ! ${seen[$id]+present} ]] || fail "Duplicate GPU: $id"
        seen[$id]=1
        [[ $(nvidia-smi -i "$id" --query-gpu=name --format=csv,noheader) == *V100* ]] || fail "Not a V100: $id"
    done
    export CUDA_DEVICE_ORDER=PCI_BUS_ID CUDA_VISIBLE_DEVICES="$requested"
    cd -- "$HOME/z8-burnin/cuda-check"
    export LD_LIBRARY_PATH="$PWD/lib${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
}

smart_snapshot() {
    local status=0
    sudo smartctl -x "$1" || status=$?
    if (( status )); then printf 'smartctl status for %s: %s (bitmask)\n' "$1" "$status" >&2; fi
    return "$status"
}

# The whole SATA drives that report 14 TB and host-managed zones, one by-id name for each drive.
host_managed_drives() {
    local disk resolved
    local -A seen=()
    for disk in /dev/disk/by-id/ata-*; do
        [[ -b "$disk" && "$disk" != *-part[0-9]* ]] || continue
        [[ $(lsblk -bdnro SIZE,ZONED -- "$disk") =~ ^14[0-9]{12}\ host-managed$ ]] || continue
        resolved=$(readlink -f -- "$disk")
        [[ ! ${seen[$resolved]+present} ]] || continue
        seen[$resolved]=1
        printf '%s\n' "$disk"
    done
}

# Print the full SMART report of each drive, then the few lines that tell how its self-test stands.
hdd_status() {
    local disk report status zones result=0 summary=''
    set +x
    for disk in "$@"; do
        status=0
        report=$(sudo smartctl -x "$disk") || status=$?
        printf '%s\n' "$report"
        summary+="${disk##*/}"$'\n'
        # dm-zoned needs both kinds: the few zones at the start for random writes, all others for sequential ones.
        zones=$(sudo blkzone report "$disk" | awk '
            /CONVENTIONAL/ { random++ }
            /SEQ_WRITE_REQUIRED/ { sequential++ }
            END { printf "%d conventional, %d sequential", random, sequential; exit !(random && sequential) }') || result=1
        summary+="  Zones: $zones"$'\n'
        if (( status )); then
            summary+="  smartctl status: $status (bitmask)"$'\n'
            result=1
        fi
        summary+=$(awk '
            function show(indent) { gsub(/[ \t]+/, " "); sub(/^ /, ""); print indent $0 }
            /^Self-test execution status/ { held = 1; show("  "); next }
            held && /^[ \t]/ { show("    "); next }
            { held = 0 }
            /overall-health|^Current Temperature:|^# 1 / || /^ *(5|9|197|198|199) [A-Z]/ { show("  ") }
        ' <<< "$report")$'\n'
    done
    printf '\n[Self-test summary]\n%s' "$summary"
    return "$result"
}

# Each NVMe controller with the PCIe link of every port from the drive up to the CPU, and its health.
nvme_summary() {
    local controller
    set +x
    for controller in /sys/class/nvme/nvme*; do
        [[ -e "$controller/model" ]] || continue
        printf '\n[%s] %s, firmware %s, NUMA node %s\n' "${controller##*/}" \
            "$(xargs < "$controller/model")" "$(xargs < "$controller/firmware_rev")" "$(<"$controller/device/numa_node")"
        pcie_path "$controller/device"
        sudo smartctl -a "/dev/${controller##*/}" |
            grep -E '^(Critical Warning|Temperature|Available Spare|Percentage Used|Power On Hours|Media and Data)' |
            sed 's/^/  /' || true
    done
}

# One field of the two namespaces that t3-namespaces named $2 and $3, socket 0 first: a jq path.
named_namespaces() {
    local json
    json=$(sudo ndctl list --namespaces --device-dax)
    [[ -n "$json" ]] || fail 'ndctl lists no namespace. Run t3-namespaces first.'
    jq -er --arg first "$2" --arg second "$3" '
        (if type == "array" then . else [.] end) as $all
        | ($first, $second) as $name
        | [$all[] | select(.name == $name)]
        | if length == 1 then .[0]'"$1"' // error("No device for " + $name)
          else error("Expected one namespace named " + $name + ", found \(length)") end' <<< "$json"
}

check_disk_ids() {
    local prefix=$1 disk resolved
    shift
    local -A seen=()
    for disk in "$@"; do
        [[ "$disk" == "/dev/disk/by-id/$prefix"* && -b "$disk" ]] || fail "Missing whole-disk by-id: $disk"
        [[ $(lsblk -dnro TYPE -- "$disk") == disk ]] || fail "Expected a whole disk: $disk"
        resolved=$(readlink -f -- "$disk")
        [[ ! ${seen[$resolved]+present} ]] || fail "Duplicate disk: $disk"
        seen[$resolved]=1
    done
}

# "path<TAB>bytes<TAB>transport" of every disk that holds a medium.
disks() {
    lsblk -dbnro PATH,SIZE,TRAN,TYPE | awk '$NF == "disk" && $2 > 0 { print $1 "\t" $2 "\t" (NF == 4 ? $3 : "") }'
}

# The installer matches a disk by this udev property, and takes the first match without a word.
disk_serial() {
    udevadm info --query=property --property=ID_SERIAL --value --name="$1"
}

# The disk with serial $1, if there is exactly one.
disk_by_serial() {
    local path rest found=()
    while IFS=$'\t' read -r path rest; do
        [[ $(disk_serial "$path") != "$1" ]] || found+=("$path")
    done < <(disks)
    [[ ${#found[@]} == 1 ]] || fail "Expected one disk with the serial $1, found ${#found[@]}."
    printf '%s\n' "${found[0]}"
}

# Prints FIT, P4618 half A and half B, one path per line. The FIT is the USB disk of 128 GB that is
# neither the running system nor Ventoy, and the P4618 halves are the two NVMe disks of 3.2 TB.
install_targets() {
    local path size transport root ventoy=$1 fit=() nvme=()
    root=$(lsblk -nrso PATH,TYPE "$(findmnt -nro SOURCE /)" | awk '$2 == "disk" { print $1 }')
    [[ -n "$root" ]] || fail 'Cannot tell which disk holds the running system.'
    while IFS=$'\t' read -r path size transport; do
        if [[ "$path" == "$ventoy" ]] || grep -qxF -- "$path" <<< "$root"; then continue; fi
        case "$transport" in
            usb) (( size < 110000000000 || size > 135000000000 )) || fit+=("$path") ;;
            nvme) (( size < 3000000000000 || size > 3400000000000 )) || nvme+=("$path") ;;
        esac
    done < <(disks)
    [[ ${#fit[@]} == 1 ]] || fail "Expected one 128 GB USB disk besides this system and Ventoy, found ${#fit[@]}."
    [[ ${#nvme[@]} == 2 ]] || fail "Expected the two 3.2 TB halves of the P4618, found ${#nvme[@]}."
    printf '%s\n' "${fit[0]}" "${nvme[@]}"
}

run_step() {
    local disk id node nodes="${1:-}" size duration count mode pid runner guard samples result=0 missing=0 speed speeds=''
    local cpu_count node_mib
    local -a selected_nodes found packages words
    local version package ventoy data mount text hash image name
    local names volume=/srv/pmem-model evidence="$HOME/z8-burnin/pmem"
    # Project Maya v1.2.45.
    local maya="$HOME/project-maya" maya_commit=db0d0a23bd89298e04249e95fef00c9a44aa09bc gpus plan other
    local maya_url=http://127.0.0.1:18000 tries keep most
    local maya_config="$maya/maya-deepseek-1214-maya-m.json"
    local mesh_patch="$PWD/inference/maya-mesh-allreduce.patch"
    local pmem_image=fw_ekvb0_1.2.0.5446_rel.bin
    local pmem_image_sum=bdf8a5c09d00202667873e6a6e7da8463f9b014348ba54ef330c5b9a8a0fcbbd
    case "$step" in
        t1-network)
            bash host/inventory.sh --network
            nmcli device status
            ip -br address
            ip route show default
            getent ahostsv4 archive.ubuntu.com
            sudo apt-get -o APT::Update::Error-Mode=any update
            ;;
        t1-cpu-prepare)
            sudo apt-get update
            sudo apt-get install intel-microcode linux-firmware-intel-wireless ethtool stress-ng rasdaemon lm-sensors numactl
            ;;
        t1-power-limit)
            (( $# <= 1 )) || fail 'Pass at most the limit in watts.'
            hold_cpu_power "$@"
            ;;
        t1-cpu)
            lscpu
            awk '/^microcode/ {print $3}' /proc/cpuinfo | sort -u
            numactl --hardware
            cpu_count=$(nproc)
            stress_with_ras \
                stress-ng --cpu "$cpu_count" --cpu-method matrixprod --verify --timeout 30m --metrics-brief
            ;;
        t1-avx)
            sudo modprobe msr
            grep -m1 -w avx512_vnni /proc/cpuinfo
            lscpu -e=CPU,CORE,SOCKET,NODE,ONLINE
            stress-ng --vnni 1 --vnni-intrinsic --vnni-method vpdpbusd512 --verify -t 5s --metrics-brief
            cpu_count=$(nproc)
            stress_with_ras stress-ng --vnni "$cpu_count" --vnni-intrinsic \
                --vnni-method vpdpbusd512 --verify --timeout 30m --metrics-brief
            ;;
        t2-memory)
            free -h
            numactl --hardware
            ras
            ;;
        t1-avx-temperature)
            sudo modprobe msr
            sudo turbostat --quiet --cpu core --interval 5 \
                --show Package,Core,CPU,Busy%,Bzy_MHz,CoreTmp,PkgTmp,CoreThr,PkgWatt,PKG_%
            ;;
        t2-temperature)
            sudo modprobe coretemp
            sudo modprobe msr
            sensors
            sudo turbostat --quiet --cpu package --interval 5 --header_iterations 1 \
                --show Package,CPU,Busy%,Bzy_MHz,PkgTmp,CoreThr
            ;;
        t2-ddr4)
            [[ $# == 1 && "$nodes" =~ ^[0-9]+(,[0-9]+)?$ ]] || fail 'Pass the actual DDR4 node or two comma-separated DDR4 nodes.'
            IFS=, read -ra selected_nodes <<< "$nodes"
            node_mib=71680
            if [[ ${#selected_nodes[@]} == 2 ]]; then
                [[ ${selected_nodes[0]} != "${selected_nodes[1]}" ]] || fail "Select two distinct DDR4 nodes."
                node_mib=73728
            fi
            free -h
            numactl --hardware
            for node in "${selected_nodes[@]}"; do
                [[ -s "/sys/devices/system/node/node$node/cpulist" ]] || fail "Missing CPU node: $node"
                [[ -n $(<"/sys/devices/system/node/node$node/cpulist") ]] || fail "Node $node has no CPU."
                awk -v minimum="$((node_mib * 1024))" '$3 == "MemFree:" { ok = ($4 > minimum) } END { exit !ok }' \
                    "/sys/devices/system/node/node$node/meminfo" || fail "Node $node needs more than $node_mib MiB free."
            done
            if [[ ${#selected_nodes[@]} == 2 ]]; then
                stress_with_ras numactl --interleave="$nodes" stressapptest -s 7200 -M 147456 -m 24 -W
            else
                stress_with_ras numactl --cpunodebind="$nodes" --membind="$nodes" \
                    stressapptest -s 7200 -M 71680 -m 12 -W
            fi
            ;;
        t3-tools)
            sudo apt-get update
            sudo apt-get install curl ndctl daxctl fio jq dmsetup xfsprogs rasdaemon stressapptest
            # Ubuntu 26.04 has no ipmctl; these three packages come from the Canonical archive.
            mkdir -p -- "$HOME/z8-ipmctl-packages"
            cd -- "$HOME/z8-ipmctl-packages"
            version=03.00.00.0485-1build1
            packages=("ipmctl_${version}_amd64.deb" "libipmctl5_${version}_amd64.deb" "libipmctl-common_${version}_all.deb")
            for package in "${packages[@]}"; do
                curl --fail --location --show-error --output "$package" \
                    "https://archive.ubuntu.com/ubuntu/pool/universe/i/ipmctl/$package"
            done
            sha256sum -c <<'EOF'
819e4b6d1deac9dcabdac70c15a84666191109cbe6fe3b8b5d36308358602253  ipmctl_03.00.00.0485-1build1_amd64.deb
2344ac0eae25fbac22f4592ae710619d537a6882208561b00d5929c5d3d0c7bf  libipmctl5_03.00.00.0485-1build1_amd64.deb
fbfe35dbb9ff4578b33850b1d1c561b748eaec3cef152b2c2fe7be4acd1370c1  libipmctl-common_03.00.00.0485-1build1_all.deb
EOF
            sudo apt-get install "${packages[@]/#/./}"
            ipmctl version
            /usr/bin/fio --enghelp | grep -E 'libpmem|dev-dax'
            ;;
        t3-before)
            mkdir -p -- "$HOME/z8-burnin"
            sudo modprobe nfit
            {
                uname -r
                sudo ipmctl show -units GiB -socket
                sudo ipmctl show -topology
                sudo ipmctl show -dimm
                sudo ipmctl show -dimm -firmware
                sudo ipmctl show -memoryresources
                sudo ipmctl show -region
                sudo ipmctl show -a -goal
                sudo ndctl list -N
            } 2>&1 | tee "$HOME/z8-burnin/pmem-before.log"
            ;;
        t3-fw-check)
            # HP SoftPaq SP113620 holds the last image for the 100 series. This step writes nothing to a module.
            sudo apt-get install cabextract
            mkdir -p -- "$HOME/z8-pmem-firmware"
            cd -- "$HOME/z8-pmem-firmware"
            curl --fail --location --show-error --output sp113620.exe \
                https://ftp.hp.com/pub/softpaq/sp113501-114000/sp113620.exe
            sha256sum -c <<'EOF'
4ceb08b58866c6d59e4c7c31885335d339ae7fe5ecc55622e95634877b92083d  sp113620.exe
EOF
            cabextract -F "$pmem_image" sp113620.exe
            sha256sum -c <<< "$pmem_image_sum  $pmem_image"
            sudo ipmctl load -source "$PWD/$pmem_image" -examine -dimm
            ;;
        t3-fw-load)
            [[ $# == 0 || ($# == 1 && $1 =~ ^0x[0-9a-fA-F]{4}(,0x[0-9a-fA-F]{4})*$) ]] ||
                fail 'Pass no argument for all modules, or module IDs joined by commas, for example 0x0001,0x1111.'
            cd -- "$HOME/z8-pmem-firmware" 2> /dev/null || fail 'Run t3-fw-check first; it fetches the image.'
            sha256sum -c <<< "$pmem_image_sum  $pmem_image"
            # A module that refuses the image must not hide what the others staged.
            result=0
            sudo ipmctl load -source "$PWD/$pmem_image" -dimm "$@" || result=$?
            sudo ipmctl show -dimm -firmware
            return "$result"
            ;;
        t3-goal)
            # The preview and its question go straight to the terminal. Through the log pipe the question
            # could wait in a buffer and the step would look stuck.
            # shellcheck disable=SC2024
            sudo ipmctl create -goal MemoryMode=0 PersistentMemoryType=AppDirect > /dev/tty 2>&1 < /dev/tty
            sudo ipmctl show -a -goal
            ;;
        t3-after)
            mkdir -p -- "$HOME/z8-burnin"
            {
                sudo ipmctl show -a -goal
                sudo ipmctl show -units GiB -socket
                sudo ipmctl show -memoryresources
                sudo ipmctl show -region
                sudo ipmctl start -diagnostic
            } 2>&1 | tee "$HOME/z8-burnin/pmem-after.log"
            sudo ndctl list -Ruv
            sudo ndctl list -N
            sudo ndctl list -RMC
            ;;
        t3-namespaces)
            [[ $# == 2 && $1 =~ ^region[0-9]+$ && $2 =~ ^region[0-9]+$ && $1 != "$2" ]] ||
                fail 'Pass the region of socket 0 and the region of socket 1, for example region0 region1.'
            sudo ndctl create-namespace -r "$1" -m fsdax -s 258G --align=2M --map=dev --name=z8-model0
            sudo ndctl create-namespace -r "$2" -m fsdax -s 258G --align=2M --map=dev --name=z8-model1
            sudo ndctl create-namespace -r "$1" -m devdax --align=2M --name=z8-tier0
            sudo ndctl create-namespace -r "$2" -m devdax --align=2M --name=z8-tier1
            sudo ndctl list -RNXu
            ;;
        t3-volume)
            names=$(named_namespaces .uuid z8-model0 z8-model1)
            mapfile -t found <<< "$names"
            sudo bash host/pmem-dax-stripe.sh create "${found[@]}"
            # The label marks the filesystem made here; a second run after a restart only mounts it.
            # Without -f, mkfs.xfs refuses a volume that carries any other filesystem.
            id=$(sudo blkid -p -o value -s LABEL /dev/mapper/z8-pmem-model || true)
            [[ "$id" == z8-model ]] ||
                sudo mkfs.xfs -L z8-model -b size=4096 -d su=2m,sw=2 -m reflink=0 /dev/mapper/z8-pmem-model
            sudo install -d "$volume"
            sudo bash host/pmem-dax-stripe.sh mount "${found[@]}"
            sudo xfs_info "$volume"
            # The hint is for the weights; other directories keep the default allocation.
            sudo install -d -o "$(id -u)" -g "$(id -g)" "$volume/ds41-llamacpp"
            sudo xfs_io -c 'extsize 2m' "$volume/ds41-llamacpp"
            findmnt -M "$volume"
            df -h "$volume"
            ;;
        t3-verify)
            findmnt -rn -M "$volume" -t xfs -O dax=always || fail 'Run t3-volume first.'
            names=$(named_namespaces '.daxregion.devices[0].chardev' z8-tier0 z8-tier1)
            mapfile -t found <<< "$names"
            [[ -c "/dev/${found[0]}" && -c "/dev/${found[1]}" ]] ||
                fail 'Both tier namespaces must still be devdax devices, not system memory.'
            mkdir -p -- "$evidence"
            rm -f -- "$evidence/burnin.sha256"
            hold_sudo
            sudo env PMEM_TEST_FILE="$volume/burnin.bin" PMEM_TEST_SIZE=400G fio --eta=always host/pmem-fsdax.fio
            sudo xfs_io -r -c 'statx -r' "$volume/burnin.bin"
            for size in 8G 448G; do
                for id in "${found[@]}"; do
                    sudo env PMEM_TEST_DAX="/dev/$id" PMEM_TEST_SIZE="$size" fio --eta=always host/pmem-devdax.fio
                done
            done
            for id in MediaTemperature PercentageRemaining; do sudo ipmctl show -sensor "$id"; done
            sudo ipmctl show -error Thermal -dimm
            sudo ipmctl show -error Media -dimm
            kernel_events
            # t3-persist compares this boot with its own, so that the check always spans a restart.
            cp -- /proc/sys/kernel/random/boot_id "$evidence/burnin.boot"
            # shellcheck disable=SC2024
            sudo sha256sum "$volume/burnin.bin" > "$evidence/burnin.sha256"
            sync
            cat -- "$evidence/burnin.sha256"
            ;;
        t3-persist)
            [[ -s "$evidence/burnin.sha256" ]] || fail 'Run t3-verify first; it writes the test file and its checksum.'
            ! cmp -s -- /proc/sys/kernel/random/boot_id "$evidence/burnin.boot" ||
                fail 'Shut down, cut the AC power and start again before this check.'
            names=$(named_namespaces .uuid z8-model0 z8-model1)
            mapfile -t found <<< "$names"
            sudo bash host/pmem-dax-stripe.sh mount "${found[@]}"
            hold_sudo
            sudo sha256sum -c "$evidence/burnin.sha256"
            sudo rm -- "$volume/burnin.bin"
            sudo bash host/pmem-dax-stripe.sh unmount "${found[@]}"
            install_model_volume "${found[@]}"
            findmnt -M "$volume"
            ;;
        t3-kmem-setup)
            [[ -s "$evidence/burnin.sha256" ]] || fail 'Run t3-verify first; it needs the tier namespaces as devdax devices.'
            names=$(named_namespaces .uuid z8-tier0 z8-tier1)
            mapfile -t found <<< "$names"
            install_slow_memory "${found[@]}"
            ;;
        t3-kmem)
            sudo bash host/pmem-numa-report.sh
            sudo journalctl -k -b -g 'Demotion targets for Node' --no-pager || true
            sudo journalctl -b -u z8-pmem-kmem.service -o short-monotonic --no-pager
            systemctl is-active z8-pmem-kmem.service || fail 'The kmem service did not finish; its log is above.'
            sudo daxctl list --devices
            sysctl kernel.numa_balancing
            for node in /sys/devices/system/node/node[0-9]*; do
                [[ -n $(<"$node/cpulist") ]] || continue
                node=${node##*/node}
                sudo systemd-run --quiet --wait --pipe --collect -p MemoryMax=2G -p MemorySwapMax=0 \
                    numactl --cpunodebind="$node" --membind="$node" python3 "$PWD/host/pmem-demotion-check.py" "$node"
            done
            printf '\n[Time to bring the slow memory online, every boot so far]\n'
            sudo journalctl -u z8-pmem-kmem.service -g 'after [0-9]+s' --no-pager
            ;;
        t3-kmem-stress)
            nodes=$(sudo daxctl list --devices | jq -er '[(if type == "array" then .[] else . end)
                | select(.mode == "system-ram").target_node] | unique | join(",")')
            [[ "$nodes" =~ ^[0-9]+,[0-9]+$ ]] || fail "Expected two slow nodes, found: ${nodes:-none}. Run t3-kmem first."
            for node in ${nodes/,/ }; do
                awk '$3 == "MemFree:" { ok = ($4 > 131072 * 1024) } END { exit !ok }' \
                    "/sys/devices/system/node/node$node/meminfo" || fail "Node $node needs more than 131072 MiB free."
            done
            stress_with_ras numactl --interleave="$nodes" stressapptest -s 7200 -M 262144 -m 24 -W
            for id in MediaTemperature PercentageRemaining; do sudo ipmctl show -sensor "$id"; done
            sudo ipmctl show -error Thermal -dimm
            sudo ipmctl show -error Media -dimm
            ;;
        t3-pmem)
            sudo ipmctl show -units GiB -socket
            for id in topology dimm firmware memoryresources region sensor; do sudo ipmctl show "-$id"; done
            sudo ipmctl show -error Thermal -dimm
            sudo ipmctl show -error Media -dimm
            sudo ipmctl start -diagnostic
            ;;
        t4-inventory)
            sudo bash host/inventory.sh
            sudo ras-mc-ctl --errors
            ;;
        t4-nvme)
            sudo apt-get install pciutils nvme-cli smartmontools
            sudo lspci -tv
            for disk in /sys/class/nvme/nvme*; do
                disk=/dev/${disk##*/}
                sudo nvme id-ctrl -H "$disk"
                sudo nvme list-subsys "${disk}n1" || true
                sudo nvme id-ns -H -n 1 "$disk" | grep '^LBA Format' || true
            done
            sudo nvme list
            nvme_summary
            ;;
        t4-nvme-read)
            # The system runs from USB, so the P4618 halves and the D4800X are the only NVMe disks.
            mapfile -t found < <(lsblk -dnpro NAME,TYPE | awk '$1 ~ "/nvme" && $2 == "disk" { print $1 }')
            [[ ${#found[@]} == 3 ]] || fail "Found ${#found[@]} NVMe disks, expected both P4618 halves and the D4800X: ${found[*]}"
            for disk in "${found[@]}"; do
                smart_snapshot "$disk" || result=1
                speed=$(sudo fio --readonly --name=nvme-read --filename="$disk" --rw=read --bs=1M \
                    --ioengine=libaio --direct=1 --iodepth=16 --time_based --runtime=300 --group_reporting |
                    tee /dev/stderr | sed -n 's/^ *READ: bw=[^(]*(\([^)]*\)).*/\1/p') || result=1
                speeds+="  $disk  $speed"$'\n'
                smart_snapshot "$disk" || result=1
            done
            nvme_summary
            printf '\n[Read speed]\n%s' "$speeds"
            return "$result"
            ;;
        t4-hdd-status|t4-hdd-start)
            # Without arguments the step takes the 14 TB host-managed SATA drives it finds.
            if (( $# == 0 )); then
                mapfile -t found < <(host_managed_drives)
                set -- "${found[@]}"
                [[ $# == 7 ]] || fail "Found $# host-managed 14 TB SATA drives, expected seven: ${found[*]##*/}"
            fi
            [[ $# == 7 ]] || fail 'Supply the seven SATA by-ids, or none to take the seven drives found.'
            check_disk_ids ata- "$@"
            for disk in "$@"; do
                size=$(lsblk -bdnro SIZE,ZONED -- "$disk")
                [[ "$size" =~ ^14[0-9]{12}\ host-managed$ ]] || fail "Expected a 14 TB host-managed drive: $disk ($size)"
            done
            lsblk -d -o NAME,MODEL,SERIAL,SIZE,ZONED,LOG-SEC,PHY-SEC "$@"
            if [[ "$step" == t4-hdd-start ]]; then
                # A start by mistake must not throw away the progress of tests that are already running.
                for disk in "$@"; do
                    [[ $(sudo smartctl -c "$disk" || true) != *'Self-test routine in progress'* ]] ||
                        fail "A self-test is already running on $disk. Look at it with t4-hdd-status."
                done
                for disk in "$@"; do sudo smartctl -t long "$disk" || result=1; done
            else
                command -v blkzone >/dev/null || sudo apt-get install util-linux-extra
                hdd_status "$@" || result=1
            fi
            return "$result"
            ;;
        t5-cuda-build) bash host/build-cuda-checks.sh ;;
        t5-gpu-burn)
            (( $# )) || set -- "$(all_v100s)"
            [[ $# == 1 ]] || fail 'Supply one, two or four V100 UUIDs.'
            local -a burn_ids
            IFS=, read -ra burn_ids <<< "$1"
            count=${#burn_ids[@]}
            case "$count" in
                1|2) duration=900 ;;
                4) duration=3600 ;;
                *) fail "Got $count V100s, expected one, two or four." ;;
            esac
            select_v100s "$1" "$count"
            gpu_snapshot
            # The queries after the load need sudo, and nobody is there to type a password.
            sudo true
            hold_sudo
            samples=$(mktemp)
            pid=$BASHPID
            # Ctrl+C ends this shell; the sampler notices and stops by itself.
            { set +x; while kill -0 "$pid"; do gpu_sample || true; sleep 5; done; } > "$samples" 2>/dev/null &
            runner=$!
            burn_guard "$((duration + 120))" "$pid" "$PWD/gpu_burn" > "$samples.stop" 2>/dev/null &
            guard=$!
            "$PWD/gpu_burn" -m 80% -tc "$duration" | tee "$samples.burn" || result=$?
            kill "$runner" "$guard" 2>/dev/null || true
            wait "$runner" "$guard" 2>/dev/null || true
            gpu_sample >> "$samples" || true
            gpu_snapshot
            kernel_events
            gpu_peaks "$samples"
            if [[ -s "$samples.stop" ]]; then
                printf '\n%s\n' "$(<"$samples.stop")"
                (( result )) || result=1
            fi
            # GPU Burn exits 0 even when it finds a faulty GPU. Only its closing list tells.
            if [[ $(grep -cE '^[[:space:]]GPU [0-9]+: OK$' "$samples.burn") != "$count" ]]; then
                printf '\nGPU Burn did not report every V100 as OK.\n'
                (( result )) || result=1
            fi
            rm -f -- "$samples" "$samples.burn" "$samples.stop"
            return "$result"
            ;;
        t5-pinned)
            (( $# )) || { nodes=0,1; set -- "$nodes" "$(all_v100s)"; }
            [[ $# == 2 && "$nodes" =~ ^[0-9]+,[0-9]+$ && ${nodes%,*} != "${nodes#*,}" ]] || fail 'Supply two distinct DDR4 nodes and four V100 UUIDs.'
            numactl --hardware
            select_v100s "$2" 4
            numactl --interleave="$nodes" ./pinned-copy 512 300 h2d
            kernel_events
            ;;
        i1-prepare)
            (( $# == 0 )) || fail 'This step takes no arguments.'
            set +x
            ventoy=$(ventoy_disk)
            names=$(install_targets "$ventoy")
            mapfile -t found <<< "$names"
            mount=$(ventoy_mount "$ventoy")
            # The new system starts with the login password of this one. Its hash stays out of the log.
            hash=$(sudo getent shadow "$(id -un)" | cut -d: -f2)
            [[ "$hash" == \$*\$*\$* ]] || fail "$(id -un) has no usable password hash on this system."
            text=$(<host/root-storage.yaml.example)
            text=${text//REPLACE_WITH_CRYPT_PASSWORD_HASH/"'$hash'"}
            for id in FIT P4618_A P4618_B; do
                size=$(disk_serial "${found[0]}")
                [[ "$size" =~ ^[A-Za-z0-9._:+-]+$ ]] || fail "Unusable serial number on ${found[0]}: $size"
                disk_by_serial "$size" > /dev/null
                text=${text//REPLACE_${id}_ID_SERIAL/"$size"}
                found=("${found[@]:1}")
            done
            [[ "$text" != *REPLACE_* ]] || fail 'The installer template has a field this step does not fill.'
            mkdir -p -- "$mount/z8/z8-kit"
            cp -r -- . "$mount/z8/z8-kit/"
            printf '%s\n' "$text" > "$mount/z8/autoinstall.yaml"
            sync
            cmp -- "$mount/z8/autoinstall.yaml" <(printf '%s\n' "$text")
            printf '\n[The installer will erase these three disks]\n'
            mapfile -t found <<< "$names"
            lsblk -o PATH,SIZE,TRAN,MODEL,SERIAL,FSTYPE,LABEL "${found[@]}"
            printf '\nWritten: %s\n' "$mount/z8/autoinstall.yaml"
            ls -- "$mount"/*.iso "$mount"/*/*.iso 2> /dev/null || true
            ;;
        i1-install)
            (( $# == 0 )) || fail 'This step takes no arguments.'
            set +x
            [[ $(findmnt -nro FSTYPE /) == overlay ]] || fail 'Run this in the Live session, not on an installed system.'
            [[ -r ../autoinstall.yaml ]] || fail 'Run this from the z8/z8-kit directory on the Ventoy disk.'
            names=$(sed -n 's/^ *match: {serial: "\(.*\)"}$/\1/p' ../autoinstall.yaml)
            found=()
            while read -r id; do
                disk=$(disk_by_serial "$id")
                found+=("$disk")
            done <<< "$names"
            [[ ${#found[@]} == 3 ]] || fail "Expected three disks in autoinstall.yaml, found ${#found[@]}."
            sudo apt-get update
            sudo env DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends mdadm
            command -v mdadm mkfs.xfs
            install -m 0600 ../autoinstall.yaml "$HOME/autoinstall.yaml"
            printf '\nOpen Install Xubuntu > Automated with autoinstall file, select %s, press Import.\nWaiting for it.\n' "$HOME/autoinstall.yaml"
            until [[ -e /autoinstall.yaml ]]; do sleep 1; done
            sleep 2
            sudo cmp -- "$HOME/autoinstall.yaml" /autoinstall.yaml || fail 'The imported file differs. Restart the Live session.'
            printf '\n[These three disks will be erased]\n'
            lsblk -o PATH,SIZE,TRAN,MODEL,SERIAL,FSTYPE,LABEL "${found[@]}"
            # The table goes through the log pipe, the question straight to the terminal.
            sleep 1
            printf 'Type ERASE to let the installer go on: ' > /dev/tty
            read -r id < /dev/tty
            [[ "$id" == ERASE ]] || fail 'Nothing released. Run this step again to continue.'
            # The desktop may have mounted an old file system of these disks.
            while read -r mount; do
                [[ -z "$mount" ]] || sudo umount -- "$(printf '%b' "$mount")"
            done < <(lsblk -nro MOUNTPOINT "${found[@]}")
            sudo touch /run/z8-storage-confirmed
            printf 'Released. Confirm in the installer window.\n'
            ;;
        i1-setup)
            # The SanDisk system and the Live session have another root file system.
            [[ $(findmnt -nro FSTYPE -M / || true) == xfs ]] || fail 'Run this step in the installed system, started from the FIT.'
            sudo apt-get update
            sudo apt-get install -y mdadm xfsprogs nvme-cli numactl pciutils dmidecode smartmontools mokutil efibootmgr \
                openssh-server tmux intel-microcode linux-firmware-intel-wireless git curl e2fsprogs memtest86+ gdisk ethtool
            text=$(boot_fstab) || fail '/etc/fstab needs one line each for /, /boot and /boot/efi. Nothing changed.'
            printf '%s\n' "$text" | sudo tee /etc/fstab.z8-new > /dev/null
            sudo findmnt --verify --tab-file /etc/fstab.z8-new
            [[ -e /etc/fstab.pre-z8-mounts ]] || sudo cp -a /etc/fstab /etc/fstab.pre-z8-mounts
            sudo mv /etc/fstab.z8-new /etc/fstab
            sudo systemctl daemon-reload
            printf '%s\n' 'add_dracutmodules+=" mdraid "' 'force_drivers+=" nvme raid0 xfs "' |
                sudo tee /etc/dracut.conf.d/51-z8-root.conf
            # The new image replaces the one that started this system only after it was found complete.
            version=$(uname -r)
            image=/boot/initrd.img-$version
            sudo dracut --force "/boot/z8-initrd-$version.new" "$version"
            set +x
            text=$(sudo lsinitrd "/boot/z8-initrd-$version.new")
            for name in '^mdraid$' '/mdadm$' '/nvme\.ko' '/raid0\.ko' '/xfs\.ko'; do
                grep -qE "$name" <<< "$text" || fail "The new initramfs has no match for $name. The old one stays in place."
            done
            sudo test -s "/boot/z8-initrd-$version.pre-dracut" || sudo cp -a "$image" "/boot/z8-initrd-$version.pre-dracut"
            sudo mv "/boot/z8-initrd-$version.new" "$image"
            sudo update-grub
            echo 'Restart now: sudo reboot'
            ;;
        i1-boot)
            [[ -d /sys/firmware/efi ]] || fail "UEFI firmware path unavailable."
            LC_ALL=C mokutil --sb-state
            sudo efibootmgr -v
            findmnt -M / -t xfs
            findmnt -M /boot -t ext4
            findmnt -M /boot/efi -t vfat
            lsblk -o NAME,PATH,MODEL,SERIAL,SIZE,FSTYPE,MOUNTPOINTS
            sudo mdadm --detail "$(findmnt -n -M / -o SOURCE)"
            sudo xfs_info /
            sudo lsinitrd -m "/boot/initrd.img-$(uname -r)"
            # The cap installed on the SanDisk test system stays there; this system needs its own unit.
            systemctl is-enabled --quiet z8-cpu-power-limit.service ||
                fail 'Install and enable z8-cpu-power-limit.service first: host/INSTALL.md, I1.4.'
            bash host/cpu-power-limit.sh check
            bash host/cpu-power-limit.sh show
            ;;
        i1-recovery)
            (( $# == 0 )) || fail 'This step takes no arguments.'
            ventoy=$(ventoy_disk)
            mount=$(ventoy_mount "$ventoy")
            name=xubuntu-26.04.1-desktop-amd64.iso
            image=$(find "$mount" -maxdepth 3 -name "$name" -print -quit)
            [[ -n "$image" && -r "$mount/z8/autoinstall.yaml" ]] || fail "Ventoy needs $name and z8/autoinstall.yaml."
            # The tools partition belongs to the disk that starts this system.
            disk=$(lsblk -nro PKNAME "$(findmnt -nro SOURCE -M /boot)")
            data=$(lsblk -nro PATH,LABEL "/dev/$disk" | awk '$2 == "Z8TOOLS" { print $1 }')
            [[ -b "$data" ]] || fail "No Z8TOOLS partition on the boot disk /dev/$disk."
            sudo install -d /mnt/z8-tools /etc/z8-storage /etc/default/grub.d
            # An interrupted run or the file manager may have left it mounted.
            if findmnt -S "$data"; then sudo umount "$data"; fi
            sudo mount -t ext4 -o noatime "$data" /mnt/z8-tools
            sudo install -d /mnt/z8-tools/iso /mnt/z8-tools/debs /mnt/z8-tools/z8g4-max
            sudo cp -- "$image" "/mnt/z8-tools/iso/$name"
            sudo install -m 0600 "$mount/z8/autoinstall.yaml" /mnt/z8-tools/autoinstall.yaml
            git -C .. archive HEAD | sudo tar -xf - -C /mnt/z8-tools/z8g4-max
            # Mounted again, the check reads the stick instead of the memory cache.
            sudo umount /mnt/z8-tools
            sudo mount -t ext4 -o ro "$data" /mnt/z8-tools
            echo "0cd5160f72ae6b7a26be7a29248b60cbd579b9e6aa8fbd274e95264da0ade43d  /mnt/z8-tools/iso/$name" |
                sudo sha256sum --check --strict - || result=$?
            sudo umount /mnt/z8-tools
            (( result == 0 )) || fail 'The ISO file on the FIT is damaged. Run this step again.'

            printf '%s\n' GRUB_TIMEOUT_STYLE=menu GRUB_TIMEOUT=5 | sudo tee /etc/default/grub.d/54-z8-fit-menu.cfg
            { printf '%s\n' '#!/bin/sh' "exec tail -n +3 \"\$0\""; cat host/grub-fit-recovery.cfg.example; } |
                sudo tee /etc/grub.d/42_z8_recovery > /dev/null
            sudo chmod 0755 /etc/grub.d/42_z8_recovery
            sudo update-grub
            sudo grub-script-check /boot/grub/grub.cfg
            sudo grep -- '--id z8-fit-live' /boot/grub/grub.cfg

            sudo install -m 0755 host/z8-recovery-backup.sh /usr/local/sbin/z8-recovery-backup
            sudo install -m 0755 host/inventory.sh /usr/local/sbin/z8-inventory
            sudo install -m 0644 host/systemd/z8-recovery-backup.{service,timer} /etc/systemd/system/
            sudo install -m 0644 host/99z8-fit-boot.example /etc/apt/apt.conf.d/99z8-fit-boot
            sudo systemctl daemon-reload
            sudo /usr/local/sbin/z8-recovery-backup --refresh-boot
            # One copy leaves the machine with Ventoy, whose files belong to this user.
            text=$mount/z8/z8-recovery-$(date +%Y%m%d-%H%M%S).tar
            # shellcheck disable=SC2024
            sudo /usr/local/sbin/z8-recovery-backup --stdout > "$text.part"
            tar -tf "$text.part" > /dev/null
            mv -- "$text.part" "$text"
            sync
            sudo systemctl enable --now z8-recovery-backup.timer
            printf 'Backup: %s\nUnplug Ventoy, restart and start "Z8 recovery" from the menu once.\n' "$text"
            ;;
        i2-xrdp)
            sudo apt-get update
            sudo apt-get install -y xrdp xorgxrdp dbus-daemon
            [[ -e "$HOME/.xsession" ]] || install -m 0700 remote/xsession.example "$HOME/.xsession"
            # The desktop at the machine and the remote one belong to the same user. Keep the remote one off its bus.
            grep -q '^unset DBUS_SESSION_BUS_ADDRESS' /etc/xrdp/startwm.sh ||
                sudo sed -i '\|^test -x /etc/X11/Xsession |i unset DBUS_SESSION_BUS_ADDRESS XDG_RUNTIME_DIR' /etc/xrdp/startwm.sh
            grep -q '^unset DBUS_SESSION_BUS_ADDRESS' /etc/xrdp/startwm.sh || fail '/etc/xrdp/startwm.sh has changed. Check it by hand.'
            sudo systemctl restart xrdp-sesman.service xrdp.service
            sudo ss -ltnp 'sport = :3389'
            ;;
        i2-remote)
            hostnamectl --static
            nmcli device status
            ip -br address
            sudo sshd -t
            systemctl status ssh.socket xrdp.service --no-pager || result=$?
            sudo ss -ltnp '( sport = :22 or sport = :3389 )'
            return "$result"
            ;;
        i3-sunshine)
            # A terminal on the remote desktop lacks these two. SSH and the local desktop already have them.
            export XDG_RUNTIME_DIR="/run/user/$UID" DBUS_SESSION_BUS_ADDRESS="unix:path=/run/user/$UID/bus"
            # The V100s encode as well, and CUDA lists the fastest card first. Sunshine sees the P1000 alone.
            id=$(nvidia-smi --query-gpu=name,uuid --format=csv,noheader | sed -n 's/^Quadro P1000, //p') || id=''
            [[ "$id" =~ ^GPU-[0-9a-f-]+$ ]] || fail 'nvidia-smi shows no P1000. Install the R580 driver and restart first: host/INSTALL.md.'
            version=2026.914.233613
            package=sunshine_$version-1+ubuntu26.04_amd64.deb
            data=$(mktemp -d)
            curl -fL -o "$data/$package" "https://github.com/SunshineStream/Sunshine/releases/download/v$version/$package"
            echo "b8a8ceeeb2b3f30a18a994ad268c94e0c91170f33a864c7aad31eed927ad7d47  $data/$package" | sha256sum --check
            sudo apt-get update
            sudo apt-get install -y "$data/$package"
            [[ -e "$HOME/.config/sunshine/sunshine.conf" ]] ||
                install -D -m 0600 remote/sunshine.conf.example "$HOME/.config/sunshine/sunshine.conf"
            name=app-dev.lizardbyte.app.Sunshine.service
            install -d "$HOME/.config/systemd/user/$name.d"
            printf '[Service]\nEnvironment=CUDA_VISIBLE_DEVICES=%s\n' "$id" > "$HOME/.config/systemd/user/$name.d/z8-gpu.conf"
            install -D -m 0644 remote/sunshine-autostart.desktop.example "$HOME/.config/autostart/z8-sunshine.desktop"
            systemctl --user daemon-reload
            if systemctl --user show-environment | grep '^DISPLAY='; then
                systemctl --user restart "$name"
                # The service itself waits five seconds before it starts Sunshine.
                sleep 15
                journalctl --user -u "$name" -n 40 --no-pager
                systemctl --user is-active "$name"
            else
                echo 'Log in to Xfce at the machine: Sunshine starts with that desktop.'
            fi
            echo "Then set its login at https://$(hostname -I | cut -d' ' -f1):47990"
            ;;
        i3-cuda)
            (( $# )) || set -- "$(all_v100s)"
            [[ $# == 1 ]] || fail 'Supply four V100 UUIDs.'
            driver_status
            select_v100s "$1" 4
            nvidia-smi topo -p2p n
            ldd ./p2pBandwidthLatencyTest ./all_reduce_perf
            ./p2pBandwidthLatencyTest
            NCCL_DEBUG=INFO ./all_reduce_perf -b 8 -e 256M -f 2 -g 4 -c 1
            IFS=, read -ra v100s <<< "$CUDA_VISIBLE_DEVICES"
            for ((i = 0; i < 4; i++)); do
                for ((j = i + 1; j < 4; j++)); do
                    pair="${v100s[i]},${v100s[j]}"
                    printf '\n[NCCL pair: %s]\n' "$pair"
                    CUDA_VISIBLE_DEVICES="$pair" NCCL_DEBUG=INFO ./all_reduce_perf -b 1M -e 16M -f 2 -g 2 -c 1
                done
            done
            kernel_events
            ;;
        i4-pmem)
            (( $# == 0 )) || fail 'This step takes no arguments.'
            [[ $(findmnt -nro FSTYPE -M / || true) == xfs ]] || fail 'Run this step in the installed system, started from the FIT.'
            sudo apt-get update
            sudo apt-get install -y ndctl daxctl jq dmsetup numactl xfsprogs
            # The namespaces and the file system on them come from T3. Nothing here formats them.
            names=$(named_namespaces .uuid z8-model0 z8-model1)
            text=$(named_namespaces .uuid z8-tier0 z8-tier1)
            mapfile -t found <<< "$names"
            install_model_volume "${found[@]}"
            findmnt -M "$volume"
            df -h "$volume"
            mapfile -t found <<< "$text"
            install_slow_memory "${found[@]}"
            echo 'Restart now: sudo reboot. Then run: bash host/run-step.sh t3-kmem'
            ;;
        i4-disks)
            (( $# == 0 )) || fail 'This step takes no arguments.'
            [[ $(findmnt -nro FSTYPE -M / || true) == xfs ]] || fail 'Run this step in the installed system, started from the FIT.'
            # Written near the end. Before that, an interrupted run may start over.
            [[ ! -e /etc/z8-storage/cold-layout.json ]] || fail 'These disks are set up already: /etc/z8-storage/cold-layout.json exists.'
            sudo install -m 0644 host/zfs-arc.conf.example /etc/modprobe.d/z8-zfs-arc.conf
            sudo apt-get update
            sudo apt-get install -y dm-zoned-tools dmsetup zfsutils-linux gdisk parted nvme-cli smartmontools util-linux-extra fio sysstat jq python3
            set +x
            mapfile -t found < <(host_managed_drives)
            [[ ${#found[@]} == 7 ]] || fail "Found ${#found[@]} host-managed 14 TB SATA drives, expected seven: ${found[*]##*/}"
            selected_nodes=()
            for disk in "${found[@]}"; do
                # SATA0 on the board is the first port of the controller, which udev counts from 1.
                id=$(udevadm info --query=property --property=ID_PATH --value --name="$disk")
                [[ "$id" =~ -ata-([1-7])(\.0)?$ ]] || fail "No SATA port 0 to 6 for ${disk##*/}: $id"
                node=$((BASH_REMATCH[1] - 1))
                [[ -z "${selected_nodes[node]:-}" ]] || fail "Two drives on SATA$node: ${selected_nodes[node]##*/} ${disk##*/}"
                selected_nodes[node]=$disk
            done
            mapfile -t found < <(disks | awk -F'\t' '$2 == 1500302958592 && $3 == "nvme" { print $1 }')
            [[ ${#found[@]} == 1 ]] || fail "Expected one 1.5 TB D4800X, found ${#found[@]}: ${found[*]}"
            data=/dev/disk/by-id/nvme-$(disk_serial "${found[0]}")
            [[ $(readlink -f "$data") == "${found[0]}" ]] || fail "No stable name for ${found[0]}: $data"
            id=$(lsblk -dnro SERIAL -- "$data")

            printf '\n[These eight disks will be erased]\n'
            for node in {0..6}; do
                printf 'SATA%s    %s\n' "$node" "$(lsblk -dno PATH,SIZE,MODEL,SERIAL -- "${selected_nodes[node]}")"
            done
            printf 'D4800X   %s\n\nSATA0-3 become the Buildbarn cold store, SATA4-6 the ZFS pool.\n' \
                "$(lsblk -dno PATH,SIZE,MODEL,SERIAL -- "$data")"
            # The table goes through the log pipe, the question straight to the terminal.
            sleep 1
            printf 'Type ERASE to erase them: ' > /dev/tty
            read -r text < /dev/tty
            [[ "$text" == ERASE ]] || fail 'Nothing erased.'
            hold_sudo
            set -x

            sudo install -d -m 0755 /etc/z8-storage /data/other /srv/buildbarn/tiered
            for node in {0..6}; do
                printf 'hc620-%s\t%s\tdmz-sata%s\n' "$node" "${selected_nodes[node]}" "$node"
            done | sudo tee /etc/z8-storage/hybrid.tsv
            sed "s|^Z8_OPTANE=.*|Z8_OPTANE=$data|" storage/storage.env.example | sudo tee /etc/z8-storage/storage.env
            sudo install -m 0755 storage/{z8-storage,z8-cold,z8-cold-scan,z8-cold-health} /usr/local/sbin/
            # The copy from i1-recovery may expect another size of D4800X and leave its partition table out.
            sudo install -m 0755 host/z8-recovery-backup.sh /usr/local/sbin/z8-recovery-backup
            sudo systemctl mask zfs-import-cache.service zfs-import-scan.service
            sudo install -m 0644 storage/systemd/{z8-dmzoned.service,z8-zpool.service,z8-cold.service,data-other.mount} \
                storage/systemd/z8-cold-{scan.service,scan@.service,health.service,health.timer,selftest.service,selftest.timer} \
                /etc/systemd/system/
            sudo systemctl daemon-reload
            # An interrupted run may have left them up.
            sudo systemctl stop data-other.mount z8-cold.service z8-zpool.service z8-dmzoned.service

            # The word typed above answers the question that each of these tools asks.
            sudo bash storage/partition-optane.sh "$data" "$(lsblk -dno MODEL -- "$data")" "$id" --create <<< "$id"
            # An earlier run's pool label would stop create-pool.sh.
            sudo wipefs --all /dev/disk/by-partlabel/z8-special
            for node in {0..6}; do
                sudo /usr/local/sbin/z8-storage format "$node" --replace <<< "hc620-$node"
            done
            sudo systemctl start z8-dmzoned.service
            sudo dmsetup status --target zoned
            text=$(sudo bash storage/create-pool.sh --create <<< z8data | tee /dev/stderr)
            id=$(sed -n 's/^Z8_POOL_GUID=\([0-9]*\)$/\1/p' <<< "$text")
            [[ -n "$id" ]] || fail 'The pool was created without a readable GUID.'
            sudo sed -i "s/^Z8_POOL_GUID=.*/Z8_POOL_GUID=$id/" /etc/z8-storage/storage.env
            sudo /usr/local/sbin/z8-cold init
            sudo systemctl enable --now data-other.mount z8-cold.service zfs-scrub-monthly@z8data.timer
            findmnt -M /data/other
            sudo zpool status -P z8data
            echo 'Restart now: sudo reboot. Then run: bash host/run-step.sh i4-status'
            ;;
        i4-status)
            sudo journalctl -b -o short-monotonic --no-pager -u z8-dmzoned -u z8-zpool \
                -u z8-cold -u data-other.mount -u z8-buildbarn
            sudo dmsetup status --target zoned || missing=1
            sudo dmsetup table --target linear
            sudo jq '.active | length' /run/z8-cold/cold-layout.json || missing=1
            sudo zpool status -P z8data || missing=1
            for disk in /data/other /srv/pmem-model; do
                findmnt -M "$disk" -o SOURCE,TARGET,FSTYPE,OPTIONS || missing=1
            done
            return "$missing"
            ;;
        i4-cold-aging)
            [[ $# == 1 ]] || fail 'Supply an existing log directory.'
            sudo bash storage/cas-aging.sh sequential "$1"
            ;;
        i4-cold-interleaved)
            [[ $# == 1 ]] || fail 'Supply an existing log directory.'
            sudo bash storage/cas-aging.sh interleaved "$1"
            ;;
        i5-setup)
            (( $# == 0 )) || fail 'This step takes no arguments.'
            sudo /usr/local/sbin/z8-cold check
            [[ $(sudo jq '.active | length' /run/z8-cold/cold-layout.json) == 32 ]] || fail 'Start the 32 cold slices first: sudo z8-cold reset all'
            findmnt -M "$volume" -t xfs -O dax=always
            systemctl is-active z8-pmem-kmem.service
            systemctl is-active z8-cpu-power-limit.service
            hold_sudo
            sudo apt-get update
            sudo apt-get install -y docker.io docker-buildx docker-compose-v2 curl jq python3
            sudo systemctl enable --now docker.service
            text=$(sudo docker info --format '{{.CgroupDriver}} {{.CgroupVersion}}')
            [[ "$text" == 'systemd 2' ]] || fail "Docker must use systemd and cgroup v2, not $text."

            sudo install -d -m 0755 /opt/z8-kit
            sudo cp -a --no-preserve=ownership buildbarn /opt/z8-kit/
            sudo install -m 0755 buildbarn/z8-buildbarn-check /usr/local/sbin/
            found=(sudo docker compose --progress plain -f compose.tiered.yaml -f compose.worker.yaml)
            (cd /opt/z8-kit/buildbarn && "${found[@]}" build cache scheduler)
            (cd /opt/z8-kit/buildbarn && "${found[@]}" pull runner-installer runner worker)

            # Six cores per socket are for inference. Until it runs, builds may use every CPU.
            data=$(mktemp -d)/cpu-layout
            python3 host/cpu-layout.py "$data"
            sudo install -m 0644 "$data"/*.slice /etc/systemd/system/
            sudo install -m 0644 "$data/z8-infer-cpu.env" /etc/z8-infer-cpu.env
            for name in system user machine z8build; do
                sudo install -Dm0644 "$data/10-z8-cpu.conf" "/etc/systemd/system/$name.slice.d/10-z8-cpu.conf"
            done
            sudo install -Dm0755 host/cpu-mode.sh /usr/local/libexec/z8-cpu-mode
            sudo install -m 0644 host/cpu-isolation/z8-infer.service storage/systemd/z8-buildbarn{,-worker}.service /etc/systemd/system/
            sudo install -Dm0644 buildbarn/worker-cpu-layout.conf.example /etc/systemd/system/z8-buildbarn-worker.service.d/80-z8-cpu.conf
            sudo systemctl daemon-reload
            sudo /usr/local/libexec/z8-cpu-mode restore

            sudo install -d -m 0755 /srv/buildbarn/tiered/{cs-hot,cms,ac}/persistent_state "$volume/bb-hot-index"
            sudo xfs_io -c 'extsize 2m' "$volume/bb-hot-index"
            sudo systemctl enable z8-buildbarn.service z8-buildbarn-worker.service
            sudo systemctl restart z8-buildbarn.service
            # Docker opens the ports before the cache is ready, so ask the cache itself.
            curl -fsS --retry 60 --retry-delay 2 --retry-all-errors -o /dev/null http://127.0.0.1:9980/-/healthy ||
                { sudo journalctl -b -u z8-buildbarn.service --no-pager -n 40; fail 'The cache did not become ready.'; }
            sudo systemctl restart z8-buildbarn-worker.service
            sudo bash storage/enable-cold-maintenance.sh
            sudo docker ps
            ;;
        i5-buck2)
            (( $# == 0 )) || fail 'This step takes no arguments.'
            version=2026-11-15
            image=buck2-x86_64-unknown-linux-gnu.zst
            hash=51d209f834c3509bc83024bf4ede62cd907135e7b289b29ed69d763dcde67b04
            data=$(mktemp -d)
            sudo apt-get install -y curl zstd
            curl -fL --retry 5 --retry-all-errors -o "$data/$image" "https://github.com/facebook/buck2/releases/download/$version/$image"
            sha256sum -c <<< "$hash  $data/$image"
            zstd -d "$data/$image" -o "$data/buck2"
            install -Dm0755 "$data/buck2" "$HOME/.local/bin/buck2"
            install -Dm0644 buildbarn/buck2-shared-worker.buckconfig "$HOME/.buckconfig.d/80-z8-farm.buckconfig"

            # A new program each time, so that the first tree has to compile it.
            cp -r buildbarn/example "$data/first"
            cp buildbarn/linux-worker-executor.bzl.example "$data/first/platforms/executor.bzl"
            echo "// $(date +%s%N)" >> "$data/first/hello.cpp"
            cp -r "$data/first" "$data/second"
            for name in first:re second:cache; do
                cd "$data/${name%:*}"
                "$HOME/.local/bin/buck2" build --remote-only --console simple --out ./result //:hello
                ./result
                text=$("$HOME/.local/bin/buck2" log what-ran)
                printf '%s\n' "$text"
                # The third column names the executor: re is the worker, cache is an earlier result.
                [[ $(cut -f3 <<< "$text" | tail -n 1) == "${name#*:}"* ]] || fail "The ${name%:*} tree should have used ${name#*:}."
                "$HOME/.local/bin/buck2" kill
            done
            echo 'PASS: the first tree built on the worker, the second took the result from the cache.'
            ;;
        i5-cold-watermark)
            [[ $# == 0 ]] || fail 'This step takes no arguments.'
            sudo bash storage/cold-watermark.sh
            ;;
        i5-worker)
            cd /opt/z8-kit/buildbarn
            mode="${1:-}"
            local -a compose
            case "$mode" in
                tiered) compose=(docker compose -p z8-tiered -f compose.tiered.yaml) ;;
                xfs) compose=(env BB_DATA_DIR=/srv/buildbarn/cache-xfs docker compose -p z8-xfs \
                    -f compose.yaml -f compose.fallback-farm.yaml) ;;
                *) fail 'Select tiered or xfs.' ;;
            esac
            compose+=(-f compose.worker.yaml -f compose.cpu-layout.yaml)
            sudo "${compose[@]}" ps
            runner=$(sudo "${compose[@]}" ps -q runner)
            [[ -n "$runner" ]] || fail "No active runner for $mode."
            sudo docker inspect --format '{{.HostConfig.CgroupParent}} {{.HostConfig.NanoCpus}}' "$runner"
            pid=$(sudo docker inspect --format '{{.State.Pid}}' "$runner")
            [[ "$pid" =~ ^[1-9][0-9]*$ ]] || fail "Runner is stopped."
            sudo cat "/proc/$pid/cgroup"
            sudo grep '^Cpus_allowed_list:' "/proc/$pid/status"
            ;;
        i6-maya-setup)
            (( $# == 0 )) || fail 'This step takes no arguments.'
            findmnt -M "$volume" -t xfs -O dax=always
            # Maya numbers the cards as nvidia-smi does. The P1000 stays with the desktop.
            gpus=$(nvidia-smi --query-gpu=index,name --format=csv,noheader | sed -n 's/, .*V100.*//p' | paste -sd,)
            [[ "$gpus" =~ ^[0-9]+(,[0-9]+){3}$ ]] || fail "Expected four V100s, found: ${gpus:-none}"
            # CUDA 13 cannot compile for the V100. Ubuntu's own toolkit is CUDA 12.4 and brings the g++ 13 it accepts.
            packages=(nvidia-cuda-toolkit g++ python3-venv curl git)
            sudo apt-get update
            plan=$(apt-get -s install --no-install-recommends "${packages[@]}")
            # The toolkit has to use the installed 580 driver. A package of another branch would replace parts of it.
            other=$(sed -nE 's/^Inst ((lib|linux-modules-|xserver-xorg-video-)?nvidia-[a-z0-9-]+-[0-9]{3})\b.*/\1/p' <<< "$plan" |
                grep -v -- '-580$' || true)
            [[ -z "$other" ]] || fail "Nothing installed. The CUDA toolkit would bring another NVIDIA driver branch: ${other//$'\n'/, }"
            sudo apt-get install -y --no-install-recommends "${packages[@]}"
            if [[ $(git -C "$maya" rev-parse -q --verify HEAD 2>/dev/null || true) != "$maya_commit" ]]; then
                [[ -d "$maya/.git" ]] || git init "$maya"
                git -C "$maya" fetch --depth=1 https://github.com/mw00/project-maya.git "$maya_commit"
                git -C "$maya" checkout --detach FETCH_HEAD
            fi
            sudo install -d -o "$(id -u)" -g "$(id -g)" "$volume/maya"
            sudo xfs_io -c 'extsize 2m' "$volume/maya"
            cd "$maya"
            # Maya keeps what is done. A second run goes on where the first one stopped, the download too.
            MAYA_UPDATE_CHECK=0 ./maya.sh --setup --yes --plain --model deepseek-1214-maya-m --gpus "$gpus" --no-vision \
                --models-dir "$volume/maya" --context 131072 --download-model --no-start --port "${maya_url##*:}" < /dev/null
            ;;
        i6-maya-bench)
            (( $# == 0 )) || fail 'This step takes no arguments.'
            cd "$maya"
            # Maya counts the PMem that serves as memory as free RAM, and it only prefers the two DDR4 nodes for its
            # copies of the experts. So keep a view of the engine's memory by node and of the cards' memory: the fullest
            # one, because the last one may show an engine that is already giving its memory back.
            samples=$(mktemp)
            # Away from the log pipe, so that a sleep left behind does not hold the step open.
            { set +x; most=0; while :; do
                if pid=$(pgrep -n -x maya-ds4) &&
                    { numastat -p "$pid" && nvidia-smi --query-gpu=index,name,memory.used,memory.total --format=csv; } \
                        > "$samples.new" 2>&1; then
                    size=$(awk '$1 == "Total" { print int($NF) }' "$samples.new")
                    if (( ${size:-0} >= most )); then
                        most=${size:-0}
                        mv "$samples.new" "$samples"
                    fi
                fi
                sleep 20
            done; } > /dev/null 2>&1 &
            runner=$!
            MAYA_UPDATE_CHECK=0 ./maya.sh --bench < /dev/null || result=$?
            kill "$runner" 2>/dev/null || true
            wait "$runner" 2>/dev/null || true
            # What the engine said about the cards' groups and about the experts it copied into RAM.
            if [[ -f maya-bench.log ]]; then
                grep -E '^ds4: (tensor parallel|NUMA node|[0-9]+ of the CPU lane|the experts VRAM leaves|PCIe lane)' maya-bench.log || true
            fi
            cat "$samples"
            kernel_events
            return "$result"
            ;;
        i6-maya-calibrate)
            (( $# == 0 )) || fail 'This step takes no arguments.'
            cd "$maya"
            # An engine start for each grouping of the cards and each number of CPU threads: Maya keeps the fastest.
            MAYA_UPDATE_CHECK=0 ./maya.sh --calibrate --no-start < /dev/null
            ;;
        i6-maya-load)
            # A number of request slots each. With a k behind it, the conversation that a slot gives up to another
            # request is kept, so that its next turn reads only its new text.
            (( $# )) || set -- 4 4k
            for mode in "$@"; do
                [[ "$mode" =~ ^[1-8]k?$ ]] || fail 'Supply numbers of request slots from 1 to 8; a k behind one keeps the conversations.'
            done
            cd "$maya"
            mkdir -p runs
            names=
            for mode in "$@"; do
                count=${mode%k}
                keep=0
                [[ "$mode" != *k ]] || keep=1
                # An empty folder each time: conversations kept from an earlier run would make this one look faster.
                data=$(mktemp -d -p "$maya/runs" "kept-p$mode-XXXXXX")
                name="runs/p$mode-$(date +%Y%m%d-%H%M%S).json"
                result=0
                # Four scripted coding agents on a server with this many slots. SIGTERM stops Maya as Ctrl+C does.
                MAYA_UPDATE_CHECK=0 MAYA_DS4_SLOT_KEEP=$keep MAYA_DS4_SLOT_DIR="$data" \
                    ./maya.sh --parallel "$count" < /dev/null > "runs/server-p$mode.log" 2>&1 &
                pid=$!
                if maya_ready "$pid" "$maya_url"; then
                    timeout 3600 .venv/bin/python tools/agent_bench.py run --url "$maya_url" --clients 4 --seed 42 \
                        --duration 900 --warmup 180 --label "p$mode" --out "$name" || result=$?
                    # Why requests failed. One that is still unanswered two minutes after the end is a drain timeout.
                    if [[ -f "$name" ]]; then
                        jq -r '.requests[] | .error // empty' "$name" | sort | uniq -c || true
                    fi
                else
                    tail -n 30 "runs/server-p$mode.log"
                    result=1
                fi
                kill "$pid" 2>/dev/null || true
                wait "$pid" || true
                # The next start needs the cards empty.
                for (( tries = 0; tries < 60; tries++ )); do
                    pgrep -x maya-ds4 > /dev/null || break
                    sleep 2
                done
                rm -rf "$data"
                # A server that cannot keep up is a result too: the other settings still run.
                (( result == 0 )) || names+=" $mode"
            done
            [[ -z "$names" ]] || fail "Requests failed in the load test with these slots:$names. Their errors are listed above; the servers' output is in runs/."
            ;;
        i6-maya-read)
            # Each argument is one set of engine settings to try, such as 'DS4_CHUNK_AUTO=1 DS4_YOCO_FLOW=1'.
            (( $# )) || set -- '' DS4_FLOW_COPY_DMA=1 DS4_CHUNK_AUTO=1 'DS4_FLOW_COPY_DMA=1 DS4_CHUNK_AUTO=1'
            for mode in "$@"; do
                [[ "$mode" =~ ^([A-Z][A-Z0-9_]*=[A-Za-z0-9_.-]+( |$))*$ ]] ||
                    fail "Supply each set of settings as one argument of NAME=VALUE words, not: $mode"
            done
            cd "$maya"
            # Each card holds a stretch of the layers, so a prompt passes them in relay, and the experts that the cards
            # cannot hold are sent to them from RAM for every chunk. Maya has two settings for that, both off as set up:
            # DS4_FLOW_COPY_DMA sends an expert to its card straight from its copy in RAM, and DS4_CHUNK_AUTO cuts a
            # prompt into smaller chunks, so that all four cards work at once. The speed test with neither, each and
            # both, or with the sets given, then the load test with the one that read an 8K prompt fastest.
            speed=0
            text=
            speeds=
            for mode in "$@"; do
                printf '\n===== speed test with: %s =====\n' "${mode:-nothing changed}"
                read -r -a found <<< "$mode"
                result=0
                # DS4_FLOW_STATS makes the engine say, for each card and prompt, how many experts it was sent and from
                # where, and how long its work waited for them.
                env MAYA_UPDATE_CHECK=0 DS4_FLOW_STATS=1 "${found[@]}" ./maya.sh --bench < /dev/null || result=$?
                # The last prompt of a speed test is an 8K one: a line a card.
                grep '^ds4 prompt stream' maya-bench.log | tail -n 4 || true
                size=
                if (( result == 0 )); then
                    # Maya adds a line a speed test: ... | decode 54.2 (37.8-59.3) | prompt 2K 129 / 8K 334 | 2026-12-31
                    size=$(tail -n 1 maya-bench-results.txt | sed -nE 's/.*\| prompt 2K [0-9.]+ \/ 8K ([0-9]+)[0-9.]* \|.*/\1/p')
                    speeds+="$(tail -n 1 maya-bench-results.txt | sed -E 's/.*(\| decode [^|]*\| prompt [^|]*)\|.*/\1/')| ${mode:-nothing changed}"$'\n'
                else
                    speeds+="| the speed test failed with exit status $result | ${mode:-nothing changed}"$'\n'
                fi
                if (( ${size:-0} > speed )); then
                    speed=$size
                    text=$mode
                fi
            done
            printf '\n%s' "$speeds"
            (( speed > 0 )) || fail 'No speed test gave a result.'
            printf '\n===== load test with: %s =====\n' "${text:-nothing changed}"
            read -r -a found <<< "$text"
            (( ${#found[@]} == 0 )) || export "${found[@]}"
            step=i6-maya-load
            ( run_step 4k )
            ;;
        i6-maya-layout)
            (( $# )) || set -- pipeline together
            keep=0
            for name in "$@"; do
                case "$name" in
                    pipeline|pipeline-direct|together|together-direct) ;;
                    mesh-*)
                        [[ "$name" =~ ^mesh-(push|pull)(-flow)?(-one)?$ ]] ||
                            fail "Unknown layout: $name. A mesh layout is mesh-push or mesh-pull, then -flow, then -one."
                        keep=1
                        ;;
                    *) fail "Unknown layout: $name. See the list: bash host/run-step.sh" ;;
                esac
            done
            cd "$maya"
            [[ -f "$maya_config" ]] || fail "Maya's config is missing: $maya_config"
            if (( keep )); then
                git apply --reverse --check "$mesh_patch" 2> /dev/null ||
                    fail 'The mesh layouts need the patch in Maya first: bash host/run-step.sh i6-maya-mesh'
                # Cards that use one another's memory froze the machine once.
                lockup_restart_on
            fi
            mkdir -p runs
            # Ways to share the work between the four cards, a speed test of each with the engine's own account of where
            # a prompt's time goes (DS4_PROF) and of what each card was sent (DS4_FLOW_STATS).
            #   pipeline: each card holds a stretch of the layers and they work one after another (--tp 1), as set up.
            #   together: every card holds a part of every layer (--tp 4), all four work on a layer together and sum
            #     their parts after it through the host's memory.
            #   -direct: the prompt's experts go to the cards off Maya's flow. For the pipeline that brings back the skip
            #     of layers 20 to 39 on a long prompt's early tokens; for cards together it is Maya's default.
            #   mesh-push, mesh-pull: cards together, their sums straight between every pair of cards (the patch of
            #     i6-maya-mesh): each stores its part into the others, or each reads the others' parts. -flow: on the flow.
            #     A prompt's large sums go in two stages: each card sums a quarter of the row and hands it to the others.
            #     -one: in one stage like a decode's small sums, each card taking the others' whole rows.
            # Not tried here: DS4_AR_P2P=1, which keeps the sums in the first card's memory for the others to reach
            # over NVLink. On 2027-01-01 the machine stopped answering during that run's first 8K prompt and had to be
            # switched off.
            names=
            speeds=
            for name in "$@"; do
                count=4
                text=MAYA_DS4_TP_GGUF_UNEVEN=1
                case "$name" in
                    pipeline) count=1; text= ;;
                    pipeline-direct) count=1; text=DS4_FLOW=0 ;;
                    together) text+=' DS4_FLOW_TP=1' ;;
                    together-direct) ;;
                    mesh-*)
                        [[ "$name" =~ ^mesh-(push|pull)(-flow)?(-one)?$ ]]
                        [[ -z "${BASH_REMATCH[2]}" ]] || text+=' DS4_FLOW_TP=1'
                        text+=" MAYA_DS4_AR_MESH=${BASH_REMATCH[1]}"
                        [[ -z "${BASH_REMATCH[3]}" ]] || text+=' MAYA_DS4_AR_MESH_TWO_FROM=0'
                        ;;
                esac
                printf '\n===== %s: --tp %s %s =====\n' "$name" "$count" "$text"
                # A copy of the config with this grouping, outside the folder where Maya looks for its configs.
                data="$maya/runs/layout-$name.json"
                jq --arg tp "$count" '(.args | index("--tp")) as $at | if $at == null then .args += ["--tp", $tp] else .args[$at + 1] = $tp end' \
                    "$maya_config" > "$data"
                read -r -a found <<< "$text"
                rm -f maya-bench.log "runs/layout-$name.log"
                result=0
                # The limit is for an engine that hangs; a speed test takes four minutes.
                timeout 1500 env MAYA_UPDATE_CHECK=0 DS4_PROF=1 DS4_FLOW_STATS=1 "${found[@]}" \
                    ./maya.sh --bench --config "$data" < /dev/null || result=$?
                rm -f "$data"
                if [[ -f maya-bench.log ]]; then
                    cp maya-bench.log "runs/layout-$name.log"
                    # How the engine placed the model and joined the cards, without its progress lines.
                    grep -E '^ds4: ' maya-bench.log | grep -vE '^ds4: (copying experts |experts [0-9]+ / |loading [0-9])' | head -n 150 || true
                    # Where each prompt's time went, and what each card was sent.
                    grep -E '^(ds4 prompt |prompt: |decode per token|MESH_AR_)' maya-bench.log || true
                    # A mesh layout counts only if the engine took the mesh: it keeps its own transport where it cannot.
                    if [[ "$name" == mesh-* ]] && (( result == 0 )) && ! grep -q '^ds4: mesh all-reduce (' maya-bench.log; then
                        echo "The engine did not take the mesh for $name: see its line above."
                        result=1
                    fi
                fi
                if (( result == 0 )); then
                    speeds+="$(tail -n 1 maya-bench-results.txt | sed -E 's/.*(\| decode [^|]*\| prompt [^|]*)\|.*/\1/')| $name"$'\n'
                else
                    speeds+="| the speed test failed with exit status $result | $name"$'\n'
                    names+=" $name"
                fi
            done
            (( keep == 0 )) || lockup_restart_off
            # What the engine has measured here for an expert computed on the CPU and for one sent to a card.
            printf '\n===== lane-times.txt =====\n'
            find "$volume/maya" -name lane-times.txt -exec tail -n 40 {} + 2> /dev/null || true
            printf '\n%s' "$speeds"
            [[ -z "$names" ]] || fail "The speed test failed with these layouts:$names. The engine's logs are in runs/."
            ;;
        i6-maya-mesh)
            [[ $# -le 1 && "${1:-on}" =~ ^(on|off)$ ]] || fail 'Supply on or off.'
            ! pgrep -x maya-ds4 > /dev/null || fail 'Stop Maya first: its engine is about to be compiled again.'
            [[ $(git -C "$maya" rev-parse HEAD) == "$maya_commit" ]] || fail "Maya is not at the commit this patch is for: $maya_commit"
            cd "$maya"
            # The patch adds an all-reduce between every pair of a group's cards (MAYA_DS4_AR_MESH=push or pull). It
            # changes nothing for an engine that is started without that setting.
            if git apply --reverse --check "$mesh_patch" 2> /dev/null; then
                if [[ "${1:-on}" == on ]]; then echo 'The patch is in already.'; else git apply --reverse "$mesh_patch"; fi
            else
                if ! git apply --check "$mesh_patch" 2> /dev/null; then
                    # An earlier version of the patch is in: the files it touches go back to the commit's.
                    mapfile -t found < <(git apply --numstat "$mesh_patch" 2> /dev/null | cut -f 3)
                    for name in "${found[@]}"; do
                        if git cat-file -e "HEAD:$name" 2> /dev/null; then git checkout -q HEAD -- "$name"; else rm -f -- "$name"; fi
                    done
                    git apply --check "$mesh_patch" 2> /dev/null ||
                        fail "The patch does not fit Maya's sources at this commit: git -C $maya status"
                fi
                if [[ "${1:-on}" == on ]]; then git apply "$mesh_patch"; else echo 'The patch is not in.'; fi
            fi
            git --no-pager diff --stat
            # The two large files take several minutes each.
            .venv/bin/ninja -C build maya-ds4
            # Maya keeps a hash of its sources beside the engine and compiles everything again where it differs.
            text=$(.venv/bin/python -c 'import setup as S; print(S.source_hash(S.ENGINE_SOURCES))')
            [[ "$text" =~ ^[0-9a-f]{16,}$ ]] || fail "Maya gave no hash of its sources: $text"
            jq --arg src "$text" '.src = $src' build/MAYA-BUILD.json > build/MAYA-BUILD.json.new
            mv build/MAYA-BUILD.json.new build/MAYA-BUILD.json
            ls -l build/maya-ds4
            ;;
        i6-crash-report)
            (( $# == 0 )) || fail 'This step takes no arguments.'
            # The machine froze on 2027-01-01 while four cards on every layer summed their parts in the first card's
            # memory (DS4_AR_P2P). What the start before this one left behind, and the state now.
            journalctl --list-boots --no-pager | tail -n 4 || true
            printf '\n===== the kernel before the freeze: its last lines =====\n'
            sudo journalctl -k -b -1 --no-pager | tail -n 150 || true
            printf '\n===== the kernel before the freeze: cards, links, hardware errors, lockups =====\n'
            sudo journalctl -k -b -1 --no-pager \
                -g 'Xid|NVRM|nvlink|mce|MCE|Machine check|Hardware Error|AER|pcieport|lockup|LOCKUP|NMI|stall|panic|Oops|BUG:|watchdog|fallen off|DMAR|iommu' |
                tail -n 100 || true
            printf '\n===== everything else before the freeze: the last lines =====\n'
            sudo journalctl -b -1 --no-pager | tail -n 40 || true
            printf '\n===== crash records kept across the restart =====\n'
            sudo find /var/lib/systemd/pstore /sys/fs/pstore -type f 2> /dev/null | head -n 20 || true
            printf '\n===== this start =====\n'
            kernel_events
            nvidia-smi -L
            nvidia-smi topo -m
            name=$(find "${log%/*}" -name 'i6-maya-layout-*.log' -printf '%T@ %p\n' | sort -n | tail -n 1 | cut -d' ' -f2-)
            if [[ -n "$name" ]]; then
                printf '\n===== the layout run: %s =====\n' "$name"
                cat "$name"
            fi
            if [[ -f "$maya/maya-bench.log" ]]; then
                printf '\n===== the engine in its last speed test: placement, links between the cards, prompts =====\n'
                grep -E '^(ds4: |ds4 prompt |prompt: |decode per token)' "$maya/maya-bench.log" |
                    grep -vE '^ds4: (copying experts |experts [0-9]+ / |loading [0-9])' | tail -n 200 || true
            fi
            if [[ -f "$HOME/z8-burnin/nvlink/progress.txt" ]]; then
                printf '\n===== the NVLink test so far =====\n'
                tail -n 40 "$HOME/z8-burnin/nvlink/progress.txt"
            fi
            # The config copy of a layout run that did not reach its end.
            rm -f "$maya"/runs/layout-*.json
            ;;
        i6-nvlink)
            (( $# == 0 )) || fail 'This step takes no arguments.'
            gpus=$(nvidia-smi --query-gpu=index,name --format=csv,noheader | sed -n 's/, .*V100.*//p' | paste -sd,)
            [[ "$gpus" =~ ^[0-9]+(,[0-9]+)+$ ]] || fail "Expected two or more V100s, found: ${gpus:-none}"
            ! pgrep -x maya-ds4 > /dev/null || fail 'Stop Maya first: this test needs the cards empty.'
            data="$HOME/z8-burnin/nvlink"
            mkdir -p "$data"
            nvcc -O3 -std=c++17 -arch=sm_70 -Xcompiler=-pthread host/peer-sum.cu -o "$data/peer-sum"
            nvidia-smi topo -m
            lockup_restart_on
            printf 'run of %s on cards %s\n' "$(date -Is)" "$gpus" >> "$data/progress.txt"
            # Repetitions, GiB occupied a card, host copies alongside, the way, then the sizes in MiB. First the cards
            # alone, then with copies from the host's pinned memory over PCIe at the same time, then also with most of
            # each card's memory taken, as an engine that holds a model has it. Reading the other cards' rows comes
            # first, storing rows into the other cards after it: that is what the cards did when the machine froze.
            for mode in '20 0 0 pull 1 16 64 256' '20 0 1 pull 64 256 512' '50 11 1 pull 64 256 512' \
                '20 0 0 push 1 16 64 256' '20 0 1 push 64 256 512' '50 11 1 push 64 256 512'; do
                read -r -a words <<< "$mode"
                printf '\n===== peer-sum %s =====\n' "$mode"
                CUDA_DEVICE_ORDER=PCI_BUS_ID CUDA_VISIBLE_DEVICES="$gpus" "$data/peer-sum" "$data/progress.txt" "${words[@]}" || result=$?
                (( result == 0 )) || break
            done
            lockup_restart_off
            kernel_events
            return "$result"
            ;;
        i6-maya-all)
            (( $# == 0 )) || fail 'This step takes no arguments.'
            systemctl is-active z8-cpu-power-limit.service
            # Hours pass between the first sudo and the last, and nobody is there to type a password.
            sudo true
            hold_sudo
            for step in i6-maya-setup i6-maya-bench i6-maya-calibrate i6-maya-bench; do
                printf '\n===== %s at %s =====\n' "$step" "$(date -Is)"
                ( run_step )
            done
            # One line a speed test: the baseline first, then the calibrated one.
            cat "$maya/maya-bench-results.txt" || true
            step=i6-maya-load
            printf '\n===== %s at %s =====\n' "$step" "$(date -Is)"
            ( run_step )
            ;;
        i6-probe)
            # Do not trace the caller’s arguments. The probe accepts endpoint overrides.
            set +x
            python3 inference/probe.py "$@" || result=$?
            set -x
            nvidia-smi --query-gpu=index,memory.used,memory.total --format=csv
            kernel_events
            return "$result"
            ;;
        i7-snapshot)
            systemctl show z8infer.slice z8build.slice z8build-local.slice user.slice \
                -p Id -p AllowedCPUs -p EffectiveCPUs -p CPUWeight
            sudo bash host/pmem-numa-report.sh "$@"
            sudo journalctl -k -b -p err --no-pager
            ;;
    esac
}

step="${1:---help}"
case "$step" in
    --help|-h) usage; exit 0 ;;
    t1-network|t1-cpu-prepare|t1-power-limit|t1-cpu|t1-avx|t1-avx-temperature|t2-memory|t2-temperature|t2-ddr4|\
    t3-tools|t3-before|t3-fw-check|t3-fw-load|t3-goal|t3-after|t3-namespaces|t3-volume|t3-verify|t3-persist|t3-kmem-setup|t3-kmem|t3-kmem-stress|t3-pmem|\
    t4-inventory|t4-nvme|t4-nvme-read|t4-hdd-status|t4-hdd-start|t5-cuda-build|t5-gpu-burn|t5-pinned|\
    i1-prepare|i1-install|i1-setup|i1-boot|i1-recovery|i2-xrdp|i2-remote|i3-sunshine|i3-cuda|i4-pmem|i4-disks|i4-status|i4-cold-aging|i4-cold-interleaved|i5-setup|i5-buck2|i5-cold-watermark|i5-worker|i6-maya-setup|i6-maya-bench|i6-maya-calibrate|i6-maya-load|i6-maya-read|i6-maya-layout|i6-maya-mesh|i6-crash-report|i6-nvlink|i6-maya-all|i6-probe|i7-snapshot) ;;
    *) usage >&2; fail "Unknown step: $step" ;;
esac
shift
cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.."
log_dir="${Z8_LOG_DIR:-$HOME/z8-burnin/steps}"
mkdir -p -- "$log_dir"
log=$(mktemp -- "$log_dir/$step-$(date +%Y%m%d-%H%M%S)-XXXXXX.log")
printf "Log: %s\n" "$log"
# The logger and parent survive Ctrl+C. The child restores normal signal handling.
trap ':' INT
if [[ "$step" == i6-maya-all || "$step" == i6-maya-load || "$step" == i6-maya-read || "$step" == i6-maya-layout ]]; then
    # A lost SSH connection closes the terminal, and Maya would stop as on Ctrl+C. These runs take from half an hour
    # to many hours, so they and everything they start ignore the hangup and go on writing the log.
    trap '' HUP
    printf 'A lost connection does not stop this step. To look at it later: tail -f %s\n' "$log"
fi
set +e
(
    trap - INT
    set -e
    printf "Started %s at %s on %s (kernel %s)\n" "$step" "$(date -Is)" "$(hostname)" "$(uname -r)"
    if [[ "$step" != i6-probe ]]; then set -x; fi
    run_step "$@"
) 2>&1 | tee -i "$log"
statuses=("${PIPESTATUS[@]}")
set -e
# Repeat the package peaks below the trace output, where they are easy to find.
grep -E '^Package id [0-9]+: peak |^Stopped the load: ' "$log" || true
printf "Finished %s: exit %s, logger exit %s\nLog: %s\n" "$step" "${statuses[0]}" "${statuses[1]}" "$log" | tee -ia "$log"
(( statuses[1] == 0 )) || exit "${statuses[1]}"
exit "${statuses[0]}"
