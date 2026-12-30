# devbox-abroad-proxy

Some foreign downloads stop partway on the box host's own route. This gives its boxes an HTTP proxy that leaves through
the VPN, at `$ABROAD_PROXY`, for the downloads that need it. The host's routes are unchanged.

The host is a client of the [VPN entrance](../censorship-bypass-gateway/README.md) like any other: add its public key
to `homelab.vpn.peers` there, and keep its private key a secret (`wg genkey`, no newline).

## Check and repair

In a box, the address seen abroad should be the VPN's, not the host's:

```sh
curl --proxy "$ABROAD_PROXY" https://www.cloudflare.com/cdn-cgi/trace
```

On the host, `systemctl status abroad-proxy`. On the entrance, `sudo wg` doesn't show this client: its tunnel is inside
sing-box, so read the entrance's monthly usage instead.
