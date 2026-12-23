# Calls

An importing host runs Element Call, LiveKit and LiveKit's Matrix token service beside Synapse. Element Call is
published as `call` below `fleet.domain`, LiveKit as `livekit`, and the token service as `livekit-jwt`. Two-person
and group calls use the same MatrixRTC transport discovery.

Set `homelab.calls.publicAddress` to the importing host's public address. LiveKit advertises that value directly and
does not ask an external service to discover it.

`livekit.service` is the call server. Its loopback API is on port 7880; media uses UDP 7882, with ICE/TCP fallback
on TCP 7881. `lk-jwt-service.service` verifies Matrix OpenID credentials and issues LiveKit participant tokens. Its
loopback listener is on port 8095.

## Admission behaviour

The token service runs as a Synapse application service. Its registration covers every local account, grants the
room-membership lookup scope and proxies the MatrixRTC token endpoints. `LIVEKIT_FULL_ACCESS_HOMESERVERS` contains
exactly `fleet.domain`.

Consequently:

- A local account must be joined to the requested Matrix room. A known nonmember is refused with HTTP 403 and
  `M_FORBIDDEN`; if membership cannot be checked, the request fails instead of receiving a token.
- Only full-access local accounts can create LiveKit rooms or delegate delayed-leave events.
- LiveKit's automatic room creation is disabled. A participant token cannot create a room by itself.
- A federated account cannot create a room on this call server. In normal Element Call operation, each participant
  uses the SFU advertised by their own homeserver, so federated participants bring their own call service.

Membership is not a second homeserver allowlist. The token service has no setting that refuses every federated
account solely because of its origin: a federated account that is joined to the room can pass the membership check
if it deliberately requests this standalone token service. Normal client discovery still selects that account's own
homeserver's SFU.

Participant tokens permit joining and publishing or subscribing to media, but not room creation. They have a
one-hour lifetime.

## State and backup

**No call data is kept or backed up.**

| State | Lifetime | Backup and restore |
|---|---|---|
| LiveKit rooms, participants, published tracks, peer connections and media in flight | Memory only | Not backed up. Restarting `livekit.service` disconnects every participant and removes every active room. |
| Token-service session and delayed-leave bookkeeping | Memory only | Not backed up. Restarting `lk-jwt-service.service` discards it. |
| Participant tokens | Stateless; issued with a one-hour lifetime | Not stored by either service and not backed up. |
| Room, participant or token database | None; neither service is configured with Redis or another database | Nothing to restore. |
| Recordings and uploaded call media | None; no recording, ingress or egress service is deployed | Nothing to restore. |
| LiveKit API credential | `<host>/call-api.age` below the fleet's secrets directory | An encrypted configuration secret, not call data. Restore it through the fleet's secrets procedure. |
| Application-service registration | `<host>/call-registration.age` below the fleet's secrets directory | Contains both application-service tokens and the registration settings. Restore it through the same secrets procedure. |
| Web certificates | Managed by the web configuration | Not backed up; issue them again. |

After a loss, deploy the call configuration and restore both encrypted credential files. There are no rooms, media
files or participant records to restore. New calls create new in-memory rooms.

## Issue the credentials

The fleet's secrets list must give both files to the importing host and the admins, with no other readers. In the
examples below, `<host>` is that host's directory below the fleet's `secrets/` directory.

### LiveKit API pair

`call-api.age` must contain exactly one line:

```text
<keyname>: <secret>
```

Generate a fresh pair without placing either value in a command argument:

```sh
nix run nixpkgs#livekit -- generate-keys
```

The command prints an API key and API secret. Put those values into the single line by editing the encrypted file
with the fleet's secret-editing procedure. Generated secrets satisfy LiveKit's minimum secret length. Do not put
either value in Nix configuration.

LiveKit accepts several pairs, but the token service rejects a file containing more than one. Keep exactly one pair
in this deployment.

### Application-service registration

`call-registration.age` contains the complete Synapse registration, including two independently generated tokens.
After adding its path to the fleet's secrets list, create it from the fleet repository root without printing the
tokens:

```sh
read -r -p 'Call host secrets directory: ' CALL_HOST
AS_TOKEN="$(openssl rand -hex 32)"
HS_TOKEN="$(openssl rand -hex 32)"
(
  cd secrets
  {
    printf '%s\n' 'id: "LiveKit JWT service"'
    printf 'as_token: %s\n' "$AS_TOKEN"
    printf 'hs_token: %s\n' "$HS_TOKEN"
    printf '%s\n' 'sender_localpart: "_lk_jwt_service"'
    printf '%s\n' 'namespaces:'
    printf '%s\n' '  users:'
    printf '%s\n' '    - exclusive: false'
    printf '%s\n' '      regex: ".*"'
    printf '%s\n' 'url: null'
    printf '%s\n' 'io.element.msc4502.scopes: [ "urn:matrix:client:io.element.msc4502:rooms:is_joined" ]'
    printf '%s\n' 'io.element.msc4512.proxy_prefix: "rtc/livekit"'
    printf '%s\n' 'io.element.msc4512.proxy_url: "http://127.0.0.1:8095"'
  } | agenix -e "${CALL_HOST}/call-registration.age"
)
unset AS_TOKEN HS_TOKEN CALL_HOST
```

`url: null` is intentional: the service needs membership lookups and request proxying, not room-event traffic. Keep
the proxy URL and port aligned with the token service's loopback listener.

Activate the configuration before the initial start. Synapse reads the registration directly; the token service
receives the same file through a systemd credential. Both read it only at process start.

## Rotate or revoke the credentials

### LiveKit API pair

There is no overlapping old-and-new credential rotation: the token service holds only one pair, and both services
read their key files only at process start.

1. Choose a time when interrupting every active call is acceptable. LiveKit's restart ends them all.
2. Generate a fresh pair and replace the single line in `<host>/call-api.age` through the fleet's secrets procedure.
3. Activate the updated configuration on the call host.
4. Restart LiveKit first and the token service immediately afterwards:

   ```sh
   sudo systemctl restart livekit.service
   sudo systemctl restart lk-jwt-service.service
   sudo systemctl is-active livekit.service lk-jwt-service.service
   curl -fsS http://127.0.0.1:8095/healthz
   ```

   The health command succeeds with HTTP 200 and an empty body. Neither Synapse nor nginx needs restarting for this
   credential change.

5. Run the [post-change checks](#verify-calls-after-a-change). Clients obtain tokens signed with the new pair and
   rejoin their calls.

Replacing the pair and restarting both units also revokes a compromised API credential. Once LiveKit has restarted,
tokens signed by the old pair cannot authenticate new connections. The restart also disconnects participants who
were already connected, so there is no need to wait for their one-hour tokens to expire.

### Application-service registration

Replace `<host>/call-registration.age` with a registration containing freshly generated, independent `as_token` and
`hs_token` values. Keep its scopes, namespaces and proxy settings unchanged unless the corresponding configuration
changes too.

Activate the updated file, then restart both consumers so neither continues with the old tokens:

```sh
sudo systemctl restart matrix-synapse.service
sudo systemctl restart lk-jwt-service.service
sudo systemctl is-active matrix-synapse.service lk-jwt-service.service
curl -fsS http://127.0.0.1:8095/healthz
```

This replaces the registration credentials and revokes the old ones. LiveKit and its active media rooms do not need
restarting for this change. Verify a new call and a refused nonmember afterwards.

## Inspect or end active rooms

Use the LiveKit CLI on the call host from a checkout matching its deployed configuration. Enter a shell containing
`lk`, then load the credential into the environment without printing it or placing it in process arguments:

```sh
nix shell nixpkgs#livekit-cli
set +x
host=$(hostname)
credential_file=$(
  nix eval --raw \
    ".#nixosConfigurations.${host}.config.age.secrets.call-api.path"
)
read -r LIVEKIT_API_KEY LIVEKIT_API_SECRET < <(
  sudo sed 's/:[[:space:]]*/ /' "$credential_file"
)
export LIVEKIT_API_KEY LIVEKIT_API_SECRET
export LIVEKIT_URL=http://127.0.0.1:7880
unset credential_file host
```

List active rooms and choose the room to inspect:

```sh
lk room list
read -r -p 'LiveKit room name: ' room
lk room participants list "$room"
```

To disconnect one participant, enter the participant ID shown by the listing:

```sh
read -r -p 'Participant ID to disconnect: ' participant_id
lk room participants remove --room "$room" "$participant_id"
```

Disconnecting a participant does not invalidate their already issued token. To end the whole room for every
participant instead:

```sh
lk room delete "$room"
```

Room deletion is disruptive and is not a substitute for rotating a compromised API pair. Clear the credentials when
finished, then leave the CLI shell:

```sh
unset LIVEKIT_API_KEY LIVEKIT_API_SECRET LIVEKIT_URL room participant_id
exit
```

## Verify calls after a change

Run the full set after installation and before switching people to the deployment. After later changes, rerun every
case affected by the change to Synapse, Element Call, either call unit, nginx, either credential or the router's
forwarded ports. API-credential rotation always requires at least the two-person call and token-service checks.
Registration rotation also requires the refused-outsider checks.

### Check the advertised services

On the call host, confirm that both units and the token service are healthy:

```sh
sudo systemctl is-active livekit.service lk-jwt-service.service
curl -fsS http://127.0.0.1:8095/healthz
```

Using an ordinary local Matrix account, ask Synapse for its stable MatrixRTC transports:

```sh
read -r -p 'Homeserver API base URL: ' MATRIX_BASE_URL
read -r -s -p 'Matrix access token: ' MATRIX_ACCESS_TOKEN
printf '\n'
curl -fsS \
  --header "Authorization: Bearer ${MATRIX_ACCESS_TOKEN}" \
  "${MATRIX_BASE_URL}/_matrix/client/v1/rtc/transports"
```

The response must be HTTP 200. Its `transports` array must contain the configured stable entry, whose `type` is
`m.livekit` and whose `url` is the LiveKit websocket URL, and the legacy entry, whose `type` is `livekit` and whose
`livekit_service_url` is the token service's HTTPS URL.

The pinned Element Call client also needs the compatibility endpoint:

```sh
curl -fsS \
  --header "Authorization: Bearer ${MATRIX_ACCESS_TOKEN}" \
  "${MATRIX_BASE_URL}/_matrix/client/unstable/org.matrix.msc4143/rtc/transports"
unset MATRIX_ACCESS_TOKEN MATRIX_BASE_URL
```

That response uses the `rtc_transports` field and must advertise the same legacy token service. Both discovery
endpoints require an access token. The unauthenticated `.well-known/matrix/client` response is not a substitute for
either check.

For client-side diagnosis, Element Call's browser console shows the LiveKit room connection lifecycle. Chromium's
`chrome://webrtc-internals` and Firefox's `about:webrtc` show the selected ICE candidate pair. On the call host,
`lk room list` and `lk room participants list` show whether a participant reached this SFU. Neither a successful page
load nor a participant list alone proves bidirectional media: test actual sound and video in both directions.

### Two-person call

1. Open a direct-message room between two local accounts. Start a voice or video call with the room's call button
   and join from the second account.
2. Verify that both people hear one another. For a video call, also verify video in both directions.
3. Confirm in the browser console that the LiveKit room reaches its connected state, and confirm on the call host
   that the SFU lists both participants.
4. Leave and rejoin once to exercise token issuance and room joining again.

Any one-way or missing audio, missing expected video, connection-looping client or absent SFU participant is a
failure.

### Group call

1. Use a Matrix room with at least three local participants. Start a call with the room's call button or use a video
   room, then join with every test participant.
2. Verify bidirectional audio between all participants and expected video from each participant publishing it.
3. Confirm that the LiveKit participant list contains the same set of participants.
4. Have one participant leave and rejoin while the others remain connected; the existing participants must stay in
   the call.

### Federated call

The other homeserver must advertise its own MatrixRTC transport through its authenticated
`/_matrix/client/v1/rtc/transports` endpoint. Its OpenID federation endpoint must be reachable by whichever token
service verifies its users.

1. Verify both homeservers' transport advertisements using an account on each.
2. In a room containing local and federated members, have the local member join first, followed by the federated
   member. Verify bidirectional audio and expected video.
3. Repeat with the federated member joining first. Join order must not move either participant onto the other
   homeserver's SFU.
4. Where both SFUs can be inspected, confirm that each participant connects to the SFU advertised by their own
   homeserver. Media between the two SFUs must work in both directions. A local SFU participant list is not expected
   to contain every federated participant.
5. With no existing local LiveKit room, confirm that a restricted federated user cannot create one here.

### Refused outsider

Test both a local account that is not joined to the target Matrix room and a federated nonmember. Each needs valid
OpenID credentials from its own homeserver so that a failure cannot be mistaken for an OpenID parsing error.

1. Attempt to join the target room's existing call and inspect the token request as well as the UI.
2. Repeat the request directly against the standalone token service if necessary. `/get_token` takes `room_id`,
   `slot_id`, `member` and `openid_token`; the legacy `/sfu/get` takes `room`, `device_id` and `openid_token`. Use
   the outsider's real request values. A successful token response would contain `url` and `jwt`.
3. When the homeserver can establish nonmembership, the request must return HTTP 403 with `M_FORBIDDEN`, no
   participant token and the error "The requesting user is not a member of the room". An HTTP 200 response
   containing `url` and `jwt`, or successful participation, is a failure even if the UI later displays a generic
   call error. HTTP 502 with `M_UNKNOWN` means membership could not be verified; it must also yield no token, but
   the federation or membership-lookup fault must be fixed before the test can pass.
4. Confirm that the outsider does not appear on the SFU.
5. Attempt a new room as the outsider as well. No new LiveKit room may appear on this SFU.

### UDP media and TCP fallback

During a working two-person or group call, inspect the selected candidate pair in the browser's WebRTC diagnostics.
The normal path must carry media to the call server's UDP port 7882.

To test fallback repeatably, block outbound UDP to port 7882 on the test client before starting a new call. Leave
TCP 7881 reachable. The client must establish the call through the ICE/TCP candidate on port 7881, and bidirectional
audio and expected video must still work. Confirm the selected TCP candidate in the browser diagnostics and the
participant on the SFU. Remove the UDP block afterwards and verify that a subsequent call can use UDP again. There
is no server or Element Call setting in this deployment that pins every new connection to TCP.
