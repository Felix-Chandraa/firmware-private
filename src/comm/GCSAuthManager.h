#pragma once

#include <QObject>
#include <QByteArray>
#include <QHash>
#include <QSet>
#include <QTimer>

#include "QGCMAVLink.h"

class LinkInterface;
class MAVLinkProtocol;

/// Native QGC side of the private AP-GCS-AUTH-v1 challenge-response protocol.
///
/// Security boundary:
///   * before authentication, all vehicle MAVLink traffic is consumed here
///     and therefore never reaches QGC Vehicle creation / normal processing;
///   * a HEARTBEAT is used only to learn the target autopilot sysid/compid;
///   * after successful signature authentication, normal QGC processing resumes;
///   * a 1 Hz GCS heartbeat keeps the FC's 5 second authenticated-session timeout
///     alive.
///
/// This authenticates possession of the GCS private key. It does not encrypt
/// MAVLink traffic after authentication.
class GCSAuthManager : public QObject
{
    Q_OBJECT

public:
    explicit GCSAuthManager(MAVLinkProtocol* protocol);
    ~GCSAuthManager() override;

    /// Returns true when the message must be consumed/suppressed.
    /// Returns false only after this link is authenticated.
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
    static constexpr uint32_t kAuthOperation = 0x47534155U; // "GSAU"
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
    bool _handleSecureReply(LinkInterface* link,
                            Session& session,
                            const mavlink_message_t& message);
    bool _sendAuthResponse(LinkInterface* link,
                           Session& session,
                           uint32_t sequence,
                           const uint8_t challenge[kChallengeSize]);
    void _sendHeartbeat(LinkInterface* link);

    QByteArray _buildContext(const Session& session,
                             uint32_t sequence,
                             const uint8_t challenge[kChallengeSize]) const;
};
