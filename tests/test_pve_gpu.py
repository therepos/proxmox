#!/usr/bin/env python3
# Purpose: Tests for pve-gpu.sh: kernel flags and boot entries, moving the GPU between VMs, the driver in a VM
# =============================================================================
# Usage:
#   python3 -m unittest discover -s tests -p test_pve_gpu.py
# =============================================================================

import unittest

from harness import Script, TempCase

GPU = Script("apps/pve-gpu.sh")
GRUB = 'GRUB_DEFAULT=0\nGRUB_CMDLINE_LINUX_DEFAULT="quiet"\nGRUB_CMDLINE_LINUX=""\n'
CMDLINE = "root=ZFS=rpool/ROOT/pve-1 boot=zfs\n"
FLAGS = "intel_iommu=on iommu=pt"

LSPCI = r'''
[ -e "$GONE" ] && exit 0
case "$*" in
  *-k*) printf '01:00.0 VGA\n\tKernel driver in use: vfio-pci\n' ;;
  "-Dn -s 01:00.0") echo "0000:01:00.0 0300: ${GPU_ID:-10de:2684} (rev a1)" ;;
  "-Dn -s 01:00.1") echo "0000:01:00.1 0403: 10de:22ba (rev a1)" ;;
  -Dn*) echo "0000:01:00.0 0300: ${GPU_ID:-10de:2684} (rev a1)"; echo "0000:01:00.1 0403: 10de:22ba (rev a1)" ;;
  *) echo "01:00.0 VGA compatible controller: NVIDIA Corporation X" ;;
esac'''

# VM configs in $PVE/qemu-server; $RUN/<id> holds "running" or "stopped"; VMs in $NOSTART do not start
QM = r'''
c="${PVE:?}/qemu-server/$2.conf"
case "$1" in
  list) echo "VMID NAME STATUS" ;;
  status) [ -f "$c" ] || exit 2; echo "status: $(cat "${RUN:?}/$2" 2>/dev/null || echo stopped)" ;;
  config) if [ "$3" = --current ]; then sed '/^\[/,$d' "$c"; else grep -v '^\[' "$c"; fi ;;
  shutdown) [ -n "$NOSHUTDOWN" ] && { echo "VM quit/powerdown failed - got timeout" >&2; exit 255; }
            echo stopped >"${RUN:?}/$2" ;;
  stop) echo stopped >"${RUN:?}/$2" ;;
  start) case " $NOSTART " in *" $2 "*) echo "start failed"; exit 255 ;; esac; echo running >"${RUN:?}/$2" ;;
  set) if [ "$3" = --delete ]; then sed -i "/^$4:/d" "$c"; else echo "${3#--}: $4" >>"$c"; fi ;;
esac'''


class HostCase(TempCase):
    """A Proxmox host in a temp folder with one NVIDIA card at 01:00."""

    def setUp(self):
        super().setUp()
        self.grub = self.write("etc/default/grub", GRUB)
        self.modules = self.write("etc/modules", "# modules\nnct6775\n")
        self.proc = self.write("proc/cmdline", "BOOT_IMAGE=/boot/vmlinuz quiet\n")
        self.cmdline = self.tmp / "etc/kernel/cmdline"
        self.state = self.tmp / "state/state.env"
        for d in ("etc/modprobe.d", "etc/kernel", "groups", "pci/devices", "pve/qemu-server", "run", "bin"):
            (self.tmp / d).mkdir(parents=True)
        self.env = {"PVE": str(self.tmp / "pve"), "RUN": str(self.tmp / "run"), "GONE": str(self.tmp / "gone")}

    def iommu_on(self):
        group = self.tmp / "groups/1/devices"
        group.mkdir(parents=True)
        for f in "01":
            dev = self.tmp / f"pci/devices/0000:01:00.{f}"
            dev.mkdir()
            (dev / "class").write_text("0x030000\n")
            (dev / "iommu_group").symlink_to(self.tmp / "groups/1")
            (group / dev.name).symlink_to(dev)

    def vm(self, vmid, text, running=False):
        if running:
            self.write(f"run/{vmid}", "running\n")
        return self.write(f"pve/qemu-server/{vmid}.conf", text)

    def running(self):
        return sorted(p.name for p in (self.tmp / "run").iterdir() if p.read_text() == "running\n")

    def paths(self):
        t = self.tmp
        return {"[[ $EUID -eq 0 ]]": "true", "/usr/local/bin/gpu": t / "bin/gpu", "/etc/default/grub": self.grub,
                "/etc/modules": self.modules, "/etc/modprobe.d": t / "etc/modprobe.d",
                "/etc/kernel/cmdline": self.cmdline, "/var/lib/gpu-setup": t / "state",
                "/var/lib/gpu-passthrough": t / "oldstate", "/sys/kernel/iommu_groups": t / "groups",
                "/sys/bus/pci/devices": t / "pci/devices", "/etc/pve": t / "pve", "/proc/cmdline": self.proc}

    def go(self, *args, stubs=None, env=None):
        base = {"pveversion": "echo pve-manager/9", "lspci": LSPCI, "qm": QM, "sleep": "",
                "lscpu": 'echo "Vendor ID:  GenuineIntel"', "lsmod": 'echo "Module Size Used"', "modinfo": "exit 1",
                "update-initramfs": "echo Generating", "update-grub": "echo Generating grub configuration file",
                "proxmox-boot-tool": "echo Running hook script"}
        return GPU.main(*args, stubs={**base, **(stubs or {})}, env={**self.env, **(env or {})}, paths=self.paths())

    def tracked(self):
        return self.state.read_text() if self.state.exists() else ""

    def modprobe(self, name):
        return (self.tmp / "etc/modprobe.d" / name).read_text()


class KernelFlags(HostCase):
    def test_first_enable_asks_for_a_reboot_not_for_the_bios(self):
        r = self.go("enable", "-y")
        self.assertEqual(r.rc, 0, r)
        self.assertNotIn("BIOS", r.text)
        self.assertIn("reboot", r.text.lower())
        self.assertEqual(self.grub.read_text(), GRUB.replace('"quiet"', f'"quiet {FLAGS}"'))
        self.assertIn(f'IOMMU_FLAGS_ADDED="{FLAGS}"', self.tracked())
        self.assertIn("update-grub", r.calls)

    def test_systemd_boot_line_gets_the_flags(self):
        self.cmdline.write_text(CMDLINE)
        r = self.go("enable", "-y")
        self.assertEqual(r.rc, 0, r)
        self.assertEqual(self.cmdline.read_text(), CMDLINE.strip() + f" {FLAGS}\n")
        self.assertIn("proxmox-boot-tool refresh", r.calls)

    def test_flags_set_but_not_used_yet_does_not_blame_the_bios(self):
        self.grub.write_text(GRUB.replace("quiet", f"quiet {FLAGS}"))
        r = self.go("enable", "-y")
        self.assertEqual(r.rc, 1, r)
        self.assertNotIn("BIOS", r.text)

    def test_enable_again_finishes_an_interrupted_one(self):
        for name, f, text, call in (("grub", self.grub, GRUB.replace("quiet", f"quiet {FLAGS}"), "update-grub"),
                                    ("systemd-boot", self.cmdline, f"{CMDLINE.strip()} {FLAGS}\n",
                                     "proxmox-boot-tool refresh")):
            with self.subTest(name):
                f.write_text(text)  # the flags are in the file, but the boot entries were never rebuilt
                r = self.go("enable", "-y")
                self.assertIn(call, r.calls)
                self.assertEqual((r.rc, f.read_text()), (1, text), r)

    def test_boot_entries_are_never_rebuilt_from_a_line_without_root(self):
        self.cmdline.write_text(FLAGS + "\n")
        r = self.go("enable", "-y")
        self.assertEqual(r.rc, 1, r)
        self.assertFalse([c for c in r.calls if c.startswith(("proxmox-boot-tool", "update-initramfs"))], r)

    def test_flags_in_use_and_no_iommu_is_the_bios(self):
        self.grub.write_text(GRUB.replace("quiet", f"quiet {FLAGS}"))
        self.proc.write_text(f"quiet {FLAGS}\n")
        r = self.go("enable", "-y")
        self.assertEqual(r.rc, 1, r)
        self.assertIn("BIOS", r.text)

    def test_a_flag_the_owner_set_is_kept_by_revert(self):
        before = GRUB.replace("quiet", "quiet iommu=pt")
        self.grub.write_text(before)
        self.go("enable", "-y")
        self.assertIn('IOMMU_FLAGS_ADDED="intel_iommu=on"', self.tracked())
        r = self.go("revert", "-y")
        self.assertEqual(r.rc, 0, r)
        self.assertEqual(self.grub.read_text(), before)

    # What a full disk does to the temp copy of the kernel line: nothing written, and a failure
    FULL = {"cat": 'case "$(readlink /proc/$$/fd/1)" in *cmdline.tmp*) exit 1 ;; esac; exec /bin/cat "$@"'}

    def test_full_disk_during_enable_leaves_the_boot_files_alone(self):
        self.cmdline.write_text(CMDLINE)
        r = self.go("enable", "-y", stubs=self.FULL)
        self.assertEqual(self.cmdline.read_text(), CMDLINE)
        self.assertNotIn("proxmox-boot-tool refresh", r.calls)
        self.assertNotEqual(r.rc, 0)
        self.assertNotIn(FLAGS, self.tracked())
        self.assertEqual([p.name for p in self.cmdline.parent.iterdir()], ["cmdline"])

    def test_full_disk_during_revert_leaves_the_boot_files_alone(self):
        on = CMDLINE.strip() + f" {FLAGS}\n"
        self.cmdline.write_text(on)
        self.write("state/state.env", f'BOOT_METHOD="systemd-boot"\nIOMMU_FLAGS_ADDED="{FLAGS}"\n')
        r = self.go("revert", "-y", stubs=self.FULL)
        self.assertEqual(self.cmdline.read_text(), on)
        self.assertNotIn("proxmox-boot-tool refresh", r.calls)
        self.assertIn(FLAGS, self.tracked())
        self.assertNotIn("State cleared", r.text)

    def test_a_kernel_line_without_root_is_never_written(self):
        self.cmdline.write_text("")
        r = self.go("enable", "-y")
        self.assertNotEqual(r.rc, 0)
        self.assertEqual(self.cmdline.read_text(), "")
        self.assertNotIn("proxmox-boot-tool refresh", r.calls)

    def test_enable_puts_the_line_back_when_the_boot_entries_fail(self):
        for name, f, text, tool in (("grub", self.grub, GRUB, "update-grub"),
                                    ("systemd-boot", self.cmdline, CMDLINE, "proxmox-boot-tool")):
            with self.subTest(name):
                f.write_text(text)
                r = self.go("enable", "-y", stubs={tool: "echo no space >&2; exit 1"})
                self.assertNotEqual(r.rc, 0, r)
                self.assertEqual(f.read_text(), text)
                self.assertNotIn(FLAGS, self.tracked())
                self.go("enable", "-y")  # so the next try does it all again
                self.assertIn(FLAGS, f.read_text())
                self.state.unlink()

    def test_revert_keeps_track_when_the_boot_entries_fail(self):
        self.go("enable", "-y")
        r = self.go("revert", "-y", stubs={"update-grub": "echo no space >&2; exit 1"})
        self.assertNotIn("State cleared", r.text)
        self.assertIn(FLAGS, self.tracked())
        r = self.go("revert", "-y")
        self.assertIn("update-grub", r.calls)
        self.assertEqual(self.grub.read_text(), GRUB)
        self.assertFalse(self.state.exists())

    def test_grub_line_in_other_styles(self):
        def enable(line):
            self.grub.write_text(f"{line}\n")
            return self.go("enable", "-y"), self.grub.read_text()
        self.assertEqual(enable("GRUB_CMDLINE_LINUX_DEFAULT='quiet'")[1],
                         f"GRUB_CMDLINE_LINUX_DEFAULT='quiet {FLAGS}'\n")
        self.assertEqual(enable('GRUB_CMDLINE_LINUX_DEFAULT="a=b|c&d" # "mine"')[1],
                         f'GRUB_CMDLINE_LINUX_DEFAULT="a=b|c&d {FLAGS}" # "mine"\n')
        for odd in ("GRUB_CMDLINE_LINUX_DEFAULT=quiet", 'GRUB_CMDLINE_LINUX_DEFAULT="a=\'b c\'"'):
            r, text = enable(odd)
            self.assertEqual((r.rc, text), (1, odd + "\n"), r)
            self.assertIn(FLAGS, r.text)
            self.assertNotIn("update-grub", r.calls)

    def test_flags_already_in_a_line_it_cannot_edit(self):
        self.iommu_on()
        odd = f'GRUB_CMDLINE_LINUX_DEFAULT="{FLAGS} a=\'b c\'"\n'
        self.grub.write_text(odd)
        r = self.go("enable", "-y")
        self.assertEqual((r.rc, self.grub.read_text()), (0, odd), r)

    def test_write_file_atomic_keeps_the_old_file(self):
        f = self.write("f", "old\n")
        r = GPU.run(f'ln -s /dev/full "{f}.tmp.$$"; write_file_atomic "{f}" <<<new && echo written || echo failed')
        self.assertFalse(f.is_symlink())  # before reading: /dev/full never ends
        self.assertEqual((r.out, f.read_text()), ("failed\n", "old\n"), r)
        r = GPU.run(f'write_file_atomic "{f}" </dev/null && echo written || echo failed')
        self.assertEqual((r.out, f.read_text()), ("failed\n", "old\n"), r)


class EnableAndRevert(HostCase):
    def setUp(self):
        super().setUp()
        self.iommu_on()

    def test_enable_then_revert_leaves_everything_as_it_was(self):
        self.modules.write_text("vfio\nnct6775\n")
        self.go("enable", "-y")
        self.assertIn("ids=10de:22ba,10de:2684", self.modprobe("gpu-setup-vfio.conf"))
        self.assertEqual(self.modules.read_text(), "vfio\nnct6775\nvfio_pci\nvfio_iommu_type1\n")
        r = self.go("revert", "-y")
        self.assertEqual(r.rc, 0, r)
        self.assertEqual((self.grub.read_text(), self.modules.read_text()), (GRUB, "vfio\nnct6775\n"))
        self.assertEqual(list((self.tmp / "etc/modprobe.d").iterdir()), [])
        self.assertFalse(self.state.exists())

    def test_reboot_is_asked_for_only_when_something_changed(self):
        self.assertIn("REBOOT REQUIRED", self.go("enable", "-y").text)
        self.assertIn("No reboot required", self.go("enable", "-y").text)
        r = self.go("enable", "-y", env={"GPU_ID": "10de:2b85"})  # another card
        self.assertIn("REBOOT REQUIRED", r.text)
        self.assertIn("10de:2b85", self.modprobe("gpu-setup-vfio.conf"))

    def test_last_module_without_a_newline_stays_its_own_line(self):
        self.modules.write_text("nct6775")
        self.go("enable", "-y")
        self.assertEqual(self.modules.read_text().split(), ["nct6775", "vfio", "vfio_pci", "vfio_iommu_type1"])

    def test_host_driver_in_use_is_always_seen(self):
        many = 'echo "nvidia 1 0"; for i in $(seq 20000); do echo "module$i 1 0"; done'
        r = GPU.run("host_has_nvidia_modules_loaded && echo seen", stubs={"lsmod": many})
        self.assertEqual(r.out, "seen\n", r)

    def test_revert_works_after_the_card_was_taken_out(self):
        self.go("enable", "-y")
        conf = self.vm(100, "hostpci0: 01:00.0,pcie=1\nhostpci1: 0000:02:00,pcie=1\nmemory: 1\n")
        self.write("gone")
        r = self.go("revert", "-y")
        self.assertEqual(r.rc, 0, r)
        self.assertEqual(self.grub.read_text(), GRUB)
        self.assertEqual(list((self.tmp / "etc/modprobe.d").iterdir()), [])
        self.assertEqual(conf.read_text(), "hostpci1: 0000:02:00,pcie=1\nmemory: 1\n")

    def test_revert_leaves_another_device_in_the_old_slot_alone(self):
        self.go("enable", "-y")
        conf = self.vm(100, "hostpci0: 0000:01:00\n")
        other = 'case "$*" in -Dn) echo "0000:01:00.0 0107: 1000:0097" ;; *) echo "01:00.0 SAS controller" ;; esac'
        r = self.go("revert", "-y", stubs={"lspci": other})
        self.assertEqual((r.rc, conf.read_text()), (0, "hostpci0: 0000:01:00\n"), r)
        self.assertEqual(self.grub.read_text(), GRUB)

    def test_enable_after_revert_in_the_same_menu(self):
        r = GPU.run(f'STATE_DIR="{self.tmp}/gone"; STATE_FILE="$STATE_DIR/state.env"; TS=1; ensure_state; echo fine')
        self.assertEqual(r.out, "fine\n", r)

    def test_without_a_terminal_nothing_is_confirmed(self):
        r = self.go("enable")
        self.assertEqual((r.rc, self.grub.read_text()), (0, GRUB), r)
        r = GPU.run('NONINTERACTIVE=0; prompt_yn "Go?" y && echo yes || echo no; '
                    'NONINTERACTIVE=1; prompt_yn "Go?" >/dev/null && echo yes')
        self.assertEqual(r.out, "no\nyes\n", r)


class Bind(HostCase):
    def setUp(self):
        super().setUp()
        self.iommu_on()

    def test_every_way_a_vm_can_hold_the_card(self):
        self.write("pve/mapping/pci.cfg", "gpu\n\tdescription x\n\tmap id=10de:2684,node=pve,path=0000:01:00\n"
                                          "nic\n\tmap id=8086:1,node=pve,path=0000:81:00.0\n")
        held = ["01:00.0,pcie=1", "0000:01:00.0", "0000:01:00,pcie=1,x-vga=1", "01:00", "mapping=gpu,pcie=1",
                "host=0000:01:00.0", "pcie=1,host=01:00", "02:00.0;01:00.0"]
        free = ["81:00.0", "0000:11:00.0", "mapping=nic", "mapping=gpu2", "0001:01:00.0", "01:00.1",
                "02:00,romfile=01:00.0"]
        for i, value in enumerate(held + free):
            self.vm(100 + i, f"hostpci0: {value}\nname: a\n[old]\nhostpci1: 01:00.0\n")
        r = GPU.run("find_vm_assignments_for_addr 0000:01:00.0", paths=self.paths())
        self.assertEqual(r.out.splitlines(), [f"{100 + i} hostpci0: {v}" for i, v in enumerate(held)], r)

    def test_status_shows_one_line_for_a_whole_card(self):
        self.vm(100, "hostpci0: 0000:01:00,pcie=1\n")
        r = self.go("status")
        self.assertEqual(r.text.count("hostpci0"), 1, r)

    def test_free_removes_a_whole_card_and_keeps_other_devices(self):
        conf = self.vm(100, "hostpci0: 0000:01:00,pcie=1,x-vga=1\nhostpci1: 0000:02:00\n", running=True)
        r = self.go("bind", "free", "-y")
        self.assertEqual((r.rc, conf.read_text()), (0, "hostpci1: 0000:02:00\n"), r)
        self.assertIn("x-vga=1", r.text)  # the removed settings are shown
        self.assertEqual(self.running(), ["100"])

    def test_moving_takes_the_card_from_the_other_vm(self):
        a = self.vm(100, "hostpci3: mapping=gpu\n")
        self.write("pve/mapping/pci.cfg", "gpu\n\tmap id=10de:2684,node=pve,path=0000:01:00\n")
        b = self.vm(200, "machine: pc-q35-9.0\nhostpci0: 02:00.0\n")
        r = self.go("bind", "200", "-y")
        self.assertEqual((r.rc, a.read_text()), (0, ""), r)
        self.assertEqual(b.read_text(), "machine: pc-q35-9.0\nhostpci0: 02:00.0\n"
                                        "hostpci1: 01:00.0,pcie=1\nhostpci2: 01:00.1,pcie=1\n")

    def test_vm_that_had_the_card_starts_again_when_the_new_one_does_not(self):
        self.vm(100, "hostpci0: 01:00.0\n", running=True)
        self.vm(200, "machine: q35\n")
        r = self.go("bind", "200", "-y", env={"NOSTART": "200"})
        self.assertEqual(self.running(), ["100"], r)

    def test_vm_that_was_switched_off_starts_again_when_bind_fails(self):
        for name, fails, still in (("the other VM does not stop", '"shutdown 200"|"stop 200"', ["100", "200"]),
                                   ("the settings are refused", '"set 200"', ["100"])):
            with self.subTest(name):
                self.vm(100, "hostpci0: 01:00.0\n", running=True)
                self.vm(200, "machine: q35\n", running=len(still) == 2)
                r = self.go("bind", "200", "-y",
                            stubs={"qm": f'case "$1 $2" in {fails}) echo locked >&2; exit 255 ;; esac' + QM})
                self.assertEqual((r.rc, self.running()), (1, still), r)
                (self.tmp / "run/200").unlink(missing_ok=True)

    def test_card_that_still_waits_for_a_restart_is_not_there_yet(self):
        self.vm(100, "machine: q35\n[PENDING]\nhostpci0: 0000:01:00,pcie=1\n", running=True)
        r = self.go("bind", "100", "-y")
        self.assertEqual([c.split()[1] for c in r.calls if c.startswith(("qm shutdown", "qm start"))],
                         ["shutdown", "start"], r)

    def test_pcie_only_for_a_vm_that_can_use_it(self):
        conf = self.vm(200, "name: b\n")
        self.go("bind", "200", "-y")
        self.assertEqual(conf.read_text(), "name: b\nhostpci0: 01:00.0\nhostpci1: 01:00.1\n")

    def test_binding_again_keeps_the_gpu_settings(self):
        text = "machine: q35\nhostpci0: 0000:01:00,pcie=1,x-vga=1,romfile=gpu.rom\n"
        conf = self.vm(100, text, running=True)
        r = self.go("bind", "100", "-y")
        self.assertEqual((r.rc, conf.read_text(), self.running()), (0, text, ["100"]), r)
        self.assertFalse([c for c in r.calls if c.startswith(("qm set", "qm stop", "qm shutdown"))], r)

    def test_binding_again_repairs_pcie_on_a_vm_that_cannot_use_it(self):
        conf = self.vm(200, "hostpci0: 01:00.0,pcie=1\nhostpci1: 01:00.1,pcie=1\n")
        self.go("bind", "200", "-y")
        self.assertNotIn("pcie=1", conf.read_text())

    def test_vm_is_asked_to_shut_down_before_it_is_stopped(self):
        self.vm(100, "hostpci0: 01:00.0\n", running=True)  # no guest agent
        r = self.go("bind", "free", "-y")
        self.assertFalse([c for c in r.calls if c.startswith("qm stop")], r)
        r = GPU.run("stop_vm_with_wait 100", stubs={"qm": QM, "sleep": ""}, env={**self.env, "NOSHUTDOWN": "1"})
        self.assertEqual((r.rc, self.running()), (0, []), r)
        stops = [c.split()[1] for c in r.calls if c.startswith(("qm shutdown", "qm stop"))]
        self.assertEqual(stops, ["shutdown", "stop"])


INSTALLED = ("nvidia-headless-580", "nvidia-utils-580", "libnvidia-compute-580:amd64", "nvidia-container-toolkit",
             "nvidia-container-toolkit-base", "libnvidia-container1:amd64", "libnvidia-container-tools")
DPKG = '[ "$1" = -l ] && printf "ii  %s 1 amd64 x\\n" ' + " ".join(INSTALLED) + "; exit 0"


class Driver(TempCase):
    def go(self, *args, **stubs):
        for d in ("apt", "sources", "keys", "lib", "bin"):
            (self.tmp / d).mkdir(exist_ok=True)
        base = {"lspci": 'echo "01:00.0 VGA compatible controller: NVIDIA Corporation AD102"', "apt-get": "",
                "apt-cache": "", "add-apt-repository": "", "systemctl": "", "reboot": "", "ldconfig": "", "sleep": "",
                "gpg": "cat >/dev/null", "curl": "exit 22", "docker": "echo nvidia", "dpkg": DPKG,
                "nvidia-smi": "echo 580.1", "ubuntu-drivers": "echo nvidia-driver-580"}
        base.update({k.replace("_", "-"): v for k, v in stubs.items()})
        t = self.tmp
        return GPU.main("driver", *args, stubs=base, paths={
            "[[ $EUID -eq 0 ]]": "true", "/usr/local/bin/gpu": t / "bin/gpu", "/etc/apt/apt.conf.d": t / "apt",
            "/etc/apt/sources.list.d": t / "sources", "/usr/share/keyrings": t / "keys", "/etc/pve": t / "pve",
            "/var/log/pve-gpu.log": t / "log", "/usr/lib/x86_64-linux-gnu": t / "lib", "/usr/bin/Xorg": t / "Xorg"})

    def apt(self, r, verb):
        return [c for c in r.calls if c.startswith(f"apt-get {verb}")]

    def test_update_leaves_the_container_toolkit_alone(self):
        r = self.go("--update", "-y", ubuntu_drivers="echo nvidia-driver-590")
        self.assertEqual(r.rc, 10, r)
        self.assertEqual(self.apt(r, "purge"),
                         ["apt-get purge -y -qq nvidia-headless-580 nvidia-utils-580 libnvidia-compute-580:amd64"])
        self.assertIn("nvidia-headless-590", self.apt(r, "install")[-1])

    def test_failed_download_keeps_the_present_driver(self):
        offline = 'case "$*" in "install -s"*) ;; install*nvidia-*) exit 100 ;; esac'
        r = self.go("--update", "-y", ubuntu_drivers="echo nvidia-driver-590; echo nvidia-driver-580", apt_get=offline)
        self.assertEqual((r.rc, self.apt(r, "purge")), (1, []), r)
        self.assertIn("[FAIL]", r.text)
        r = self.go("--compute", "-y", nvidia_smi="exit 9", apt_get=offline)  # repair
        self.assertEqual((r.rc, self.apt(r, "purge")), (1, []), r)

    def test_driver_that_does_not_build_falls_back_to_an_older_one(self):
        r = self.go("--compute", "-y", nvidia_smi="exit 9",
                    ubuntu_drivers="echo nvidia-driver-580; echo nvidia-driver-590",
                    apt_get='case "$*" in *download-only*|*" -s "*) ;; *headless-590*) exit 100 ;; esac')
        self.assertEqual(r.rc, 10, r)
        self.assertIn("nvidia-headless-580 (REBOOT", r.text)

    def test_repair_removes_packages_that_block_the_driver(self):
        purged = self.tmp / "purged"
        blocked = f'case "$*" in purge*) touch "{purged}" ;; install*headless*) [ -e "{purged}" ] || exit 100 ;; esac'
        r = self.go("--compute", "-y", nvidia_smi="exit 9", apt_get=blocked, apt_cache="exit 100")  # no such package
        self.assertEqual((r.rc, self.apt(r, "purge")), (1, []), r)
        r = self.go("--compute", "-y", nvidia_smi="exit 9", apt_get=blocked)
        self.assertEqual((r.rc, len(self.apt(r, "purge"))), (10, 1), r)

    def test_update_takes_the_next_branch_when_the_newest_is_not_there(self):
        r = self.go("--update", "-y", ubuntu_drivers="echo nvidia-driver-590; echo nvidia-driver-585",
                    apt_get='case "$*" in install*headless-590*) exit 100 ;; esac', apt_cache="exit 100")
        self.assertEqual(r.rc, 10, r)
        self.assertIn("nvidia-headless-585 (REBOOT", r.text)

    def test_no_driver_listed_tries_the_ppa_and_says_so(self):
        r = self.go("--compute", "-y", nvidia_smi="exit 9", ubuntu_drivers="")
        self.assertEqual(r.rc, 1, r)
        self.assertIn("add-apt-repository -y ppa:graphics-drivers/ppa", r.calls)
        self.assertIn("[FAIL]", r.text)

    def test_candidate_branches(self):
        listed = {"ubuntu-drivers": "printf 'nvidia-driver-%s\\n' 570 580-server 590-open 590 570-server"}
        r = GPU.run("list_candidate_branches desktop | paste -sd,; list_candidate_branches compute | paste -sd,",
                    stubs=listed)
        self.assertEqual(r.out, "590,570\n590,580,570\n", r)

    def test_update_repairs_a_driver_that_does_not_answer(self):
        r = self.go("--update", "-y", nvidia_smi="echo mismatch; exit 18")
        self.assertEqual(r.rc, 10, r)
        self.assertTrue([c for c in self.apt(r, "install") if "nvidia-headless-580" in c], r)

    def test_no_terminal_means_no_reboot(self):
        r = self.go("--compute", nvidia_smi="exit 9")
        self.assertEqual(r.rc, 10, r)
        self.assertFalse([c for c in r.calls if "reboot" in c], r)

    def test_missing_binutils_does_not_stop_the_desktop_driver(self):
        r = self.go("--desktop", "-y", nvidia_smi="exit 9", apt_get='case "$*" in *binutils*) exit 100 ;; esac')
        self.assertEqual(r.rc, 10, r)

    def test_old_library_is_found_in_a_long_symbol_list(self):
        self.write("lib/libnvidia-glcore.so.1")
        r = GPU.run("check_glibc_compat >/dev/null && echo fine || echo too old",
                    paths={"/usr/lib/x86_64-linux-gnu": self.tmp / "lib"},
                    stubs={"ldd": 'echo "ldd (GNU libc) 2.39"',
                           "nm": 'echo "U __malloc_hook"; for i in $(seq 20000); do echo "0000 T symbol$i"; done'})
        self.assertEqual(r.out, "too old\n", r)

    def test_toolkit_list_is_saved_only_when_it_is_one(self):
        r = self.go("--compute", "-y", docker="", curl="echo '<html>503</html>'")
        self.assertEqual((r.rc, list((self.tmp / "sources").iterdir())), (1, []), r)
        r = self.go("--compute", "-y", docker="", nvidia_ctk="", curl="echo 'deb https://host/$(ARCH) /'")
        self.assertEqual(r.rc, 0, r)
        saved = (self.tmp / "sources/nvidia-container-toolkit.list").read_text()
        self.assertRegex(saved, r"^deb \[signed-by=.*\] https://host/\$\(ARCH\) /\n$")


if __name__ == "__main__":
    unittest.main()
