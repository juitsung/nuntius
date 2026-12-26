#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// pjsua call phases (based on pjsip_inv_state, simplified for Swift).
typedef NS_ENUM(NSInteger, RedezPjsuaCallPhase) {
    RedezPjsuaCallPhaseCalling = 0,     ///< INVITE sent
    RedezPjsuaCallPhaseIncoming,        ///< INVITE received
    RedezPjsuaCallPhaseEarly,           ///< 1xx (the other party's phone is ringing)
    RedezPjsuaCallPhaseConnecting,      ///< 2xx, waiting for ACK
    RedezPjsuaCallPhaseConfirmed,       ///< On a call
    RedezPjsuaCallPhaseDisconnected     ///< Call ended
};

/// Transport protocol (values match SIPTransport on the Swift side).
typedef NS_ENUM(NSInteger, RedezPjsuaTransport) {
    RedezPjsuaTransportUDP = 0,
    RedezPjsuaTransportTCP,
    RedezPjsuaTransportTLS
};

/// Extension status (BLF): the latest content of one dialog event subscription (RFC 4235, Event: dialog).
/// Strings are the raw values from the PBX's NOTIFY; the mapping to lamp states is in Swift (BLFState.fromDialogInfo).
@interface RedezPjsuaBLFInfo : NSObject
/// Subscription target URI (same string as passed to setBLFTargets:)
@property (nonatomic, copy) NSString *uri;
/// Subscription state name: NULL / SENT / ACCEPTED / PENDING / ACTIVE / TERMINATED
@property (nonatomic, copy) NSString *subscriptionState;
/// Whether the NOTIFY contains a <dialog> element (none means the extension is idle)
@property (nonatomic) BOOL hasDialog;
/// <dialog><state>: trying / proceeding / early / confirmed / terminated
@property (nonatomic, copy) NSString *dialogState;
/// <dialog direction>: initiator / recipient
@property (nonatomic, copy) NSString *direction;
/// <remote><identity> (usually the caller while ringing)
@property (nonatomic, copy) NSString *remoteIdentity;
/// SIP status code (e.g. 404, 489) and reason when the subscription ended
@property (nonatomic) NSInteger terminationCode;
@property (nonatomic, copy) NSString *terminationReason;
@end

/// Result of a periodic extension status refresh (resubscribeBLF). URIs are the same strings as passed to setBLFTargets:.
@interface RedezPjsuaBLFRefreshResult : NSObject
/// Number of SUBSCRIBEs sent (refreshed or recreated subscriptions)
@property (nonatomic) NSInteger sent;
/// URIs whose subscription was terminated or stuck and was recreated
@property (nonatomic, copy) NSArray<NSString *> *recreated;
/// URIs a SUBSCRIBE couldn't be sent for
@property (nonatomic, copy) NSArray<NSString *> *failed;
@end

/// pjsua event callbacks. All methods are called on the main thread.
@protocol RedezPjsuaDelegate <NSObject>
/// Registration state changed. code is the SIP status code; expires of 0 means signed out.
/// logReason is the English version of the reason, for the diagnostics log.
- (void)pjsuaRegistrationChangedWithCode:(NSInteger)code
                                  reason:(NSString *)reason
                               logReason:(NSString *)logReason
                                 expires:(NSInteger)expires;
/// Call state changed (including incoming calls). lastCode/lastReason are the last SIP status received.
/// logReason is the English version of the reason, for the diagnostics log.
- (void)pjsuaCall:(NSInteger)callId
     changedPhase:(RedezPjsuaCallPhase)phase
           remote:(NSString *)remote
         lastCode:(NSInteger)lastCode
       lastReason:(NSString *)lastReason
        logReason:(NSString *)logReason;
/// Media state changed: held is YES when either side has put the call on hold.
- (void)pjsuaCall:(NSInteger)callId mediaHeld:(BOOL)held;
/// SIP MESSAGE received. from is the raw From header value, e.g. "1002" <sip:1002@pbx>.
- (void)pjsuaMessageFrom:(NSString *)from body:(NSString *)body;
@optional
/// Final response received for a SIP MESSAGE we sent. token is the value passed to sendMessage:to:token:error:;
/// code is the SIP status code (2xx means the PBX accepted it) and reason is the reason phrase.
- (void)pjsuaMessageStatus:(NSInteger)token code:(NSInteger)code reason:(NSString *)reason;
/// Extension status (BLF) subscription changed (NOTIFY received, subscription accepted or ended).
- (void)pjsuaBLFChanged:(RedezPjsuaBLFInfo *)info;
/// Voicemail (MWI, RFC 3842): message-summary NOTIFY received.
/// body is the raw content, e.g. "Messages-Waiting: yes\r\nVoice-Message: 2/5 (0/0)";
/// solicited is YES if it answers a SUBSCRIBE we sent, NO if the PBX sent it on its own (Asterisk mailbox= setting).
- (void)pjsuaVoicemailSummary:(NSString *)body solicited:(BOOL)solicited;
/// Voicemail subscription state changed: state is SENT / ACCEPTED / PENDING / ACTIVE / TERMINATED;
/// on termination, reason is the PBX's response or the cause (e.g. Not Found, Bad Event) and may be an empty string.
- (void)pjsuaVoicemailSubscriptionState:(NSString *)state reason:(NSString *)reason;
@end

/// Thin Objective-C wrapper around the pjsua C API. pjsua is a global singleton, so this class is one too.
/// All methods can be called from any thread (pj_thread_register is called internally).
@interface RedezPjsua : NSObject

@property (class, nonatomic, readonly) RedezPjsua *shared;
@property (nonatomic, weak, nullable) id<RedezPjsuaDelegate> delegate;

- (instancetype)init NS_UNAVAILABLE;

/// Creates and starts pjsua (UDP/TCP transports, codecs compatible with older Asterisk, sound device closed).
- (BOOL)startWithUserAgent:(NSString *)userAgent error:(NSError **)error;

/// NAT traversal settings, applied at the next registerIdentity.
/// stunServer: STUN server (host[:port]); nil or an empty string means no STUN.
/// ice: whether to use ICE (older Asterisk versions mostly don't support it; off by default).
/// rewrite: automatically correct Contact, Via and SDP addresses from the rport/received values the PBX returns.
/// keepAlive: UDP NAT keep-alive interval in seconds; 0 turns it off.
- (void)configureNATWithSTUNServer:(nullable NSString *)stunServer
                               ice:(BOOL)ice
                    rewriteContact:(BOOL)rewrite
                  keepAliveSeconds:(NSInteger)keepAlive;

/// Registers an account (Digest authentication). proxy is the outbound proxy URI and may be nil.
/// First prepares the SIP UDP transport in the background per the NAT settings (rebuilt if the STUN setting changed), then adds the account on the main thread.
/// NO only means an error that could be detected right away in the parameters or state; later failures are reported through the delegate's registration state (code 0).
- (BOOL)registerIdentity:(NSString *)identity
               registrar:(NSString *)registrar
                   proxy:(nullable NSString *)proxy
                authUser:(NSString *)authUser
                password:(NSString *)password
               transport:(RedezPjsuaTransport)transport
                   error:(NSError **)error;
/// Signs out and deletes the account.
- (void)unregister;
@property (nonatomic, readonly) BOOL hasAccount;

/// Sends REGISTER again right away (used when returning to the foreground and by the periodic check).
- (void)refreshRegistration;
/// Call when the network changes (Wi‑Fi switch, new IP): rebuilds the connection and registers again.
- (void)handleNetworkChange;
/// Whether the pjsua account is currently registered (2xx and not expired).
@property (nonatomic, readonly) BOOL isRegistered;

/// Extension status (BLF): sets the URIs whose dialog events to subscribe to (call on the main thread).
/// If registered, subscriptions are added or removed right away; otherwise they're created after registration succeeds (2xx).
/// Subscriptions are removed on sign-out or account change, and rebuilt after re-registration when the network changes.
- (void)setBLFTargets:(NSArray<NSString *> *)uris;
/// Sends SUBSCRIBE again right away for terminated subscriptions, e.g. after a PBX restart (used when returning to the foreground or re-registering).
- (void)refreshBLF;
/// Periodic extension status refresh (call on the main thread):
/// • Active subscription: sends a refresh SUBSCRIBE in the existing dialog (Expires shortened to 300 seconds); the PBX answers with a NOTIFY carrying the current state
/// • Terminated or missing subscription: deleted and recreated (new SUBSCRIBE)
/// • No response to a SUBSCRIBE (still waiting after two refreshes in a row): recreated
/// Does nothing if not registered.
- (RedezPjsuaBLFRefreshResult *)resubscribeBLF;

/// Voicemail (MWI): sends the message-summary SUBSCRIBE again right away; the PBX answers with a NOTIFY carrying the current counts.
/// A terminated subscription is recreated. Returns NO if not registered.
- (BOOL)checkVoicemail;

/// Places a call and returns the pjsua call id, or -1 on failure.
- (NSInteger)makeCall:(NSString *)uri error:(NSError **)error;
- (BOOL)answerCall:(NSInteger)callId error:(NSError **)error;
- (BOOL)hangupCall:(NSInteger)callId error:(NSError **)error;
/// Hold (re-INVITE a=sendonly) / resume (re-INVITE + UNHOLD).
- (BOOL)setHold:(BOOL)hold call:(NSInteger)callId error:(NSError **)error;
/// Mute: disconnects the microphone → call link in the conference bridge.
- (void)setMuted:(BOOL)muted call:(NSInteger)callId;
/// Sends DTMF per RFC 2833.
- (void)sendDTMF:(NSString *)digits call:(NSInteger)callId;

/// Opens the sound device when CallKit activates the audio session, and closes it on deactivation.
- (void)setSoundDeviceActive:(BOOL)active;

/// Sends a SIP MESSAGE (text/plain).
- (BOOL)sendMessage:(NSString *)text to:(NSString *)uri error:(NSError **)error;
/// Sends a SIP MESSAGE and reports the PBX's response through pjsuaMessageStatus:code:reason: (only if token is greater than 0).
- (BOOL)sendMessage:(NSString *)text to:(NSString *)uri token:(NSInteger)token error:(NSError **)error;

@end

NS_ASSUME_NONNULL_END
