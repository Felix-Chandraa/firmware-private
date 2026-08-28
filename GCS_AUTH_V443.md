# QGroundControl v4.4.3 Native AP-GCS-AUTH Integration

Base QGC: `v4.4.3` (`495a17b4964d3ed90f241388b3a02a35e96c9663`)

The custom QGC performs:

```
vehicle heartbeat
-> AUTH_START (42999)
-> 32-byte challenge
-> sign AP-GCS-AUTH-v1 55-byte context
-> SECURE_COMMAND AUTH_RESPONSE
-> FC verification
-> normal QGC MAVLink traffic
```

Auth operation: `0x47534155`

The runtime private key is **not stored in this repository**.

Default local location:

```
~/.config/ardupilot-auth-test/gcs_auth_test_private_key.dat
```

Override:

```bash
export QGC_GCS_AUTH_PRIVATE_KEY=/secure/path/private_key.dat
```

## MAVLink v4.4.3 compatibility

QGC 4.4.3 keeps its original c_library_v2 API:

`55988d1ec99761b9c5e447a51dcb258161672805`

The setup script grafts only:

- SECURE_COMMAND (11004)
- SECURE_COMMAND_REPLY (11005)

from the pinned generated-header revision:

`663f9109025433f241ee9fef60e0dbbec64a6cea`

Do not update the entire c_library_v2 submodule to current master for this
QGC release because newer generated APIs are not source-compatible with
QGC 4.4.3.

## Build

Run:

```bash
./tools/gcs_auth/setup_qgc443_auth_and_push.sh --no-push
```

Binary:

```
build-auth/staging/QGroundControl
```

## Runtime

```bash
export QGC_GCS_AUTH_PRIVATE_KEY="$HOME/.config/ardupilot-auth-test/gcs_auth_test_private_key.dat"
./build-auth/staging/QGroundControl
```

Expected authentication log:

```
[GCS-AUTH] AP-GCS-AUTH-v1 manager active
[GCS-AUTH] autopilot discovered: 1 1
[GCS-AUTH] AUTH_START sent to 1 1
[GCS-AUTH] signed AUTH_RESPONSE sent; sequence ...
[GCS-AUTH] AUTHENTICATED: 1 1
```
