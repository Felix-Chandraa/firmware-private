#!/usr/bin/env bash
set -Eeuo pipefail

# ============================================================================
# install_and_verify_qgc443_auth.sh
#
# Purpose:
#   Install dependencies, restore the exact QGroundControl 4.4.3 MAVLink API,
#   graft only SECURE_COMMAND / SECURE_COMMAND_REPLY, build the custom QGC
#   source already stored in this repository, and verify the resulting binary.
#
# IMPORTANT:
#   - This script DOES NOT rewrite GCSAuthManager.cc/.h.
#   - It uses the checked-in custom GCS source exactly as cloned.
#   - It DOES NOT contain or install a private authentication key.
#   - It DOES NOT flash any flight controller.
#
# Intended repository:
#   https://github.com/Felix-Chandraa/firmware-private
#   branch: feature/qgc443-gcs-auth
#
# Tested project design:
#   QGC 4.4.3
#   Qt 5.15.2 gcc_64 + Qt Charts
#   AP-GCS-AUTH-v1
#   SECURE_COMMAND       11004
#   SECURE_COMMAND_REPLY 11005
#
# Basic mentor usage after clone:
#
#   chmod +x install_and_verify_qgc443_auth.sh
#   ./install_and_verify_qgc443_auth.sh
#
# Build only, without apt changes:
#
#   ./install_and_verify_qgc443_auth.sh --no-apt
#
# After successful verification:
#
#   export QGC_GCS_AUTH_PRIVATE_KEY=/secure/path/gcs_auth_private_key.dat
#   ./build-auth/staging/QGroundControl
#
# ============================================================================

EXPECTED_BRANCH="feature/qgc443-gcs-auth"

QGC_BASE_COMMIT="495a17b4964d3ed90f241388b3a02a35e96c9663"
MAVLINK_QGC_COMMIT="55988d1ec99761b9c5e447a51dcb258161672805"
MAVLINK_AUTH_SOURCE_COMMIT="663f9109025433f241ee9fef60e0dbbec64a6cea"

QT_VERSION="5.15.2"
QT_ROOT="${HOME}/Qt/${QT_VERSION}/gcc_64"

DO_APT=1
CLEAN_BUILD=1
DO_RUN=0
KEY_PATH=""

die() {
    echo "ERROR: $*" >&2
    exit 1
}

note() {
    printf '\n============================================================\n'
    printf '=== %s\n' "$*"
    printf '============================================================\n'
}

usage() {
    cat <<'EOF'
Usage:
  ./install_and_verify_qgc443_auth.sh [options]

Options:
  --no-apt          Do not install Ubuntu/Debian packages.
  --keep-build      Reuse build-auth instead of deleting it first.
  --run             Run QGroundControl after a successful build.
  --key PATH        Runtime PRIVATE_KEYV1 file. Implies --run.
  -h, --help        Show this help.

Examples:
  ./install_and_verify_qgc443_auth.sh

  ./install_and_verify_qgc443_auth.sh --no-apt

  ./install_and_verify_qgc443_auth.sh \
      --key ~/Downloads/gcs_auth_private_key.dat
EOF
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --no-apt)
            DO_APT=0
            shift
            ;;
        --keep-build)
            CLEAN_BUILD=0
            shift
            ;;
        --run)
            DO_RUN=1
            shift
            ;;
        --key)
            [[ $# -ge 2 ]] || die "--key requires PATH"
            KEY_PATH="$2"
            DO_RUN=1
            shift 2
            ;;
        -h|--help)
            usage
            exit 0
            ;;
        *)
            die "Unknown option: $1"
            ;;
    esac
done

# Resolve repository root from the script location.
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

if git -C "$SCRIPT_DIR" rev-parse --show-toplevel >/dev/null 2>&1; then
    QGC="$(git -C "$SCRIPT_DIR" rev-parse --show-toplevel)"
else
    die "Run this script from inside the cloned custom QGC Git repository"
fi

cd "$QGC"

note "1. VERIFY CUSTOM QGC SOURCE"

[[ -f qgroundcontrol.pro ]] \
    || die "qgroundcontrol.pro missing"

[[ -f src/comm/GCSAuthManager.cc ]] \
    || die "src/comm/GCSAuthManager.cc missing"

[[ -f src/comm/GCSAuthManager.h ]] \
    || die "src/comm/GCSAuthManager.h missing"

[[ -f src/comm/GCSAuth/monocypher.cpp ]] \
    || die "src/comm/GCSAuth/monocypher.cpp missing"

[[ -f src/comm/GCSAuth/monocypher.h ]] \
    || die "src/comm/GCSAuth/monocypher.h missing"

[[ -f src/comm/MAVLinkProtocol.cc ]] \
    || die "src/comm/MAVLinkProtocol.cc missing"

grep -q 'AP-GCS-AUTH-v1 manager active' \
    src/comm/GCSAuthManager.cc \
    || die "Expected AP-GCS-AUTH-v1 implementation marker missing"

grep -q 'AUTH_START sent to' \
    src/comm/GCSAuthManager.cc \
    || die "Expected AUTH_START implementation marker missing"

grep -q 'signed AUTH_RESPONSE sent' \
    src/comm/GCSAuthManager.cc \
    || die "Expected signed AUTH_RESPONSE implementation marker missing"

grep -q 'AUTHENTICATED:' \
    src/comm/GCSAuthManager.cc \
    || die "Expected AUTHENTICATED implementation marker missing"

grep -q 'GCSAuthManager' \
    src/comm/MAVLinkProtocol.cc \
    || die "MAVLinkProtocol auth gate missing"

grep -q 'src/comm/GCSAuthManager.cc' \
    qgroundcontrol.pro \
    || die "GCSAuthManager missing from qmake project"

grep -q 'src/comm/GCSAuth/monocypher.cpp' \
    qgroundcontrol.pro \
    || die "Monocypher missing from qmake project"

# Do not silently compile locally edited authentication source.
if ! git diff --quiet -- \
    src/comm/GCSAuthManager.cc \
    src/comm/GCSAuthManager.h \
    src/comm/GCSAuth/monocypher.cpp \
    src/comm/GCSAuth/monocypher.h \
    src/comm/MAVLinkProtocol.cc \
    qgroundcontrol.pro
then
    die "Custom auth source has uncommitted modifications. Refusing to build a different GCS."
fi

CURRENT_BRANCH="$(git branch --show-current || true)"

echo "Repository    : $QGC"
echo "Branch        : ${CURRENT_BRANCH:-detached}"
echo "Current HEAD  : $(git rev-parse HEAD)"
echo "Auth source   : checked-in and unmodified"

if [[ -n "$CURRENT_BRANCH" && "$CURRENT_BRANCH" != "$EXPECTED_BRANCH" ]]; then
    echo "WARNING: expected branch '$EXPECTED_BRANCH', currently '$CURRENT_BRANCH'."
    echo "         Source checks passed, but verify this is the intended snapshot."
fi

echo "CUSTOM GCS SOURCE: PASS"

note "2. INSTALL HOST BUILD DEPENDENCIES"

if [[ "$DO_APT" -eq 1 ]]; then
    if ! command -v apt-get >/dev/null 2>&1; then
        die "Automatic dependency install currently supports Ubuntu/Debian (apt-get)"
    fi

    sudo apt-get update

    sudo apt-get install -y \
        build-essential \
        curl \
        git \
        patchelf \
        pkg-config \
        python3 \
        python3-pip \
        python3-venv \
        speech-dispatcher \
        libudev-dev \
        libsdl2-dev \
        gstreamer1.0-plugins-bad \
        gstreamer1.0-libav \
        gstreamer1.0-gl

    # Runtime serial access. Group membership takes effect after logout/login.
    if getent group dialout >/dev/null 2>&1; then
        sudo usermod -a -G dialout "$USER" || true
    fi

    echo "APT DEPENDENCIES: PASS"
else
    echo "APT dependency install skipped (--no-apt)"
fi

note "3. INITIALIZE QGC SUBMODULES"

git submodule sync --recursive
git submodule update --init --recursive

MAV="$QGC/libs/mavlink/include/mavlink/v2.0"

[[ -e "$MAV/.git" ]] \
    || die "MAVLink c_library_v2 submodule not initialized"

echo "MAVLink submodule initialized: PASS"

note "4. RESTORE EXACT QGC 4.4.3 MAVLINK API"

git -C "$MAV" fetch --quiet origin "$MAVLINK_QGC_COMMIT" || true
git -C "$MAV" checkout --detach "$MAVLINK_QGC_COMMIT"
git -C "$MAV" reset --hard "$MAVLINK_QGC_COMMIT" >/dev/null
git -C "$MAV" clean -fd >/dev/null

ACTUAL_MAVLINK="$(git -C "$MAV" rev-parse HEAD)"

[[ "$ACTUAL_MAVLINK" == "$MAVLINK_QGC_COMMIT" ]] \
    || die "Unexpected MAVLink base: $ACTUAL_MAVLINK"

# Critical compatibility test discovered during the original integration.
if grep -q 'opaque_id' "$MAV/common/mavlink_msg_mission_count.h"; then
    die "Newer incompatible MISSION_COUNT API detected"
fi

echo "MAVLink QGC 4.4.3 base: $ACTUAL_MAVLINK"
echo "MISSION_COUNT OLD API : PASS"

note "5. GRAFT ONLY SECURE_COMMAND 11004 / 11005"

TMP="$(mktemp -d)"

cleanup() {
    rm -rf "$TMP"
}
trap cleanup EXIT

git -C "$MAV" fetch --quiet --depth=1 origin "$MAVLINK_AUTH_SOURCE_COMMIT"

git -C "$MAV" show \
    "$MAVLINK_AUTH_SOURCE_COMMIT:ardupilotmega/mavlink_msg_secure_command.h" \
    > "$TMP/mavlink_msg_secure_command.h"

git -C "$MAV" show \
    "$MAVLINK_AUTH_SOURCE_COMMIT:ardupilotmega/mavlink_msg_secure_command_reply.h" \
    > "$TMP/mavlink_msg_secure_command_reply.h"

grep -q '#define MAVLINK_MSG_ID_SECURE_COMMAND 11004' \
    "$TMP/mavlink_msg_secure_command.h" \
    || die "SECURE_COMMAND 11004 missing from pinned auth message source"

grep -q '#define MAVLINK_MSG_ID_SECURE_COMMAND_REPLY 11005' \
    "$TMP/mavlink_msg_secure_command_reply.h" \
    || die "SECURE_COMMAND_REPLY 11005 missing from pinned auth message source"

cp "$TMP/mavlink_msg_secure_command.h" \
   "$MAV/ardupilotmega/mavlink_msg_secure_command.h"

cp "$TMP/mavlink_msg_secure_command_reply.h" \
   "$MAV/ardupilotmega/mavlink_msg_secure_command_reply.h"

python3 - "$MAV" <<'PY'
from pathlib import Path
import re
import sys

root = Path(sys.argv[1])
apm = root / "ardupilotmega" / "ardupilotmega.h"
all_h = root / "all" / "all.h"

SECURE = "{11004, 11, 232, 232, 3, 8, 9}"
REPLY  = "{11005, 93, 230, 230, 0, 0, 0}"

def patch_crc_table(path: Path):
    lines = path.read_text().splitlines(True)
    out = []
    saw_table = False

    for line in lines:
        if "#define MAVLINK_MESSAGE_CRCS" in line:
            saw_table = True

            if "{11004," not in line:
                m = re.search(r"\{11003,[^}]+\}", line)

                if not m:
                    raise SystemExit(
                        f"FAIL: message 11003 CRC anchor missing in {path}"
                    )

                replacement = (
                    m.group(0)
                    + ", "
                    + SECURE
                    + ", "
                    + REPLY
                )

                line = (
                    line[:m.start()]
                    + replacement
                    + line[m.end():]
                )

        out.append(line)

    if not saw_table:
        raise SystemExit(
            f"FAIL: MAVLINK_MESSAGE_CRCS table missing in {path}"
        )

    path.write_text("".join(out))

def patch_apm_includes(path: Path):
    text = path.read_text()

    inc1 = '#include "./mavlink_msg_secure_command.h"'
    inc2 = '#include "./mavlink_msg_secure_command_reply.h"'

    if inc1 in text and inc2 in text:
        return

    lines = text.splitlines(True)
    out = []
    inserted = False

    for line in lines:
        out.append(line)

        if "mavlink_msg_device_op_write_reply.h" in line and not inserted:
            out.append(inc1 + "\n")
            out.append(inc2 + "\n")
            inserted = True

    if not inserted:
        raise SystemExit(
            "FAIL: device_op_write_reply include anchor missing"
        )

    path.write_text("".join(out))

patch_crc_table(apm)
patch_crc_table(all_h)
patch_apm_includes(apm)
PY

grep -q '#define MAVLINK_MSG_ID_SECURE_COMMAND 11004' \
    "$MAV/ardupilotmega/mavlink_msg_secure_command.h" \
    || die "SECURE_COMMAND header verification failed"

grep -q '#define MAVLINK_MSG_ID_SECURE_COMMAND_REPLY 11005' \
    "$MAV/ardupilotmega/mavlink_msg_secure_command_reply.h" \
    || die "SECURE_COMMAND_REPLY header verification failed"

grep -q '{11004, 11, 232, 232, 3, 8, 9}' \
    "$MAV/all/all.h" \
    || die "SECURE_COMMAND CRC parser entry missing"

grep -q '{11005, 93, 230, 230, 0, 0, 0}' \
    "$MAV/all/all.h" \
    || die "SECURE_COMMAND_REPLY CRC parser entry missing"

echo "SECURE_COMMAND 11004       : PASS"
echo "SECURE_COMMAND_REPLY 11005 : PASS"
echo "MAVLink parser CRC table   : PASS"

note "6. INSTALL / VERIFY QT 5.15.2 + QT CHARTS"

QMAKE="$QT_ROOT/bin/qmake"
LRELEASE="$QT_ROOT/bin/lrelease"
QT_CHARTS="$QT_ROOT/lib/libQt5Charts.so"

qt_complete=1

[[ -x "$QMAKE" ]] || qt_complete=0
[[ -x "$LRELEASE" ]] || qt_complete=0
[[ -e "$QT_CHARTS" ]] || qt_complete=0

if [[ "$qt_complete" -eq 0 ]]; then
    VENV="$QGC/.venv-qgc443-installer"

    python3 -m venv "$VENV"

    "$VENV/bin/python" -m pip install --upgrade pip
    "$VENV/bin/python" -m pip install 'aqtinstall==3.3.0'

    set +e

    "$VENV/bin/aqt" install-qt \
        linux desktop "$QT_VERSION" gcc_64 \
        --outputdir "$HOME/Qt" \
        --modules qtcharts

    AQT_RC=$?

    set -e

    # The originally tested setup encountered a mirror TLS failure after
    # required Qt components were already present. Validate files directly.
    if [[ ! -x "$QMAKE" || ! -x "$LRELEASE" || ! -e "$QT_CHARTS" ]]; then
        echo "Default mirror did not produce complete required Qt files."
        echo "Retrying via JAIST Qt mirror..."

        "$VENV/bin/aqt" install-qt \
            linux desktop "$QT_VERSION" gcc_64 \
            --outputdir "$HOME/Qt" \
            --base https://ftp.jaist.ac.jp/pub/qtproject \
            --timeout 30 \
            --modules qtcharts
    elif [[ "$AQT_RC" -ne 0 ]]; then
        echo "WARNING: aqt returned $AQT_RC but required Qt files validate PASS."
    fi
fi

[[ -x "$QMAKE" ]] \
    || die "Qt 5.15.2 qmake missing"

[[ -x "$LRELEASE" ]] \
    || die "Qt 5.15.2 lrelease missing"

[[ -e "$QT_CHARTS" ]] \
    || die "Qt 5.15.2 Charts missing"

"$QMAKE" -v
"$LRELEASE" -version
ls -l "$QT_CHARTS"

echo "QT 5.15.2 QMAKE : PASS"
echo "QT LRELEASE     : PASS"
echo "QT CHARTS       : PASS"

note "7. CLEAN BUILD CUSTOM QGC"

BUILD="$QGC/build-auth"

if [[ "$CLEAN_BUILD" -eq 1 ]]; then
    rm -rf "$BUILD"
fi

mkdir -p "$BUILD"

export PATH="$QT_ROOT/bin:$PATH"

(
    cd "$BUILD"

    "$QMAKE" ../qgroundcontrol.pro CONFIG+=release

    make -j"$(nproc)" 2>&1 | tee build.log
)

note "8. VERIFY BUILD ARTIFACTS"

BINARY="$BUILD/staging/QGroundControl"

[[ -x "$BINARY" ]] \
    || die "QGroundControl executable not created"

[[ -f "$BUILD/GCSAuthManager.o" ]] \
    || die "GCSAuthManager.o not created"

[[ -f "$BUILD/monocypher.o" ]] \
    || die "monocypher.o not created"

if grep -q 'error:' "$BUILD/build.log"; then
    echo "First compiler error:" >&2
    grep -n -m1 -B10 -A30 'error:' "$BUILD/build.log" >&2 || true
    die "Compiler error detected"
fi

echo "QGroundControl executable : PASS"
echo "GCSAuthManager.o          : PASS"
echo "monocypher.o              : PASS"
echo "Compiler errors           : NONE"

note "9. VERIFY AUTH CODE IS LINKED INTO EXECUTABLE"

# strings is a practical post-link check that the tested log markers survived
# into the final executable.
for marker in \
    'AP-GCS-AUTH-v1 manager active' \
    'AUTH_START sent to' \
    'signed AUTH_RESPONSE sent' \
    'AUTHENTICATED:'
do
    # Read the executable directly. Do not use `strings | grep -q` under
    # `set -o pipefail`: grep exits as soon as it finds a match, which can
    # SIGPIPE `strings` and falsely make the pipeline fail with status 141.
    if ! grep -aFq "$marker" "$BINARY"; then
        die "Auth marker missing from linked QGroundControl binary: $marker"
    fi
done

echo "AP-GCS-AUTH manager marker : PASS"
echo "AUTH_START marker          : PASS"
echo "AUTH_RESPONSE marker       : PASS"
echo "AUTHENTICATED marker       : PASS"

note "10. RUNTIME LIBRARY CHECK"

MISSING_LIBS="$(
    ldd "$BINARY" \
        | awk '/not found/ {print}' \
        || true
)"

if [[ -n "$MISSING_LIBS" ]]; then
    echo "$MISSING_LIBS" >&2
    die "One or more runtime shared libraries are missing"
fi

echo "Runtime shared libraries: PASS"

note "11. FINAL RESULT"

echo "CUSTOM QGC INSTALL / BUILD / STATIC AUTH VERIFICATION: PASS"
echo
echo "Binary:"
echo "  $BINARY"
echo
echo "This proves:"
echo "  - exact checked-in custom auth source was used"
echo "  - QGC 4.4.3-compatible MAVLink API was used"
echo "  - SECURE_COMMAND 11004 / 11005 were added"
echo "  - Qt 5.15.2 + Charts were used"
echo "  - GCSAuthManager and Monocypher compiled"
echo "  - auth markers are present in the final linked executable"
echo
echo "It does NOT prove the live FC handshake unless a board and authorized key"
echo "are used. The original project already passed that hardware/runtime test."

if [[ "$DO_RUN" -eq 0 ]]; then
    echo
    echo "To run later with an authorized key:"
    echo
    echo '  export QGC_GCS_AUTH_PRIVATE_KEY="/secure/path/gcs_auth_private_key.dat"'
    echo "  $BINARY"
    exit 0
fi

note "12. OPTIONAL LIVE RUN"

if [[ -n "$KEY_PATH" ]]; then
    KEY_PATH="${KEY_PATH/#\~/$HOME}"

    [[ -f "$KEY_PATH" ]] \
        || die "Private key file not found: $KEY_PATH"

    # Validate without printing secret material.
    python3 - "$KEY_PATH" <<'PY'
from pathlib import Path
import base64
import sys

p = Path(sys.argv[1])
raw = p.read_bytes().strip()
prefix = b"PRIVATE_KEYV1:"

if not raw.startswith(prefix):
    raise SystemExit("ERROR: key is not PRIVATE_KEYV1 format")

try:
    decoded = base64.b64decode(
        raw[len(prefix):],
        validate=True,
    )
except Exception:
    raise SystemExit("ERROR: invalid PRIVATE_KEYV1 Base64 payload")

if len(decoded) != 32:
    raise SystemExit(
        f"ERROR: decoded key is {len(decoded)} bytes; expected 32"
    )

print("PRIVATE_KEYV1 format: PASS (32-byte decoded key)")
PY

    export QGC_GCS_AUTH_PRIVATE_KEY="$(readlink -f "$KEY_PATH")"
fi

echo "Starting:"
echo "  $BINARY"
echo
echo "For a live authenticated FC, expected terminal markers include:"
echo "  [GCS-AUTH] AUTH_START sent ..."
echo "  [GCS-AUTH] signed AUTH_RESPONSE sent ..."
echo "  [GCS-AUTH] AUTHENTICATED ..."
echo

exec "$BINARY"
