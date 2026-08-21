#!/usr/bin/env python3

import os
os.environ["MAVLINK20"] = "1"

import argparse
import base64
import struct
import threading
import time
from pathlib import Path

import monocypher
from pymavlink import mavutil


AUTH_COMMAND = 42999
AUTH_OPERATION = 0x47534155


def load_private_key(path):
    text = Path(path).expanduser().read_text().strip()

    if not text.startswith("PRIVATE_KEYV1:"):
        raise RuntimeError(
            "Private key must use PRIVATE_KEYV1 format"
        )

    key = base64.b64decode(
        text[len("PRIVATE_KEYV1:"):]
    )

    if len(key) != 32:
        raise RuntimeError(
            f"Private key length is {len(key)}, expected 32 bytes"
        )

    return key


def send_gcs_heartbeat(m):
    m.mav.heartbeat_send(
        mavutil.mavlink.MAV_TYPE_GCS,
        mavutil.mavlink.MAV_AUTOPILOT_INVALID,
        0,
        0,
        0,
    )

def maintain_authenticated_heartbeat(m, stop_event):
    """
    Keep the authenticated MAVLink session alive.

    The flight controller has:
        AP_GCS_AUTH_TIMEOUT_MS = 5000 ms

    A valid packet from the authenticated owner calls
    auth_note_activity(), so send a GCS heartbeat every second.
    """
    while not stop_event.wait(1.0):
        try:
            send_gcs_heartbeat(m)
        except Exception as exc:
            print(f"\\n[KEEPALIVE] Heartbeat error: {exc}")
            return


def wait_vehicle(m, own_sysid, timeout=10):
    deadline = time.time() + timeout

    while time.time() < deadline:
        send_gcs_heartbeat(m)

        msg = m.recv_match(
            type="HEARTBEAT",
            blocking=False,
        )

        if (
            msg is not None
            and msg.get_srcSystem() != own_sysid
        ):
            return msg

        time.sleep(0.05)

    return None


def authenticate(
    m,
    private_key,
    gcs_sysid,
    gcs_compid,
    vehicle_sysid,
    vehicle_compid,
):
    print("[AUTH] Sending AUTH_START...")

    m.mav.command_long_send(
        vehicle_sysid,
        vehicle_compid,
        AUTH_COMMAND,
        0,
        1,
        0,
        0,
        0,
        0,
        0,
        0,
    )

    deadline = time.time() + 5
    challenge = None

    while time.time() < deadline:
        msg = m.recv_match(
            type="SECURE_COMMAND_REPLY",
            blocking=True,
            timeout=1,
        )

        if msg is None:
            continue

        if (
            int(msg.operation) == AUTH_OPERATION
            and int(msg.data_length) == 32
        ):
            challenge = msg
            break

    if challenge is None:
        raise RuntimeError(
            "AUTH_CHALLENGE was not received"
        )

    seq = int(challenge.sequence)
    nonce = bytes(challenge.data[:32])

    print("[AUTH] Challenge received")
    print("[AUTH] Sequence:", seq)
    print("[AUTH] Nonce length:", len(nonce))

    context = (
        b"AP-GCS-AUTH-v1"
        + bytes([1])
        + struct.pack("<I", seq)
        + nonce
        + bytes([
            gcs_sysid,
            gcs_compid,
            vehicle_sysid,
            vehicle_compid,
        ])
    )

    if len(context) != 55:
        raise RuntimeError(
            f"Context length {len(context)}, expected 55"
        )

    signature = monocypher.signature_sign(
        private_key,
        context,
    )

    if len(signature) != 64:
        raise RuntimeError(
            f"Signature length {len(signature)}, expected 64"
        )

    payload = signature + bytes(156)

    print("[AUTH] Context signed locally")
    print("[AUTH] Signature length:", len(signature))
    print("[AUTH] Private key was NOT transmitted")
    print("[AUTH] Sending AUTH_RESPONSE...")

    m.mav.secure_command_send(
        vehicle_sysid,
        vehicle_compid,
        seq,
        AUTH_OPERATION,
        0,
        64,
        payload,
    )

    time.sleep(0.3)


def request_version(m, vsys, vcomp):
    m.mav.command_long_send(
        vsys,
        vcomp,
        mavutil.mavlink.MAV_CMD_REQUEST_MESSAGE,
        0,
        mavutil.mavlink.MAVLINK_MSG_ID_AUTOPILOT_VERSION,
        0,
        0,
        0,
        0,
        0,
        0,
    )

    deadline = time.time() + 3
    ack = None
    version = None

    while time.time() < deadline:
        msg = m.recv_match(
            blocking=False
        )

        if msg is None:
            time.sleep(0.02)
            continue

        if (
            msg.get_type() == "COMMAND_ACK"
            and int(msg.command)
            == mavutil.mavlink.MAV_CMD_REQUEST_MESSAGE
        ):
            ack = msg

        if msg.get_type() == "AUTOPILOT_VERSION":
            version = msg

    return ack, version


def fetch_params(m, vsys, vcomp):
    while m.recv_match(blocking=False) is not None:
        pass

    m.mav.param_request_list_send(
        vsys,
        vcomp,
    )

    params = {}
    deadline = time.time() + 3

    while time.time() < deadline:
        msg = m.recv_match(
            blocking=False
        )

        if msg is None:
            time.sleep(0.02)
            continue

        if msg.get_type() == "PARAM_VALUE":
            name = msg.param_id

            if isinstance(name, bytes):
                name = name.decode(
                    errors="replace"
                )

            name = str(name).rstrip("\x00")

            params[name] = {
                "value": float(msg.param_value),
                "index": int(msg.param_index),
                "count": int(msg.param_count),
            }

    return params


def read_param(m, vsys, vcomp, name):
    while m.recv_match(blocking=False) is not None:
        pass

    m.mav.param_request_read_send(
        vsys,
        vcomp,
        name.encode(),
        -1,
    )

    return m.recv_match(
        type="PARAM_VALUE",
        blocking=True,
        timeout=3,
    )


def main():
    parser = argparse.ArgumentParser(
        description=(
            "Authenticate to WeActH743 "
            "using AP-GCS-AUTH challenge-response"
        )
    )

    parser.add_argument(
        "--port",
        required=True,
        help="Serial port, e.g. /dev/serial/by-id/...-if00",
    )

    parser.add_argument(
        "--key",
        default=(
            "~/.config/ardupilot-auth-test/"
            "gcs_auth_test_private_key.dat"
        ),
    )

    parser.add_argument(
        "--sysid",
        type=int,
        default=255,
    )

    parser.add_argument(
        "--compid",
        type=int,
        default=190,
    )

    args = parser.parse_args()

    mavutil.set_dialect(
        "ardupilotmega"
    )

    print("==============================================")
    print(" WeActH743 Authenticated GCS Helper")
    print("==============================================")
    print("Port:", args.port)
    print("GCS identity:", args.sysid, args.compid)
    print("Private key:", Path(args.key).expanduser())
    print()

    private_key = load_private_key(
        args.key
    )

    print("[KEY] PRIVATE_KEYV1 loaded")
    print("[KEY] Length: 32 bytes")
    print("[KEY] Key contents will NOT be displayed")
    print()

    m = mavutil.mavlink_connection(
        args.port,
        baud=115200,
        source_system=args.sysid,
        source_component=args.compid,
        autoreconnect=False,
    )

    print("[LINK] Waiting for vehicle heartbeat...")

    hb = wait_vehicle(
        m,
        args.sysid,
    )

    if hb is None:
        raise RuntimeError(
            "Vehicle heartbeat not received"
        )

    vsys = hb.get_srcSystem()
    vcomp = hb.get_srcComponent()

    print(
        f"[LINK] Vehicle found: "
        f"{vsys}:{vcomp}"
    )

    print()

    authenticate(
        m,
        private_key,
        args.sysid,
        args.compid,
        vsys,
        vcomp,
    )

    print()
    print("[VERIFY] Requesting AUTOPILOT_VERSION...")

    ack, version = request_version(
        m,
        vsys,
        vcomp,
    )

    if version is None:
        print()
        print("AUTHENTICATION FAILED")
        print(
            "Normal MAVLink command is still blocked."
        )
        m.close()
        raise SystemExit(1)

    print("[VERIFY] AUTOPILOT_VERSION received")

    # Keep this authenticated owner session alive.
    keepalive_stop = threading.Event()
    keepalive_thread = threading.Thread(
        target=maintain_authenticated_heartbeat,
        args=(m, keepalive_stop),
        daemon=True,
    )
    keepalive_thread.start()

    print("[KEEPALIVE] GCS heartbeat every 1.0 second")
    print("[KEEPALIVE] Auth timeout on FC: 5.0 seconds")
    print()
    print("==============================================")
    print(" AUTHENTICATION SUCCESSFUL")
    print(" NORMAL MAVLINK SEQUENCE IS OPEN")
    print("==============================================")

    print()
    print("Commands:")
    print("  params             fetch visible parameters")
    print("  read NAME          read one parameter")
    print("  version            request AUTOPILOT_VERSION")
    print("  help               show commands")
    print("  quit               close connection")
    print()

    while True:
        try:
            command = input("AUTH-GCS> ").strip()
        except (EOFError, KeyboardInterrupt):
            print()
            break

        if not command:
            continue

        if command in ("quit", "exit"):
            break

        if command == "help":
            print("params")
            print("read NAME")
            print("version")
            print("quit")
            continue

        if command == "params":
            params = fetch_params(
                m,
                vsys,
                vcomp,
            )

            if not params:
                print("No visible parameters")
                continue

            print(
                f"Visible parameter count: "
                f"{len(params)}"
            )

            for name, info in params.items():
                print(
                    f"{info['index']}/{info['count']} "
                    f"{name} = {info['value']}"
                )

            continue

        if command.startswith("read "):
            name = command[5:].strip()

            if not name:
                print("Usage: read PARAM_NAME")
                continue

            result = read_param(
                m,
                vsys,
                vcomp,
                name,
            )

            if result is None:
                print(
                    f"{name}: HIDDEN / NO RESPONSE"
                )
            else:
                print(result)

            continue

        if command == "version":
            ack, version = request_version(
                m,
                vsys,
                vcomp,
            )

            print("ACK:", ack)
            print(
                "AUTOPILOT_VERSION:",
                version,
            )
            continue

        print(
            "Unknown command. Type 'help'."
        )

    keepalive_stop.set()
    keepalive_thread.join(timeout=2)
    m.close()
    print("Connection closed.")


if __name__ == "__main__":
    main()
