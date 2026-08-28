#!/usr/bin/env bash
set -Eeuo pipefail

# ============================================================================
# QGroundControl v4.4.3 + AP-GCS-AUTH
# Automated install -> build -> verify -> Git commit -> GitHub push
# ============================================================================
#
# Designed for the current project layout:
#   QGC repo:       ~/qgroundcontrol-auth-4.4.3
#   ArduPilot repo: ~/ardupilot-param-lock
#   Qt:             ~/Qt/5.15.2/gcc_64
#
# IMPORTANT SECURITY BEHAVIOR
# ---------------------------
# - PRIVATE_KEYV1 is NEVER copied into this repository.
# - No *.dat / *.key / *.pem / runtime log / build output is staged.
# - Only an explicit allow-list of source/documentation files is committed.
# - The private key remains at:
#     ~/.config/ardupilot-auth-test/gcs_auth_test_private_key.dat
#   or wherever QGC_GCS_AUTH_PRIVATE_KEY points at runtime.
#
# MAVLink compatibility
# ---------------------
# QGC 4.4.3 pins c_library_v2 commit:
#   55988d1ec99761b9c5e447a51dcb258161672805
#
# Updating the entire MAVLink library breaks QGC 4.4.3 APIs (for example
# MISSION_COUNT gained opaque_id in newer generated headers).
#
# Therefore this script keeps the original QGC 4.4.3 MAVLink API and grafts
# ONLY:
#   SECURE_COMMAND       = 11004
#   SECURE_COMMAND_REPLY = 11005
#
# The two generated headers are taken from the already-tested c_library_v2
# revision:
#   663f9109025433f241ee9fef60e0dbbec64a6cea
#
# Usage
# -----
# If you already have a writable GitHub remote named "github" or "private":
#
#   ./setup_qgc443_auth_and_push.sh
#
# If the only remote is upstream mavlink/qgroundcontrol, provide your fork:
#
#   ./setup_qgc443_auth_and_push.sh \
#       --github-url git@github.com:YOUR_USERNAME/YOUR_REPO.git
#
# HTTPS is also accepted:
#
#   ./setup_qgc443_auth_and_push.sh \
#       --github-url https://github.com/YOUR_USERNAME/YOUR_REPO.git
#
# Options:
#   --qgc PATH
#   --ardupilot PATH
#   --qt-root PATH
#   --branch NAME
#   --remote NAME
#   --github-url URL
#   --commit-message TEXT
#   --no-qt-install
#   --no-build
#   --no-push
#   --keep-build
#
# This script does NOT flash a flight controller.
# ============================================================================

QGC="${HOME}/qgroundcontrol-auth-4.4.3"
ARDUPILOT="${HOME}/ardupilot-param-lock"
QT_ROOT="${HOME}/Qt/5.15.2/gcc_64"
BRANCH="feature/qgc443-gcs-auth"
REMOTE=""
GITHUB_URL=""
COMMIT_MESSAGE="QGC: add native AP-GCS-AUTH support for v4.4.3"
INSTALL_QT=1
DO_BUILD=1
DO_PUSH=1
KEEP_BUILD=0

QGC_BASE_TAG="v4.4.3"
QGC_BASE_COMMIT="495a17b4964d3ed90f241388b3a02a35e96c9663"
MAVLINK_QGC_COMMIT="55988d1ec99761b9c5e447a51dcb258161672805"
MAVLINK_AUTH_SOURCE_COMMIT="663f9109025433f241ee9fef60e0dbbec64a6cea"

AUTH_COMMAND=42999
AUTH_OPERATION_HEX="0x47534155"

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
    sed -n '1,100p' "$0"
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --qgc)
            [[ $# -ge 2 ]] || die "--qgc requires PATH"
            QGC="$2"; shift 2 ;;
        --ardupilot)
            [[ $# -ge 2 ]] || die "--ardupilot requires PATH"
            ARDUPILOT="$2"; shift 2 ;;
        --qt-root)
            [[ $# -ge 2 ]] || die "--qt-root requires PATH"
            QT_ROOT="$2"; shift 2 ;;
        --branch)
            [[ $# -ge 2 ]] || die "--branch requires NAME"
            BRANCH="$2"; shift 2 ;;
        --remote)
            [[ $# -ge 2 ]] || die "--remote requires NAME"
            REMOTE="$2"; shift 2 ;;
        --github-url)
            [[ $# -ge 2 ]] || die "--github-url requires URL"
            GITHUB_URL="$2"; shift 2 ;;
        --commit-message)
            [[ $# -ge 2 ]] || die "--commit-message requires TEXT"
            COMMIT_MESSAGE="$2"; shift 2 ;;
        --no-qt-install)
            INSTALL_QT=0; shift ;;
        --no-build)
            DO_BUILD=0; shift ;;
        --no-push)
            DO_PUSH=0; shift ;;
        --keep-build)
            KEEP_BUILD=1; shift ;;
        -h|--help)
            usage
            exit 0 ;;
        *)
            die "Unknown option: $1" ;;
    esac
done

QGC="${QGC/#\~/$HOME}"
ARDUPILOT="${ARDUPILOT/#\~/$HOME}"
QT_ROOT="${QT_ROOT/#\~/$HOME}"

[[ -d "$QGC/.git" ]] || die "QGroundControl repo not found: $QGC"
[[ -e "$ARDUPILOT/.git" ]] || die "ArduPilot repo/worktree not found: $ARDUPILOT"

QGC="$(readlink -f "$QGC")"
ARDUPILOT="$(readlink -f "$ARDUPILOT")"
QT_ROOT="$(readlink -m "$QT_ROOT")"

cd "$QGC"

note "1. VERIFY QGC 4.4.3 BASE"

git rev-parse --verify "$QGC_BASE_TAG^{commit}" >/dev/null 2>&1 \
    || die "Tag $QGC_BASE_TAG not found in this repo"

ACTUAL_TAG_COMMIT="$(git rev-parse "$QGC_BASE_TAG^{commit}")"

[[ "$ACTUAL_TAG_COMMIT" == "$QGC_BASE_COMMIT" ]] || {
    echo "Expected tag commit: $QGC_BASE_COMMIT"
    echo "Actual tag commit  : $ACTUAL_TAG_COMMIT"
    die "Unexpected QGC v4.4.3 tag commit"
}

git merge-base --is-ancestor "$QGC_BASE_COMMIT" HEAD \
    || die "Current HEAD is not based on QGC v4.4.3"

echo "QGC repo      : $QGC"
echo "Base tag      : $QGC_BASE_TAG"
echo "Base commit   : $QGC_BASE_COMMIT"
echo "Current HEAD  : $(git rev-parse HEAD)"

note "2. CREATE / SWITCH FEATURE BRANCH"

CURRENT_BRANCH="$(git branch --show-current || true)"

if [[ -z "$CURRENT_BRANCH" ]]; then
    if git show-ref --verify --quiet "refs/heads/$BRANCH"; then
        git switch "$BRANCH"
    else
        git switch -c "$BRANCH"
    fi
elif [[ "$CURRENT_BRANCH" != "$BRANCH" ]]; then
    if git show-ref --verify --quiet "refs/heads/$BRANCH"; then
        # Keep current uncommitted changes if Git can switch safely.
        git switch "$BRANCH"
    else
        git switch -c "$BRANCH"
    fi
fi

echo "Working branch: $(git branch --show-current)"

note "3. VERIFY ARDUPILOT AUTH SOURCE"

for f in \
    "$ARDUPILOT/libraries/AP_CheckFirmware/monocypher.h" \
    "$ARDUPILOT/libraries/AP_CheckFirmware/monocypher.cpp" \
    "$ARDUPILOT/libraries/GCS_MAVLink/GCS_Common.cpp"
do
    [[ -f "$f" ]] || die "Required ArduPilot file missing: $f"
done

grep -q 'AP-GCS-AUTH-v1' \
    "$ARDUPILOT/libraries/GCS_MAVLink/GCS_Common.cpp" \
    || die "ArduPilot source does not contain AP-GCS-AUTH-v1"

grep -q 'AP_GCS_AUTH_COMMAND_ID' \
    "$ARDUPILOT/libraries/GCS_MAVLink/GCS_Common.cpp" \
    || die "ArduPilot source does not contain the custom auth command implementation"

echo "ArduPilot HEAD: $(git -C "$ARDUPILOT" rev-parse HEAD)"
echo "Auth source     : PASS"

note "4. PREPARE MAVLINK SUBMODULE"

MAV="$QGC/libs/mavlink/include/mavlink/v2.0"

[[ -e "$MAV/.git" ]] || {
    git submodule update --init --recursive
}

[[ -e "$MAV/.git" ]] || die "MAVLink submodule unavailable: $MAV"

# Always restore the API pinned by QGC 4.4.3 before applying the small graft.
git -C "$MAV" fetch --quiet origin "$MAVLINK_QGC_COMMIT" || true
git -C "$MAV" checkout --detach "$MAVLINK_QGC_COMMIT"

[[ "$(git -C "$MAV" rev-parse HEAD)" == "$MAVLINK_QGC_COMMIT" ]] \
    || die "Could not restore QGC 4.4.3 MAVLink commit"

# Clear any previous working-tree graft so reruns are deterministic.
git -C "$MAV" reset --hard "$MAVLINK_QGC_COMMIT" >/dev/null
git -C "$MAV" clean -fd >/dev/null

if grep -q 'opaque_id' "$MAV/common/mavlink_msg_mission_count.h"; then
    die "Pinned MISSION_COUNT unexpectedly contains opaque_id"
fi

TMP_AUTH="$(mktemp -d)"
cleanup_tmp() {
    rm -rf "$TMP_AUTH"
}
trap cleanup_tmp EXIT

# Fetch exactly the revision from which the working SECURE_COMMAND headers were
# previously tested. Do NOT check it out as the QGC MAVLink API.
git -C "$MAV" fetch --quiet --depth=1 origin "$MAVLINK_AUTH_SOURCE_COMMIT"

git -C "$MAV" show \
    "$MAVLINK_AUTH_SOURCE_COMMIT:ardupilotmega/mavlink_msg_secure_command.h" \
    > "$TMP_AUTH/mavlink_msg_secure_command.h"

git -C "$MAV" show \
    "$MAVLINK_AUTH_SOURCE_COMMIT:ardupilotmega/mavlink_msg_secure_command_reply.h" \
    > "$TMP_AUTH/mavlink_msg_secure_command_reply.h"

grep -q '#define MAVLINK_MSG_ID_SECURE_COMMAND 11004' \
    "$TMP_AUTH/mavlink_msg_secure_command.h" \
    || die "SECURE_COMMAND 11004 missing in pinned source revision"

grep -q '#define MAVLINK_MSG_ID_SECURE_COMMAND_REPLY 11005' \
    "$TMP_AUTH/mavlink_msg_secure_command_reply.h" \
    || die "SECURE_COMMAND_REPLY 11005 missing in pinned source revision"

cp "$TMP_AUTH/mavlink_msg_secure_command.h" \
   "$MAV/ardupilotmega/mavlink_msg_secure_command.h"
cp "$TMP_AUTH/mavlink_msg_secure_command_reply.h" \
   "$MAV/ardupilotmega/mavlink_msg_secure_command_reply.h"

python3 - "$MAV" <<'PY'
from pathlib import Path
import re
import sys

root = Path(sys.argv[1])
apm = root / "ardupilotmega" / "ardupilotmega.h"
all_h = root / "all" / "all.h"

secure_entry = "{11004, 11, 232, 232, 3, 8, 9}"
reply_entry = "{11005, 93, 230, 230, 0, 0, 0}"

def patch_crc_table(path: Path):
    lines = path.read_text().splitlines(True)
    output = []
    found = False

    for line in lines:
        if "#define MAVLINK_MESSAGE_CRCS" in line:
            found = True
            if "{11004," not in line:
                anchor = re.search(r"\{11003,[^}]+\}", line)
                if not anchor:
                    raise SystemExit(
                        f"FAIL: message 11003 CRC anchor not found in {path}"
                    )
                replacement = (
                    anchor.group(0)
                    + ", "
                    + secure_entry
                    + ", "
                    + reply_entry
                )
                line = (
                    line[:anchor.start()]
                    + replacement
                    + line[anchor.end():]
                )
        output.append(line)

    if not found:
        raise SystemExit(f"FAIL: MAVLINK_MESSAGE_CRCS not found in {path}")

    path.write_text("".join(output))

def patch_ardupilotmega_includes(path: Path):
    text = path.read_text()
    inc1 = '#include "./mavlink_msg_secure_command.h"'
    inc2 = '#include "./mavlink_msg_secure_command_reply.h"'

    if inc1 in text and inc2 in text:
        return

    lines = text.splitlines(True)
    output = []
    inserted = False

    for line in lines:
        output.append(line)
        if "mavlink_msg_device_op_write_reply.h" in line and not inserted:
            output.append(inc1 + "\n")
            output.append(inc2 + "\n")
            inserted = True

    if not inserted:
        raise SystemExit(
            "FAIL: device_op_write_reply include anchor not found"
        )

    path.write_text("".join(output))

patch_crc_table(apm)
patch_crc_table(all_h)
patch_ardupilotmega_includes(apm)
PY

grep -q '{11004, 11, 232, 232, 3, 8, 9}' "$MAV/all/all.h" \
    || die "SECURE_COMMAND parser entry missing"

grep -q '{11005, 93, 230, 230, 0, 0, 0}' "$MAV/all/all.h" \
    || die "SECURE_COMMAND_REPLY parser entry missing"

echo "Pinned QGC MAVLink API : PASS"
echo "SECURE_COMMAND 11004   : PASS"
echo "SECURE_REPLY 11005     : PASS"

note "5. INSTALL / VERIFY QGC AUTH SOURCES"

mkdir -p "$QGC/src/comm/GCSAuth"
cp "$ARDUPILOT/libraries/AP_CheckFirmware/monocypher.h" \
   "$QGC/src/comm/GCSAuth/monocypher.h"
cp "$ARDUPILOT/libraries/AP_CheckFirmware/monocypher.cpp" \
   "$QGC/src/comm/GCSAuth/monocypher.cpp"

# Install the already hardware-tested Qt5 integration only if absent.
if [[ ! -f "$QGC/src/comm/GCSAuthManager.h" ]]; then
cat > "$QGC/src/comm/GCSAuthManager.h" <<'EOF'
#pragma once

#include <QObject>
#include <QByteArray>
#include <QHash>
#include <QSet>
#include <QTimer>

#include "QGCMAVLink.h"

class LinkInterface;
class MAVLinkProtocol;

class GCSAuthManager : public QObject
{
    Q_OBJECT

public:
    explicit GCSAuthManager(MAVLinkProtocol* protocol);
    ~GCSAuthManager() override;

    bool handleIncoming(LinkInterface* link, const mavlink_message_t& message);

private slots:
    void _sendKeepalives();

private:
    enum class State {
        Locked,
        AwaitChallenge,
        AwaitResult,
        Authenticated,
    };

    struct Session {
        State state = State::Locked;
        uint8_t vehicleSysId = 0;
        uint8_t vehicleCompId = 0;
        uint32_t sequence = 0;
        qint64 lastAuthStartMs = 0;
    };

    static constexpr uint16_t kAuthCommand = 42999;
    static constexpr uint32_t kAuthOperation = 0x47534155U;
    static constexpr float kAuthStart = 1.0f;
    static constexpr int kChallengeSize = 32;
    static constexpr int kSignatureSize = 64;
    static constexpr int kContextSize = 55;
    static constexpr int kKeepaliveMs = 1000;
    static constexpr int kAuthRetryMs = 3000;

    MAVLinkProtocol* _protocol = nullptr;
    QHash<LinkInterface*, Session> _sessions;
    QSet<LinkInterface*> _registeredLinks;
    QTimer _keepaliveTimer;
    QByteArray _privateKey;

    void _registerLink(LinkInterface* link);
    bool _ensurePrivateKey();

    void _reset(LinkInterface* link);
    void _sendMessage(LinkInterface* link, mavlink_message_t& message);
    void _sendAuthStart(LinkInterface* link, Session& session);

    bool _handleSecureReply(
        LinkInterface* link,
        Session& session,
        const mavlink_message_t& message);

    bool _sendAuthResponse(
        LinkInterface* link,
        Session& session,
        uint32_t sequence,
        const uint8_t challenge[kChallengeSize]);

    void _sendHeartbeat(LinkInterface* link);

    QByteArray _buildContext(
        const Session& session,
        uint32_t sequence,
        const uint8_t challenge[kChallengeSize]) const;
};
EOF
fi

if [[ ! -f "$QGC/src/comm/GCSAuthManager.cc" ]]; then
cat > "$QGC/src/comm/GCSAuthManager.cc" <<'EOF'
#include "GCSAuthManager.h"

#include <QDateTime>
#include <QDebug>
#include <QDir>
#include <QFile>

#include <cstring>

#include "LinkInterface.h"
#include "MAVLinkProtocol.h"
#include "GCSAuth/monocypher.h"

#ifndef MAVLINK_MSG_ID_SECURE_COMMAND
#error "QGC MAVLink C library lacks SECURE_COMMAND"
#endif

#ifndef MAVLINK_MSG_ID_SECURE_COMMAND_REPLY
#error "QGC MAVLink C library lacks SECURE_COMMAND_REPLY"
#endif

static_assert(MAVLINK_MSG_ID_SECURE_COMMAND == 11004,
              "Unexpected SECURE_COMMAND message id");
static_assert(MAVLINK_MSG_ID_SECURE_COMMAND_REPLY == 11005,
              "Unexpected SECURE_COMMAND_REPLY message id");

GCSAuthManager::GCSAuthManager(MAVLinkProtocol* protocol)
    : QObject(protocol)
    , _protocol(protocol)
{
    _keepaliveTimer.setInterval(kKeepaliveMs);
    _keepaliveTimer.setSingleShot(false);

    connect(&_keepaliveTimer,
            &QTimer::timeout,
            this,
            &GCSAuthManager::_sendKeepalives);

    _keepaliveTimer.start();

    qInfo() << "[GCS-AUTH] AP-GCS-AUTH-v1 manager active";
}

GCSAuthManager::~GCSAuthManager()
{
    if (!_privateKey.isEmpty()) {
        crypto_wipe(
            _privateKey.data(),
            static_cast<size_t>(_privateKey.size()));
        _privateKey.clear();
    }
}

void GCSAuthManager::_registerLink(LinkInterface* link)
{
    if (_registeredLinks.contains(link)) {
        return;
    }

    _registeredLinks.insert(link);

    connect(link, &LinkInterface::disconnected, this, [this, link]() {
        _sessions.remove(link);
        _registeredLinks.remove(link);
        qInfo()
            << "[GCS-AUTH] link disconnected; authentication state cleared";
    });
}

bool GCSAuthManager::_ensurePrivateKey()
{
    if (_privateKey.size() == 32) {
        return true;
    }

    QString keyPath = qEnvironmentVariable("QGC_GCS_AUTH_PRIVATE_KEY");

    if (keyPath.isEmpty()) {
        keyPath =
            QDir::homePath()
            + QStringLiteral(
                "/.config/ardupilot-auth-test/"
                "gcs_auth_test_private_key.dat");
    }

    QFile file(keyPath);

    if (!file.open(QIODevice::ReadOnly)) {
        qCritical()
            << "[GCS-AUTH] cannot open PRIVATE_KEYV1 file:"
            << keyPath;
        return false;
    }

    const QByteArray encodedFile = file.readAll().trimmed();
    static const QByteArray prefix("PRIVATE_KEYV1:");

    if (!encodedFile.startsWith(prefix)) {
        qCritical()
            << "[GCS-AUTH] key file is not PRIVATE_KEYV1:"
            << keyPath;
        return false;
    }

    const QByteArray decoded =
        QByteArray::fromBase64(encodedFile.mid(prefix.size()));

    if (decoded.size() != 32) {
        qCritical()
            << "[GCS-AUTH] decoded private key has"
            << decoded.size()
            << "bytes; expected 32";
        return false;
    }

    _privateKey = decoded;

    // Never print the private key contents.
    qInfo()
        << "[GCS-AUTH] private key loaded from"
        << keyPath;

    return true;
}

void GCSAuthManager::_reset(LinkInterface* link)
{
    auto it = _sessions.find(link);

    if (it == _sessions.end()) {
        return;
    }

    it->state = State::Locked;
    it->sequence = 0;
    it->lastAuthStartMs = 0;
}

void GCSAuthManager::_sendMessage(
    LinkInterface* link,
    mavlink_message_t& message)
{
    uint8_t buffer[MAVLINK_MAX_PACKET_LEN] = {};

    const uint16_t length =
        mavlink_msg_to_send_buffer(buffer, &message);

    link->writeBytesThreadSafe(
        reinterpret_cast<const char*>(buffer),
        static_cast<int>(length));
}

void GCSAuthManager::_sendAuthStart(
    LinkInterface* link,
    Session& session)
{
    mavlink_command_long_t command = {};

    command.target_system = session.vehicleSysId;
    command.target_component = session.vehicleCompId;
    command.command = kAuthCommand;
    command.confirmation = 0;
    command.param1 = kAuthStart;

    mavlink_message_t message = {};

    mavlink_msg_command_long_encode_chan(
        static_cast<uint8_t>(_protocol->getSystemId()),
        static_cast<uint8_t>(_protocol->getComponentId()),
        link->mavlinkChannel(),
        &message,
        &command);

    _sendMessage(link, message);

    session.state = State::AwaitChallenge;
    session.lastAuthStartMs =
        QDateTime::currentMSecsSinceEpoch();

    qInfo()
        << "[GCS-AUTH] AUTH_START sent to"
        << session.vehicleSysId
        << session.vehicleCompId;
}

QByteArray GCSAuthManager::_buildContext(
    const Session& session,
    uint32_t sequence,
    const uint8_t challenge[kChallengeSize]) const
{
    QByteArray context(kContextSize, '\0');

    static const char domain[] = "AP-GCS-AUTH-v1";

    static_assert(
        sizeof(domain) - 1 == 14,
        "Unexpected auth domain length");

    std::memcpy(context.data(), domain, 14);
    context[14] = static_cast<char>(1);

    context[15] =
        static_cast<char>((sequence >> 0) & 0xff);
    context[16] =
        static_cast<char>((sequence >> 8) & 0xff);
    context[17] =
        static_cast<char>((sequence >> 16) & 0xff);
    context[18] =
        static_cast<char>((sequence >> 24) & 0xff);

    std::memcpy(
        context.data() + 19,
        challenge,
        kChallengeSize);

    context[51] =
        static_cast<char>(_protocol->getSystemId());
    context[52] =
        static_cast<char>(_protocol->getComponentId());
    context[53] =
        static_cast<char>(session.vehicleSysId);
    context[54] =
        static_cast<char>(session.vehicleCompId);

    return context;
}

bool GCSAuthManager::_sendAuthResponse(
    LinkInterface* link,
    Session& session,
    uint32_t sequence,
    const uint8_t challenge[kChallengeSize])
{
    if (!_ensurePrivateKey()) {
        qCritical()
            << "[GCS-AUTH] authentication cannot continue without private key";
        return false;
    }

    const QByteArray context =
        _buildContext(
            session,
            sequence,
            challenge);

    if (context.size() != kContextSize) {
        qCritical()
            << "[GCS-AUTH] internal context size error";
        return false;
    }

    uint8_t signature[kSignatureSize] = {};

    crypto_sign(
        signature,
        reinterpret_cast<const uint8_t*>(
            _privateKey.constData()),
        nullptr,
        reinterpret_cast<const uint8_t*>(
            context.constData()),
        static_cast<size_t>(context.size()));

    mavlink_secure_command_t command = {};

    command.target_system = session.vehicleSysId;
    command.target_component = session.vehicleCompId;
    command.sequence = sequence;
    command.operation = kAuthOperation;
    command.data_length = 0;
    command.sig_length = kSignatureSize;

    std::memcpy(
        command.data,
        signature,
        kSignatureSize);

    mavlink_message_t message = {};

    mavlink_msg_secure_command_encode_chan(
        static_cast<uint8_t>(_protocol->getSystemId()),
        static_cast<uint8_t>(_protocol->getComponentId()),
        link->mavlinkChannel(),
        &message,
        &command);

    crypto_wipe(signature, sizeof(signature));

    _sendMessage(link, message);

    session.sequence = sequence;
    session.state = State::AwaitResult;

    qInfo()
        << "[GCS-AUTH] signed AUTH_RESPONSE sent; sequence"
        << sequence;

    return true;
}

bool GCSAuthManager::_handleSecureReply(
    LinkInterface* link,
    Session& session,
    const mavlink_message_t& message)
{
    if (message.msgid != MAVLINK_MSG_ID_SECURE_COMMAND_REPLY) {
        return false;
    }

    if (message.sysid != session.vehicleSysId
        || message.compid != session.vehicleCompId) {
        return true;
    }

    mavlink_secure_command_reply_t reply = {};

    mavlink_msg_secure_command_reply_decode(
        &message,
        &reply);

    if (reply.operation != kAuthOperation) {
        return true;
    }

    if (session.state == State::AwaitChallenge) {
        if (reply.data_length != kChallengeSize) {
            qWarning()
                << "[GCS-AUTH] malformed challenge; data_length="
                << reply.data_length;
            _reset(link);
            return true;
        }

        uint8_t challenge[kChallengeSize] = {};

        std::memcpy(
            challenge,
            reply.data,
            kChallengeSize);

        const bool sent =
            _sendAuthResponse(
                link,
                session,
                reply.sequence,
                challenge);

        crypto_wipe(
            challenge,
            sizeof(challenge));

        if (!sent) {
            _reset(link);
        }

        return true;
    }

    if (session.state == State::AwaitResult) {
        if (reply.sequence != session.sequence) {
            qWarning()
                << "[GCS-AUTH] result sequence mismatch";
            _reset(link);
            return true;
        }

        if (reply.result == MAV_RESULT_ACCEPTED) {
            session.state = State::Authenticated;

            qInfo()
                << "[GCS-AUTH] AUTHENTICATED:"
                << session.vehicleSysId
                << session.vehicleCompId;

            return true;
        }

        qWarning()
            << "[GCS-AUTH] authentication rejected; MAV_RESULT="
            << reply.result;

        _reset(link);
        return true;
    }

    return true;
}

bool GCSAuthManager::handleIncoming(
    LinkInterface* link,
    const mavlink_message_t& message)
{
    _registerLink(link);

    Session& session = _sessions[link];

    if (session.state == State::Authenticated) {
        return false;
    }

    if (message.msgid == MAVLINK_MSG_ID_SECURE_COMMAND_REPLY) {
        return _handleSecureReply(
            link,
            session,
            message);
    }

    if (message.msgid == MAVLINK_MSG_ID_HEARTBEAT
        && message.compid == MAV_COMP_ID_AUTOPILOT1) {

        if (session.vehicleSysId == 0) {
            session.vehicleSysId = message.sysid;
            session.vehicleCompId = message.compid;

            qInfo()
                << "[GCS-AUTH] autopilot discovered:"
                << session.vehicleSysId
                << session.vehicleCompId;
        }

        if (message.sysid != session.vehicleSysId
            || message.compid != session.vehicleCompId) {
            return true;
        }

        const qint64 now =
            QDateTime::currentMSecsSinceEpoch();

        if (session.state == State::Locked) {
            if (_ensurePrivateKey()) {
                _sendAuthStart(link, session);
            }
            return true;
        }

        if (session.state == State::AwaitChallenge
            && now - session.lastAuthStartMs >= kAuthRetryMs) {
            _sendAuthStart(link, session);
        }
    }

    // Fail closed until authentication succeeds.
    return true;
}

void GCSAuthManager::_sendHeartbeat(LinkInterface* link)
{
    mavlink_message_t message = {};

    mavlink_msg_heartbeat_pack_chan(
        static_cast<uint8_t>(_protocol->getSystemId()),
        static_cast<uint8_t>(_protocol->getComponentId()),
        link->mavlinkChannel(),
        &message,
        MAV_TYPE_GCS,
        MAV_AUTOPILOT_INVALID,
        0,
        0,
        MAV_STATE_ACTIVE);

    _sendMessage(link, message);
}

void GCSAuthManager::_sendKeepalives()
{
    for (auto it = _sessions.begin();
         it != _sessions.end();
         ++it) {

        LinkInterface* link = it.key();
        Session& session = it.value();

        if (session.state != State::Authenticated) {
            continue;
        }

        if (!link || !link->isConnected()) {
            continue;
        }

        // FC authenticated-session inactivity timeout is 5000 ms.
        _sendHeartbeat(link);
    }
}
EOF
fi

# Patch qgroundcontrol.pro idempotently.
if ! grep -q 'src/comm/GCSAuthManager.h' "$QGC/qgroundcontrol.pro"; then
python3 - "$QGC/qgroundcontrol.pro" <<'PY'
from pathlib import Path
import sys

p = Path(sys.argv[1])
s = p.read_text()

header_anchor = "    src/comm/MAVLinkProtocol.h \\\n"
source_anchor = "    src/comm/MAVLinkProtocol.cc \\\n"

if header_anchor not in s:
    raise SystemExit("FAIL: MAVLinkProtocol.h qmake anchor not found")
if source_anchor not in s:
    raise SystemExit("FAIL: MAVLinkProtocol.cc qmake anchor not found")

s = s.replace(
    header_anchor,
    "    src/comm/GCSAuthManager.h \\\n"
    "    src/comm/GCSAuth/monocypher.h \\\n"
    + header_anchor,
    1,
)

s = s.replace(
    source_anchor,
    "    src/comm/GCSAuthManager.cc \\\n"
    "    src/comm/GCSAuth/monocypher.cpp \\\n"
    + source_anchor,
    1,
)

p.write_text(s)
PY
fi

# Patch MAVLinkProtocol receive path idempotently.
if ! grep -q 'Private AP-GCS-AUTH-v1 gate' \
    "$QGC/src/comm/MAVLinkProtocol.cc"; then

python3 - "$QGC/src/comm/MAVLinkProtocol.cc" <<'PY'
from pathlib import Path
import sys

p = Path(sys.argv[1])
s = p.read_text()

include_anchor = '#include "QGCMAVLink.h"\n'

if include_anchor not in s:
    raise SystemExit("FAIL: QGCMAVLink include anchor not found")

if '#include "GCSAuthManager.h"' not in s:
    s = s.replace(
        include_anchor,
        include_anchor + '#include "GCSAuthManager.h"\n',
        1,
    )

status_anchor = """            //-----------------------------------------------------------------
            // MAVLink Status
"""

auth_hook = """            //-----------------------------------------------------------------
            // Private AP-GCS-AUTH-v1 gate.
            //
            // This runs after first-packet MAVLink version negotiation but
            // before normal QGC forwarding/logging/Vehicle processing.
            static GCSAuthManager* gcsAuthManager =
                new GCSAuthManager(this);

            if (gcsAuthManager->handleIncoming(link, _message)) {
                continue;
            }

"""

if status_anchor not in s:
    raise SystemExit("FAIL: MAVLink Status insertion anchor not found")

s = s.replace(
    status_anchor,
    auth_hook + status_anchor,
    1,
)

p.write_text(s)
PY
fi

grep -q 'GCSAuthManager' "$QGC/src/comm/MAVLinkProtocol.cc" \
    || die "MAVLinkProtocol auth hook missing"

grep -q 'src/comm/GCSAuthManager.cc' "$QGC/qgroundcontrol.pro" \
    || die "qgroundcontrol.pro auth source entry missing"

echo "GCSAuthManager source : PASS"
echo "MAVLink receive gate  : PASS"
echo "qmake source list      : PASS"

note "6. SAVE REPRODUCIBLE SETUP SCRIPT IN REPO"

mkdir -p "$QGC/tools/gcs_auth"

SCRIPT_PATH="$(realpath -m "$0")"
SELF="$SCRIPT_PATH"
REPO_SELF="$QGC/tools/gcs_auth/setup_qgc443_auth_and_push.sh"

if [[ "$SELF" != "$(readlink -m "$REPO_SELF")" ]]; then
    cp "$SELF" "$REPO_SELF"
    chmod +x "$REPO_SELF"
fi

cat > "$QGC/GCS_AUTH_V443.md" <<EOF
# QGroundControl v4.4.3 Native AP-GCS-AUTH Integration

Base QGC: \`$QGC_BASE_TAG\` (\`$QGC_BASE_COMMIT\`)

The custom QGC performs:

\`\`\`
vehicle heartbeat
-> AUTH_START ($AUTH_COMMAND)
-> 32-byte challenge
-> sign AP-GCS-AUTH-v1 55-byte context
-> SECURE_COMMAND AUTH_RESPONSE
-> FC verification
-> normal QGC MAVLink traffic
\`\`\`

Auth operation: \`$AUTH_OPERATION_HEX\`

The runtime private key is **not stored in this repository**.

Default local location:

\`\`\`
~/.config/ardupilot-auth-test/gcs_auth_test_private_key.dat
\`\`\`

Override:

\`\`\`bash
export QGC_GCS_AUTH_PRIVATE_KEY=/secure/path/private_key.dat
\`\`\`

## MAVLink v4.4.3 compatibility

QGC 4.4.3 keeps its original c_library_v2 API:

\`$MAVLINK_QGC_COMMIT\`

The setup script grafts only:

- SECURE_COMMAND (11004)
- SECURE_COMMAND_REPLY (11005)

from the pinned generated-header revision:

\`$MAVLINK_AUTH_SOURCE_COMMIT\`

Do not update the entire c_library_v2 submodule to current master for this
QGC release because newer generated APIs are not source-compatible with
QGC 4.4.3.

## Build

Run:

\`\`\`bash
./tools/gcs_auth/setup_qgc443_auth_and_push.sh --no-push
\`\`\`

Binary:

\`\`\`
build-auth/staging/QGroundControl
\`\`\`

## Runtime

\`\`\`bash
export QGC_GCS_AUTH_PRIVATE_KEY="\$HOME/.config/ardupilot-auth-test/gcs_auth_test_private_key.dat"
./build-auth/staging/QGroundControl
\`\`\`

Expected authentication log:

\`\`\`
[GCS-AUTH] AP-GCS-AUTH-v1 manager active
[GCS-AUTH] autopilot discovered: 1 1
[GCS-AUTH] AUTH_START sent to 1 1
[GCS-AUTH] signed AUTH_RESPONSE sent; sequence ...
[GCS-AUTH] AUTHENTICATED: 1 1
\`\`\`
EOF

# Keep local/generated material out of normal commits.
IGNORE_BLOCK_BEGIN="# BEGIN LOCAL AP-GCS-AUTH BUILD OUTPUT"
if ! grep -qF "$IGNORE_BLOCK_BEGIN" "$QGC/.gitignore"; then
cat >> "$QGC/.gitignore" <<'EOF'

# BEGIN LOCAL AP-GCS-AUTH BUILD OUTPUT
build-auth/
qgc-auth-runtime.log
*.tlog
.venv-qgc443-setup/
# END LOCAL AP-GCS-AUTH BUILD OUTPUT
EOF
fi

note "7. INSTALL / VERIFY QT 5.15.2"

QMAKE="$QT_ROOT/bin/qmake"
LRELEASE="$QT_ROOT/bin/lrelease"
QT_CHARTS="$QT_ROOT/lib/libQt5Charts.so"

qt_ready=1

[[ -x "$QMAKE" ]] || qt_ready=0
[[ -x "$LRELEASE" ]] || qt_ready=0
[[ -e "$QT_CHARTS" ]] || qt_ready=0

if [[ "$qt_ready" -eq 0 ]]; then
    [[ "$INSTALL_QT" -eq 1 ]] \
        || die "Qt 5.15.2 incomplete and --no-qt-install was supplied"

    SETUP_VENV="$QGC/.venv-qgc443-setup"

    python3 -m venv "$SETUP_VENV"
    "$SETUP_VENV/bin/python" -m pip install --upgrade pip
    "$SETUP_VENV/bin/python" -m pip install 'aqtinstall==3.3.0'

    set +e
    "$SETUP_VENV/bin/aqt" install-qt \
        linux desktop 5.15.2 gcc_64 \
        --outputdir "$HOME/Qt" \
        --modules qtcharts
    AQT_RC=$?
    set -e

    # aqt may terminate because one optional archive mirror failed even when
    # all tools actually required by this QGC build are already installed.
    # Therefore validate the resulting toolchain instead of trusting only RC.
    [[ -x "$QMAKE" ]] || die "Qt qmake missing after install attempt"
    [[ -x "$LRELEASE" ]] || die "Qt lrelease missing after install attempt"
    [[ -e "$QT_CHARTS" ]] || die "Qt Charts missing after install attempt"

    if [[ "$AQT_RC" -ne 0 ]]; then
        echo "WARNING: aqt returned $AQT_RC, but required Qt tools validated PASS."
    fi
fi

"$QMAKE" -v
"$LRELEASE" -version
ls -l "$QT_CHARTS"

echo "Qt 5.15.2/qmake : PASS"
echo "Qt Charts        : PASS"

note "8. BUILD CUSTOM QGC 4.4.3"

if [[ "$DO_BUILD" -eq 1 ]]; then
    BUILD="$QGC/build-auth"

    if [[ "$KEEP_BUILD" -eq 0 ]]; then
        rm -rf "$BUILD"
    fi

    mkdir -p "$BUILD"

    export PATH="$QT_ROOT/bin:$PATH"

    (
        cd "$BUILD"

        "$QMAKE" ../qgroundcontrol.pro CONFIG+=release

        make -j"$(nproc)" 2>&1 | tee build.log
    )

    [[ -x "$BUILD/staging/QGroundControl" ]] \
        || die "QGroundControl executable was not created"

    [[ -f "$BUILD/GCSAuthManager.o" ]] \
        || die "GCSAuthManager.o missing"

    [[ -f "$BUILD/monocypher.o" ]] \
        || die "monocypher.o missing"

    if grep -q 'error:' "$BUILD/build.log"; then
        echo "Compiler errors found:" >&2
        grep -n -m1 -B10 -A30 'error:' "$BUILD/build.log" >&2 || true
        die "Build log contains compiler error"
    fi

    echo "QGroundControl executable : PASS"
    echo "GCSAuthManager.o          : PASS"
    echo "monocypher.o              : PASS"
else
    echo "Build skipped (--no-build)"
fi

note "9. SECURITY CHECK BEFORE GIT"

PRIVATE_DEFAULT="$HOME/.config/ardupilot-auth-test/gcs_auth_test_private_key.dat"

if [[ -e "$PRIVATE_DEFAULT" ]]; then
    if [[ "$(readlink -f "$PRIVATE_DEFAULT")" == "$QGC/"* ]]; then
        die "Private key is inside QGC repository. Move it out before commit."
    fi
fi

# Do NOT scan the entire vendored QGC source tree for *.pem/*.key.
# Upstream dependencies legitimately contain test certificates, e.g.
# libs/qmlglsink/gst-plugins-good/tests/files/test-{cert,key}.pem.
# Security is enforced on the explicit staged allow-list below instead.
echo "Repository-wide secret scan: SKIPPED (vendored test fixtures exist)"
echo "Private key location guard : PASS"

note "10. GIT STAGE ALLOW-LIST"

# Explicit allow-list: the MAVLink submodule working-tree graft is NOT committed.
# It is recreated deterministically by this setup script after a fresh clone.
git add -- \
    .gitignore \
    qgroundcontrol.pro \
    src/comm/MAVLinkProtocol.cc \
    src/comm/GCSAuthManager.h \
    src/comm/GCSAuthManager.cc \
    src/comm/GCSAuth/monocypher.h \
    src/comm/GCSAuth/monocypher.cpp \
    tools/gcs_auth/setup_qgc443_auth_and_push.sh \
    GCS_AUTH_V443.md

echo "Staged files:"
git diff --cached --name-status

# Strong staged-file policy.
while IFS= read -r staged; do
    case "$staged" in
        *.dat|*.key|*.pem|*.p12|*.pfx|*.tlog|*qgc-auth-runtime.log*|build-auth/*)
            die "Forbidden file staged: $staged"
            ;;
    esac
done < <(git diff --cached --name-only)

# Scan staged textual diff for an ACTUAL PRIVATE_KEYV1 payload.
# Documentation and source code are allowed to mention the literal prefix
# "PRIVATE_KEYV1:"; only a long Base64-like value after the prefix is treated
# as secret material.
if git diff --cached --no-ext-diff -U0 \
    | grep -E '^\+.*PRIVATE_KEYV1:[A-Za-z0-9+/=]{32,}' >/dev/null
then
    die "Actual PRIVATE_KEYV1 payload detected in staged content"
fi

echo "Staged secret-content guard: PASS"

if git diff --cached --quiet; then
    echo "No new outer-repository changes to commit."
else
    note "11. COMMIT"

    git commit -m "$COMMIT_MESSAGE"
fi

echo
echo "Current commit:"
git --no-pager log -1 --oneline --decorate

note "12. SELECT GITHUB REMOTE"

if [[ -n "$GITHUB_URL" ]]; then
    if [[ -z "$REMOTE" ]]; then
        REMOTE="github"
    fi

    if git remote get-url "$REMOTE" >/dev/null 2>&1; then
        git remote set-url "$REMOTE" "$GITHUB_URL"
    else
        git remote add "$REMOTE" "$GITHUB_URL"
    fi
fi

if [[ -z "$REMOTE" ]]; then
    if git remote get-url github >/dev/null 2>&1; then
        REMOTE="github"
    elif git remote get-url private >/dev/null 2>&1; then
        REMOTE="private"
    elif git remote get-url origin >/dev/null 2>&1; then
        ORIGIN_URL="$(git remote get-url origin)"

        if [[ "$ORIGIN_URL" != *"mavlink/qgroundcontrol"* ]]; then
            REMOTE="origin"
        fi
    fi
fi

echo "Available remotes:"
git remote -v

if [[ "$DO_PUSH" -eq 0 ]]; then
    echo
    echo "GitHub push skipped (--no-push)."
elif [[ -z "$REMOTE" ]]; then
    cat <<EOF

No writable personal GitHub remote was detected.

The source IS committed locally.

Your current 'origin' appears to be upstream mavlink/qgroundcontrol, so this
script intentionally refuses to push there.

Rerun only the Git/push part by executing this script with your fork URL:

  $REPO_SELF \\
    --github-url git@github.com:YOUR_USERNAME/YOUR_REPO.git \\
    --no-qt-install \\
    --no-build

EOF
    exit 2
else
    REMOTE_URL="$(git remote get-url "$REMOTE")"

    if [[ "$REMOTE_URL" == *"github.com/mavlink/qgroundcontrol"* ]]; then
        die "Refusing to push custom project branch to upstream mavlink/qgroundcontrol"
    fi

    note "13. PUSH TO GITHUB"

    echo "Remote : $REMOTE"
    echo "URL    : $REMOTE_URL"
    echo "Branch : $BRANCH"

    git push -u "$REMOTE" "$BRANCH"

    echo
    echo "GITHUB PUSH: PASS"
fi

note "FINAL RESULT"

echo "QGC branch       : $(git branch --show-current)"
echo "QGC commit       : $(git rev-parse HEAD)"
echo "Qt root          : $QT_ROOT"
echo "MAVLink base     : $MAVLINK_QGC_COMMIT"
echo "Auth msg source  : $MAVLINK_AUTH_SOURCE_COMMIT"

if [[ "$DO_BUILD" -eq 1 ]]; then
    echo "Binary           : $QGC/build-auth/staging/QGroundControl"
fi

echo
echo "Runtime private key was NOT copied or committed."
echo "No flight-controller flash/erase/write operation was performed."
