# GPUs

Checks and recovery for video and compute cards. Card inventory, driver choices, fan curves and the intentional-removal
switches are configuration; this page covers the manual checks around them.

## After a boot or driver change

### Check the helper card

`cmp-check.service` runs at boot and performs ten seconds of real work on each active helper card. Run it again after
driver or unlock work:

```sh
sudo systemctl restart cmp-check.service
systemctl status cmp-check.service
journalctl -u cmp-check.service
```

It must complete successfully. A failure means the card is absent, unlocked incorrectly or computing wrong results;
do not start helper-model work until it passes. The unit is disabled while every helper card is marked `out`, and its
device condition skips it when the card is unexpectedly absent.

### Check the main cards' memory windows

Every main card must have its 32 GiB BAR1 before the NVIDIA driver loads. Read BAR1 directly from sysfs; its entry is
the second line of each card's `resource` file:

```sh
for device in /sys/bus/pci/devices/*; do
  [ "$(cat "$device/vendor")" = 0x10de ] || continue
  printf '\n%s\n' "${device##*/}"
  sed -n '2p' "$device/resource"
done
nvidia-smi -L
```

Each resource line contains the start, end and flags in hexadecimal. An assigned 32 GiB window satisfies
`end - start + 1 = 0x800000000`; a zero start and end mean that BAR1 is unassigned. `nvidia-smi` must list every
configured main card. BAR1 is only the processor's window into a card; its size does not reduce the card's own memory.

If a card has no BAR1, the driver can report `BAR1 is 0M` and skip that card. Check the early-boot fit operation:

```sh
systemctl status gpu-bar-fit.service
journalctl -b -u gpu-bar-fit.service
journalctl -k -b | grep -E 'BAR1|nvidia'
```

`gpu-bar-fit.service` sets the windows, removes the cards' root ports and rescans before `nvidia` can load. Reboot to
run it again; starting it after the driver is loaded does not repair the allocation. Do not use `resource1_resize`,
which refuses a BAR the kernel never placed. Do not enlarge the windows to work around a failure: the root port must
also fit the second BAR and the alignment required by BAR1.

Keep `podman-main-model.service` stopped while any main card lacks its window. If a reboot with a successful
`gpu-bar-fit` run still leaves a card without BAR1, investigate the firmware's above-4G PCI allocation and the card
itself before enabling the model.

### Validate peer-to-peer before the model uses it

On a new card or unlock setup, keep the model stopped until all of these checks pass. First confirm that gpu-unlock
opened the P2P mailbox for every main card and that the driver accepts P2P itself:

```sh
journalctl -k -b | grep gpu_unlock
nvidia-smi --query-gpu=index,pci.bus_id --format=csv,noheader
nvidia-smi topo -p2p rw
```

Each card's PCI address must prefix both `gpu_unlock: unlocked` and
`gpu_unlock: PCIe P2P mailbox permissions and read override enabled`. Use the bus-ID query to distinguish identical
cards and correlate them with NVIDIA's indexes. In the topology matrix, every distinct main-card pair must report `OK`
for peer read and write access. An unsupported capability can still produce a zero exit status, so inspect the matrix
rather than relying on the command's exit code.

Then stop every consumer of the main cards, including the model:

```sh
sudo systemctl stop podman-main-model.service
```

Run `p2p_test.py` in the model's image, giving the container `--device nvidia.com/gpu=all --ipc=host`. The test enables
peer access, copies a 256 MiB pattern in both directions and compares every word, then checks an NCCL all-reduce across
two processes. Run its NCCL check once with the default transport and again with `NCCL_P2P_LEVEL=SYS`; the second run's
channels must use `P2P/CUMEM`, exercising the path the model uses.

A pass requires all of the following:

- peer access reports true in both directions;
- both copies report `identical=True mismatched_words=0`;
- both NCCL ranks report `correct=True`;
- the test exits zero and ends with `RESULT: P2P COPIES CORRECTLY`.

Topology `OK` alone is not a content test. If anything fails, leave the model stopped and treat the P2P path as unsafe.

Never use `ForceP2P`. With the mailbox still locked, forcing P2P can send a peer copy into host memory and crash the
kernel. After a passing test, restore the model:

```sh
sudo systemctl start podman-main-model.service
```

## Diagnose card alerts

`alert-hardware.timer` starts the hardware checks shortly after boot and again after each inactive minute. All card,
temperature, memory-sensor and fan checks run in the same oneshot unit; there are no per-check units. Rerun them and
inspect delivery errors with:

```sh
sudo systemctl start alert-hardware.service
journalctl -u alert-hardware.service
```

An alert is posted once under its key and is not posted again until its condition has cleared. Consequently, a quiet
journal does not mean that an earlier condition cleared.

### Temperature

For NVIDIA cards, read the same core and memory values as the checks:

```sh
gpu-temps
```

It prints one `index core memory` line per card, in degrees Celsius. Compare a temperature alert with the limit the
card reports, or with its configured fixed limit where the card reports none. The alert clears when the reading is
5 °C below that limit.

The 90HX does not expose memory temperature through the driver. `gpu-temps` reads its card register instead, so an
NVML-only query is not enough to diagnose its memory alert. A100s use the core and memory limits they report.

### A memory sensor that stopped answering

Run `gpu-temps` repeatedly and check whether memory changes from a number to `N/A`. The
`card:<name>:memory-sensor` alert is for a sensor that answered previously and then stopped; a card that has never had
a memory reading is not treated as a stopped sensor.

On a 90HX, a new `N/A` means checking the register-reading path as well as the card. On an A100, check the driver and
card health before restarting model work.

### A fan at 0 rpm

A `fan:<name>` alert means the tachometer reported zero. Check that the fan actually turns and inspect its controller:

- For board-driven fans, read `fan1_input` and the last controller readings under
  `/sys/devices/platform/nct6775.*/hwmon/hwmon*/` and `/run/gpu-fans/status`. Board-mode status lines show each card's
  core and memory readings and its requested duty out of 255.
- For Uno-driven fans, inspect `/run/gpu-fans-uno/status`. Its last line has the form
  `RPM <r0> <r1> DUTY <d0> <d1> FAILSAFE <0|1>`. Healthy automatic control ends in `FAILSAFE 0`, and each channel's
  duty must match its card's curve.

A low starting duty can leave a fan stopped, but a disconnected or failed fan gives the same alert. Do not silence it
without checking both. The fan check is skipped while the same card's read alert is active, so a missing card does not
also produce a stopped-fan alert.

### A missing or unreadable card

A missing card uses the `card:<name>:read` alert and posts `<host>: <name> card is missing`. An unreadable card or core
sensor uses the same alert key with a more specific message. The alert clears after the card is seen again.

Inspect `/sys/bus/pci/devices` and compare the present functions with the PCI addresses in the host's card
configuration. On an NVIDIA host, the bus-ID query above provides the same correlation for cards the driver can see.
Then check the kernel and driver logs:

```sh
journalctl -k -b
journalctl -b -u nvidia-persistenced.service
```

Units that require the card have device-file conditions, so they are skipped rather than entering a restart loop.
Containers bind only the card devices that exist when they start; after the card returns, restart such a container to
give it the devices.

For a planned removal, set that card's `out` switch in its host configuration instead. This disables its dependent
work and its alerts while retaining the rest of its configuration. Do not use `out` to hide an unexplained hardware
failure.

## Move a gpu-unlock pin

The unlock commits and their update locations are marked `pinned:` in `modules/gpu-drivers-and-unlock/default.nix`:

```sh
git grep -n 'pinned:' -- modules/gpu-drivers-and-unlock
```

Use the fleet's weekly version proposal rather than editing a server. The proposal puts each version bump in its own
commit, runs the repository checks and lists upstream's breaking changes. After review, an admin merges the pull
request. The nightly update then installs it; reboot the affected server to load the new kernel module.

After that reboot:

- for a helper card, run `cmp-check.service` again;
- for main cards, recheck every BAR1 window, the gpu-unlock log and `nvidia-smi topo -p2p rw`, and repeat the content
  test before returning the model to P2P.

If the new pin breaks a card, select the previous NixOS generation in the boot menu. Once the previous generation has
passed the relevant checks, revert the offending pin commit on `main` so the nightly update does not reinstall it.

## Remeasure after a card or cooler swap

Find every value tied to the old hardware:

```sh
git grep -n 'tuned:'
```

Do not carry fan duties, temperature limits or performance assumptions across a hardware swap. Measure the duty that
starts each fan from a standstill, the lowest duty that keeps it turning, RPM across the working range and the
temperatures under the card's real load. For a helper card, also recheck the quiet everyday ceiling. For main cards,
check every channel under the main model's load, since inadequate airflow lets the memory slow down.

Update every affected `tuned:` value with the name of the part it suits, and record the new measurements and their
date in the fleet's `docs/hosts.md`. Restore automatic control and rerun the card and alert checks afterwards.

### Board-driven fans

Stop automatic control, then explicitly return the first header to manual PWM mode before writing a duty:

```sh
sudo systemctl stop gpu-fans.service
cd /sys/devices/platform/nct6775.*/hwmon/hwmon*
echo 1 | sudo tee pwm1_mode
echo 1 | sudo tee pwm1_enable
printf '%s\n' "$duty" | sudo tee pwm1
cat fan1_input
```

For each measurement, assign `duty` an integer from 0 to 255, write it and let the RPM settle before reading
`fan1_input`. In DC mode the control pin is undriven and the fan runs full regardless of the duty, so a reading taken
without setting PWM mode is not a fan-curve measurement.

Restore automatic control when finished:

```sh
sudo systemctl start gpu-fans.service
cat /run/gpu-fans/status
```

### Uno-driven fans

Stop the host controller before taking over the serial protocol:

```sh
sudo systemctl stop gpu-fans-uno.service
```

Assign `duty0` and `duty1` the candidate percentage duties, each from 0 to 100, then send them over the serial link:

```sh
sudo sh -c 'exec 3<>/dev/gpu-fans; sleep 2; stty 115200 raw cs8 -parenb -cstopb -echo -hupcl <&3; printf "S %s %s\n" "$1" "$2" >&3; IFS= read -r reply <&3; printf "%s\n" "$reply"' sh "$duty0" "$duty1"
```

The link is 115200 8N1. `S <d0> <d1>` sets both channel duties, and channel n drives card n. A dash in place of a duty
gives that channel the firmware's fixed fallback; `R` reports without changing either duty. The reply is
`RPM <r0> <r1> DUTY <d0> <d1> FAILSAFE <0|1>`.

Send a valid `S` command every five seconds while holding a duty for measurement. After ten seconds without one, the
Uno uses its compiled-in fallback duty on both channels and reports `FAILSAFE 1`; that RPM must not be mistaken for the
requested test duty. An invalid or incomplete `S` command changes nothing and does not reset the failsafe timer.

Restore automatic control and confirm that the status leaves failsafe:

```sh
sudo systemctl start gpu-fans-uno.service
cat /run/gpu-fans-uno/status
```

To install firmware built from the configuration's source, run:

```sh
sudo gpu-fans-uno-flash
```

The command defaults to `/dev/gpu-fans` and accepts another serial device as its only argument. It stops
`gpu-fans-uno.service` before flashing and restarts it on exit, including after a failed flash. Check the runtime
status and both cards' fan readings afterwards.

## State

This feature has no accounts for people, no keys, service data or backups, and there is nothing here to restore. Model
images and weights belong to the model configuration, are pinned and fetched onto the using server's disk, and are
downloaded again after a loss rather than backed up.