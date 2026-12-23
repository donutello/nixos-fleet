# CUPS and AirScan

This module turns a fleet's printer list into CUPS queues and SANE AirScan devices. The fleet declares its printers
and their users; this module declares the supported driver models.

The desktop profile enables CUPS. A host that imports this module without that profile must set
`services.printing.enable = true`; a non-empty printer list does not enable it.

Scanning uses fixed WSD endpoints only. AirScan discovery is disabled because multicast discovery cannot cross a
container's NAT. Consequently, every printer needs an address reachable from each selected host and a model entry
with its correct WSD port and path. A route needed by only one host belongs in that host's configuration and README
in the fleet.

## Add a printer

Add one attribute to `printers` in the fleet's `fleet.nix`. Its attribute name becomes the CUPS queue name and the
scanner's display name. Set:

- `model` to the exact name of an entry in this module's `printerModels`;
- `address` to the printer's fixed address, without a scheme, port or path;
- `users` to the people who use it, each declared in `fleet.people`.

If the model is not supported yet, add its driver model first. Rebuild and switch every host that gains the printer.
CUPS updates an ensured queue from its declaration when CUPS starts, overwriting later manual changes to that queue.

## Add a driver model

Add one attribute to `printerModels` in `default.nix`, keyed by the exact model string that fleet printer entries
will use. Each entry needs:

- `driver`: the package to install in `services.printing.drivers`;
- `ppd`: the PPD or CUPS driver-model value supplied for that printer;
- `printPath`: the path appended to the printer's `ipp://` address;
- `wsdPort` and `wsdPath`: the printer's WSD scanner endpoint.

Use values verified for that model and driver. The print and scan values are independent: a working PPD does not
establish the IPP path or WSD endpoint. A model without a usable fixed WSD endpoint needs a module change before it
can be supported; discovery alone is not sufficient.

## Change who uses a printer

Edit the printer's `users` list in `fleet.nix`. A host receives the printer when its `hostAdmins` entry contains at
least one listed person who is also declared in `fleet.people`. Adding or removing a person can therefore change
several hosts at once. This selects hosts; it creates no printer accounts or per-person access rules.

Rebuild and switch every affected host. A host that gains the printer receives both its queue and its scanner
endpoint. On a host that loses it, the generated scanner endpoint disappears, but CUPS never deletes a queue merely
because it left `ensurePrinters`. After confirming that the host no longer receives the printer, inspect its queues
with `lpstat -s` and remove the stale one with:

```console
lpadmin -x <printer-name>
```

The same manual removal is required after deleting or renaming a printer entry.

## State and backup

This feature keeps no service state or accounts and needs no backup. The printer list, driver models and host
selection are all configuration. A stale CUPS queue is removable configuration residue, not data to preserve.
