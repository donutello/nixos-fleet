# GPU fans

The module drives a helper card's fan from its motherboard and two main cards' fans through an Arduino Uno. Fan curves,
temperature limits and alert registration are in the Nix and controller files; this page covers the physical setup and
the checks repeated after hardware work.

The Uno firmware is built from `uno.ino` by the configuration. Neither controller keeps state outside its runtime status
files, so there is nothing here to back up and no account, token or key to issue or restore.

## Board-header PWM

The helper card's own 4-pin fan is rewired to the board's pinout and connected to board header 1, exposed by the
`nct6775` driver as `pwm1` and `fan1`. Keep it on that header; nothing else drives a case fan from the GPU.

The motherboard firmware can leave this header in DC mode, which does not drive the control pin of a 4-pin fan and
leaves it running at full speed. The module loads the Super I/O driver; `gpu-fans.service` selects PWM and manual
control and saves the previous settings in `/run/gpu-fans`. Stopping the service restores those settings. Full-speed
operation before the service first starts, or after a stop that restores DC mode, is therefore expected.

After starting the machine or reconnecting the fan, check:

```sh
systemctl --no-pager --full status gpu-fans.service
cat /run/gpu-fans/status
```

The status must name the card and report its core and memory temperatures and requested duty. If the core temperature
can't be read, the controller requests full duty rather than leaving the card without cooling; without a memory reading
the core alone sets the duty. A replacement board needs its Super I/O chip, header number and sysfs names established
again: the current controller expects exactly one `nct6775` hwmon device and header 1.

## Uno wiring

Use this controller where the board has no spare fan header. The setup expects the Uno clone with the CH340 USB bridge
to be its host's only USB serial device; the udev rule creates `/dev/gpu-fans` and activates `gpu-fans-uno.service`.

Both fans take their motor power from the PSU, never from the Uno. Fan ground, PSU ground and Uno GND are common. The
tachometer and PWM leads connect directly to the Uno; the tachometer inputs use the AVR's internal pull-ups.

The existing harness uses the standard 4-pin PWM fan connector:

| Pin | Signal | Connection |
|---|---|---|
| 1 | Ground | Common fan, PSU and Uno ground |
| 2 | +12 V | PSU fan-power harness only |
| 3 | Tachometer | Channel input below |
| 4 | PWM control | Channel output below |

Channel assignment follows the configured cards' PCI-address order, not NVIDIA's runtime GPU index. Changing a
`pciAddress` can therefore exchange the channels; check both fans after such a change.

| Channel | Card | 25 kHz PWM output | Tachometer input |
|---|---|---|---|
| 0 | Main card with the lower `homelab.gpu.cards` `pciAddress` | D10 | D4 |
| 1 | Main card with the higher `homelab.gpu.cards` `pciAddress` | D9 | D2 |

## Flash the Uno

On the host with the Uno attached, run:

```sh
sudo gpu-fans-uno-flash
```

The command defaults to `/dev/gpu-fans`; another device path can be passed as its first argument. It stops the fan
controller, flashes the firmware built from this repository and starts the controller again. Opening the serial port
resets the Uno, and its bootloader takes about two seconds before the firmware starts.

Then verify:

```sh
systemctl --no-pager --full status gpu-fans-uno.service
cat /run/gpu-fans-uno/status
```

The last status line is the Uno's reply:

```text
RPM <channel-0-rpm> <channel-1-rpm> DUTY <channel-0-percent> <channel-1-percent> FAILSAFE <0-or-1>
```

While the controller is running normally, both RPM readings must be nonzero and the reply must show `FAILSAFE 0`.
The host sends both duties every five seconds. After ten seconds without a complete valid command, the Uno sets both
channels to its fixed 8% fallback. That is the measured standstill-start duty, not a duty suitable for sustained full
model load. A card marked `out` is sent the fallback duty, while a host-side temperature-reading failure requests full
duty for every active card.

## Test the Uno failsafe

Test with the main model idle. This briefly commands full speed, then leaves the Uno on its fallback for about a second;
do not use it as a load test. The shell's exit trap restores automatic control even when the serial exchange fails.

```sh
sudo sh -c '
  systemctl stop gpu-fans-uno.service
  trap "systemctl start gpu-fans-uno.service" EXIT
  exec 3<>/dev/gpu-fans
  stty 115200 raw -echo -hupcl <&3
  sleep 2
  printf "S 100 100\n" >&3
  IFS= read -r reply <&3
  printf "%s\n" "$reply"
  sleep 11
  printf "R\n" >&3
  IFS= read -r reply <&3
  printf "%s\n" "$reply"
'
cat /run/gpu-fans-uno/status
```

The first reply must show `DUTY 100 100 FAILSAFE 0`. The second, after more than ten seconds without a command, must show
`DUTY 8 8 FAILSAFE 1`. Both fans must report nonzero RPM throughout. Once the controller has restarted, its status reply
must return to `FAILSAFE 0`.

Do not leave the controller stopped for an extended serial session: during that time there is no temperature-following
fan control.

## Stopped-fan alerts

`alert-hardware` checks the fans once a minute and posts one alert per stopped-fan episode. Requested or reported duty is
not part of the decision: a tachometer reading of zero raises the alert even at full requested duty. A later nonzero
reading clears it; after that, another zero reading starts a new alert. Marking the card `out` also clears and suppresses
its fan alert, and an active unreadable-card alert suppresses the fan check for that card.

- The board-header alert reads the board's `fan1_input` directly and remains independent of the fan controller.
- The Uno alert reads the RPM reply saved in `/run/gpu-fans-uno/status`. The Uno's failsafe flag does not itself raise
  an alert. Stopping or restarting `gpu-fans-uno.service` removes that runtime file, so zero-RPM detection is
  unavailable until the controller writes it again; a crashing unit is instead covered by failed-service alerting. A
  missing or unreadable status file neither raises nor clears a fan alert.

Check airflow and tachometer wiring before clearing a real alert. Clearing its state without restoring a nonzero reading
only causes it to be posted again on the next check.

To test Matrix delivery on an alerting host:

```sh
sudo post-alert test
```

For an obstruction-free stopped-fan notification drill, use a separate test key and remove its stored state afterwards:

```sh
sudo post-alert raise test:fan-stopped "gpu-fans: stopped-fan alert drill"
sudo post-alert clear test:fan-stopped
```

This drills delivery, not tachometer detection. Do not obstruct or disconnect a fan, or command it to stop, merely to
rehearse the alert.

## Replace a card, fan or cooler

For a planned removal, set the card's `out` attribute under `homelab.gpu.cards` in that machine's host configuration.
Its dependent work and alerts then stay off while the remaining configuration is retained. Do not use `out` to conceal
an unexplained hardware failure. Change the card's `pciAddress` in the same host entry when the slot changes, and
recheck the Uno channel order.

Every hardware-dependent fan value is marked for remeasurement:

```sh
git grep -n 'tuned:' -- modules/gpu-fan-curves
```

For each replacement, repeat the measurements rather than carrying the old curve across:

1. From a standstill, find the lowest duty that starts each fan reliably, then find the duty at which it stops. Record
   RPM at those duties and at the duties used by the curve. The controller's start duty and the Uno fallback must use the
   reliable start measurement, not the lower keep-turning duty.
2. Read the replacement card's reported core and memory limits. Retain an explicit limit only where the card does not
   report a usable one; the helper card's register-read memory sensor uses the explicit limit in `default.nix`.
3. On a board-header host, establish the everyday quiet ceiling by ear with the background models running. The curve
   must remain at or below that duty in its cool band and still reach full cooling near the temperature limits.
4. On the Uno host, run the main model's real load and watch both core and memory temperatures, fan RPM and throttling.
   Strong airflow is required to keep the cards' memory from slowing under load; a successful idle test does not
   validate this curve.
5. Update the marked constants and record the new measurements, with their measurement date, in the fleet's
   `docs/hosts.md`. Repeat the board-header or Uno failsafe checks above before clearing a planned `out` marking.
