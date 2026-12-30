# devbox-abroad-proxy

Some foreign downloads stop partway on the box host's own route. This gives its boxes an HTTP proxy that leaves through
the [VPN exit](../censorship-bypass-exit/README.md), at `$ABROAD_PROXY`, for the downloads that need it. The host's
routes are unchanged.

The host logs in to the exit with Hysteria2, as a router does. The login may be one a router on the same site already
has; what goes through the proxy then counts as that router's.

## Check and repair

In a box, the address seen abroad should be the exit's, not the host's:

```sh
curl --proxy "$ABROAD_PROXY" https://www.cloudflare.com/cdn-cgi/trace
```

On the host, `systemctl status abroad-proxy`.
