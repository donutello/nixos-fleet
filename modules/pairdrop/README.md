# File drop

PairDrop transfers files between browsers, and coturn relays between those that can't reach each other. There are no fleet-managed accounts, keys or retained files, and no service data is backed up. A replacement is restored solely by deploying this module; there is no exported data, account or credential to recover.

## Connections

Browsers normally use WebRTC for direct peer-to-peer transfers. The ICE configuration replaces PairDrop's default and names only `coturn.service` on this host, at port 3478 (UDP and TCP), so browsers contact neither Google's STUN service nor any other external one. It tells each browser its public address; if the two still can't connect directly, it relays between them. Relayed files stay encrypted between the browsers.

The relay's login is part of the page and therefore public. What limits the relay is where it sends: only to the relay addresses it handed out itself. coturn refuses every other address, and the nftables table `file-drop-relay` keeps it from reaching UDP services of this host. The router forwards port 3478 alone; the relayed ports, 49160-49223, are used only inside the host. Two ports serve one pair, so 32 pairs can be relayed at a time.

To check the relay, open `about:webrtc` in Firefox or `chrome://webrtc-internals` during a transfer between two networks: the chosen candidate pair is of type `relay`, or `srflx` when the direct way worked. `journalctl -u coturn` shows refused addresses as `denied in the range`.

When either browser reports that it cannot use WebRTC while a peer is being set up, the client automatically selects the WebSocket fallback. The instance then relays the complete transfer, including file contents, over the existing signaling WebSocket. This fallback is not end-to-end encrypted against the instance: relayed traffic is readable by it and uses its network capacity.

A failed WebRTC or ICE connection between browsers that support WebRTC is not retried over the WebSocket; the peer fails instead. This happens only when the relay is out of reach too. If the fallback WebSocket drops, its transfer also fails. The client reconnects to the instance and marks non-WebRTC peers disconnected, with no further transfer path available.

## External requests

The instance serves all browser assets and signaling itself. Startup and ordinary transfers require no CDN, telemetry or update-check endpoint. The disabled donation and Twitter buttons make no requests. The remaining external GitHub and FAQ links are contacted only when a user opens them.
