#!/usr/bin/env python3

"""
Provision dedicated GCS authentication PUBLIC keys into an ArduPilot
bootloader image.

Private keys are never accepted by this tool.

The GCS authentication trust store is separate from the existing
firmware-signing trust store.
"""

from argparse import ArgumentParser
import base64
from pathlib import Path
import sys

DESCRIPTOR = b"GCSAUTH1"
VERSION = 1
KEY_LEN = 32
MAX_KEYS = 2
DESCRIPTOR_LEN = 8 + 1 + 1 + 2 + MAX_KEYS * KEY_LEN


def decode_public_key(path):
    text = Path(path).read_text().strip()
    prefix = "PUBLIC_KEYV1:"

    if not text.startswith(prefix):
        raise ValueError(
            f"{path}: expected PUBLIC_KEYV1 public key"
        )

    key = base64.b64decode(text[len(prefix):], validate=True)

    if len(key) != KEY_LEN:
        raise ValueError(
            f"{path}: public key is {len(key)} bytes, expected {KEY_LEN}"
        )

    return key


parser = ArgumentParser(
    description="Provision GCS authentication public keys into bootloader"
)
parser.add_argument("bootloader")
parser.add_argument(
    "keys",
    nargs="+",
    help="one or two PUBLIC_KEYV1 files"
)

args = parser.parse_args()

if len(args.keys) > MAX_KEYS:
    print(
        f"Too many GCS auth keys: {len(args.keys)} "
        f"(maximum {MAX_KEYS})"
    )
    sys.exit(1)

try:
    keys = [decode_public_key(k) for k in args.keys]
except Exception as e:
    print(f"Key error: {e}")
    sys.exit(1)

path = Path(args.bootloader)
img = path.read_bytes()

offset = img.find(DESCRIPTOR)

if offset < 0:
    print("Failed to find GCS authentication descriptor")
    sys.exit(1)

if img.find(DESCRIPTOR, offset + 1) >= 0:
    print("Refusing to patch: descriptor appears more than once")
    sys.exit(1)

if offset + DESCRIPTOR_LEN > len(img):
    print("Descriptor extends beyond bootloader image")
    sys.exit(1)

old_version = img[offset + 8]

if old_version != VERSION:
    print(
        f"Unsupported descriptor version {old_version}; "
        f"expected {VERSION}"
    )
    sys.exit(1)

slots = b"".join(keys)
slots += bytes((MAX_KEYS - len(keys)) * KEY_LEN)

replacement = (
    DESCRIPTOR
    + bytes([
        VERSION,
        len(keys),
        0,
        0,
    ])
    + slots
)

if len(replacement) != DESCRIPTOR_LEN:
    raise RuntimeError("Internal descriptor size error")

patched = (
    img[:offset]
    + replacement
    + img[offset + DESCRIPTOR_LEN:]
)

if len(patched) != len(img):
    raise RuntimeError("Bootloader size changed during provisioning")

path.write_bytes(patched)

print("Provisioned GCS authentication trust store")
print(f"Bootloader: {path}")
print(f"Descriptor offset: 0x{offset:X}")
print(f"Version: {VERSION}")
print(f"Key count: {len(keys)}")
print(f"Descriptor size: {DESCRIPTOR_LEN}")
