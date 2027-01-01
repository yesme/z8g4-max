import hashlib
import json
from pathlib import Path
import os
import pty
import re
import shutil
import signal
import subprocess
from tempfile import TemporaryDirectory
import time


def stub(path, body):
    path.write_text("#!/usr/bin/env bash\nset -euo pipefail\n" + body + "\n")
    path.chmod(0o755)


script = Path("z8-kit/host/run-step.sh").resolve()
with TemporaryDirectory() as directory:
    root = Path(directory)
    fake_bin = root / "bin"
    fake_bin.mkdir()
    checks = root / "z8-burnin/cuda-check"
    checks.mkdir(parents=True)
    logs = root / "logs"
    env = {**os.environ, "PATH": f"{fake_bin}:{os.environ['PATH']}", "HOME": str(root),
           "Z8_LOG_DIR": str(logs), "Z8_FIXTURE": str(root)}
    stub(fake_bin / "sudo", 'if [[ "$*" == "-n -v" ]]; then echo kept >> "$Z8_FIXTURE/sudo-kept.log"; exit; fi\nexec "$@"')
    stub(fake_bin / "systemctl", 'echo "$*" >> "$Z8_FIXTURE/systemctl.log"')
    stub(fake_bin / "numactl", ":")
    stub(fake_bin / "ras-mc-ctl", 'printf "RAS %s\\n" "$1"')
    stub(fake_bin / "journalctl", "echo kernel-capture")
    stub(fake_bin / "nvidia-smi", """
case "$*" in
    '--query-gpu=name,uuid --format=csv,noheader') cat "$Z8_FIXTURE/gpus" ;;
    '--query-gpu=index,name --format=csv,noheader') cat "$Z8_FIXTURE/gpu-index" ;;
    '--query-gpu=index,name,memory.used,memory.total --format=csv') echo gpu-memory ;;
    *--query-gpu=name,pci.bus_id*)
        printf '%s\n' 'Quadro P1000, 00000000:91:00.0, 99, N/A, [N/A], 1, 16, [N/A]' \
            'Tesla V100-SXM2-16GB, 00000000:3B:00.0, 61, 58, 291.50, 3, 8, 0' ;;
    *--query-gpu=name*) echo 'Tesla V100-SXM2-16GB' ;;
    '-q -d ECC,POWER,TEMPERATURE,PAGE_RETIREMENT') echo gpu-snapshot ;;
    -L) echo 'GPU 1: Tesla V100-SXM2-16GB' ;;
    'topo -m') echo 'GPU1 X NV2 NV2 NV2' ;;
    '--query-gpu=uuid,pci.bus_id,pcie.link.gen.current,pcie.link.width.current --format=csv') echo pcie-link ;;
    *) printf 'Unexpected nvidia-smi arguments: %s\\n' "$*" >&2; exit 2 ;;
esac
""")
    stub(checks / "gpu_burn", """
printf 'Burn: %s %s\\n' "$CUDA_VISIBLE_DEVICES" "$*"
IFS=, read -ra gpus <<< "$CUDA_VISIBLE_DEVICES"
for i in "${!gpus[@]}"; do printf '\\tGPU %s: %s\\n' "$i" "$(cat "$Z8_FIXTURE/burn-$i" 2>/dev/null || echo OK)"; done
""")

    def run(*args, target=script):
        return subprocess.run(["bash", str(target), *args], env=env, text=True, capture_output=True, timeout=20)

    public = set(re.findall(r"^  ([ti]\d-[\w-]+)\s", run("--help").stdout, re.M))
    dispatch, allowed = script.read_text().split('case "$step" in')[1:]
    steps = lambda body: set(re.findall(r"\b[ti]\d-[\w-]+(?=[|)])", body.split("\nesac")[0]))
    assert public == steps(dispatch) == steps(allowed)
    for step in ("i4-cold-aging", "i4-cold-interleaved"):
        invalid = run(step)
        assert invalid.returncode == 2 and "Supply an existing log directory" in invalid.stdout

    result = run("t5-gpu-burn", "GPU-abcd")
    assert result.returncode == 0, result.stdout + result.stderr
    assert "Burn: GPU-abcd -m 80% -tc 900" in result.stdout
    assert result.stdout.count("\ngpu-snapshot\n") == result.stdout.count("\npcie-link\n") == 2
    result = run("t5-gpu-burn", "GPU-abcd,GPU-ef01")
    assert result.returncode == 0 and "Burn: GPU-abcd,GPU-ef01 -m 80% -tc 900" in result.stdout
    result = run("t5-gpu-burn", "GPU-abcd,GPU-ef01,GPU-2345")
    assert result.returncode == 2 and "\nBurn:" not in result.stdout
    result = run("t5-gpu-burn", "GPU-abcd,GPU-ef01,GPU-2345,GPU-6789")
    assert result.returncode == 0 and "-tc 3600" in result.stdout, result.stdout
    result = run("t5-gpu-burn", "GPU-abcd,GPU-abcd,GPU-2345,GPU-6789")
    assert result.returncode == 2 and "Duplicate GPU" in result.stdout and "\nBurn:" not in result.stdout

    # Without UUIDs the step takes every V100 and leaves the display card alone.
    (root / "gpus").write_text("Quadro P1000, GPU-0000\nTesla V100-SXM2-16GB, GPU-abcd\nTesla V100-SXM2-16GB, GPU-ef01\n")
    result = run("t5-gpu-burn")
    assert result.returncode == 0 and "\nBurn: GPU-abcd,GPU-ef01 -m 80% -tc 900" in result.stdout, result.stdout
    peaks = result.stdout.split("ECC errors]\n")[1].splitlines()[0]
    assert peaks == "0000:3b:00.0  NUMA node unknown  Gen3 x8  GPU 61 C  HBM 58 C  291.50 W  0 uncorrected", peaks
    # GPU Burn itself exits 0 here.
    (root / "burn-1").write_text("FAULTY\n")
    result = run("t5-gpu-burn")
    assert result.returncode == 1 and "did not report every V100 as OK" in result.stdout, result.stdout
    (root / "burn-1").unlink()
    # Its workers outlive a control process that dies, and one that hangs never ends them. Neither may
    # leave a GPU busy. The stand-ins carry the program's path as their name, as the real processes do.
    normal_burn = (checks / "gpu_burn").read_text()
    limited = script.with_name(f".{script.name}.{os.getpid()}")
    try:
        limited.write_text(script.read_text().replace("duration + 120", "4"))
        for ending, reason in (("sleep 2; kill -9 $$", "its control process died"), ("while :; do sleep 0.2; done", "it was still running after 4 s")):
            stub(checks / "gpu_burn", f"exec -a \"$0\" bash -c '(while :; do sleep 0.2; done) & {ending}' worker")
            result = run("t5-gpu-burn", target=limited)
            assert result.returncode == 137 and f"Killed GPU Burn: {reason}." in result.stdout, result.stdout
            assert subprocess.run(["pgrep", "-f", f"^{checks}/gpu_burn "], capture_output=True).stdout == b""
    finally:
        limited.unlink()
    (checks / "gpu_burn").write_text(normal_burn)
    (root / "gpus").write_text("Quadro P1000, GPU-0000\n")
    result = run("t5-gpu-burn")
    assert result.returncode == 2 and "Got 0 V100s" in result.stdout and "\nBurn:" not in result.stdout, result.stdout
    (root / "gpus").write_text("".join(f"Tesla V100-SXM2-16GB, GPU-{i}{i}\n" for i in range(4)))
    stub(checks / "pinned-copy", 'printf "Pinned: %s %s\\n" "$CUDA_VISIBLE_DEVICES" "$*"')
    stub(fake_bin / "numactl", '[[ "$1" == --hardware ]] || { printf "%s\\n" "$1"; shift; "$@"; }')
    result = run("t5-pinned")
    assert result.returncode == 0 and "\n--interleave=0,1\nPinned: GPU-00,GPU-11,GPU-22,GPU-33 512 300 h2d" in result.stdout, result.stdout
    stub(fake_bin / "numactl", ":")

    # Treat disposable files as block devices only in this temporary script copy.
    fixture_host = root / "kit/host"
    fixture_host.mkdir(parents=True)
    fixture = fixture_host / script.name
    diskdir = root / "dev/disk/by-id"
    diskdir.mkdir(parents=True)
    fixture.write_text(script.read_text().replace("/dev/disk/by-id/", f"{diskdir}/").replace(" -b ", " -f ")
                       .replace("/sys/class/hwmon/", f"{root}/hwmon/")
                       .replace("/etc/z8-cpu-power.env", f"{root}/etc/z8-cpu-power.env")
                       .replace("/etc/systemd/system/", f"{root}/etc/systemd/system/")
                       .replace("/usr/local/libexec/", f"{root}/libexec/")
                       .replace(" /autoinstall.yaml", f" {root}/imported.yaml")
                       .replace("/run/z8-storage-confirmed", f"{root}/released")
                       .replace("/etc/fstab", f"{root}/etc/fstab").replace("/etc/dracut.conf.d/", f"{root}/etc/")
                       .replace("/boot/z8-initrd", f"{root}/boot/z8-initrd").replace("/boot/initrd", f"{root}/boot/initrd")
                       .replace("/etc/xrdp/", f"{root}/etc/xrdp/")
                       .replace("/dev/tty", f"{root}/tty").replace("/usr/bin/fio", f"{fake_bin}/fio"))
    # The installer's file names the FIT and both P4618 halves, never the running system or Ventoy, which
    # are USB disks as well. The last column is what udev reports as ID_SERIAL.
    normal_disks = [("/dev/sda", 123010547712, "usb", "SanDisk_Ultra_Fit_1-0:0"), ("/dev/sdb", 250059350016, "usb", "Samsung_Portable_SSD_T3_2-0:0"),
                    ("/dev/sdc", 128320801792, "usb", "Samsung_Flash_Drive_FIT_3-0:0"), ("/dev/sdd", 0, "usb", "Card_Reader_4-0:0"),
                    ("/dev/sde", 14000519643136, "sata", "HC620_5"), ("/dev/pmem0", 277025390592, "", ""),
                    ("/dev/nvme0n1", 3200631791616, "nvme", "INTEL_P4618_6-1_1"), ("/dev/nvme1n1", 1500302958592, "nvme", "INTEL_D4800X_7_1"),
                    ("/dev/nvme2n1", 3200631791616, "nvme", "INTEL_P4618_6-2_1")]

    def attach(disks):
        (root / "disks").write_text("".join(f"{path} {size} {transport} disk\n" for path, size, transport, _ in disks))
        (root / "serials").write_text("".join(f"{path} {serial}\n" for path, _, _, serial in disks))

    ventoy = root / "ventoy disk"
    ventoy.mkdir()
    (root / "dev/sdb1").touch()
    stub(fake_bin / "lsblk", f"""
case "$*" in
    '-nro PKNAME,LABEL') printf ' \\n \\nsda \\nsda root\\nsdb Ventoy\\nsdb VTOYEFI\\nsdc OLD\\n' ;;
    '-dbnro PATH,SIZE,TRAN,TYPE') cat "$Z8_FIXTURE/disks" ;;
    '-nrso PATH,TYPE /dev/sda2') printf '/dev/sda2 part\\n/dev/sda disk\\n' ;;
    '-nro PATH,PARTN /dev/sdb') printf '/dev/sdb \\n{root}/dev/sdb1 1\\n/dev/sdb2 2\\n' ;;
    '-nro MOUNTPOINT '*) printf '\\n/media/old\\\\x20disk\\n' ;;
    *) printf 'TABLE %s\\n' "$*" ;;
esac
""")
    stub(fake_bin / "findmnt", f"""
case "$*" in
    '-nro SOURCE /') echo /dev/sda2 ;;
    '-nro FSTYPE /'|'-nro FSTYPE -M /') cat "$Z8_FIXTURE/root-type" ;;
    '--verify --tab-file {root}/etc/fstab.z8-new') [[ ! -e "$Z8_FIXTURE/bad-fstab" ]] ;;
    '-nro TARGET --source {root}/dev/sdb1') printf '%s\\n' '{root}/ventoy\\x20disk' ;;
    *) exit 1 ;;
esac
""")
    stub(fake_bin / "udevadm", 'awk -v path="${!##--name=}" \'$1 == path { print $2 }\' "$Z8_FIXTURE/serials"')
    stub(fake_bin / "getent", '[[ "$1" == shadow ]]; echo "$2:$(cat "$Z8_FIXTURE/hash"):20000:0:99999:7:::"')
    stub(fake_bin / "umount", 'printf "%s\\n" "$*" >> "$Z8_FIXTURE/umount.log"')
    stub(fake_bin / "apt-get", 'echo "apt-get $*"')
    stub(fake_bin / "mdadm", ":")
    stub(fake_bin / "mkfs.xfs", ":")
    template = script.with_name("root-storage.yaml.example")
    (fixture_host / template.name).write_text(template.read_text())
    (root / "root-type").write_text("ext4\n")
    (root / "hash").write_text("$y$j9T$salt/.$hash&\\1")
    filled = ventoy / "z8/autoinstall.yaml"
    fit, halves = normal_disks[2], [normal_disks[6], normal_disks[8]]
    second_stick = ("/dev/sdf", 128035676160, "usb", "Another_Stick_8-0:0")
    twin = (*halves[1][:3], halves[0][3])
    for disks, reason in (([d for d in normal_disks if d != fit], "found 0"), ([*normal_disks, second_stick], "found 2"),
                          ([d for d in normal_disks if d != halves[0]], "halves of the P4618, found 1"),
                          ([twin if d == halves[1] else d for d in normal_disks], "Expected one disk with the serial INTEL_P4618_6-1_1, found 2")):
        attach(disks)
        result = run("i1-prepare", target=fixture)
        assert result.returncode == 2 and reason in result.stdout and not filled.exists(), result.stdout
    attach(normal_disks)
    result = run("i1-prepare", target=fixture)
    assert result.returncode == 0, result.stdout + result.stderr
    expected = template.read_text().replace("REPLACE_WITH_CRYPT_PASSWORD_HASH", "'$y$j9T$salt/.$hash&\\1'")
    for name, disk in (("FIT", fit), ("P4618_A", halves[0]), ("P4618_B", halves[1])):
        expected = expected.replace(f"REPLACE_{name}_ID_SERIAL", disk[3])
    assert filled.read_text() == expected and "REPLACE" not in expected
    assert "TABLE -o PATH,SIZE,TRAN,MODEL,SERIAL,FSTYPE,LABEL /dev/sdc /dev/nvme0n1 /dev/nvme2n1\n" in result.stdout, result.stdout
    assert "salt" not in result.stdout + "".join(log.read_text() for log in logs.glob("i1-prepare-*"))

    # The Live session runs the copy on Ventoy. Only the typed word releases the installer, and only for
    # the file that step wrote.
    live = ventoy / "z8/z8-kit/host" / script.name
    released, typed = root / "released", root / "tty"
    result = run("i1-install", target=live)
    assert result.returncode == 2 and "in the Live session" in result.stdout, result.stdout
    # A terminal answers after the question; the stand-in is a plain file, which the question overwrites.
    question = "Type ERASE to let the installer go on: "
    live.write_text(live.read_text().replace(f"{question}' > {typed}", f"{question}'"))
    (root / "root-type").write_text("overlay\n")
    for imported, word, reason in ((expected + "\n", "ERASE\n", "The imported file differs"), (expected, "y\n", "Nothing released")):
        (root / "imported.yaml").write_text(imported)
        typed.write_text(word)
        result = run("i1-install", target=live)
        assert result.returncode == 2 and reason in result.stdout and not released.exists(), result.stdout
    typed.write_text("ERASE\n")
    attach([d for d in normal_disks if d != halves[1]])
    result = run("i1-install", target=live)
    assert result.returncode == 2 and "found 0" in result.stdout and not released.exists(), result.stdout
    # Device names may change between the two systems.
    attach([(halves[1][0], *halves[0][1:]), (halves[0][0], *halves[1][1:]), fit, normal_disks[1]])
    result = run("i1-install", target=live)
    assert result.returncode == 0 and released.exists(), result.stdout + result.stderr
    assert "/dev/sdc /dev/nvme2n1 /dev/nvme0n1\n" in result.stdout, result.stdout
    assert (root / "umount.log").read_text() == "-- /media/old disk\n"
    assert (root / "autoinstall.yaml").stat().st_mode & 0o777 == 0o600

    # The first boot's fstab, as the installer writes it, keeps its devices. A new initramfs replaces the
    # running one only when it can assemble and mount the root file system.
    (root / "etc").mkdir()
    (root / "boot").mkdir()
    (fixture_host / "fstab-boot.example").write_text(script.with_name("fstab-boot.example").read_text())
    fstab, kernel = root / "etc/fstab", os.uname().release
    image, saved = root / f"boot/initrd.img-{kernel}", root / f"boot/z8-initrd-{kernel}.pre-dracut"
    image.write_text("installed\n")
    stub(fake_bin / "dracut", '[[ "$1" == --force && "$3" == "$(uname -r)" ]]; cp "$Z8_FIXTURE/dracut-image" "$2"')
    stub(fake_bin / "lsinitrd", 'cat "$1"')
    stub(fake_bin / "update-grub", ":")
    rows = ["# / was on /dev/md0 during curtin installation", "/dev/disk/by-id/md-uuid-1:2 / xfs defaults 0 1", "/dev/disk/by-uuid/2 /boot ext4 defaults 0 1",
            "/dev/disk/by-uuid/3-4 /boot/efi vfat defaults 0 1", "tmpfs /scratch tmpfs size=1G 0 0"]
    whole = "mdraid\n- 1 usr/sbin/mdadm\n- 1 drivers/nvme/host/nvme.ko.zst\n- 1 drivers/md/raid0.ko.zst\n- 1 fs/xfs/xfs.ko.zst\n"
    installed = "\n".join(rows) + "\n"
    fstab.write_text(installed)
    (root / "dracut-image").write_text(whole)
    result = run("i1-setup", target=fixture)
    assert result.returncode == 2 and "in the installed system" in result.stdout and "apt-get" not in result.stdout, result.stdout
    (root / "root-type").write_text("xfs\n")
    fstab.write_text("\n".join(rows[:3]) + "\n")
    result = run("i1-setup", target=fixture)
    assert result.returncode == 2 and "Nothing changed" in result.stdout and len(fstab.read_text().splitlines()) == 3, result.stdout
    fstab.write_text(installed)
    (root / "bad-fstab").touch()
    result = run("i1-setup", target=fixture)
    assert result.returncode != 0 and fstab.read_text() == installed, result.stdout
    (root / "bad-fstab").unlink()
    (root / "dracut-image").write_text(whole.replace("raid0", "raid1"))
    result = run("i1-setup", target=fixture)
    assert result.returncode == 2 and "no match for /raid0" in result.stdout and image.read_text() == "installed\n", result.stdout
    (root / "dracut-image").write_text(whole)
    for _ in range(2):
        result = run("i1-setup", target=fixture)
        assert result.returncode == 0 and "Restart now" in result.stdout, result.stdout + result.stderr
        assert fstab.read_text().splitlines() == [
            rows[0], "/dev/disk/by-id/md-uuid-1:2 / xfs defaults,noatime,nodiscard 0 0",
            "/dev/disk/by-uuid/2 /boot ext4 defaults,noatime,errors=remount-ro,X-fstrim.notrim 0 2",
            "/dev/disk/by-uuid/3-4 /boot/efi vfat defaults,noatime,umask=0077,X-fstrim.notrim 0 2", rows[4]]
        assert (root / "etc/fstab.pre-z8-mounts").read_text() == installed
        assert image.read_text() == whole and saved.read_text() == "installed\n"
    (fake_bin / "udevadm").unlink()
    (fake_bin / "findmnt").unlink()

    # The FIT gets the Live system from Ventoy, its GRUB entry and the first backup. The copy counts only
    # when it reads back right after the partition was mounted again.
    shutil.copytree(script.parent, fixture_host, dirs_exist_ok=True, ignore=shutil.ignore_patterns(script.name))
    tools, menu = root / "tools", root / "etc/42_z8_recovery"
    (root / "dev/sdc3").touch()
    (root / "etc/systemd/system").mkdir(parents=True)
    stub(fake_bin / "lsblk", f"""
case "$*" in
    '-nro PKNAME,LABEL') printf 'sda \\nsdb Ventoy\\nsdb VTOYEFI\\nsdc Z8TOOLS\\n' ;;
    '-nro PATH,PARTN /dev/sdb') printf '/dev/sdb \\n{root}/dev/sdb1 1\\n' ;;
    '-nro PKNAME /dev/sdc2') echo sdc ;;
    '-nro PATH,LABEL /dev/sdc') printf '/dev/sdc \\n/dev/sdc2 Z8BOOT\\n{root}/dev/sdc3 Z8TOOLS\\n' ;;
    *) exit 1 ;;
esac
""")
    stub(fake_bin / "findmnt", f"""
case "$*" in
    '-nro SOURCE -M /boot') echo /dev/sdc2 ;;
    '-nro TARGET --source {root}/dev/sdb1') printf '%s\\n' '{root}/ventoy\\x20disk' ;;
    *) exit 1 ;;
esac
""")
    for tool in ("mount", "umount"):
        stub(fake_bin / tool, f'echo "{tool} $*"')
    stub(fake_bin / "git", '[[ "$*" == "-C .. archive HEAD" ]]; tar -cf - host/run-step.sh')
    stub(fake_bin / "update-grub", f'sh {menu} > {root}/grub.cfg')
    stub(fake_bin / "grub-script-check", '[[ -s "$1" ]]')
    recovery, text = fixture.with_name("recovery-step.sh"), fixture.read_text()
    for old, new in (("/mnt/z8-tools", tools), ("/mnt/z8-ventoy", root / "mnt"),
                     ("/etc/default/grub.d", root / "etc/grub.d"), ("/etc/grub.d/42", root / "etc/42"),
                     ("/boot/grub/grub.cfg", root / "grub.cfg"), ("/etc/apt/apt.conf.d/", f"{root}/etc/"),
                     ("/etc/z8-storage", root / "etc/z8-storage"), ("/usr/local/sbin/", f"{fake_bin}/")):
        assert old in text, old
        text = text.replace(old, str(new))
    recovery.write_text(text)
    # A Ventoy disk that cannot be mounted ends the step.
    (fake_bin / "findmnt").rename(fake_bin / "findmnt.on")
    stub(fake_bin / "findmnt", "exit 1")
    stub(fake_bin / "mount", "exit 32")
    result = run("i1-recovery", target=recovery)
    assert result.returncode == 2 and "Cannot mount" in result.stdout, result.stdout
    (fake_bin / "findmnt.on").rename(fake_bin / "findmnt")
    stub(fake_bin / "mount", 'echo "mount $*"')
    result = run("i1-recovery", target=recovery)
    assert result.returncode == 2 and "Ventoy needs xubuntu-26.04.1" in result.stdout and not tools.exists(), result.stdout
    iso = "xubuntu-26.04.1-desktop-amd64.iso"
    (ventoy / "iso").mkdir()
    (ventoy / "iso" / iso).write_text("live\n")
    result = run("i1-recovery", target=recovery)
    assert result.returncode == 2 and "is damaged" in result.stdout and not menu.exists(), result.stdout
    recovery.write_text(re.sub(r"[0-9a-f]{64}(?=  \S+/iso/)", hashlib.sha256(b"live\n").hexdigest(), text))
    backup = fixture_host / "z8-recovery-backup.sh"
    stub(backup, 'if [[ "$1" == --stdout ]]; then tar -cf - "$0"; else echo "$1" >> "$Z8_FIXTURE/backup.log"; fi')
    result = run("i1-recovery", target=recovery)
    assert result.returncode == 0, result.stdout + result.stderr
    assert (tools / "iso" / iso).read_text() == "live\n" and (tools / "z8g4-max/host/run-step.sh").exists()
    assert (tools / "autoinstall.yaml").read_text() == filled.read_text() and (tools / "autoinstall.yaml").stat().st_mode & 0o777 == 0o600
    assert (root / "grub.cfg").read_text() == script.with_name("grub-fit-recovery.cfg.example").read_text()
    assert (root / "etc/grub.d/54-z8-fit-menu.cfg").read_text() == "GRUB_TIMEOUT_STYLE=menu\nGRUB_TIMEOUT=5\n"
    assert (root / "backup.log").read_text() == "--refresh-boot\n" and (root / "etc/99z8-fit-boot").exists()
    assert [path.suffix for path in (ventoy / "z8").glob("z8-recovery-*")] == [".tar"]
    actions = re.findall(r"^(?:u?mount) .*$", result.stdout, re.M)
    assert actions == [f"mount -t ext4 -o noatime {root}/dev/sdc3 {tools}", f"umount {tools}",
                       f"mount -t ext4 -o ro {root}/dev/sdc3 {tools}", f"umount {tools}"], actions
    for tool in ("findmnt", "mount", "umount", "git", "update-grub", "grub-script-check", "z8-recovery-backup"):
        (fake_bin / tool).unlink()
    (root / "systemctl.log").unlink()

    # The remote desktop's session stays off the local desktop's bus.
    remote, xrdp = root / "kit/remote", root / "etc/xrdp"
    shutil.copytree(script.parents[1] / "remote", remote)
    xrdp.mkdir()
    (xrdp / "startwm.sh").write_text(". ~/.profile\ntest -x /etc/X11/Xsession && exec /etc/X11/Xsession\nexec /bin/sh /etc/X11/Xsession\n")
    stub(fake_bin / "ss", "echo listening")
    for _ in range(2):
        result = run("i2-xrdp", target=fixture)
        assert result.returncode == 0 and "listening" in result.stdout, result.stdout + result.stderr
        assert (xrdp / "startwm.sh").read_text().splitlines()[1:3] == [
            "unset DBUS_SESSION_BUS_ADDRESS XDG_RUNTIME_DIR", "test -x /etc/X11/Xsession && exec /etc/X11/Xsession"]
        assert (root / ".xsession").stat().st_mode & 0o777 == 0o700
    (xrdp / "startwm.sh").write_text("exec startxfce4\n")
    result = run("i2-xrdp", target=fixture)
    assert result.returncode == 2 and "startwm.sh has changed" in result.stdout, result.stdout

    # Sunshine gets the verified package and sees the P1000 alone.
    unit = "app-dev.lizardbyte.app.Sunshine.service"
    gpu = root / f".config/systemd/user/{unit}.d/z8-gpu.conf"
    stub(fake_bin / "curl", '[[ "$1 $2" == "-fL -o" ]]; echo package > "$3"')
    result = run("i3-sunshine", target=fixture)
    assert result.returncode == 2 and "no P1000" in result.stdout and "curl" not in result.stdout, result.stdout
    (root / "gpus").write_text("Tesla V100-SXM2-16GB, GPU-abcd\nQuadro P1000, GPU-0123-ef\n")
    result = run("i3-sunshine", target=fixture)
    assert result.returncode == 1 and "FAILED" in result.stdout and "apt-get install" not in result.stdout and not gpu.exists(), result.stdout
    good = hashlib.sha256(b"package\n").hexdigest()
    fixture.write_text(re.sub(r'echo "[0-9a-f]{64}  \$data/\$package"', f'echo "{good}  $data/$package"', fixture.read_text())
                       .replace("sleep 15", "sleep 0"))
    normal_systemctl = (fake_bin / "systemctl").read_text()
    result = run("i3-sunshine", target=fixture)
    assert result.returncode == 0 and "Log in to Xfce" in result.stdout, result.stdout + result.stderr
    assert gpu.read_text() == "[Service]\nEnvironment=CUDA_VISIBLE_DEVICES=GPU-0123-ef\n"
    config = root / ".config/sunshine/sunshine.conf"
    assert config.read_text() == (remote / "sunshine.conf.example").read_text()
    assert unit in (root / ".config/autostart/z8-sunshine.desktop").read_text()
    # With a desktop up it starts right away, and settings made since then stay.
    config.write_text("mine\n")
    stub(fake_bin / "systemctl", '[[ "$XDG_RUNTIME_DIR" == /run/user/* && "$DBUS_SESSION_BUS_ADDRESS" == "unix:path=$XDG_RUNTIME_DIR/bus" ]]\n[[ "$2" != show-environment ]] || echo DISPLAY=:0\n[[ "$2" != is-active ]] || { echo failed; exit 3; }')
    result = run("i3-sunshine", target=fixture)
    assert result.returncode == 3 and "Log in to Xfce" not in result.stdout and config.read_text() == "mine\n", result.stdout
    (fake_bin / "systemctl").write_text(normal_systemctl)
    (root / "systemctl.log").unlink()
    for tool in ("curl", "ss"):
        (fake_bin / tool).unlink()

    # The boot drive on USB stays out of the NVMe test.
    disks = ["/dev/nvme0n1", "/dev/nvme1n1", "/dev/nvme2n1"]
    listed = "\\n".join(f"{disk} disk" for disk in ("/dev/sda", *disks))
    stub(fake_bin / "lsblk", f'[[ "$*" == "-dnpro NAME,TYPE" ]]; printf "{listed}\\n"')
    stub(fake_bin / "smartctl", '[[ "$1" == -x ]]; exit 4')
    stub(fake_bin / "fio", '[[ "$1" == --readonly ]]; printf "%s\\n" "$*" >> "$Z8_FIXTURE/fio.log";'
         'echo "   READ: bw=1714MiB/s (1797MB/s), 1714MiB/s-1714MiB/s (1797MB/s-1797MB/s), io=502GiB"')
    result = run("t4-nvme-read", target=fixture)
    assert result.returncode == 1, result.stdout + result.stderr
    assert result.stdout.count("(bitmask)") >= 6
    calls = (root / "fio.log").read_text().splitlines()
    assert len(calls) == 3 and all(disk in call for disk, call in zip(disks, calls))
    assert (result.stdout + result.stderr).count("READ: bw=1714MiB/s") == 3
    assert "[Read speed]\n" + "".join(f"  {disk}  1797MB/s\n" for disk in disks) in result.stdout, result.stdout
    stub(fake_bin / "lsblk", 'printf "/dev/nvme0n1 disk\\n/dev/nvme1n1 disk\\n"')
    result = run("t4-nvme-read", target=fixture)
    assert result.returncode == 2 and "Found 2 NVMe disks" in result.stdout, result.stdout

    # One P4618 half behind the switch on its card: the summary walks from the drive up to the root port.
    ports = root / "pci/pci0000:16/0000:16:00.0/0000:17:00.0/0000:18:01.0/0000:19:00.0"
    ports.mkdir(parents=True)
    for port, width in zip((ports, *ports.parents), (4, 4, 8, 8)):
        (port / "current_link_speed").write_text("8.0 GT/s PCIe\n")
        (port / "current_link_width").write_text(f"{width}\n")
        (port / "max_link_width").write_text("8\n")
    (ports / "numa_node").write_text("0\n")
    controller = root / "nvme/nvme0"
    controller.mkdir(parents=True)
    (controller / "device").symlink_to(ports)
    (controller / "model").write_text("P4618 half        \n")
    (controller / "firmware_rev").write_text("FW1     \n")
    nvme_fixture = fixture_host / "nvme-step.sh"
    nvme_fixture.write_text(fixture.read_text().replace("/sys/class/nvme/", f"{root}/nvme/"))
    for tool in ("apt-get", "nvme"):
        stub(fake_bin / tool, ":")
    stub(fake_bin / "lspci", """
case "$*" in
    '-s 0000:19:00.0 -vv') printf '\\t\\tCESta:\\tRxErr+ BadTLP- BadDLLP+ Rollover- Timeout- AdvNonFatalErr+\\n' ;;
    '-s 0000:18:01.0 -vv') printf '\\t\\tCESta:\\tRxErr- BadTLP- BadDLLP- Rollover- Timeout- AdvNonFatalErr+\\n' ;;
esac
""")
    stub(fake_bin / "smartctl", 'printf "Serial Number: private\\nPercentage Used:    3%%\\n"; exit 4')
    result = run("t4-nvme", target=nvme_fixture)
    assert result.returncode == 0, result.stdout + result.stderr
    summary = result.stdout.split("[nvme0] ")[1].splitlines()
    assert summary[:6] == ["P4618 half, firmware FW1, NUMA node 0", "  0000:19:00.0  8.0 GT/s PCIe x4 (max x8), error flags: RxErr BadDLLP",
                           "  0000:18:01.0  8.0 GT/s PCIe x4 (max x8), no error flags",
                           "  0000:17:00.0  8.0 GT/s PCIe x8 (max x8), error flags unavailable",
                           "  0000:16:00.0  8.0 GT/s PCIe x8 (max x8), error flags unavailable", "  Percentage Used:    3%"], summary

    # The drive steps find the seven host-managed drives themselves and leave every other SATA device alone.
    drives = [diskdir / f"ata-HC620-{number}" for number in range(7)]
    for drive in [*drives, diskdir / "ata-HC620-0-part1", diskdir / "ata-SanDisk-boot"]:
        drive.touch()
    (diskdir / "ata-HC620-6-alias").symlink_to(drives[6])
    stub(fake_bin / "lsblk", """
case "$*" in
    "-dnro TYPE -- "*) if [[ "$*" == *-part* ]]; then echo part; else echo disk; fi ;;
    "-bdnro SIZE,ZONED -- "*)
        if [[ "$*" == *HC620* ]]; then echo '14000519643136 host-managed'; else echo '512110190592 none'; fi ;;
    "-d -o NAME,MODEL,SERIAL,SIZE,ZONED,LOG-SEC,PHY-SEC "*) echo drive-table ;;
    *) exit 2 ;;
esac
""")
    stub(fake_bin / "smartctl", """
case "$1" in
    -x) cat "$Z8_FIXTURE/smart-report"; exit "${Z8_SMART_STATUS:-0}" ;;
    -c) cat "$Z8_FIXTURE/smart-capabilities" ;;
    -t) printf '%s\\n' "$*" >> "$Z8_FIXTURE/smartctl.log" ;;
    *) exit 2 ;;
esac
""")
    zone = "  start: 0x0, len 0x080000, cap 0x080000, wptr 0x000000 reset:0 non-seq:0, zcond: 0(nw) [type: %s]\n"
    (root / "zones").write_text(zone % "1(CONVENTIONAL)" + 3 * (zone % "2(SEQ_WRITE_REQUIRED)"))
    stub(fake_bin / "blkzone", '[[ "$1" == report && "$2" == *HC620* ]]; cat "$Z8_FIXTURE/zones"')
    idle = "Self-test execution status:      (   0)\tThe previous self-test routine completed\n\t\t\t\t\twithout error.\n"
    busy = "Self-test execution status:      ( 249)\tSelf-test routine in progress...\n\t\t\t\t\t90% of test remaining.\n"
    (root / "smart-capabilities").write_text(idle)
    (root / "smart-report").write_text(
        "SMART overall-health self-assessment test result: PASSED\n\n"
        "Offline data collection status:  (0x82)\tOffline data collection activity\n\t\t\t\t\twas completed without error.\n"
        + busy +
        "Total time to complete Offline \ndata collection: \t\t(  101) seconds.\n"
        "  1 Raw_Read_Error_Rate     PO-R--   100   100   016    -    0\n"
        "  5 Reallocated_Sector_Ct   PO--CK   100   100   005    -    0\n"
        "  9 Power_On_Hours          -O--C-   094   094   000    -    48890\n"
        " 19 Unknown_Attribute       -O--C-   100   100   000    -    0\n"
        "197 Current_Pending_Sector  -O---K   100   100   000    -    0\n"
        "198 Offline_Uncorrectable   ---R--   100   100   000    -    0\n"
        "199 UDMA_CRC_Error_Count    -O-R--   200   200   000    -    0\n"
        "# 1  Extended offline    Self-test routine in progress 90%      1234         -\n"
        "# 2  Short offline       Completed without error       00%      1200         -\n"
        "Current Temperature:                    38 Celsius\n")
    result = run("t4-hdd-start", target=fixture)
    assert result.returncode == 0, result.stdout + result.stderr
    started = (root / "smartctl.log").read_text().splitlines()
    assert started == [f"-t long {drive}" for drive in drives], started
    # A second start would end the running tests, so it is refused.
    (root / "smart-capabilities").write_text(busy)
    result = run("t4-hdd-start", target=fixture)
    assert result.returncode == 2 and "already running" in result.stdout, result.stdout
    assert (root / "smartctl.log").read_text().splitlines() == started
    result = run("t4-hdd-status", *[str(drives[0])] * 7, target=fixture)
    assert result.returncode == 2 and "Duplicate disk" in result.stdout, result.stdout
    result = run("t4-hdd-status", target=fixture)
    assert result.returncode == 0, result.stdout + result.stderr
    summary = result.stdout.split("[Self-test summary]\n")[1]
    assert summary.startswith("""ata-HC620-0
  Zones: 1 conventional, 3 sequential
  SMART overall-health self-assessment test result: PASSED
  Self-test execution status: ( 249) Self-test routine in progress...
    90% of test remaining.
  5 Reallocated_Sector_Ct PO--CK 100 100 005 - 0
  9 Power_On_Hours -O--C- 094 094 000 - 48890
  197 Current_Pending_Sector -O---K 100 100 000 - 0
  198 Offline_Uncorrectable ---R-- 100 100 000 - 0
  199 UDMA_CRC_Error_Count -O-R-- 200 200 000 - 0
  # 1 Extended offline Self-test routine in progress 90% 1234 -
  Current Temperature: 38 Celsius
ata-HC620-1
"""), summary
    assert summary.count("90% of test remaining.") == 7 and "Raw_Read" not in summary and "Unknown" not in summary
    assert "alias" not in summary and "SanDisk" not in summary and "part1" not in summary
    env["Z8_SMART_STATUS"] = "64"
    result = run("t4-hdd-status", target=fixture)
    del env["Z8_SMART_STATUS"]
    assert result.returncode == 1 and result.stdout.count("  smartctl status: 64 (bitmask)") == 7, result.stdout
    result = run("t4-hdd-status", *map(str, drives), target=fixture)
    assert result.returncode == 0 and result.stdout.count("\nata-HC620-") == 7, result.stdout
    # A drive without sequential zones cannot be the one that dm-zoned is planned for.
    (root / "zones").write_text(zone % "1(CONVENTIONAL)")
    result = run("t4-hdd-status", target=fixture)
    assert result.returncode == 1 and result.stdout.count("Zones: 1 conventional, 0 sequential") == 7, result.stdout
    result = run("t4-hdd-status", *map(str, drives[:6]), target=fixture)
    assert result.returncode == 2 and "Supply the seven SATA by-ids" in result.stdout
    drives[3].unlink()
    (root / "smart-capabilities").write_text(idle)
    result = run("t4-hdd-start", target=fixture)
    assert result.returncode == 2 and "Found 6 host-managed 14 TB SATA drives" in result.stdout, result.stdout
    assert (root / "smartctl.log").read_text().splitlines() == started

    # The PMem steps wrap the long command blocks of the manual.
    for tool in ("ipmctl", "ndctl", "modprobe"):
        stub(fake_bin / tool, f'printf "{tool} %s\\n" "$*" | tee -a "$Z8_FIXTURE/pmem.log"\n'
                              '[[ ! -e "$Z8_FIXTURE/refuse-$1" ]]')
    stub(fake_bin / "apt-get", 'printf "%s\\n" "$*" >> "$Z8_FIXTURE/apt.log"')
    stub(fake_bin / "curl", '[[ "$1 $2 $3 $4" == "--fail --location --show-error --output" ]]\n'
                             'echo deb > "$5"; echo "$6" >> "$Z8_FIXTURE/curl.log"')
    stub(fake_bin / "sha256sum", '[[ "$1" == -c ]]; cat >> "$Z8_FIXTURE/sums.log"; [[ ! -e "$Z8_FIXTURE/bad-sum" ]]')
    stub(fake_bin / "fio", 'if [[ "$1" == --enghelp ]]; then printf "libpmem\\ndev-dax\\nsync\\n"; exit; fi\n'
                            '[[ "$1" == --readonly ]]; printf "%s\\n" "$*" >> "$Z8_FIXTURE/fio.log"')
    debs = [f"{name}_03.00.00.0485-1build1_{arch}.deb"
            for name, arch in (("ipmctl", "amd64"), ("libipmctl5", "amd64"), ("libipmctl-common", "all"))]
    # A package that fails its checksum is never installed.
    (root / "bad-sum").touch()
    result = run("t3-tools", target=fixture)
    assert result.returncode != 0 and "ipmctl version" not in result.stdout, result.stdout
    assert not any("ipmctl" in line for line in (root / "apt.log").read_text().splitlines())
    (root / "bad-sum").unlink()
    (root / "apt.log").unlink()
    (root / "sums.log").unlink()
    (root / "curl.log").unlink()
    result = run("t3-tools", target=fixture)
    assert result.returncode == 0, result.stdout + result.stderr
    assert (root / "apt.log").read_text().splitlines() == [
        "update", "install curl ndctl daxctl fio jq dmsetup xfsprogs rasdaemon stressapptest",
        "install " + " ".join(f"./{deb}" for deb in debs)], (root / "apt.log").read_text()
    assert (root / "curl.log").read_text().splitlines() == [
        f"https://archive.ubuntu.com/ubuntu/pool/universe/i/ipmctl/{deb}" for deb in debs]
    assert [line.split()[1] for line in (root / "sums.log").read_text().splitlines()] == debs
    assert all((root / "z8-ipmctl-packages" / deb).read_text() == "deb\n" for deb in debs)
    assert "\nipmctl version\n" in result.stdout and "\nlibpmem\ndev-dax\n" in result.stdout, result.stdout

    pmem = root / "pmem.log"
    pmem.unlink()
    result = run("t3-before", target=fixture)
    assert result.returncode == 0, result.stdout + result.stderr
    before = ["modprobe nfit", "ipmctl show -units GiB -socket", "ipmctl show -topology", "ipmctl show -dimm",
              "ipmctl show -dimm -firmware", "ipmctl show -memoryresources", "ipmctl show -region",
              "ipmctl show -a -goal", "ndctl list -N"]
    assert pmem.read_text().splitlines() == before
    saved = (root / "z8-burnin/pmem-before.log").read_text()
    assert all(f"\n{line}\n" in saved for line in before[1:]) and "modprobe" not in saved, saved

    # The firmware check proves the package and the image, then only examines; nothing is staged.
    stub(fake_bin / "cabextract", 'printf "cabextract %s\\n" "$*" >> "$Z8_FIXTURE/pmem.log"; echo image > "$2"')
    for name in ("pmem.log", "apt.log", "sums.log", "curl.log"):
        (root / name).unlink()
    result = run("t3-fw-load", target=fixture)
    assert result.returncode == 2 and "Run t3-fw-check first" in result.stdout and not pmem.exists(), result.stdout
    (root / "bad-sum").touch()
    result = run("t3-fw-check", target=fixture)
    assert result.returncode != 0 and not pmem.exists(), result.stdout
    (root / "bad-sum").unlink()
    (root / "sums.log").unlink()
    result = run("t3-fw-check", target=fixture)
    assert result.returncode == 0, result.stdout + result.stderr
    image = root / "z8-pmem-firmware/fw_ekvb0_1.2.0.5446_rel.bin"
    assert pmem.read_text().splitlines() == [
        "cabextract -F fw_ekvb0_1.2.0.5446_rel.bin sp113620.exe", f"ipmctl load -source {image} -examine -dimm"]
    assert (root / "apt.log").read_text().splitlines() == ["install cabextract"] * 2
    assert set((root / "curl.log").read_text().splitlines()) == {
        "https://ftp.hp.com/pub/softpaq/sp113501-114000/sp113620.exe"}
    assert (root / "sums.log").read_text().splitlines() == [
        "4ceb08b58866c6d59e4c7c31885335d339ae7fe5ecc55622e95634877b92083d  sp113620.exe",
        "bdf8a5c09d00202667873e6a6e7da8463f9b014348ba54ef330c5b9a8a0fcbbd  fw_ekvb0_1.2.0.5446_rel.bin"]

    # Staging takes all modules or a comma list of IDs, and shows the staged versions even when a module refuses.
    pmem.unlink()
    for arguments in (("0x1",), ("0x0001", "0x1111"), ("all",), ("0x0001,",), ("0x0001;reboot",)):
        result = run("t3-fw-load", *arguments, target=fixture)
        assert result.returncode == 2 and "module IDs joined by commas" in result.stdout, result.stdout
    assert not pmem.exists()
    result = run("t3-fw-load", "0x0001,0x1111", target=fixture)
    assert result.returncode == 0, result.stdout + result.stderr
    result = run("t3-fw-load", target=fixture)
    assert result.returncode == 0, result.stdout + result.stderr
    (root / "refuse-load").touch()
    result = run("t3-fw-load", target=fixture)
    (root / "refuse-load").unlink()
    assert result.returncode == 1, result.stdout + result.stderr
    staged = "ipmctl show -dimm -firmware"
    assert pmem.read_text().splitlines() == [
        f"ipmctl load -source {image} -dimm 0x0001,0x1111", staged,
        f"ipmctl load -source {image} -dimm", staged, f"ipmctl load -source {image} -dimm", staged]
    (root / "bad-sum").touch()
    result = run("t3-fw-load", target=fixture)
    (root / "bad-sum").unlink()
    assert result.returncode != 0 and pmem.read_text().count("load") == 3, result.stdout

    # The goal's preview and question bypass the log pipe; the resulting goal is logged.
    pmem.unlink()
    (root / "tty").write_text("y\n")
    result = run("t3-goal", target=fixture)
    assert result.returncode == 0, result.stdout + result.stderr
    assert pmem.read_text().splitlines() == [
        "ipmctl create -goal MemoryMode=0 PersistentMemoryType=AppDirect", "ipmctl show -a -goal"]
    assert (root / "tty").read_text() == "ipmctl create -goal MemoryMode=0 PersistentMemoryType=AppDirect\n"
    assert "\nipmctl create -goal" not in result.stdout and "\nipmctl show -a -goal\n" in result.stdout

    pmem.unlink()
    result = run("t3-after", target=fixture)
    assert result.returncode == 0, result.stdout + result.stderr
    after = ["ipmctl show -a -goal", "ipmctl show -units GiB -socket", "ipmctl show -memoryresources",
             "ipmctl show -region", "ipmctl start -diagnostic"]
    assert pmem.read_text().splitlines() == after + ["ndctl list -Ruv", "ndctl list -N", "ndctl list -RMC"]
    saved = (root / "z8-burnin/pmem-after.log").read_text()
    assert all(f"\n{line}\n" in saved for line in after) and "ndctl" not in saved, saved

    pmem.unlink()
    for arguments in (("region0",), ("region0", "region0"), ("region0", "regionX"), ("0", "1")):
        result = run("t3-namespaces", *arguments, target=fixture)
        assert result.returncode == 2 and "Pass the region of socket 0" in result.stdout, result.stdout
    assert not pmem.exists()
    result = run("t3-namespaces", "region2", "region0", target=fixture)
    assert result.returncode == 0, result.stdout + result.stderr
    assert pmem.read_text().splitlines() == [
        "ndctl create-namespace -r region2 -m fsdax -s 258G --align=2M --map=dev --name=z8-model0",
        "ndctl create-namespace -r region0 -m fsdax -s 258G --align=2M --map=dev --name=z8-model1",
        "ndctl create-namespace -r region2 -m devdax --align=2M --name=z8-tier0",
        "ndctl create-namespace -r region0 -m devdax --align=2M --name=z8-tier1",
        "ndctl list -RNXu"]

    # The volume steps find the namespaces by name, so that nobody types a UUID.
    volume, boot_id, dev = root / "srv/pmem-model", root / "boot_id", root / "dev"
    text = fixture.read_text()
    for old, new in (("/srv/pmem-model", str(volume)), ("/proc/sys/kernel/random/boot_id", str(boot_id)),
                     ('-c "/dev/${', f'-f "{dev}/${{'), ("/etc/z8-storage", f"{root}/etc/z8-storage"),
                     ("/usr/local/sbin/", f"{root}/sbin/")):
        assert old in text, old
        text = text.replace(old, new)
    fixture.write_text(text)
    (root / "sbin").mkdir()
    (root / "etc/systemd/system").mkdir(parents=True, exist_ok=True)
    (fixture_host / "systemd").mkdir(exist_ok=True)
    for name in ("pmem-model.env.example", "pmem-device-wait.sh", "systemd/z8-pmem-model.service"):
        (fixture_host / name).write_text((script.parent / name).read_text())
    calls = root / "volume.log"
    record = 'printf "%s %s\\n" "${0##*/}" "$*" >> "$Z8_FIXTURE/volume.log"\n'
    stub(fixture_host / "pmem-dax-stripe.sh", record)
    stub(fake_bin / "ndctl", 'cat "$Z8_FIXTURE/namespaces.json"')
    stub(fake_bin / "blkid", 'cat "$Z8_FIXTURE/label" 2>/dev/null || exit 2')
    for tool in ("mkfs.xfs", "xfs_info", "xfs_io", "ipmctl"):
        stub(fake_bin / tool, record)
    stub(fake_bin / "fio", record + 'echo "${PMEM_TEST_FILE:-$PMEM_TEST_DAX} $PMEM_TEST_SIZE" >> "$Z8_FIXTURE/volume.log"\n'
                                    '[[ ! -e "$Z8_FIXTURE/bad-fio" ]]')
    stub(fake_bin / "findmnt", '[[ ! -e "$Z8_FIXTURE/unmounted" ]]')
    stub(fake_bin / "sha256sum", record + 'if [[ "$1" == -c ]]; then [[ ! -e "$Z8_FIXTURE/bad-sum" ]]; else echo "cafe  $1"; fi')
    ids = {name: f"{digit * 8}-{digit * 4}-{digit * 4}-{digit * 4}-{digit * 12}"
           for name, digit in (("z8-model0", "a"), ("z8-model1", "b"), ("z8-tier0", "c"), ("z8-tier1", "d"))}
    # ndctl lists socket 1 first on this machine.
    listing = [{"dev": f"namespace{name[-1]}", "name": name, "uuid": ids[name],
                **({"daxregion": {"devices": [{"chardev": f"dax{name[-1]}.1"}]}} if "tier" in name else {})}
               for name in ("z8-tier1", "z8-model1", "z8-tier0", "z8-model0")]
    models = f"{ids['z8-model0']} {ids['z8-model1']}"

    for namespaces, message in (("", "Run t3-namespaces first"), (json.dumps(listing[:3]), "named z8-model0, found 0"),
                                (json.dumps(listing + listing[3:]), "named z8-model0, found 2")):
        (root / "namespaces.json").write_text(namespaces)
        result = run("t3-volume", target=fixture)
        assert result.returncode != 0 and message in result.stdout and not calls.exists(), result.stdout
    (root / "namespaces.json").write_text(json.dumps(listing))
    result = run("t3-volume", target=fixture)
    assert result.returncode == 0, result.stdout + result.stderr
    # The fixture turns every " -b " into " -f ", see above.
    mkfs = "mkfs.xfs -L z8-model -f size=4096 -d su=2m,sw=2 -m reflink=0 /dev/mapper/z8-pmem-model"
    opened = [f"pmem-dax-stripe.sh create {models}", f"pmem-dax-stripe.sh mount {models}", f"xfs_info {volume}",
              f"xfs_io -c extsize 2m {volume}/ds41-llamacpp"]
    assert calls.read_text().splitlines() == [opened[0], mkfs, *opened[1:]], calls.read_text()
    # The second run mounts the filesystem of the first one and never formats it again.
    calls.unlink()
    (root / "label").write_text("z8-model\n")
    result = run("t3-volume", target=fixture)
    assert result.returncode == 0 and calls.read_text().splitlines() == opened, result.stdout + result.stderr

    calls.unlink()
    boot_id.write_text("first\n")
    result = run("t3-persist", target=fixture)
    assert result.returncode == 2 and "Run t3-verify first" in result.stdout, result.stdout
    (root / "unmounted").touch()
    result = run("t3-verify", target=fixture)
    assert result.returncode == 2 and "Run t3-volume first" in result.stdout, result.stdout
    (root / "unmounted").unlink()
    result = run("t3-verify", target=fixture)
    assert result.returncode == 2 and "must still be devdax" in result.stdout and not calls.exists(), result.stdout
    for name in ("dax0.1", "dax1.1"):
        (dev / name).touch()
    # A failed read-back leaves no checksum behind for t3-persist.
    (root / "bad-fio").touch()
    result = run("t3-verify", target=fixture)
    evidence = root / "z8-burnin/pmem"
    assert result.returncode == 1 and not (evidence / "burnin.sha256").exists(), result.stdout
    (root / "bad-fio").unlink()
    calls.unlink()
    result = run("t3-verify", target=fixture)
    assert result.returncode == 0, result.stdout + result.stderr
    burnin = f"{volume}/burnin.bin"
    dax_runs = [line for size in ("8G", "448G") for name in ("dax0.1", "dax1.1")
                for line in ("fio --eta=always host/pmem-devdax.fio", f"/dev/{name} {size}")]
    assert calls.read_text().splitlines() == [
        "fio --eta=always host/pmem-fsdax.fio", f"{burnin} 400G", f"xfs_io -r -c statx -r {burnin}", *dax_runs,
        "ipmctl show -sensor MediaTemperature", "ipmctl show -sensor PercentageRemaining",
        "ipmctl show -error Thermal -dimm", "ipmctl show -error Media -dimm", f"sha256sum {burnin}"], calls.read_text()
    assert (evidence / "burnin.sha256").read_text() == f"cafe  {burnin}\n"

    # The check needs a restart, and a file that changed stays where it is.
    calls.unlink()
    result = run("t3-persist", target=fixture)
    assert result.returncode == 2 and "cut the AC power" in result.stdout and not calls.exists(), result.stdout
    boot_id.write_text("second\n")
    Path(burnin).write_text("test data")
    (root / "bad-sum").touch()
    result = run("t3-persist", target=fixture)
    (root / "bad-sum").unlink()
    assert result.returncode == 1 and Path(burnin).exists() and "unmount" not in calls.read_text(), result.stdout
    calls.unlink()
    (root / "systemctl.log").unlink(missing_ok=True)
    result = run("t3-persist", target=fixture)
    assert result.returncode == 0 and not Path(burnin).exists(), result.stdout + result.stderr
    assert calls.read_text().splitlines() == [
        f"pmem-dax-stripe.sh mount {models}", f"sha256sum -c {evidence}/burnin.sha256",
        f"pmem-dax-stripe.sh unmount {models}"], calls.read_text()
    filled = f"Z8_PMEM_FS0={ids['z8-model0']}\nZ8_PMEM_FS1={ids['z8-model1']}\nZ8_PMEM_DEVICE_WAIT=90\n"
    assert (root / "etc/z8-storage/pmem-model.env").read_text() == filled
    assert (root / "z8-burnin/pmem-model.env").read_text() == filled
    assert (root / "sbin/pmem-dax-stripe.sh").exists() and (root / "sbin/pmem-device-wait.sh").exists()
    assert (root / "systemctl.log").read_text().splitlines() == ["daemon-reload", "enable --now z8-pmem-model.service"]
    (root / "systemctl.log").unlink()

    # Slow memory: the setup reads the UUIDs by name and leaves the conversion to the next boot.
    text = fixture.read_text()
    for old, new in (('"/boot/config-$(uname -r)"', f'"{root}/kernel-config"'), ("/etc/default/grub.d", f"{root}/grub.d"),
                     ("/etc/sysctl.d/", f"{root}/sysctl.d/"), ("/sys/devices/system/node", str(root / "nodes"))):
        assert old in text, old
        text = text.replace(old, new)
    fixture.write_text(text)
    (root / "sysctl.d").mkdir(exist_ok=True)
    for name in ("pmem-kmem.env.example", "pmem-kmem.sh", "90-z8-tiering.conf.example", "60-z8-pmem.cfg.example",
                 "systemd/z8-pmem-kmem.service"):
        (fixture_host / name).write_text((script.parent / name).read_text())
    stub(fixture_host / "pmem-numa-report.sh", record)
    for tool in ("update-grub", "journalctl", "systemd-run"):
        stub(fake_bin / tool, record)
    stub(fake_bin / "sysctl", record)
    stub(fake_bin / "daxctl", 'cat "$Z8_FIXTURE/dax.json"')
    calls.unlink()
    (root / "kernel-config").write_text("# CONFIG_MHP_MEMMAP_ON_MEMORY is not set\n")
    result = run("t3-kmem-setup", target=fixture)
    assert result.returncode == 2 and "cannot keep the page descriptors" in result.stdout, result.stdout
    assert not (root / "etc/z8-storage/pmem-kmem.env").exists() and not calls.exists()
    (root / "kernel-config").write_text("CONFIG_MHP_MEMMAP_ON_MEMORY=y\n")
    result = run("t3-kmem-setup", target=fixture)
    assert result.returncode == 0, result.stdout + result.stderr
    filled = (f"Z8_DAX0_UUID={ids['z8-tier0']}\nZ8_DAX1_UUID={ids['z8-tier1']}\nZ8_PMEM_DEVICE_WAIT=90\n"
              "Z8_MEMMAP_ON_MEMORY=1\nZ8_ENABLE_DEMOTION=1\n")
    assert (root / "etc/z8-storage/pmem-kmem.env").read_text() == filled
    assert (root / "z8-burnin/pmem-kmem.env").read_text() == filled
    assert "memhp_default_state=offline" in (root / "grub.d/60-z8-pmem.cfg").read_text()
    assert calls.read_text().splitlines() == ["update-grub "], calls.read_text()
    assert (root / "systemctl.log").read_text().splitlines() == ["daemon-reload", "enable z8-pmem-kmem.service"]
    (root / "systemctl.log").unlink()

    # The installed system takes both halves over by name and formats nothing.
    calls.unlink()
    kept = {name: (root / "etc/z8-storage" / name) for name in ("pmem-model.env", "pmem-kmem.env")}
    texts = {name: path.read_text() for name, path in kept.items()}
    for path in kept.values():
        path.unlink()
    result = run("i4-pmem", target=fixture)
    assert result.returncode == 2 and "in the installed system" in result.stdout and not calls.exists(), result.stdout
    stub(fake_bin / "findmnt", "echo xfs")
    shutil.rmtree(volume)
    result = run("i4-pmem", target=fixture)
    assert result.returncode == 0 and volume.is_dir(), result.stdout + result.stderr
    assert {name: path.read_text() for name, path in kept.items()} == texts
    assert calls.read_text().splitlines() == ["update-grub "], calls.read_text()
    assert (root / "systemctl.log").read_text().splitlines() == [
        "daemon-reload", "enable --now z8-pmem-model.service", "daemon-reload", "enable z8-pmem-kmem.service"]
    (root / "systemctl.log").unlink()
    stub(fake_bin / "findmnt", '[[ ! -e "$Z8_FIXTURE/unmounted" ]]')

    # The disk step pairs each drive with its SATA port, erases only after the typed word, and answers the
    # questions of the tools it runs. Once the cold layout exists, it does nothing.
    shutil.copytree(script.parents[1] / "storage", root / "kit/storage")
    shutil.copy(script.with_name("zfs-arc.conf.example"), fixture_host)
    text, disk_step = fixture.read_text(), fixture_host / "disk-step.sh"
    for old, new in ((f"them: ' > {typed}", "them: '"), ("/etc/modprobe.d/", f"{root}/etc/"), ("/data/other", f"{root}/other"),
                     ("/srv/buildbarn", f"{root}/buildbarn"), ("| tee /dev/stderr", "")):
        assert old in text, old
        text = text.replace(old, new)
    disk_step.write_text(text)
    steps, optane = root / "disks.log", dev / "nvme1n1"
    for path in (optane, *drives):
        path.touch()
    (diskdir / "nvme-INTEL_D4800X_1").symlink_to(optane)
    record = 'read -r word; printf "%s %s <%s>\\n" "${0##*/}" "$*" "$word" >> "$Z8_FIXTURE/disks.log"\n'
    for name in ("partition-optane.sh", "z8-storage"):
        stub(root / "kit/storage" / name, record)
    stub(root / "kit/storage/create-pool.sh", record + "printf 'Initial available: 1 bytes\\nZ8_POOL_GUID=4242\\n'")
    stub(root / "kit/storage/z8-cold", 'echo "z8-cold $*" >> "$Z8_FIXTURE/disks.log"; touch "$Z8_FIXTURE/etc/z8-storage/cold-layout.json"')
    stub(fake_bin / "findmnt", "echo xfs")
    for tool in ("dmsetup", "zpool"):
        stub(fake_bin / tool, ":")
    stub(fake_bin / "wipefs", 'echo "wipefs $*" >> "$Z8_FIXTURE/disks.log"')
    stub(fake_bin / "lsblk", f"""
case "$*" in
    "-bdnro SIZE,ZONED -- "*HC620*) echo '14000519643136 host-managed' ;;
    "-bdnro SIZE,ZONED -- "*) echo '512110190592 none' ;;
    "-dbnro PATH,SIZE,TRAN,TYPE") printf '/dev/nvme0n1 3200631791616 nvme disk\\n{optane} 1500302958592 nvme disk\\n' ;;
    "-dnro SERIAL -- "*) echo OPTANE1 ;;
    "-dno MODEL -- "*) echo 'INTEL SSD D4800X' ;;
    "-dno PATH,SIZE,MODEL,SERIAL -- "*) echo "DISK ${{!#}}" ;;
    *) exit 2 ;;
esac
""")
    ports = dict(zip(range(7), (4, 1, 7, 2, 6, 3, 5)))
    def cable(ports):
        (root / "ports").write_text("".join(f"{drives[drive]} pci-0000:00:17.0-ata-{port}.0\n" for drive, port in ports.items()))
    stub(fake_bin / "udevadm", 'if [[ "$*" == *ID_PATH* ]]; then awk -v path="${!##--name=}" \'$1 == path { print $2 }\' '
                               '"$Z8_FIXTURE/ports"; else echo INTEL_D4800X_1; fi')
    typed.write_text("ERASE\n")
    for wrong, reason in (({**ports, 0: 8}, "No SATA port 0 to 6"), ({**ports, 0: 1}, "Two drives on SATA0")):
        cable(wrong)
        result = run("i4-disks", target=disk_step)
        assert result.returncode == 2 and reason in result.stdout and not steps.exists(), result.stdout
    cable(ports)
    typed.write_text("erase\n")
    result = run("i4-disks", target=disk_step)
    assert result.returncode == 2 and "Nothing erased" in result.stdout and not steps.exists(), result.stdout
    typed.write_text("ERASE\n")
    result = run("i4-disks", target=disk_step)
    assert result.returncode == 0, result.stdout + result.stderr
    by_port = [drives[drive] for drive in sorted(ports, key=ports.get)]
    assert (root / "etc/z8-storage/hybrid.tsv").read_text() == "".join(
        f"hc620-{port}\t{drive}\tdmz-sata{port}\n" for port, drive in enumerate(by_port))
    assert f"SATA0    DISK {by_port[0]}\n" in result.stdout and f"D4800X   DISK {diskdir}/nvme-INTEL_D4800X_1\n" in result.stdout
    settings = (root / "etc/z8-storage/storage.env").read_text()
    assert f"\nZ8_OPTANE={diskdir}/nvme-INTEL_D4800X_1\nZ8_POOL_GUID=4242\n" in settings, settings
    assert steps.read_text().splitlines() == [
        f"partition-optane.sh {diskdir}/nvme-INTEL_D4800X_1 INTEL SSD D4800X OPTANE1 --create <OPTANE1>",
        "wipefs --all /dev/disk/by-partlabel/z8-special",
        *(f"z8-storage format {port} --replace <hc620-{port}>" for port in range(7)),
        "create-pool.sh --create <z8data>", "z8-cold init"], steps.read_text()
    units = (root / "systemctl.log").read_text().splitlines()
    assert units[-2:] == ["start z8-dmzoned.service", "enable --now data-other.mount z8-cold.service zfs-scrub-monthly@z8data.timer"], units
    assert len(list((root / "etc/systemd/system").glob("z8-cold*"))) == 7 and (root / "etc/systemd/system/data-other.mount").exists()
    steps.unlink()
    result = run("i4-disks", target=disk_step)
    assert result.returncode == 2 and "set up already" in result.stdout and not steps.exists(), result.stdout
    (root / "systemctl.log").unlink()
    for tool in ("udevadm", "dmsetup", "zpool", "wipefs"):
        (fake_bin / tool).unlink()
    stub(fake_bin / "findmnt", '[[ ! -e "$Z8_FIXTURE/unmounted" ]]')

    # The Buildbarn step stops before it installs anything while cold slices are missing. Then it waits for the
    # cache itself before it starts the worker.
    (root / "kit/buildbarn").symlink_to(script.parents[1] / "buildbarn")
    text, build_step = fixture.read_text(), fixture_host / "build-step.sh"
    for old, new in (("/opt/z8-kit", f"{root}/opt"), ("/run/z8-cold/", f"{root}/"),
                     ("/srv/buildbarn", f"{root}/buildbarn"), ("/etc/z8-infer-cpu.env", f"{root}/etc/z8-infer-cpu.env")):
        assert old in text, old
        text = text.replace(old, new)
    build_step.write_text(text)
    order = root / "build.log"
    record = 'printf "%s %s\\n" "${0##*/}" "$*" >> "$Z8_FIXTURE/build.log"\n'
    for tool in ("systemctl", "curl", "xfs_io", "apt-get"):
        stub(fake_bin / tool, record)
    stub(fake_bin / "docker", record + '[[ "$1" != info ]] || echo "systemd 2"')
    stub(fixture_host / "cpu-mode.sh", record)
    (fixture_host / "cpu-layout.py").write_text(
        "import pathlib, sys\npath = pathlib.Path(sys.argv[1])\npath.mkdir()\n"
        "for name in ('z8build.slice', 'z8-infer-cpu.env', '10-z8-cpu.conf'):\n    (path / name).write_text(name)\n")
    stub(root / "kit/storage/enable-cold-maintenance.sh", record)
    for count in (24, 32):
        (root / "cold-layout.json").write_text(json.dumps({"active": [f"slice-{n}" for n in range(count)]}))
        result = run("i5-setup", target=build_step)
        if count == 24:
            assert result.returncode == 2 and "Start the 32 cold slices" in result.stdout and not order.exists(), result.stdout
    assert result.returncode == 0, result.stdout + result.stderr
    lines = order.read_text().splitlines()
    wanted = ["is-active z8-cpu-power-limit", "apt-get install -y docker.io docker-buildx docker-compose-v2", "build cache scheduler",
              "pull runner-installer runner worker", "z8-cpu-mode restore", "extsize 2m", "restart z8-buildbarn.service", "/-/healthy",
              "restart z8-buildbarn-worker.service", "enable-cold-maintenance.sh", "docker ps"]
    found = [next(n for n, line in enumerate(lines) if want in line) for want in wanted]
    assert found == sorted(found), order.read_text()
    assert (root / "opt/buildbarn/compose.tiered.yaml").is_file() and (volume / "bb-hot-index").is_dir()
    assert all((root / f"buildbarn/tiered/{name}/persistent_state").is_dir() for name in ("cs-hot", "cms", "ac"))
    units = root / "etc/systemd/system"
    for name in ("z8build.slice", "system.slice.d/10-z8-cpu.conf", "z8build.slice.d/10-z8-cpu.conf", "z8-infer.service",
                 "z8-buildbarn.service", "z8-buildbarn-worker.service", "z8-buildbarn-worker.service.d/80-z8-cpu.conf"):
        assert (units / name).is_file(), name
    stub(fake_bin / "systemctl", 'echo "$*" >> "$Z8_FIXTURE/systemctl.log"')

    # Buck2 has to use the worker for the first tree and the cache for the second.
    stub(fake_bin / "curl", ":")
    stub(fake_bin / "sha256sum", ":")
    (root / "buck2").write_text("""#!/usr/bin/env bash
case "$1" in
    build) [[ -f platforms/executor.bzl ]] && printf '#!/bin/sh\\ntail -n 1 hello.cpp\\n' > result && chmod 755 result ;;
    log) printf 'build\\troot//:hello (cxx)\\t%s\\tdigest\\n' "$(cat "$Z8_FIXTURE/${PWD##*/}")" ;;
esac
""")
    stub(fake_bin / "zstd", 'cp "$Z8_FIXTURE/buck2" "${!#}"')
    (root / "first").write_text("re(OSFamily=linux)")
    for second, code in (("re(OSFamily=linux)", 2), ("cache", 0)):
        (root / "second").write_text(second)
        result = run("i5-buck2", target=build_step)
        assert result.returncode == code and ("\nPASS: " in result.stdout) == (code == 0), result.stdout + result.stderr
    assert (root / ".buckconfig.d/80-z8-farm.buckconfig").is_file()

    # Maya gets the four V100s by their numbers, whichever number the P1000 has, and only beside the 580 driver.
    maya, commit, v100 = root / "project-maya", "db0d0a23bd89298e04249e95fef00c9a44aa09bc", "Tesla V100-SXM2-16GB"
    stub(fake_bin / "git", record + """
if [[ "$1" == apply ]]; then
    [[ ! -e "$Z8_FIXTURE/patch-broken" ]] || exit 1
    case "$*" in
        *--numstat*) printf '3\t1\tsrc/ds4/ds4_model.cu\n9\t0\tsrc/ds4/ds4_mesh_ar.cuh\n' ;;
        *--reverse*--check*) [[ -e "$Z8_FIXTURE/patch-in" ]] ;;
        *--check*) [[ ! -e "$Z8_FIXTURE/patch-in" && ! -e "$Z8_FIXTURE/patch-old" ]] ;;
        *--reverse*) rm "$Z8_FIXTURE/patch-in" ;;
        *) touch "$Z8_FIXTURE/patch-in" ;;
    esac
    exit
fi
# (An earlier version of the patch is gone once the file it changed is the commit's again.)
if [[ "$1" == cat-file ]]; then [[ "$3" == HEAD:src/ds4/ds4_model.cu ]]; exit; fi
if [[ "$1" == checkout ]]; then rm -f "$Z8_FIXTURE/patch-old"; exit; fi
case "${3:-}" in
    rev-parse) cat "$Z8_FIXTURE/maya-head" 2>/dev/null || true ;;
    checkout) cp "$Z8_FIXTURE/maya.sh" "$2/maya.sh" ;;
esac
[[ "$1" != init ]] || mkdir -p "$2/.git"
""")
    stub(root / "maya.sh", 'printf "maya.sh %s %s\\n" "$MAYA_UPDATE_CHECK" "$*" >> "$Z8_FIXTURE/build.log"\n'
         'dma=${DS4_FLOW_COPY_DMA:-0} cut=${DS4_CHUNK_AUTO:-0}\n'
         '[[ "$1" != --bench && "$1" != --parallel ]] || echo "${1#--} $dma $cut" >> "$Z8_FIXTURE/settings.log"\n'
         '[[ "$1" != --bench || $cut != 1 || ! -e "$Z8_FIXTURE/cut-fails" ]] || exit 3\n'
         # A speed test with a config of its own: the engine arguments in it, and which settings came with it.
         '[[ "${2:-}" != --config ]] || echo "layout $(jq -c .args "$3") ${DS4_AR_P2P:-0}${DS4_FLOW_TP:-0}'
         '${MAYA_DS4_TP_GGUF_UNEVEN:-0}${DS4_PROF:-0}${DS4_FLOW_STATS:-0}" >> "$Z8_FIXTURE/layout.log"\n'
         '[[ "$1" != --bench || "${DS4_FLOW_TP:-0}" != 1 || ! -e "$Z8_FIXTURE/together-fails" ]] || exit 3\n'
         'bonus=0; [[ $dma$cut != 00 || ! -e "$Z8_FIXTURE/unchanged-wins" ]] || bonus=900\n'
         # A result line as Maya writes it. The 8K prompt reads fastest with the smaller chunks alone.
         '[[ "$1" != --bench ]] || { cp "$Z8_FIXTURE/engine.log" maya-bench.log; echo "result | decode 54.2 (37.8-59.3) | prompt 2K 129 / 8K '
         '$(( 334 + bonus + 66 * dma + 266 * cut - 116 * dma * cut )).5 | 2026-12-31" >> maya-bench-results.txt; [[ -e "$Z8_FIXTURE/quick" ]] || sleep 1; }\n'
         '[[ "$1" != --parallel ]] || echo "kept $MAYA_DS4_SLOT_KEEP $MAYA_DS4_SLOT_DIR" >> "$Z8_FIXTURE/kept.log"\n'
         '[[ "$1" != --parallel || -e "$Z8_FIXTURE/server-dies" ]] || exec sleep 30\n'
         'exit "$(cat "$Z8_FIXTURE/maya-exit" 2>/dev/null || echo 0)"')
    copied = "ds4: 9000 of the CPU lane's 9000 experts copied into RAM (128.0 GB, 2 NUMA parts) in 60.0 s"
    streams = "".join(f"ds4 prompt stream, CUDA{card}: {size} tokens in 9000 ms; 700 experts streamed\n" for size in (2048, 8192) for card in range(4))
    (root / "engine.log").write_text(f"ds4: loading\nds4: tensor parallel 2 -> 1: the shapes do not split\n{copied}\n{streams}")
    stub(fake_bin / "pgrep", "echo 4242")
    stub(fake_bin / "numastat", 'echo "numastat $*"\necho x >> "$Z8_FIXTURE/samples"\n'
         '(( $(wc -l < "$Z8_FIXTURE/samples") == 2 )) && echo "Total  55744.98  71580.62  0.00  0.00  127325.59" || '
         'echo "Total  19374.21  36677.93  0.00  0.00  56052.14"')
    stub(fake_bin / "sleep", '[[ "$1" != 20 ]] || exec /usr/bin/sleep 0.15\nexec /usr/bin/sleep "$@"')
    stub(fake_bin / "apt-get", record + '[[ "$1" != -s ]] || cat "$Z8_FIXTURE/apt-plan"')
    source = "Ubuntu:26.04/resolute [amd64])"
    plan = (f"Inst gcc-13 (13.4.0-10ubuntu1.1 {source}\nInst nvidia-firmware-580-580.196.11 (580.196.11-0ubuntu0.26.04.1 {source}\n"
            f"Inst libnvidia-ml-dev (12.4.127~12.4.1-8 {source}\nInst nvidia-cuda-toolkit (12.4.131~12.4.1-8 {source}\n")
    (root / "apt-plan").write_text(plan)
    (root / "gpu-index").write_text(f"0, Quadro P1000\n1, {v100}\n2, {v100}\n3, {v100}\n")
    order.unlink()
    result = run("i6-maya-setup", target=build_step)
    assert result.returncode == 2 and "Expected four V100s, found: 1,2,3" in result.stdout and not order.exists(), result.stdout
    (root / "gpu-index").write_text(f"0, Quadro P1000\n1, {v100}\n2, {v100}\n3, {v100}\n4, {v100}\n")
    (root / "unmounted").touch()
    result = run("i6-maya-setup", target=build_step)
    assert result.returncode != 0 and not order.exists(), result.stdout
    (root / "unmounted").unlink()
    (root / "apt-plan").write_text(plan + f"Inst nvidia-kernel-common-595 (595.112.13-0ubuntu0.26.04.1 {source}\n"
                                   f"Inst libnvidia-compute-595 (595.112.13-0ubuntu0.26.04.1 {source}\n")
    result = run("i6-maya-setup", target=build_step)
    assert result.returncode == 2 and "driver branch: nvidia-kernel-common-595, libnvidia-compute-595" in result.stdout, result.stdout
    assert "apt-get install -y" not in order.read_text() and not maya.exists(), order.read_text()
    (root / "apt-plan").write_text(plan)
    order.unlink()
    result = run("i6-maya-setup", target=build_step)
    assert result.returncode == 0, result.stdout + result.stderr
    lines, packages = order.read_text().splitlines(), "--no-install-recommends nvidia-cuda-toolkit g++ python3-venv curl git"
    wanted = ["apt-get update", f"apt-get -s install {packages}", f"apt-get install -y {packages}", f"git init {maya}",
              f"git -C {maya} fetch --depth=1 https://github.com/mw00/project-maya.git {commit}",
              f"git -C {maya} checkout --detach FETCH_HEAD", f"xfs_io -c extsize 2m {volume}/maya",
              f"maya.sh 0 --setup --yes --plain --model deepseek-1214-maya-m --gpus 1,2,3,4 --no-vision "
              f"--models-dir {volume}/maya --context 131072 --download-model --no-start --port 18000"]
    assert [line for line in lines if line in wanted] == wanted, order.read_text()
    assert (volume / "maya").is_dir()
    # A second run keeps the checkout, and Maya's own exit status is the step's.
    (root / "maya-head").write_text(commit + "\n")
    (root / "maya-exit").write_text("3\n")
    order.unlink()
    result = run("i6-maya-setup", target=build_step)
    assert result.returncode == 3 and not re.search(r"^git (init|.* fetch) ", order.read_text(), re.M), result.stdout + order.read_text()
    order.unlink()
    began = time.monotonic()
    result = run("i6-maya-bench", target=build_step)
    # The engine's own lines about its memory, then the fullest sample of it by node and of the cards: the second
    # of several here, not the last, which may show an engine that is giving its memory back.
    shown = f"ds4: tensor parallel 2 -> 1: the shapes do not split\n{copied}\n+ cat "
    assert result.returncode == 3 and shown in result.stdout and "ds4: loading" not in result.stdout, result.stdout
    assert len((root / "samples").read_text().splitlines()) > 3, "too few samples to tell the fullest from the last"
    assert "\nnumastat -p 4242\nTotal  55744.98  71580.62  0.00  0.00  127325.59\ngpu-memory\n+ kernel_events\n" in result.stdout, result.stdout
    assert "56052.14" not in result.stdout, result.stdout
    assert time.monotonic() - began < 10, "the sampler held the step open"
    (root / "maya-exit").write_text("0\n")
    result = run("i6-maya-bench", target=build_step)
    assert result.returncode == 0 and order.read_text() == "maya.sh 0 --bench\n" * 2, result.stdout + order.read_text()
    result = run("i6-maya-calibrate", target=build_step)
    assert result.returncode == 0 and order.read_text().endswith("maya.sh 0 --calibrate --no-start\n"), result.stdout

    # The load test serves with each setting in turn, waits for an answer first, and stops the server again.
    stub(fake_bin / "pgrep", "exit 1")
    stub(fake_bin / "curl", record + """[[ ! -e "$Z8_FIXTURE/server-dies" ]] || exit 7
case "$*" in *' -d '*) ;; */v1/models) echo '{"data": [{"id": "deepseek-1214"}]}' ;; esac""")
    (maya / ".venv/bin").mkdir(parents=True)
    # The stand-in for Maya's load tool writes its result file as the tool does, with two kinds of error when it fails.
    stub(maya / ".venv/bin/python", record + """if [[ "$1" == -c ]]; then cat "$Z8_FIXTURE/source-hash"; exit; fi
while (( $# > 1 )); do [[ "$1" != --out ]] || out=$2; shift; done
status=$(cat "$Z8_FIXTURE/load-exit" 2>/dev/null || echo 0)
[[ "$out" != *"$(cat "$Z8_FIXTURE/load-fails" 2>/dev/null || echo none)"-* ]] || status=1
if (( status )); then
    echo '{"requests": [{"t_done": 1}, {"error": "drain timeout"}, {"error": "timed out"}, {"error": "drain timeout"}]}' > "$out"
else
    echo '{"requests": [{"t_done": 1}]}' > "$out"
fi
exit "$status"
""")
    for wrong in ("9", "0k", "4x"):
        result = run("i6-maya-load", wrong, target=build_step)
        assert result.returncode == 2 and "from 1 to 8" in result.stdout, result.stdout
    order.unlink()
    result = run("i6-maya-load", target=build_step)
    assert result.returncode == 0, result.stdout + result.stderr
    lines = [line for line in order.read_text().splitlines() if not line.startswith("curl -fsS -m 10 ")]
    assert len(lines) == 6 and [lines[0], lines[3]] == ["maya.sh 0 --parallel 4"] * 2, lines
    asked = '"model":"deepseek-1214"'
    assert all(asked in lines[n] and lines[n].endswith(" http://127.0.0.1:18000/v1/chat/completions") for n in (1, 4)), lines
    wanted = "python tools/agent_bench.py run --url http://127.0.0.1:18000 --clients 4 --seed 42 --duration 900 --warmup 180"
    assert all(lines[n].startswith(f"{wanted} --label p{mode} --out runs/p{mode}-") for n, mode in ((2, "4"), (5, "4k"))), lines
    # Only the second server keeps conversations, each in a folder of its own that is gone afterwards.
    kept = [line.split() for line in (root / "kept.log").read_text().splitlines()]
    assert [line[1] for line in kept] == ["0", "1"] and kept[0][2] != kept[1][2], kept
    assert all(line[2].startswith(f"{maya}/runs/kept-p") and not Path(line[2]).exists() for line in kept), kept
    assert not subprocess.run(["pgrep", "-f", f"{maya}/maya.sh"], capture_output=True).stdout, "a server was left running"
    # Failed requests with the first setting: their kinds are counted, the second setting still runs, and the step fails.
    (root / "load-fails").write_text("p2\n")
    order.unlink()
    result = run("i6-maya-load", "2", "4k", target=build_step)
    assert result.returncode == 2 and "Requests failed in the load test with these slots: 2. " in result.stdout, result.stdout
    assert re.search(r"\n +2 drain timeout\n +1 timed out\n", result.stdout), result.stdout
    assert [line for line in order.read_text().splitlines() if line.startswith("maya.sh ")] == ["maya.sh 0 --parallel 2", "maya.sh 0 --parallel 4"]
    (root / "load-fails").unlink()
    (root / "server-dies").touch()
    order.unlink()
    result = run("i6-maya-load", "2", target=build_step)
    assert result.returncode == 2 and "agent_bench" not in order.read_text(), result.stdout + order.read_text()
    assert "these slots: 2. " in result.stdout, result.stdout
    (root / "server-dies").unlink()

    # The two settings for reading prompts: a speed test with neither, each and both, then the load test with the one
    # that read the 8K prompt fastest, here the smaller chunks alone.
    (root / "quick").touch()
    settings = root / "settings.log"
    settings.unlink()
    order.unlink()
    for wrong in ("4", "DS4_CHUNK_AUTO", "ds4_chunk_auto=1", "DS4_CHUNK_AUTO=1;reboot", "DS4_CHUNK_AUTO=$(reboot)"):
        result = run("i6-maya-read", wrong, target=build_step)
        assert result.returncode == 2 and "NAME=VALUE" in result.stdout and not order.exists(), result.stdout
    result = run("i6-maya-read", target=build_step)
    assert result.returncode == 0, result.stdout + result.stderr
    assert settings.read_text().splitlines() == ["bench 0 0", "bench 1 0", "bench 0 1", "bench 1 1", "parallel 0 1"], settings.read_text()
    table = "".join(f"| decode 54.2 (37.8-59.3) | prompt 2K 129 / 8K {speed}.5 | {name}\n" for speed, name in (
        (334, "nothing changed"), (400, "DS4_FLOW_COPY_DMA=1"), (600, "DS4_CHUNK_AUTO=1"), (550, "DS4_FLOW_COPY_DMA=1 DS4_CHUNK_AUTO=1")))
    assert f"\n\n{table}+ " in result.stdout and "\n===== load test with: DS4_CHUNK_AUTO=1 =====\n" in result.stdout, result.stdout
    assert "+ env MAYA_UPDATE_CHECK=0 DS4_FLOW_STATS=1 DS4_FLOW_COPY_DMA=1 DS4_CHUNK_AUTO=1 ./maya.sh --bench\n" in result.stdout, result.stdout
    # After each speed test, what the engine said about the last prompt, the 8K one: a line a card.
    last = "".join(f"ds4 prompt stream, CUDA{card}: 8192 tokens in 9000 ms; 700 experts streamed\n" for card in range(4))
    assert result.stdout.count(f"\n{last}") == 4 and "CUDA3: 2048 tokens" not in result.stdout, result.stdout
    lines = [line for line in order.read_text().splitlines() if line.startswith(("maya.sh ", "python "))]
    assert lines[:5] == ["maya.sh 0 --bench"] * 4 + ["maya.sh 0 --parallel 4"] and " --label p4k --out runs/p4k-" in lines[5] and len(lines) == 6, lines
    assert (root / "kept.log").read_text().splitlines()[-1].startswith("kept 1 "), (root / "kept.log").read_text()
    # A setting that the engine does not survive is left out: the load test then takes the fastest of the others.
    (root / "cut-fails").touch()
    settings.unlink()
    result = run("i6-maya-read", target=build_step)
    assert result.returncode == 0 and settings.read_text().splitlines()[-1] == "parallel 1 0", result.stdout + settings.read_text()
    failed = "\n| the speed test failed with exit status 3 | "
    assert all(f"{failed}{name}\n" in result.stdout for name in ("DS4_CHUNK_AUTO=1", "DS4_FLOW_COPY_DMA=1 DS4_CHUNK_AUTO=1")), result.stdout
    assert "\n===== load test with: DS4_FLOW_COPY_DMA=1 =====\n" in result.stdout, result.stdout
    (root / "cut-fails").unlink()
    # Sets of settings given as arguments are tried in place of the usual four.
    settings.unlink()
    result = run("i6-maya-read", "DS4_CHUNK_AUTO=1", "DS4_FLOW_COPY_DMA=1 DS4_CHUNK_AUTO=1 DS4_YOCO_FLOW=1", target=build_step)
    assert result.returncode == 0, result.stdout + result.stderr
    assert settings.read_text().splitlines() == ["bench 0 1", "bench 1 1", "parallel 0 1"], settings.read_text()
    assert "\n===== speed test with: DS4_FLOW_COPY_DMA=1 DS4_CHUNK_AUTO=1 DS4_YOCO_FLOW=1 =====\n" in result.stdout, result.stdout
    # With nothing changed being the fastest, the load test runs as it is; with no result at all, nothing is served.
    (root / "unchanged-wins").touch()
    settings.unlink()
    result = run("i6-maya-read", target=build_step)
    assert result.returncode == 0 and settings.read_text().splitlines()[-1] == "parallel 0 0", result.stdout + settings.read_text()
    assert "\n===== load test with: nothing changed =====\n" in result.stdout, result.stdout
    (root / "unchanged-wins").unlink()
    (root / "maya-exit").write_text("3\n")
    settings.unlink()
    result = run("i6-maya-read", target=build_step)
    assert result.returncode == 2 and "No speed test gave a result." in result.stdout, result.stdout
    assert settings.read_text().splitlines() == ["bench 0 0", "bench 1 0", "bench 0 1", "bench 1 1"], settings.read_text()
    (root / "maya-exit").write_text("0\n")
    (root / "quick").unlink()

    # The two layouts: a speed test of each with a copy of the config that names its grouping, the engine's own lines
    # after each, and Maya's config left as it was.
    config, layouts = maya / "maya-deepseek-1214-maya-m.json", ("pipeline", "together")
    result = run("i6-maya-layout", target=build_step)
    assert result.returncode == 2 and "config is missing" in result.stdout, result.stdout
    original = '{"exe": "x", "args": ["--pack", "p", "--tp", "2", "--parallel", "4"]}\n'
    config.write_text(original)
    (root / "quick").touch()
    order.unlink()
    result = run("i6-maya-layout", "4", target=build_step)
    assert result.returncode == 2 and "Unknown layout: 4" in result.stdout and not order.exists(), result.stdout
    result = run("i6-maya-layout", target=build_step)
    assert result.returncode == 0, result.stdout + result.stderr
    with_tp = lambda tp: f'layout ["--pack","p","--tp","{tp}","--parallel","4"] '
    # No run asks for the sums over NVLink: the machine stopped answering in that one.
    assert (root / "layout.log").read_text().splitlines() == [with_tp(1) + "00011", with_tp(4) + "01111"]
    assert "DS4_AR_P2P" not in result.stdout, result.stdout
    assert config.read_text() == original and not list((maya / "runs").glob("layout-*.json"))
    assert all((maya / "runs" / f"layout-{name}.log").read_text() == (root / "engine.log").read_text() for name in layouts)
    assert [line for line in order.read_text().splitlines() if line.startswith("maya.sh ")] == [
        f"maya.sh 0 --bench --config {maya}/runs/layout-{name}.json" for name in layouts], order.read_text()
    assert result.stdout.count("\nds4: tensor parallel 2 -> 1: the shapes do not split\n") == 2, result.stdout
    assert result.stdout.count("\nds4 prompt stream, CUDA3: 8192 tokens in 9000 ms; 700 experts streamed\n") == 2, result.stdout
    table = "".join(f"| decode 54.2 (37.8-59.3) | prompt 2K 129 / 8K 334.5 | {name}\n" for name in layouts)
    assert f"\n\n{table}+ " in result.stdout, result.stdout
    # A config that names no grouping gets one. A layout whose speed test fails is named, after the others ran, and
    # keeps no log from an earlier run.
    config.write_text('{"args": ["--pack", "p"]}\n')
    (root / "together-fails").touch()
    (root / "layout.log").unlink()
    result = run("i6-maya-layout", target=build_step)
    assert result.returncode == 2 and "failed with these layouts: together. " in result.stdout, result.stdout
    assert (root / "layout.log").read_text().splitlines()[0] == 'layout ["--pack","p","--tp","1"] 00011', (root / "layout.log").read_text()
    assert "\n| the speed test failed with exit status 3 | together\n" in result.stdout, result.stdout
    assert sorted(path.name for path in (maya / "runs").glob("layout-*")) == ["layout-pipeline.log"]
    (root / "together-fails").unlink()
    # Named layouts and their settings. The mesh ones need the patch in Maya, and count only when the engine says that
    # it took the mesh: without it the engine keeps its own transport and the numbers would be another layout's.
    config.write_text(original)
    (root / "layout.log").unlink()
    result = run("i6-maya-layout", "pipeline-direct", "together-direct", target=build_step)
    assert result.returncode == 0, result.stdout + result.stderr
    assert "+ timeout 1500 env MAYA_UPDATE_CHECK=0 DS4_PROF=1 DS4_FLOW_STATS=1 DS4_FLOW=0 ./maya.sh --bench " in result.stdout, result.stdout
    assert (root / "layout.log").read_text().splitlines() == [with_tp(1) + "00011", with_tp(4) + "00111"], (root / "layout.log").read_text()
    order.unlink()
    result = run("i6-maya-layout", "pipeline", "mesh-push", target=build_step)
    assert result.returncode == 2 and "need the patch in Maya first" in result.stdout, result.stdout
    assert not [line for line in order.read_text().splitlines() if line.startswith("maya.sh ")], order.read_text()
    (root / "patch-in").touch()
    result = run("i6-maya-layout", "mesh-push", target=build_step)
    assert result.returncode == 2 and "The engine did not take the mesh for mesh-push" in result.stdout, result.stdout
    plain = (root / "engine.log").read_text()
    (root / "engine.log").write_text(plain + "ds4: mesh all-reduce (pull) on the group of 4 from GPU1: every pair\n")
    (volume / "maya" / "pack").mkdir(exist_ok=True)
    (volume / "maya" / "pack" / "lane-times.txt").write_text("cpu 0.41 ms, pcie 9.8 ms\n")
    for wrong in ("mesh-both", "mesh-push-one-flow", "mesh-pull-flowing"):
        result = run("i6-maya-layout", wrong, target=build_step)
        assert result.returncode == 2 and f"Unknown layout: {wrong}" in result.stdout, result.stdout
    result = run("i6-maya-layout", "mesh-pull-one", "mesh-pull-flow-one", target=build_step)
    assert result.returncode == 0, result.stdout + result.stderr
    assert "MAYA_DS4_TP_GGUF_UNEVEN=1 MAYA_DS4_AR_MESH=pull MAYA_DS4_AR_MESH_TWO_FROM=0 ./maya.sh --bench " in result.stdout, result.stdout
    assert ("MAYA_DS4_TP_GGUF_UNEVEN=1 DS4_FLOW_TP=1 MAYA_DS4_AR_MESH=pull MAYA_DS4_AR_MESH_TWO_FROM=0 ./maya.sh --bench "
            in result.stdout), result.stdout
    result = run("i6-maya-layout", "mesh-pull", "mesh-push-flow", target=build_step)
    assert result.returncode == 0, result.stdout + result.stderr
    assert re.search(r"\n===== lane-times.txt =====\n\+ find .*\ncpu 0.41 ms, pcie 9.8 ms\n", result.stdout), result.stdout
    assert "MAYA_DS4_TP_GGUF_UNEVEN=1 MAYA_DS4_AR_MESH=pull ./maya.sh --bench " in result.stdout, result.stdout
    assert "MAYA_DS4_TP_GGUF_UNEVEN=1 DS4_FLOW_TP=1 MAYA_DS4_AR_MESH=push ./maya.sh --bench " in result.stdout, result.stdout
    assert "+ sudo sysctl -w kernel.hardlockup_panic=1 kernel.softlockup_panic=1 kernel.panic=30\n" in result.stdout, result.stdout
    assert "\n| decode 54.2 (37.8-59.3) | prompt 2K 129 / 8K 334.5 | mesh-pull\n" in result.stdout, result.stdout
    (root / "engine.log").write_text(plain)

    # The patch goes into Maya at the pinned commit only, the engine is compiled, and the hash that Maya keeps of its
    # sources is brought up to date. Asked twice, it is left in; "off" takes it out again.
    (maya / "build").mkdir()
    (maya / "build" / "maya-ds4").touch()
    stamp = maya / "build" / "MAYA-BUILD.json"
    stamp.write_text('{"src": "3425526af7e76ada", "archs": [70]}\n')
    (root / "source-hash").write_text("8f8733db402600a8\n")
    stub(maya / ".venv/bin/ninja", record)
    patch = build_step.parent.parent / "inference" / "maya-mesh-allreduce.patch"   # (beside this test's copy of the kit)
    (root / "patch-in").unlink()
    for wrong in (("sideways",), ("on", "off")):
        result = run("i6-maya-mesh", *wrong, target=build_step)
        assert result.returncode == 2 and "Supply on or off" in result.stdout, result.stdout
    (root / "maya-head").write_text("0" * 40 + "\n")
    order.unlink()
    result = run("i6-maya-mesh", target=build_step)
    assert result.returncode == 2 and "not at the commit" in result.stdout and "apply" not in order.read_text(), result.stdout
    (root / "maya-head").write_text(commit + "\n")
    order.unlink()
    result = run("i6-maya-mesh", target=build_step)
    assert result.returncode == 0, result.stdout + result.stderr
    lines = order.read_text().splitlines()
    assert lines[1:] == [f"git apply --reverse --check {patch}", f"git apply --check {patch}", f"git apply {patch}",
                         "git --no-pager diff --stat", "ninja -C build maya-ds4",
                         "python -c import setup as S; print(S.source_hash(S.ENGINE_SOURCES))"], lines
    assert json.loads(stamp.read_text()) == {"src": "8f8733db402600a8", "archs": [70]} and (root / "patch-in").exists()
    result = run("i6-maya-mesh", "on", target=build_step)
    assert result.returncode == 0 and "The patch is in already." in result.stdout and (root / "patch-in").exists(), result.stdout
    result = run("i6-maya-mesh", "off", target=build_step)
    assert result.returncode == 0 and not (root / "patch-in").exists(), result.stdout + result.stderr
    result = run("i6-maya-mesh", "off", target=build_step)
    assert result.returncode == 0 and "The patch is not in." in result.stdout, result.stdout
    (root / "patch-broken").touch()
    order.unlink()
    result = run("i6-maya-mesh", target=build_step)
    assert result.returncode == 2 and "does not fit" in result.stdout and "ninja" not in order.read_text(), result.stdout
    (root / "patch-broken").unlink()
    # An earlier version of the patch is in: the file it changed goes back to the commit's and the file it added goes,
    # then the patch goes in. "off" leaves the commit's files.
    for mode in ("on", "off"):
        (root / "patch-in").unlink(missing_ok=True)
        (root / "patch-old").touch()
        (maya / "src" / "ds4").mkdir(parents=True, exist_ok=True)
        (maya / "src" / "ds4" / "ds4_mesh_ar.cuh").write_text("an earlier version\n")
        order.unlink()
        result = run("i6-maya-mesh", mode, target=build_step)
        assert result.returncode == 0, result.stdout + result.stderr
        lines = order.read_text().splitlines()
        assert lines[1:8] == [f"git apply --reverse --check {patch}", f"git apply --check {patch}", f"git apply --numstat {patch}",
                              "git cat-file -e HEAD:src/ds4/ds4_model.cu", "git checkout -q HEAD -- src/ds4/ds4_model.cu",
                              "git cat-file -e HEAD:src/ds4/ds4_mesh_ar.cuh", f"git apply --check {patch}"], lines
        assert (lines[8] == f"git apply {patch}") == (mode == "on") and "ninja -C build maya-ds4" in lines, lines
        assert not (maya / "src" / "ds4" / "ds4_mesh_ar.cuh").exists() and (root / "patch-in").exists() == (mode == "on")
        assert ("The patch is not in." in result.stdout) == (mode == "off"), result.stdout
    # A hash that is none stops the step before it writes Maya's record.
    (root / "source-hash").write_text("Traceback\n")
    result = run("i6-maya-mesh", target=build_step)
    assert result.returncode == 2 and "gave no hash" in result.stdout, result.stdout
    assert json.loads(stamp.read_text())["src"] == "8f8733db402600a8"
    (root / "patch-in").unlink()
    (root / "quick").unlink()

    # After a freeze: the report reads the kernel's log of the start before this one, shows the layout run that was
    # cut short and the engine's last lines, and removes the config copy that run left behind.
    stub(fake_bin / "journalctl", 'echo "journal $*"')
    (maya / "runs" / "layout-together-nvlink.json").write_text("{}\n")
    direct = "ds4: DS4_AR_P2P: 673.7 MB of all-reduce buffers in their group's first GPU, peers reaching them directly"
    (maya / "maya-bench.log").write_text(f"ds4: loading 3\n{direct}\nnoise\nds4 prompt stream, CUDA0: 2048 tokens\n")
    result = run("i6-crash-report", "now", target=build_step)
    assert result.returncode == 2, result.stdout
    result = run("i6-crash-report", target=build_step)
    assert result.returncode == 0, result.stdout + result.stderr
    # (This test's copy of the script has every " -b " as " -f ", for the block devices that are files here.)
    assert "\njournal -k -f -1 --no-pager\n" in result.stdout and "\njournal -f -1 --no-pager\n" in result.stdout, result.stdout
    assert re.search(r"\njournal -k -f -1 --no-pager -g Xid\|NVRM\|.*lockup.*\n", result.stdout), result.stdout
    assert "\nGPU 1: Tesla V100-SXM2-16GB\n" in result.stdout and "\nGPU1 X NV2 NV2 NV2\n" in result.stdout, result.stdout
    # The newest layout run is the last one above, with the mesh layouts.
    assert "\n===== mesh-push-flow: --tp 4 MAYA_DS4_TP_GGUF_UNEVEN=1 DS4_FLOW_TP=1 MAYA_DS4_AR_MESH=push =====\n" in result.stdout, result.stdout
    assert f"\n{direct}\nds4 prompt stream, CUDA0: 2048 tokens\n" in result.stdout and "\nnoise\n" not in result.stdout, result.stdout
    assert "\nds4: loading 3\n" not in result.stdout and not list((maya / "runs").glob("layout-*.json")), result.stdout
    stub(fake_bin / "journalctl", "echo kernel-capture")

    # The NVLink test: compiled for the V100s and run on them, the P1000 left out, first reading the other cards' rows
    # and then storing rows into them, with the kernel told to restart after a lockup and its settings put back.
    kept_sysctl = (fake_bin / "sysctl").read_text()
    stub(fake_bin / "sysctl", record + '[[ "$1" != -n ]] || printf "0\\n1\\n5\\n"')
    stub(fake_bin / "nvcc", record + """while (( $# > 1 )); do [[ "$1" != -o ]] || out=$2; shift; done
printf '%s\\n' '#!/bin/bash' 'echo "peer-sum $CUDA_DEVICE_ORDER $CUDA_VISIBLE_DEVICES $*" >> "$Z8_FIXTURE/build.log"' \\
    'exit "$(cat "$Z8_FIXTURE/peer-exit" 2>/dev/null || echo 0)"' > "$out"
chmod +x "$out"
""")
    nvlink = root / "z8-burnin" / "nvlink"
    stub(fake_bin / "pgrep", "echo 4242")
    order.unlink()
    result = run("i6-nvlink", target=build_step)
    assert result.returncode == 2 and "Stop Maya first" in result.stdout and not order.exists(), result.stdout
    stub(fake_bin / "pgrep", "exit 1")
    result = run("i6-nvlink", target=build_step)
    assert result.returncode == 0, result.stdout + result.stderr
    lines = order.read_text().splitlines()
    peer = f"peer-sum PCI_BUS_ID 1,2,3,4 {nvlink}/progress.txt "
    assert lines == [
        f"nvcc -O3 -std=c++17 -arch=sm_70 -Xcompiler=-pthread host/peer-sum.cu -o {nvlink}/peer-sum",
        "sysctl -n kernel.hardlockup_panic kernel.softlockup_panic kernel.panic",
        "sysctl -w kernel.hardlockup_panic=1 kernel.softlockup_panic=1 kernel.panic=30",
        peer + "20 0 0 pull 1 16 64 256", peer + "20 0 1 pull 64 256 512", peer + "50 11 1 pull 64 256 512",
        peer + "20 0 0 push 1 16 64 256", peer + "20 0 1 push 64 256 512", peer + "50 11 1 push 64 256 512",
        "sysctl -w kernel.hardlockup_panic=0 kernel.softlockup_panic=1 kernel.panic=5"], lines
    assert re.fullmatch(r"run of \S+ on cards 1,2,3,4\n", (nvlink / "progress.txt").read_text()), (nvlink / "progress.txt").read_text()
    # A test that fails ends the step with its status, after the first run, and the kernel's settings still go back.
    (root / "peer-exit").write_text("1\n")
    order.unlink()
    result = run("i6-nvlink", target=build_step)
    lines = order.read_text().splitlines()
    assert result.returncode == 1 and len([line for line in lines if line.startswith("peer-sum ")]) == 1, result.stdout
    assert lines[-1] == "sysctl -w kernel.hardlockup_panic=0 kernel.softlockup_panic=1 kernel.panic=5", lines
    (root / "peer-exit").unlink()
    (fake_bin / "sysctl").write_text(kept_sysctl)
    (fake_bin / "nvcc").unlink()

    # All of it in one go: the speed test before and after the calibration, then the load test.
    order.unlink()
    (root / "maya-exit").write_text("3\n")
    result = run("i6-maya-all", target=build_step)
    assert result.returncode == 3 and "--bench" not in order.read_text(), result.stdout + order.read_text()
    (root / "maya-exit").write_text("0\n")
    (maya / "maya-bench-results.txt").unlink()
    order.unlink()
    result = run("i6-maya-all", target=build_step)
    assert result.returncode == 0, result.stdout + result.stderr
    stages = [line.split(" ", 2)[2].split(" --model")[0] for line in order.read_text().splitlines() if line.startswith("maya.sh ")]
    assert stages == ["--setup --yes --plain", "--bench", "--calibrate --no-start", "--bench", "--parallel 4", "--parallel 4"], stages
    line = "result | decode 54.2 (37.8-59.3) | prompt 2K 129 / 8K 334.5 | 2026-12-31"
    assert f"\n{line}\n{line}\n+ step=i6-maya-load\n" in result.stdout and "\n===== i6-maya-load at " in result.stdout, result.stdout
    assert "is-active z8-cpu-power-limit.service" in (root / "systemctl.log").read_text()
    # A lost SSH connection closes the terminal in the middle: the run goes on to its end and keeps its log.
    order.unlink()
    child, terminal = pty.fork()
    if child == 0:
        os.execvpe("bash", ["bash", str(build_step), "i6-maya-all"], env)
    seen = b""
    while b"===== i6-maya-bench" not in seen:
        seen += os.read(terminal, 4096)
    os.close(terminal)
    deadline = time.monotonic() + 30
    while os.waitpid(child, os.WNOHANG) == (0, 0):
        assert time.monotonic() < deadline, "the run did not end after the terminal had closed"
        time.sleep(0.2)
    stages = [line.split(" ", 2)[2].split(" --model")[0] for line in order.read_text().splitlines() if line.startswith("maya.sh ")]
    assert stages == ["--setup --yes --plain", "--bench", "--calibrate --no-start", "--bench", "--parallel 4", "--parallel 4"], stages
    logged = max(logs.glob("i6-maya-all-*.log"), key=lambda path: path.stat().st_mtime).read_text()
    assert "\n===== i6-maya-load at " in logged and "\nFinished i6-maya-all: exit 0, " in logged, logged[-600:]
    stub(fake_bin / "apt-get", record)
    for tool in ("git", "pgrep", "numastat", "sleep"):
        (fake_bin / tool).unlink()

    for tool in ("curl", "xfs_io", "docker", "zstd", "sha256sum"):
        (fake_bin / tool).unlink()

    # Each node with CPUs gets the demotion check; the slow nodes have none.
    for node, cpus in enumerate(("0-25,52-77", "26-51,78-103", "", "")):
        (root / f"nodes/node{node}").mkdir(parents=True, exist_ok=True)
        (root / f"nodes/node{node}/cpulist").write_text(cpus + "\n")
        (root / f"nodes/node{node}/meminfo").write_text(f"Node {node} MemFree: {200 << 20} kB\n")
    tiers = [{"chardev": f"dax{node - 2}.1", "mode": "system-ram", "target_node": node} for node in (3, 2)]
    (root / "dax.json").write_text(json.dumps(tiers))
    calls.unlink()
    result = run("t3-kmem", target=fixture)
    assert result.returncode == 0, result.stdout + result.stderr
    checks = [line for line in calls.read_text().splitlines() if line.startswith("systemd-run")]
    assert [line.split("numactl ")[1].split(" python3 ")[0] for line in checks] == [
        "--cpunodebind=0 --membind=0", "--cpunodebind=1 --membind=1"], checks
    assert [line.split()[-1] for line in checks] == ["0", "1"] and "pmem-demotion-check.py" in checks[0]

    calls.unlink()
    # The fixture has no power limiter yet, so this run ends right before the load.
    result = run("t3-kmem-stress", target=fixture)
    assert "+ stress_with_ras numactl --interleave=2,3 stressapptest -s 7200 -M 262144 -m 24 -W" in result.stdout, result.stdout
    (root / "nodes/node3/meminfo").write_text(f"Node 3 MemFree: {100 << 20} kB\n")
    result = run("t3-kmem-stress", target=fixture)
    assert result.returncode == 2 and "Node 3 needs more than" in result.stdout, result.stdout
    (root / "dax.json").write_text(json.dumps([dict(tier, mode="devdax") for tier in tiers]))
    result = run("t3-kmem-stress", target=fixture)
    assert result.returncode != 0 and "stressapptest -s" not in result.stdout, result.stdout
    # Hand the shared fixture back as the later steps expect it.
    (fake_bin / "systemd-run").unlink()
    (root / "systemctl.log").unlink()

    net = root / "net"
    nic = net / "enp1s0"
    (nic / "device").mkdir(parents=True)
    (nic / "device/driver").symlink_to("/driver/e1000e")
    (nic / "address").write_text("00:11:22:33:44:55\n")
    (nic / "speed").write_text("1000\n")
    (nic / "duplex").write_text("full\n")
    inv = script.with_name("inventory.sh").read_text()
    (fixture_host / "inventory.sh").write_text(inv.replace("/sys/class/net/", f"{net}/"))
    stub(fake_bin / "lspci", "echo 'Ethernet controller: Intel I219-LM'")
    stub(fake_bin / "nmcli", "echo enp1s0")
    stub(fake_bin / "ethtool", """printf 'Supported link modes: 100baseT/Full\\n    1000baseT/Full\\nSupported pause frame use: No\\n'""")
    stub(fake_bin / "ip", "echo default via 192.0.2.1")
    stub(fake_bin / "getent", "echo archive.ubuntu.com")
    stub(fake_bin / "apt-get", '[[ "$*" == "-o APT::Update::Error-Mode=any update" ]]')
    result = run("t1-network", target=fixture)
    assert result.returncode == 0, result.stdout + result.stderr
    assert "driver=e1000e" in result.stdout and "negotiated speed=1000 Mb/s" in result.stdout
    assert "Supported link modes: 100baseT/Full" in result.stdout and "1000baseT/Full" in result.stdout

    # The CPU steps sample the package temperatures under load and end the load at the stop line.
    workload = fake_bin / "stress-ng"
    stub(fake_bin / "lscpu", 'if [[ "$*" == "--online --parse=SOCKET" ]]; then printf "# Socket\\n0\\n1\\n0\\n"; fi')
    # Speed up the periodic sampler, keeping the first sample inside the workload.
    stub(fake_bin / "sleep", 'exec /bin/sleep 0.05')
    workload.write_text("""#!/usr/bin/env python3
from pathlib import Path
import os
import signal
import sys
from time import sleep
room = Path(os.environ["Z8_FIXTURE"])
def wind_down(signum, frame):
    # A load that takes a moment to end keeps heating meanwhile.
    (room / "hwmon/hwmon1/temp1_input").write_text(os.environ["Z8_SLOW_STOP"] + "000\\n")
    sleep(0.5)
    sys.exit(0)
if "Z8_SLOW_STOP" in os.environ:
    signal.signal(signal.SIGTERM, wind_down)
with (room / "stress.log").open("a") as log:
    print("full", *sys.argv[1:], file=log)
if "Z8_HOLD" in os.environ:
    (room / "under-load").touch()
    sleep(30)
if "Z8_HEAT" in os.environ:
    # The second package heats up while the load runs, and the first one where the test asks for it.
    if "Z8_HEAT_FIRST" in os.environ:
        (room / "hwmon/hwmon0/temp1_input").write_text(os.environ["Z8_HEAT_FIRST"] + "000\\n")
    (room / "hwmon/hwmon1/temp1_input").write_text(os.environ["Z8_HEAT"] + "000\\n")
    sleep(float(os.environ["Z8_HEAT_SECONDS"]))
else:
    sleep(0.4)
""")
    workload.chmod(0o755)
    stress_log = root / "stress.log"

    # The stress steps start only when no package may burst above the cooler rating.
    limiter = script.with_name("cpu-power-limit.sh").read_text()
    (fixture_host / "cpu-power-limit.sh").write_text(limiter.replace("/sys/class/powercap", f"{root}/powercap"))
    limits = []
    for index in (0, 1):
        zone = root / f"powercap/intel-rapl:{index}"
        zone.mkdir(parents=True)
        (zone / "name").write_text(f"package-{index}\n")
        for number, (kind, microwatts, window) in enumerate((("long_term", 205000000, 31981568),
                                                              ("short_term", 266500000, 999424))):
            (zone / f"constraint_{number}_name").write_text(kind + "\n")
            (zone / f"constraint_{number}_power_limit_uw").write_text(f"{microwatts}\n")
            (zone / f"constraint_{number}_time_window_us").write_text(f"{window}\n")
            limits.append(zone / f"constraint_{number}_power_limit_uw")
    result = run("t1-cpu", target=fixture)
    assert result.returncode == 1 and not stress_log.exists(), result.stdout + result.stderr
    assert "package-1 may draw 266.5 W in bursts" in result.stdout and "t1-power-limit" in result.stdout, result.stdout
    # One command applies the level and keeps it after a reboot: the script, the boot unit and the saved level.
    (fixture_host / "systemd").mkdir(exist_ok=True)
    unit = script.with_name("systemd") / "z8-cpu-power-limit.service"
    (fixture_host / "systemd" / unit.name).write_text(unit.read_text())
    example = script.with_name("z8-cpu-power.env.example").read_text()
    (fixture_host / "z8-cpu-power.env.example").write_text(example)
    (root / "etc/systemd/system").mkdir(parents=True, exist_ok=True)
    saved, installed = root / "etc/z8-cpu-power.env", root / "libexec/z8-cpu-power-limit"
    services = root / "systemctl.log"
    level = lambda: [line for line in saved.read_text().splitlines() if not line.startswith("#")]
    assert run("t1-power-limit", "240", target=fixture).returncode == 2
    assert run("t1-power-limit", "195", "205", target=fixture).returncode == 2
    assert {limit.read_text() for limit in limits} == {"205000000\n", "266500000\n"}
    assert not saved.exists() and not installed.exists() and not services.exists()
    # Without a level and without a saved one, the kit default applies and is saved.
    result = run("t1-power-limit", target=fixture)
    assert result.returncode == 0 and "package-1: long-term 165.0 W over 32.0 s, short-term 165.0 W" in result.stdout
    assert {limit.read_text() for limit in limits} == {"165000000\n"}
    assert saved.read_text() == example and level() == ["Z8_CPU_POWER_WATTS=165"]
    assert installed.read_text() == (fixture_host / "cpu-power-limit.sh").read_text() and os.access(installed, os.X_OK)
    assert (root / "etc/systemd/system" / unit.name).read_text() == unit.read_text()
    # The unit is enabled for the next boot and never restarted: a restart would reach the services requiring it.
    assert services.read_text().splitlines()[-2:] == ["daemon-reload", f"enable {unit.name}"], services.read_text()
    result = run("t1-power-limit", "175", target=fixture)
    assert result.returncode == 0 and "package-0: long-term 175.0 W over 32.0 s, short-term 175.0 W" in result.stdout
    assert {limit.read_text() for limit in limits} == {"175000000\n"} and level() == ["Z8_CPU_POWER_WATTS=175"]
    # After a boot the firmware is back at its default; without a level the saved one returns, not the kit default.
    limits[0].write_text("205000000\n")
    limits[1].write_text("266500000\n")
    result = run("t1-power-limit", target=fixture)
    assert result.returncode == 0 and {limit.read_text() for limit in limits} == {"175000000\n"}, result.stdout
    assert level() == ["Z8_CPU_POWER_WATTS=175"]
    # A refused level changes nothing that is saved.
    assert run("t1-power-limit", "240", target=fixture).returncode == 2 and level() == ["Z8_CPU_POWER_WATTS=175"]
    result = run("t1-power-limit", "205", target=fixture)
    assert result.returncode == 0 and {limit.read_text() for limit in limits} == {"205000000\n"}

    def packages(*temperatures):
        for index, temperature in enumerate(temperatures):
            sensor = root / f"hwmon/hwmon{index}"
            sensor.mkdir(parents=True, exist_ok=True)
            (sensor / "temp1_label").write_text(f"Package id {index}\n")
            (sensor / "temp1_input").write_text(f"{temperature}000\n")
            (sensor / "temp1_crit").write_text("93000\n")
            (sensor / "temp1_max").write_text("87000\n")
            (sensor / "temp2_label").write_text("Core 0\n")
            (sensor / "temp2_input").write_text("99000\n")

    def cpu_step(*temperatures, **extra):
        packages(*temperatures)
        stress_log.unlink(missing_ok=True)
        env.update(extra)
        try:
            result = run("t1-cpu", target=fixture)
        finally:
            for name in extra:
                del env[name]
        return result, [line.split()[0] for line in stress_log.read_text().splitlines()] if stress_log.exists() else []

    result, stages = cpu_step(64, 60)
    assert result.returncode == 0 and stages == ["full"], result.stdout + result.stderr
    assert "--cpu-load" not in stress_log.read_text()
    # The line is 6 °C below the critical temperature, whatever the sensor's own high threshold says.
    assert "Package id 0: peak 64 °C, stop line 87 °C\nPackage id 1: peak 60 °C, stop line 87 °C" in result.stdout
    # The peaks are repeated below the trace output, right above the last two lines.
    assert ("Package id 0: peak 64 °C, stop line 87 °C\nPackage id 1: peak 60 °C, stop line 87 °C\n"
            "Finished t1-cpu: exit 0, logger exit 0\nLog: ") in result.stdout, result.stdout
    readings = result.stdout.split("\n[Last package readings in °C, one second apart]\n")[1]
    assert re.search(r"^Package id 0:( 64){2,}\nPackage id 1:( 60){2,}$", readings, re.M), result.stdout
    assert "\nCore 0: " not in result.stdout and "Stopped the load" not in result.stdout, result.stdout
    # The cached sudo credentials are renewed while the load runs, and no longer once the step has ended.
    kept = (root / "sudo-kept.log").read_text()
    assert kept.startswith("kept\n"), kept
    time.sleep(0.3)
    assert (root / "sudo-kept.log").read_text() == kept
    limits[1].write_text("240000000\n")
    result, stages = cpu_step(64, 60, Z8_POWER_CHECK="off")
    assert result.returncode == 0 and stages == ["full"], result.stdout + result.stderr
    limits[1].write_text("205000000\n")

    # A package at its stop line ends a load that would have gone on, and the evidence is still collected.
    started = time.monotonic()
    result, stages = cpu_step(64, 60, Z8_HEAT="88", Z8_HEAT_SECONDS="15")
    assert result.returncode == 1 and stages == ["full"] and time.monotonic() - started < 10, result.stdout
    assert "Stopped the load: Package id 1 reached 88 °C, stop line 87 °C" in result.stdout, result.stdout
    assert "Package id 1: peak 88 °C, stop line 87 °C" in result.stdout
    assert re.search(r"\nStopped the load: Package id 1 reached 88 °C[^\n]*\nFinished t1-cpu: exit 1", result.stdout)
    assert re.search(r"^Package id 1:( 60)* 88", result.stdout, re.M), result.stdout
    assert "RAS --error-count" in result.stdout.split("\n[RAS after stress]\n")[1], result.stdout
    # One degree below the line the load runs to its end.
    result, stages = cpu_step(64, 60, Z8_HEAT="86", Z8_HEAT_SECONDS="1")
    assert result.returncode == 0 and "Package id 1: peak 86 °C" in result.stdout, result.stdout
    # The round that stops the load records both packages, not only the one listed first.
    result, stages = cpu_step(64, 60, Z8_HEAT_FIRST="88", Z8_HEAT="91", Z8_HEAT_SECONDS="15")
    assert result.returncode == 1 and "Stopped the load: Package id 0 reached 88 °C" in result.stdout, result.stdout
    assert "Package id 0: peak 88 °C" in result.stdout and "Package id 1: peak 91 °C" in result.stdout, result.stdout
    # Sampling goes on while a stopped load winds down, so the peak is the real one.
    result, stages = cpu_step(64, 60, Z8_HEAT="88", Z8_HEAT_SECONDS="15", Z8_SLOW_STOP="90")
    assert result.returncode == 1 and "Stopped the load: Package id 1 reached 88 °C" in result.stdout, result.stdout
    assert "Package id 1: peak 90 °C" in result.stdout, result.stdout
    # The override runs the same load without the watchdog.
    result, stages = cpu_step(64, 60, Z8_HEAT="88", Z8_HEAT_SECONDS="1", Z8_THERMAL_GATE="off")
    assert result.returncode == 0 and stages == ["full"], result.stdout + result.stderr
    assert "Stopped the load" not in result.stdout and "Peak package temperature" not in result.stdout

    # No load starts while a package has no reading, unless the watchdog is switched off.
    packages(64, 60)
    (root / "hwmon/hwmon1/temp1_label").unlink()
    stress_log.unlink(missing_ok=True)
    result = run("t1-cpu", target=fixture)
    assert result.returncode == 1 and not stress_log.exists(), result.stdout + result.stderr
    assert "no temperature reading for Package id 1" in result.stdout and "Package id 0." not in result.stdout
    env["Z8_THERMAL_GATE"] = "off"
    result = run("t1-cpu", target=fixture)
    del env["Z8_THERMAL_GATE"]
    assert result.returncode == 0 and stress_log.exists(), result.stdout + result.stderr

    # Ctrl+C from a terminal signals every process in the foreground group.
    def interrupt():
        packages(64, 60)
        stress_log.unlink(missing_ok=True)
        (root / "under-load").unlink(missing_ok=True)
        step_logs = logs / "interrupt"
        with (root / "terminal.log").open("w+") as terminal:
            process = subprocess.Popen(
                ["bash", str(fixture), "t1-cpu"], env={**env, "Z8_HOLD": "1", "Z8_LOG_DIR": str(step_logs)},
                stdout=terminal, stderr=subprocess.STDOUT, start_new_session=True,
            )
            try:
                until = time.monotonic() + 10
                while not (root / "under-load").exists() and time.monotonic() < until:
                    if process.poll() is not None:
                        break
                    time.sleep(0.05)
                assert (root / "under-load").exists(), "test did not reach the workload"
                os.killpg(process.pid, signal.SIGINT)
                status = process.wait(timeout=10)
            finally:
                if process.poll() is None:
                    os.killpg(process.pid, signal.SIGKILL)
                    process.wait()
            terminal.seek(0)
            output = terminal.read()
        saved = next(step_logs.glob("t1-cpu-*.log")).read_text()
        assert status == 130, output
        for transcript in (output, saved):
            assert "\n[RAS after stress]\n" in transcript, transcript
            assert "RAS --error-count" in transcript.split("\n[RAS after stress]\n")[1], transcript
            assert "Finished t1-cpu: exit 130, logger exit 0" in transcript, transcript
        return [line.split()[0] for line in stress_log.read_text().splitlines()]

    assert interrupt() == ["full"]

print("Step runner tests passed: GPU arguments, SMART errors, Ethernet-only setup, the CPU power limit, "
      "the thermal watchdog and Ctrl+C with post-stress RAS.")
