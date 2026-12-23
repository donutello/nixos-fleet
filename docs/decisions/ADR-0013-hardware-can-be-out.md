# ADR-0013: a machine runs on without a part

status: accepted
date: 2026-12-23

## Context

Parts leave a machine for a while: a card goes out for a repair, a disk dies, a device is unplugged. A unit that needs a
part that isn't there fails, restarts and alerts in a loop, and a container that binds the part's device doesn't start.

## Decision

- A machine runs on without any part it can do without, and every service that doesn't need the part keeps running.
- Each part that services depend on and that can leave the machine is listed once in the machine's configuration, with
  a switch that marks it out. A module that uses the part reads it from that list.
- While a part is out, nothing that needs it starts, and nothing waits for it or alerts about it.
- A part that vanishes without its switch is noticed by one check, which alerts once, and again only after the part has
  come back. The units that need it are skipped by a condition on its device, never started to fail.
- A container binds only the devices present when it starts.

## Consequences

- Taking a part out is one switch. What is written for the part stays as it is, ready for its return.
- A missing part gives one alert, not one per unit and retry.
- A service that needs the part is down while the part is out, without an alert of its own.

## Rejected options

- **Commenting out what needs the part.** No list to keep, but every module that uses it is edited twice, and the part
  comes back to code that has drifted.
- **Letting the units fail.** Nothing to write, but a missing part restarts and alerts in a loop, and a container that
  binds it stays down.
