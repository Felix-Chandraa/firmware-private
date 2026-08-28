#include "GCSAuthManager.h"

#include <QDateTime>
#include <QDebug>
#include <QDir>
#include <QFile>
#include <QProcessEnvironment>

#include <cstring>

#include "LinkInterface.h"
#include "MAVLinkProtocol.h"
#include "GCSAuth/monocypher.h"

#ifndef MAVLINK_MSG_ID_SECURE_COMMAND
#error "QGC MAVLink C library is too old: SECURE_COMMAND is missing"
#endif

#ifndef MAVLINK_MSG_ID_SECURE_COMMAND_REPLY
#error "QGC MAVLink C library is too old: SECURE_COMMAND_REPLY is missing"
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
        crypto_wipe(_privateKey.data(), static_cast<size_t>(_privateKey.size()));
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
        qInfo() << "[GCS-AUTH] link disconnected; authentication state cleared";
    });
}

bool GCSAuthManager::_ensurePrivateKey()
{
    if (_privateKey.size() == 32) {
        return true;
    }

    QString keyPath =
        qEnvironmentVariable("QGC_GCS_AUTH_PRIVATE_KEY");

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

    // Never print key bytes.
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

void GCSAuthManager::_sendMessage(LinkInterface* link,
                                  mavlink_message_t& message)
{
    uint8_t buffer[MAVLINK_MAX_PACKET_LEN] = {};
    const uint16_t length =
        mavlink_msg_to_send_buffer(buffer, &message);

    link->writeBytesThreadSafe(
        reinterpret_cast<const char*>(buffer),
        static_cast<int>(length));
}

void GCSAuthManager::_sendAuthStart(LinkInterface* link,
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

    // Exact FC-side AP-GCS-AUTH-v1 signed context:
    //
    //  0..13  ASCII "AP-GCS-AUTH-v1"
    //  14      version = 1
    //  15..18  challenge sequence, uint32 little-endian
    //  19..50  32-byte nonce
    //  51      GCS sysid
    //  52      GCS compid
    //  53      vehicle sysid
    //  54      vehicle compid
    static const char domain[] = "AP-GCS-AUTH-v1";
    static_assert(sizeof(domain) - 1 == 14,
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

    std::memcpy(context.data() + 19,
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
        _buildContext(session, sequence, challenge);

    if (context.size() != kContextSize) {
        qCritical()
            << "[GCS-AUTH] internal context size error";
        return false;
    }

    uint8_t signature[kSignatureSize] = {};

    crypto_sign(
        signature,
        reinterpret_cast<const uint8_t*>(_privateKey.constData()),
        nullptr,
        reinterpret_cast<const uint8_t*>(context.constData()),
        static_cast<size_t>(context.size()));

    mavlink_secure_command_t command = {};
    command.target_system = session.vehicleSysId;
    command.target_component = session.vehicleCompId;
    command.sequence = sequence;
    command.operation = kAuthOperation;

    // FC implementation expects signature-only response:
    //   data_length = 0
    //   sig_length  = 64
    //   signature   = data[0..63]
    command.data_length = 0;
    command.sig_length = kSignatureSize;
    std::memcpy(command.data,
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
        // Other SECURE_COMMAND traffic must not escape into QGC while locked.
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
        std::memcpy(challenge,
                    reply.data,
                    kChallengeSize);

        const bool sent =
            _sendAuthResponse(
                link,
                session,
                reply.sequence,
                challenge);

        crypto_wipe(challenge, sizeof(challenge));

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

            // The successful auth reply itself is intentionally hidden from
            // normal QGC. The next normal FC packet (usually heartbeat) creates
            // the Vehicle object.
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

    // Challenge/result messages are always consumed while locked.
    if (message.msgid == MAVLINK_MSG_ID_SECURE_COMMAND_REPLY) {
        return _handleSecureReply(
            link,
            session,
            message);
    }

    // Only autopilot HEARTBEAT is used to discover the vehicle before auth.
    // Nothing is passed into normal QGC processing yet.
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

        // Ignore other vehicles on this physical link for this first integration.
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

        // Retry AUTH_START if no challenge arrives. Keep below the FC's
        // 5-second challenge timeout but do not spam every heartbeat.
        if (session.state == State::AwaitChallenge
            && now - session.lastAuthStartMs >= kAuthRetryMs) {
            _sendAuthStart(link, session);
        }
    }

    // Fail closed: all normal messages remain hidden until authenticated.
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

        // FC AP-GCS-AUTH session inactivity timeout is 5000 ms.
        // 1 Hz gives comfortable margin and binds activity to the same
        // QGC sysid/compid used during authentication.
        _sendHeartbeat(link);
    }
}
