# Office design models

This module publishes design generation and layer splitting through the importing host's AI gateway. It runs no model
itself: the gateway sends requests to a loopback TCP forwarder, which reaches a manually operated office listener over
the VPN path supplied by the host and its network.

| Gateway route | Public operation | Job |
|---|---|---|
| `design` | `POST /v1/images/generations` | Draw UI drafts, posters and text-heavy slides from a description. |
| `layer-splitting` | `POST /v1/images/edits` | Split a finished design into independently editable layers. |

Design generation does not edit an existing picture. Layer splitting takes the finished picture as a multipart file
upload. Neither alias may be repointed to an ordinary image editor or a language model to conceal an office failure.

The importing host must set all four values:

- `apiPath`: the listener's API base path, including `/v1` where its OpenAI-compatible API uses it, without a trailing
  slash;
- `designModel`: the exact served identifier for design generation;
- `layerModel`: the exact served identifier for layer splitting;
- `officeAddress`: the listener's VPN-reachable address, not an assumed router address.

Take the identifiers from the actual office deployment rather than deriving them from project names. These settings
describe the manual listener; changing them installs or reconfigures nothing on the office machine.

## API and authentication contract

The office listener must implement the **native Images API** below its configured API path:

- `images/generations` for design generation;
- `images/edits` for layer splitting, including multipart image uploads.

The gateway does not translate either public operation into chat completions. A listener that passes a
`/chat/completions` test can therefore still be incompatible with both public routes.

Callers send the gateway alias in `model`: `design` or `layer-splitting`. The gateway substitutes the corresponding
`designModel` or `layerModel` value before contacting the office listener. For layer splitting, callers send the
image as a multipart file, not as a string containing an address or encoded image.

The module configures no upstream API key, and the gateway removes the caller's gateway credential before forwarding.
The office listener must consequently accept the requests arriving through this private path without requiring the
caller's bearer token. A direct upstream `401` or `403` is an office-listener compatibility problem, not a reason to
put a caller's gateway token in the upstream request.

Only the minimal native Images API contract is assumed here. Additional sampling fields, dimension restrictions,
layer-count conventions and detailed response semantics must come from the actual office deployment and be checked
with real requests; they are not inferred from the model names.

## Lending hours and the network boundary

The office path is available from 19:00 until 07:00 on working days and throughout weekends, evaluated in the
importing host's configured `time.timeZone`. Lending therefore starts at 19:00 on a weekday, ends at 07:00 the next
morning, and continues from Friday evening until Monday morning without a weekend interruption.

`design-models-scheduler.service` remains running and reconciles `design-models-upstream.service` with that schedule.
At the end of lending hours it stops the forwarder's whole control group. A request still running then is
disconnected rather than allowed to finish late, and there is no queue for later execution.

The gateway routes remain registered while the office path is unavailable. Calls to them then fail without delaying
or redirecting other gateway routes, and the gateway does not retry a failed inference request.

The request path is:

```text
caller
  -> the importing host's public AI gateway
  -> the loopback TCP forwarder on port 17252
  -> the host's VPN path
  -> the office network's manually configured routing or forwarding
  -> the office listener on TCP 17252
```

This module declares no VPN endpoint, office route or last-leg forwarding. Those must already carry the forwarder's
connections to `officeAddress`. A listening loopback socket proves only that socat is running, not that the VPN or the
office listener is reachable.

## Validate an office deployment

Validate after the office listener is installed or reconfigured, after a quantization or memory change, and before
restoring a withdrawn feature. Perform inference tests during lending hours.

The intended two-card split uses a community quantization that has not been validated on this hardware. Successful
model loading must be demonstrated on that deployment; sufficient GPU memory and host memory cannot be inferred from
a listening socket or a readiness response. No particular readiness or model-list endpoint is assumed here. Use the
configured model identifiers and real native Images API requests instead.

### Inspect the schedule and forwarder

On the importing host:

```sh
timedatectl
systemctl status design-models-scheduler.service design-models-upstream.service --no-pager
ss -ltnp 'sport = :17252'
journalctl -u design-models-scheduler.service -u design-models-upstream.service -n 100 --no-pager
```

An inactive upstream outside lending hours is expected. During lending hours, the scheduler should have started it
and socat should be listening on loopback.

Set the direct API base to the loopback listener followed by the configured `apiPath`, and create a private temporary
directory for the responses:

```sh
read -rp 'Loopback office API base, including apiPath: ' OFFICE_API_BASE
OFFICE_API_BASE=${OFFICE_API_BASE%/}
SMOKE_DIR=$(mktemp -d)
```

### Test design generation directly

Use the exact identifier assigned to `designModel`:

```sh
read -rp 'Served design-model identifier: ' DESIGN_MODEL

jq -n --arg model "$DESIGN_MODEL" '{
  model: $model,
  prompt: "A clean editorial botanical poster"
}' > "${SMOKE_DIR}/direct-design-request.json"

curl --fail-with-body --silent --show-error \
  "${OFFICE_API_BASE}/images/generations" \
  --header 'Content-Type: application/json' \
  --data-binary @"${SMOKE_DIR}/direct-design-request.json" \
  > "${SMOKE_DIR}/direct-design-response.json"

jq -e '(.data[0].b64_json? // .data[0].url?) |
  (type == "string" and length > 0)' \
  "${SMOKE_DIR}/direct-design-response.json"
```

Inspect the returned image, not just its JSON envelope. It must contain a coherent generated design. If the listener
requires additional generation fields, record its actual contract and determine whether the public route can carry
those fields before accepting the deployment.

### Test layer splitting directly

Choose a flattened PNG and use the exact identifier assigned to `layerModel`:

```sh
read -rp 'Flattened PNG to decompose: ' INPUT_IMAGE
read -rp 'Served layer-model identifier: ' LAYER_MODEL

curl --fail-with-body --silent --show-error \
  "${OFFICE_API_BASE}/images/edits" \
  --form "model=${LAYER_MODEL}" \
  --form "image=@${INPUT_IMAGE};type=image/png" \
  --form 'prompt=Separate the complete background from every foreground object and all text.' \
  > "${SMOKE_DIR}/direct-layers-response.json"

jq -e '(.data[0].b64_json? // .data[0].url?) |
  (type == "string" and length > 0)' \
  "${SMOKE_DIR}/direct-layers-response.json"
```

Inspect every returned image. Check the requested layer count, useful separation and editability against the office
deployment's own documented contract. Do not assume that a reconstructed composite, a particular channel layout or a
particular response ordering exists without that deployment demonstrating it.

### Test both public gateway routes

Use an existing personal gateway token and the gateway's HTTPS origin. Keep the token out of shell history and curl's
process arguments:

```sh
read -rp 'Gateway HTTPS origin: ' GATEWAY_ORIGIN
GATEWAY_ORIGIN=${GATEWAY_ORIGIN%/}
read -rsp 'Gateway bearer token: ' GATEWAY_TOKEN
printf '\n'

gateway_curl() {
  printf 'header = "Authorization: Bearer %s"\n' "$GATEWAY_TOKEN" |
    curl --config - --fail-with-body --silent --show-error "$@"
}

jq -n '{
  model: "design",
  prompt: "A clean editorial botanical poster"
}' > "${SMOKE_DIR}/public-design-request.json"

gateway_curl "${GATEWAY_ORIGIN}/v1/images/generations" \
  --header 'Content-Type: application/json' \
  --data-binary @"${SMOKE_DIR}/public-design-request.json" \
  > "${SMOKE_DIR}/public-design-response.json"

gateway_curl "${GATEWAY_ORIGIN}/v1/images/edits" \
  --form 'model=layer-splitting' \
  --form "image=@${INPUT_IMAGE};type=image/png" \
  --form 'prompt=Separate the complete background from every foreground object and all text.' \
  > "${SMOKE_DIR}/public-layers-response.json"

jq -e '(.data[0].b64_json? // .data[0].url?) |
  (type == "string" and length > 0)' \
  "${SMOKE_DIR}/public-design-response.json"
jq -e '(.data[0].b64_json? // .data[0].url?) |
  (type == "string" and length > 0)' \
  "${SMOKE_DIR}/public-layers-response.json"

unset GATEWAY_TOKEN
```

Inspect these images as well. Direct success followed by public failure indicates a gateway/listener API-contract or
request-translation problem; it does not by itself indicate GPU exhaustion. After inspection, remove the temporary
responses:

```sh
rm -rf -- "$SMOKE_DIR"
unset SMOKE_DIR OFFICE_API_BASE DESIGN_MODEL LAYER_MODEL INPUT_IMAGE GATEWAY_ORIGIN
```

## Diagnose a failed request

Work from the nearest component outward:

1. **Check the clock and module units.** An inactive forwarder during weekday working hours is normal. Unexpected
   starts or stops require checking the host's clock and configured timezone before changing the schedule.

   ```sh
   timedatectl
   systemctl is-active design-models-scheduler.service design-models-upstream.service
   journalctl -u design-models-scheduler.service -u design-models-upstream.service -n 100 --no-pager
   ```

2. **Check the VPN and routed path on the importing host.** Inspect the VPN units and routes declared by that host.
   Socat can accept a local connection while every upstream connection fails.

   ```sh
   read -rp 'Configured office listener address: ' OFFICE_ADDRESS
   ip route get "$OFFICE_ADDRESS"
   journalctl -u design-models-upstream.service -n 100 --no-pager
   unset OFFICE_ADDRESS
   ```

   Then inspect the office network's manually supplied route or forward and the listener itself. This module creates
   neither.

3. **Separate authentication failures.** A public `401` or `403` first requires checking the caller's gateway token.
   A direct loopback `401` or `403` means the manually operated listener requires an upstream credential that this
   module does not supply.

4. **Check model initialization and resources.** Inspect the office server's complete loading log, selected
   quantization, GPU-memory use and host-memory use. A readiness answer or an open TCP port does not prove that an
   inference worker or diffusion engine initialized successfully.

5. **Compare direct and public native requests.** Preserve the exact public response and inspect the gateway logs:

   ```sh
   journalctl -u litellm.service -u nginx.service -n 100 --no-pager
   ```

   If direct native requests succeed but public requests fail, check the listener's Images API request and response
   compatibility before changing model settings or blaming the VPN. A chat-completions-only success is not evidence
   for either public route.

The office machine remains manually operated. No command installed by this module administers its model server,
weights, quantization or host resources.

## Withdraw and restore the feature

Temporary lending-hour, VPN and office-listener outages require no configuration change. Restore the path and repeat
validation.

If the required models cannot load with the available resources, or the listener cannot provide the native Images API
contract, withdraw the feature rather than substituting another model:

1. Remove this module from the importing host's module list and remove that host's now-unused
   `homelab.designModels` assignments. There is no enable switch.
2. Run `nix fmt` and `nix flake check`, then deploy through the normal reviewed change process.
3. Confirm that the two aliases no longer reach the office listener and that unrelated gateway routes still answer.
4. Give the responsible fleet admin the validation evidence and whether the failure was model loading, host
   resources, VPN reachability or API compatibility. Any alternative use of the office capacity is a separate manual
   decision, not an automatic model fallback.

Restore the module only after a new office deployment passes both the direct and public native-request tests.

## State, accounts and recovery

This module keeps no model files, generated images, databases or other persistent state. Its scheduler and forwarder
are recreated from the configuration, and their logs remain in the journal. After a reinstall, deploy the
configuration and validate the manual office path again; there is no module state to restore.

The module creates no accounts and holds no tokens. Callers use the existing AI-gateway credentials. Issue, rotation
and revocation are documented in the [web README](../nginx-edge/README.md#ai-gateway-tokens). Do not create a
design-model-specific gateway token or place an office credential in these routes.

The office listener, its model weights and its server installation remain outside this repository and outside the
fleet's backups. Their recovery is a manual office operation followed by the validation above.
