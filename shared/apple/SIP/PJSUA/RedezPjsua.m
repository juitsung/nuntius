#import "RedezPjsua.h"
// Some Doxygen comments in the PJSIP headers don't match their declarations; silence those documentation warnings
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdocumentation"
#pragma clang diagnostic ignored "-Wdocumentation-deprecated-sync"
#include <pjsua-lib/pjsua.h>
// Periodic extension status refresh needs the buddy's dialog and subscription (the public pjsua API won't resend SUBSCRIBE while a subscription is active)
#include <pjsua-lib/pjsua_internal.h>
#pragma clang diagnostic pop

#define THIS_FILE "RedezPjsua.m"

// MARK: - Helpers

static NSString *RedezString(const pj_str_t *s) {
    if (s == NULL || s->ptr == NULL || s->slen <= 0) return @"";
    NSString *str = [[NSString alloc] initWithBytes:s->ptr
                                             length:(NSUInteger)s->slen
                                           encoding:NSUTF8StringEncoding];
    return str ?: @"";
}

/// Note: pj_str() only stores the pointer and doesn't copy the content; the caller must keep the string alive while it's in use.
static pj_str_t RedezPjStr(NSString *s) {
    return pj_str((char *)s.UTF8String);
}

/// Pick a string for the UI language (same rule as Swift's tr(): UserDefaults "appLanguage"; "system" follows the preferred language)
static NSString *RedezTr(NSString *zh, NSString *en) {
    NSString *lang = [NSUserDefaults.standardUserDefaults stringForKey:@"appLanguage"];
    BOOL english;
    if ([lang isEqualToString:@"en"]) english = YES;
    else if ([lang isEqualToString:@"zh-TW"]) english = NO;
    else if ([lang isEqualToString:@"zh-Hans"]) english = NO;
    else english = ![NSLocale.preferredLanguages.firstObject.lowercaseString hasPrefix:@"zh"];
    // Simplified Chinese: converted from the Traditional text
    if (!english) {
        NSString *sys = NSLocale.preferredLanguages.firstObject.lowercaseString ?: @"";
        BOOL followSystem = lang.length == 0 || [lang isEqualToString:@"system"];
        BOOL hans = [lang isEqualToString:@"zh-Hans"] ||
            (followSystem && ([sys hasPrefix:@"zh-hans"] || [sys hasPrefix:@"zh-cn"] || [sys hasPrefix:@"zh-sg"]));
        if (hans) return [zh stringByApplyingTransform:@"Hant-Hans" reverse:NO] ?: zh;
    }
    return english ? en : zh;
}

/// NSLocalizedDescriptionKey follows the UI language; NSDebugDescriptionErrorKey is always English, for the diagnostics log.
static NSError *RedezSimpleError(NSInteger code, NSString *zh, NSString *en) {
    return [NSError errorWithDomain:@"RedezPjsua"
                               code:code
                           userInfo:@{NSLocalizedDescriptionKey: RedezTr(zh, en),
                                      NSDebugDescriptionErrorKey: en}];
}

static NSError *RedezError(pj_status_t status, NSString *zh, NSString *en) {
    char buf[PJ_ERR_MSG_SIZE];
    pj_strerror(status, buf, sizeof(buf));
    return RedezSimpleError(status, [NSString stringWithFormat:@"%@：%s", zh, buf],
                            [NSString stringWithFormat:@"%@: %s", en, buf]);
}

/// Threads not created by PJSIP (e.g. the main thread or CallKit's queue) must be registered before calling pjsua.
static void RedezRegisterThread(void) {
    if (!pj_thread_is_registered()) {
        static __thread pj_thread_desc desc;
        pj_thread_t *thread = NULL;
        pj_bzero(desc, sizeof(desc));
        pj_thread_register("redez", desc, &thread);
    }
}

// MARK: - pjsua callbacks (run on PJSIP threads; the delegate is always notified on the main thread)

static void RedezOnRegState2(pjsua_acc_id acc_id, pjsua_reg_info *info);
static void RedezOnIncomingCall(pjsua_acc_id acc_id, pjsua_call_id call_id, pjsip_rx_data *rdata);
static void RedezOnCallState(pjsua_call_id call_id, pjsip_event *e);
static void RedezOnCallMediaState(pjsua_call_id call_id);
static void RedezOnPager2(pjsua_call_id call_id, const pj_str_t *from, const pj_str_t *to,
                        const pj_str_t *contact, const pj_str_t *mime_type,
                        const pj_str_t *body, pjsip_rx_data *rdata, pjsua_acc_id acc_id);
static void RedezOnBuddyDlgEventState(pjsua_buddy_id buddy_id);
static void RedezOnPagerStatus(pjsua_call_id call_id, const pj_str_t *to, const pj_str_t *body,
                             void *user_data, pjsip_status_code status, const pj_str_t *reason);
static void RedezOnMWIInfo(pjsua_acc_id acc_id, pjsua_mwi_info *mwi_info);
static void RedezOnMWIState(pjsua_acc_id acc_id, pjsip_evsub *evsub);

@implementation RedezPjsuaBLFInfo
@end

@implementation RedezPjsuaBLFRefreshResult
@end

/// Expires (in seconds) of the SUBSCRIBE sent in the existing dialog during a periodic refresh.
/// pjsua's first subscription always uses PJSIP_DLG_EVENT_DEFAULT_EXPIRES (600 seconds, set at compile time).
/// With a shorter value, pjsip's automatic renewals use it too, so subscriptions lost in a PBX restart are noticed sooner.
/// Asterisk chan_sip accepts values between subminexpiry (60 by default) and submaxexpiry (3600 by default).
static const pj_uint32_t RedezBLFRefreshExpires = 300;
/// Voicemail subscription lifetime in seconds. checkVoicemail alternates between two values so pjsua_acc_modify is forced to refresh the subscription.
static const unsigned RedezMWIExpires = 3600;
/// Minimum gap in seconds between SUBSCRIBEs for the same extension: the previous one may still be waiting for the PBX
static const NSTimeInterval RedezBLFMinResubscribeGap = 5;
/// Minimum gap in seconds before recreating a subscription the PBX explicitly rejected (404 no hint, 403, 489 dialog event not supported)
static const NSTimeInterval RedezBLFRejectedRetryGap = 300;

typedef NS_ENUM(NSInteger, RedezBLFRefreshOutcome) {
    RedezBLFRefreshOutcomeSent,          ///< SUBSCRIBE sent in the existing dialog
    RedezBLFRefreshOutcomePending,       ///< No response to the first SUBSCRIBE yet
    RedezBLFRefreshOutcomeNeedsRecreate, ///< Subscription terminated or doesn't exist
    RedezBLFRefreshOutcomeBusy,          ///< Couldn't get the lock (a PJSIP thread is busy with it); skipped this time
    RedezBLFRefreshOutcomeFailed         ///< Couldn't send SUBSCRIBE
};

@interface RedezPjsua ()
@property (nonatomic) BOOL started;
@property (nonatomic) pjsua_acc_id accountId;
@property (nonatomic) pjsua_transport_id tcpTransport;
/// Muted calls (pjsua call ids); they must stay muted after media is renegotiated.
@property (nonatomic, strong) NSMutableSet<NSNumber *> *mutedCalls;
// NAT settings
@property (nonatomic, copy, nullable) NSString *stunServer;
@property (nonatomic) BOOL iceEnabled;
@property (nonatomic) BOOL rewriteContact;
@property (nonatomic) NSInteger keepAliveSeconds;
/// Serial queue that prepares the SIP UDP transport (including STUN resolution); the next four properties are only accessed on this queue (except in start).
@property (nonatomic, strong) dispatch_queue_t natQueue;
@property (atomic) pjsua_transport_id udpTransport;
/// The basic UDP transport created at startup (no STUN); pjsua requires id 0 to always exist, so it is never closed.
@property (atomic) pjsua_transport_id baseUDPTransport;
/// The working STUN server used when the current UDP transport was created; nil means no STUN.
@property (nonatomic, copy, nullable) NSString *transportSTUNServer;
@property (nonatomic) BOOL transportSTUNUsable;
/// Registration generation, and whether a registration is still pending (main thread only).
@property (nonatomic) NSUInteger registrationGeneration;
@property (nonatomic) BOOL registrationPending;
// Extension status (BLF), main thread only
/// URIs we want to subscribe to (order preserved)
@property (nonatomic, copy) NSArray<NSString *> *blfTargets;
/// Existing pjsua buddies: URI → buddy id
@property (nonatomic, strong) NSMutableDictionary<NSString *, NSNumber *> *blfBuddies;
/// The pjsua account these buddies belong to
@property (nonatomic) pjsua_acc_id blfAccountId;
/// After a network change, rebuild all subscriptions at the next successful registration (the old ones' Via/Contact are no longer valid)
@property (nonatomic) BOOL blfNeedsRebuild;
/// When a SUBSCRIBE was last sent for each URI (for periodic refresh)
@property (nonatomic, strong) NSMutableDictionary<NSString *, NSDate *> *blfLastSent;
/// Number of refreshes in a row that found the first SUBSCRIBE still unanswered
@property (nonatomic, strong) NSMutableDictionary<NSString *, NSNumber *> *blfPendingTicks;
@end

@implementation RedezPjsua

+ (RedezPjsua *)shared {
    static RedezPjsua *instance;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ instance = [[RedezPjsua alloc] initPrivate]; });
    return instance;
}

- (instancetype)initPrivate {
    if ((self = [super init])) {
        _accountId = PJSUA_INVALID_ID;
        _udpTransport = PJSUA_INVALID_ID;
        _baseUDPTransport = PJSUA_INVALID_ID;
        _tcpTransport = PJSUA_INVALID_ID;
        _mutedCalls = [NSMutableSet set];
        _blfTargets = @[];
        _blfBuddies = [NSMutableDictionary dictionary];
        _blfAccountId = PJSUA_INVALID_ID;
        _blfLastSent = [NSMutableDictionary dictionary];
        _blfPendingTicks = [NSMutableDictionary dictionary];
        _rewriteContact = YES;
        _keepAliveSeconds = 15;
        _natQueue = dispatch_queue_create("RedezPjsua.nat", DISPATCH_QUEUE_SERIAL);
    }
    return self;
}

- (void)notify:(void (^)(id<RedezPjsuaDelegate> d))block {
    dispatch_async(dispatch_get_main_queue(), ^{
        id<RedezPjsuaDelegate> d = self.delegate;
        if (d) block(d);
    });
}

- (BOOL)isMuted:(pjsua_call_id)callId {
    @synchronized (self.mutedCalls) { return [self.mutedCalls containsObject:@(callId)]; }
}

// MARK: Startup

- (BOOL)startWithUserAgent:(NSString *)userAgent error:(NSError **)error {
    if (self.started) return YES;

    pj_status_t status = pjsua_create();
    if (status != PJ_SUCCESS) {
        if (error) *error = RedezError(status, @"pjsua_create 失敗", @"pjsua_create failed");
        return NO;
    }

    pjsua_config cfg;
    pjsua_config_default(&cfg);
    cfg.user_agent = RedezPjStr(userAgent);
    cfg.cb.on_reg_state2 = &RedezOnRegState2;
    cfg.cb.on_incoming_call = &RedezOnIncomingCall;
    cfg.cb.on_call_state = &RedezOnCallState;
    cfg.cb.on_call_media_state = &RedezOnCallMediaState;
    cfg.cb.on_pager2 = &RedezOnPager2;
    cfg.cb.on_pager_status = &RedezOnPagerStatus;   // Result of a message we sent (2xx or an error from the PBX)
    cfg.cb.on_buddy_dlg_event_state = &RedezOnBuddyDlgEventState;   // BLF (RFC 4235 dialog events)
    cfg.cb.on_mwi_info = &RedezOnMWIInfo;           // Voicemail notifications (RFC 3842 message-summary)
    cfg.cb.on_mwi_state = &RedezOnMWIState;
    cfg.enable_unsolicited_mwi = PJ_TRUE;         // Accept NOTIFYs the PBX sends on its own (chan_sip mailbox= setting)
    cfg.stun_srv_cnt = 0;                 // No STUN by default; configureNAT sets it at runtime
    cfg.stun_ignore_failure = PJ_TRUE;    // Registration can continue if STUN fails (using the local address)
    cfg.stun_try_ipv6 = PJ_FALSE;
    cfg.use_srtp = PJMEDIA_SRTP_DISABLED; // Older Asterisk chan_sip doesn't support SRTP
    cfg.max_calls = 4;

    pjsua_logging_config log;
    pjsua_logging_config_default(&log);
    log.level = 4;
#if DEBUG
    // DEBUG builds: print full SIP packets (REGISTER/INVITE and responses) to the Xcode console to help track down problems such as 408
    log.console_level = 4;
    log.msg_logging = PJ_TRUE;
#else
    log.console_level = 3;
    log.msg_logging = PJ_FALSE;
#endif

    pjsua_media_config media;
    pjsua_media_config_default(&media);
    media.enable_ice = PJ_FALSE;          // No ICE
    media.no_vad = PJ_TRUE;               // Turn off silence detection so older PBXs don't receive choppy RTP
    media.clock_rate = 16000;             // Support G.722 wideband

    // Older Asterisk chan_sip mostly has TCP off (tcpenable=no):
    // disable the automatic switch to TCP for UDP requests over 1300 bytes (RFC 3261 18.1.1),
    // or an INVITE with SDP may go to the PBX's TCP port 5060 and never get a response (408).
    pjsip_cfg()->endpt.disable_tcp_switch = PJ_TRUE;

    status = pjsua_init(&cfg, &log, &media);
    if (status != PJ_SUCCESS) {
        pjsua_destroy();
        if (error) *error = RedezError(status, @"pjsua_init 失敗", @"pjsua_init failed");
        return NO;
    }

    // Transports: UDP and TCP; TLS isn't supported yet (needs OpenSSL).
    pjsua_transport_config tcfg;
    pjsua_transport_config_default(&tcfg);
    tcfg.port = 0;                        // Let the system pick the local port
    pjsua_transport_id udp = PJSUA_INVALID_ID, tcp = PJSUA_INVALID_ID;
    status = pjsua_transport_create(PJSIP_TRANSPORT_UDP, &tcfg, &udp);
    if (status != PJ_SUCCESS) {
        pjsua_destroy();
        if (error) *error = RedezError(status, @"建立 UDP 傳輸失敗", @"Failed to create UDP transport");
        return NO;
    }
    status = pjsua_transport_create(PJSIP_TRANSPORT_TCP, &tcfg, &tcp);
    if (status != PJ_SUCCESS) {
        PJ_LOG(2, (THIS_FILE, "Failed to create TCP transport; using UDP only"));
        tcp = PJSUA_INVALID_ID;
    }

    status = pjsua_start();
    if (status != PJ_SUCCESS) {
        pjsua_destroy();
        if (error) *error = RedezError(status, @"pjsua_start 失敗", @"pjsua_start failed");
        return NO;
    }

    // CallKit controls the sound device: keep it closed until didActivate.
    pjsua_set_no_snd_dev();
    [self configureCodecs];

    self.udpTransport = udp;
    self.baseUDPTransport = udp;
    self.tcpTransport = tcp;
    self.started = YES;
    return YES;
}

/// Compatibility with older Asterisk (chan_sip): enable only PCMU, PCMA, G.722 and GSM, in that order of priority.
- (void)configureCodecs {
    pjsua_codec_info codecs[64];
    unsigned count = PJ_ARRAY_SIZE(codecs);
    if (pjsua_enum_codecs(codecs, &count) == PJ_SUCCESS) {
        for (unsigned i = 0; i < count; i++) {
            pjsua_codec_set_priority(&codecs[i].codec_id, PJMEDIA_CODEC_PRIO_DISABLED);
        }
    }
    const char *preferred[] = { "PCMU/8000", "PCMA/8000", "G722/16000", "GSM/8000" };
    pj_uint8_t prio = PJMEDIA_CODEC_PRIO_HIGHEST;
    for (size_t i = 0; i < PJ_ARRAY_SIZE(preferred); i++) {
        pj_str_t id = pj_str((char *)preferred[i]);
        pjsua_codec_set_priority(&id, prio--);
    }
}

// MARK: NAT

- (void)configureNATWithSTUNServer:(NSString *)stunServer
                               ice:(BOOL)ice
                    rewriteContact:(BOOL)rewrite
                  keepAliveSeconds:(NSInteger)keepAlive {
    NSString *trimmed = [stunServer stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
    self.stunServer = trimmed.length > 0 ? trimmed : nil;
    self.iceEnabled = ice;
    self.rewriteContact = rewrite;
    self.keepAliveSeconds = MAX(0, keepAlive);
}

/// pjsua_resolve_stun_servers requires a callback; we use the function's return value instead, so there's nothing to do here.
static void RedezIgnoreSTUNResult(const pj_stun_resolve_result *result) {
    PJ_UNUSED_ARG(result);
}

/// Prepares the SIP UDP transport per the STUN setting and returns whether STUN is usable. Runs only on natQueue (may block for several seconds).
///
/// pjsua only uses STUN to find the public address when it creates a UDP transport, so a changed STUN setting requires a new UDP transport.
/// In pjsua 2.17 the TCP transport doesn't use STUN (only public_addr), so it doesn't need rebuilding.
///
/// Important: never close the UDP transport created at startup (baseUDPTransport, pjsua id 0).
/// pjsua_acc_add checks that tpdata[0] exists, and closing it triggers an assert that crashes the app
/// (this was the cause of the "crash after setting STUN" bug).
/// Therefore:
///   - STUN off or unusable: always use the basic transport, id 0 (normal pjsua behavior, no public_addr).
///     pjsua has no STUN server configured when the basic transport is created, so its address is the local IP.
///   - STUN usable: create a separate "STUN UDP transport"; when the STUN setting changes again, close only that extra one.
- (BOOL)prepareUDPTransportForSTUN:(nullable NSString *)wanted {
    NSString *current = self.transportSTUNServer;
    BOOL same = (wanted == nil && current == nil) || [wanted isEqualToString:current];
    if (same && self.udpTransport != PJSUA_INVALID_ID) {
        return self.transportSTUNUsable;
    }
    if (pjsua_call_get_count() > 0) {
        // Switching transports would drop the active call: keep the current one and apply the change at the next registration
        PJ_LOG(3, (THIS_FILE, "Call in progress; not applying the new STUN setting yet"));
        return self.transportSTUNUsable;
    }

    pjsua_transport_id newId = PJSUA_INVALID_ID;
    BOOL usable = NO;
    if (wanted.length > 0) {
        char buf[256];
        strlcpy(buf, wanted.UTF8String, sizeof(buf));
        pj_str_t srv = pj_str(buf);
        // Resolve and test the STUN server ourselves first: with stun_ignore_failure set, pjsua reports success even on failure
        pj_status_t status = pjsua_resolve_stun_servers(1, &srv, PJ_TRUE, NULL, &RedezIgnoreSTUNResult);
        if (status == PJ_SUCCESS) {
            // pjsua_update_stun_servers copies the string with pj_strdup, so a local buf is fine
            status = pjsua_update_stun_servers(1, &srv, PJ_TRUE);
        }
        if (status == PJ_SUCCESS) {
            pjsua_transport_config tcfg;
            pjsua_transport_config_default(&tcfg);
            tcfg.port = 0;
            status = pjsua_transport_create(PJSIP_TRANSPORT_UDP, &tcfg, &newId);
            if (status != PJ_SUCCESS) newId = PJSUA_INVALID_ID;
        }
        usable = (newId != PJSUA_INVALID_ID);
        if (!usable) {
            PJ_PERROR(2, (THIS_FILE, status, "STUN server unavailable; using the local address: %s", buf));
        }
    }
    if (!usable) newId = self.baseUDPTransport;

    // Close the old "STUN UDP transport" (only the extra one; the basic transport, id 0, always stays).
    // Not forced: a sign-out REGISTER that was just sent can still finish on the old transport.
    pjsua_transport_id oldId = self.udpTransport;
    if (oldId != PJSUA_INVALID_ID && oldId != self.baseUDPTransport && oldId != newId) {
        pjsua_transport_close(oldId, PJ_FALSE);
    }
    self.udpTransport = newId;
    // Set to nil on failure, so the next registration tries the same STUN server again
    self.transportSTUNServer = usable ? wanted : nil;
    self.transportSTUNUsable = usable;
    PJ_LOG(3, (THIS_FILE, "SIP UDP transport id=%d (STUN: %s)", newId, usable ? "on" : "off"));
    return usable;
}

// MARK: Registration

- (BOOL)hasAccount {
    return self.accountId != PJSUA_INVALID_ID || self.registrationPending;
}

- (BOOL)registerIdentity:(NSString *)identity
               registrar:(NSString *)registrar
                   proxy:(NSString *)proxy
                authUser:(NSString *)authUser
                password:(NSString *)password
               transport:(RedezPjsuaTransport)transport
                   error:(NSError **)error {
    if (!self.started) {
        if (error) *error = RedezSimpleError(1, @"SIP 引擎尚未啟動", @"SIP engine is not running");
        return NO;
    }
    if (transport != RedezPjsuaTransportUDP && transport != RedezPjsuaTransportTCP) {
        // TODO: Enable TLS after rebuilding PJSIP with OpenSSL.
        if (error) *error = RedezSimpleError(2, @"尚未支援 TLS，請改用 UDP 或 TCP", @"TLS is not supported yet; use UDP or TCP");
        return NO;
    }
    RedezRegisterThread();

    [self unregister];   // Also invalidates any older registration still in progress
    NSUInteger generation = self.registrationGeneration;
    self.registrationPending = YES;

    // Prepare the UDP transport on a background queue (STUN resolution may block for several seconds), then add the account on the main thread.
    // Errors from adding the account are reported through the delegate's registration state (code 0).
    NSString *wanted = self.stunServer;
    NSString *identityCopy = [identity copy], *registrarCopy = [registrar copy];
    NSString *proxyCopy = [proxy copy], *authCopy = [authUser copy], *passwordCopy = [password copy];
    dispatch_async(self.natQueue, ^{
        RedezRegisterThread();
        BOOL stunUsable = [self prepareUDPTransportForSTUN:wanted];
        pjsua_transport_id udp = self.udpTransport;
        dispatch_async(dispatch_get_main_queue(), ^{
            if (generation != self.registrationGeneration) return;   // A newer registration has started, or we've signed out
            self.registrationPending = NO;
            pjsua_transport_id tid = (transport == RedezPjsuaTransportUDP) ? udp : self.tcpTransport;
            NSError *addError = nil;
            if (![self addAccountWithIdentity:identityCopy registrar:registrarCopy proxy:proxyCopy
                                     authUser:authCopy password:passwordCopy transportId:tid
                                   stunUsable:stunUsable error:&addError]) {
                NSString *reason = addError.localizedDescription ?: RedezTr(@"新增帳號失敗", @"Failed to add account");
                NSString *logReason = addError.userInfo[NSDebugDescriptionErrorKey] ?: @"Failed to add account";
                [self notify:^(id<RedezPjsuaDelegate> d) {
                    [d pjsuaRegistrationChangedWithCode:0 reason:reason logReason:logReason expires:0];
                }];
            }
        });
    });
    return YES;
}

/// Actually adds the pjsua account (main thread).
- (BOOL)addAccountWithIdentity:(NSString *)identity
                     registrar:(NSString *)registrar
                         proxy:(nullable NSString *)proxy
                      authUser:(NSString *)authUser
                      password:(NSString *)password
                   transportId:(pjsua_transport_id)tid
                    stunUsable:(BOOL)stunUsable
                         error:(NSError **)error {
    RedezRegisterThread();
    if (tid == PJSUA_INVALID_ID) {
        if (error) *error = RedezSimpleError(3, @"此傳輸協定無法使用", @"This transport is unavailable");
        return NO;
    }

    pjsua_acc_config acc;
    pjsua_acc_config_default(&acc);
    acc.id = RedezPjStr(identity);
    acc.reg_uri = RedezPjStr(registrar);
    // Standby reliability: a shorter registration lifetime and quick retries, so the registration doesn't expire on the PBX and cause "extension not found"
    acc.reg_timeout = 120;                 // Refresh the registration within every 2 minutes (Asterisk minexpiry is 60 by default)
    acc.reg_retry_interval = 30;           // Retry every 30 seconds after a failed registration (pjsua's default of 300 seconds is too long)
    acc.reg_first_retry_interval = 5;      // Wait only 5 seconds before the first retry
    acc.reg_retry_random_interval = 5;
    acc.drop_calls_on_reg_fail = PJ_FALSE;
    acc.transport_id = tid;
    acc.cred_count = 1;
    acc.cred_info[0].realm = pj_str("*");
    acc.cred_info[0].scheme = pj_str("digest");
    acc.cred_info[0].username = RedezPjStr(authUser);
    acc.cred_info[0].data_type = PJSIP_CRED_DATA_PLAIN_PASSWD;
    acc.cred_info[0].data = RedezPjStr(password);
    if (proxy.length > 0) {
        acc.proxy_cnt = 1;
        acc.proxy[0] = RedezPjStr(proxy);
    }
    // NAT traversal: use STUN only when the server really works (avoids reusing an old server left in pjsua)
    BOOL useStun = stunUsable && self.stunServer.length > 0;
    acc.sip_stun_use = useStun ? PJSUA_STUN_USE_DEFAULT : PJSUA_STUN_USE_DISABLED;
    acc.media_stun_use = useStun ? PJSUA_STUN_USE_DEFAULT : PJSUA_STUN_USE_DISABLED;
    acc.allow_contact_rewrite = self.rewriteContact ? PJ_TRUE : PJ_FALSE;
    acc.allow_via_rewrite = self.rewriteContact ? PJ_TRUE : PJ_FALSE;
    acc.allow_sdp_nat_rewrite = self.rewriteContact ? PJ_TRUE : PJ_FALSE;
    acc.ka_interval = (unsigned)self.keepAliveSeconds;
    // ICE is off by default (older Asterisk doesn't support it); SRTP and RTCP-mux are always off
    acc.ice_cfg_use = PJSUA_ICE_CONFIG_USE_CUSTOM;
    pjsua_media_config mediaDefaults;
    pjsua_media_config_default(&mediaDefaults);
    pjsua_ice_config_from_media_config(NULL, &acc.ice_cfg, &mediaDefaults);
    acc.ice_cfg.enable_ice = self.iceEnabled ? PJ_TRUE : PJ_FALSE;
    acc.use_srtp = PJMEDIA_SRTP_DISABLED;
    acc.enable_rtcp_mux = PJ_FALSE;
    // Voicemail: SUBSCRIBE (Event: message-summary) is sent automatically after registering, and recreated on each registration refresh if it was terminated
    acc.mwi_enabled = PJ_TRUE;
    acc.mwi_expires = RedezMWIExpires;

    pjsua_acc_id accId = PJSUA_INVALID_ID;
    pj_status_t status = pjsua_acc_add(&acc, PJ_TRUE, &accId);  // pjsua copies the settings
    if (status != PJ_SUCCESS) {
        if (error) *error = RedezError(status, @"新增帳號失敗", @"Failed to add account");
        return NO;
    }
    self.accountId = accId;
    return YES;
}

- (void)unregister {
    self.registrationGeneration += 1;   // Cancel any registration still being prepared in the background
    self.registrationPending = NO;
    if (!self.started || self.accountId == PJSUA_INVALID_ID) return;
    RedezRegisterThread();
    // BLF buddies are tied to the account: remove them before deleting it (this sends SUBSCRIBE with Expires: 0 to unsubscribe)
    [self removeAllBLF];
    pjsua_acc_del(self.accountId);   // Automatically sends REGISTER with expires=0
    self.accountId = PJSUA_INVALID_ID;
}

// MARK: Registration upkeep

- (void)refreshRegistration {
    if (!self.started || self.accountId == PJSUA_INVALID_ID || self.registrationPending) return;
    RedezRegisterThread();
    pj_status_t status = pjsua_acc_set_registration(self.accountId, PJ_TRUE);
    if (status != PJ_SUCCESS) {
        PJ_LOG(2, (THIS_FILE, "Failed to resend REGISTER: %d", status));
    }
    [self refreshBLF];
}

- (void)handleNetworkChange {
    if (!self.started || self.accountId == PJSUA_INVALID_ID || self.registrationPending) return;
    RedezRegisterThread();
    // The network changed: old BLF subscriptions (the dialog's Via/Contact/transport) are no longer reliable, so rebuild them after registering
    if (self.blfBuddies.count > 0) self.blfNeedsRebuild = YES;
    pjsua_ip_change_param param;
    pjsua_ip_change_param_default(&param);
    pj_status_t status = pjsua_handle_ip_change(&param);
    if (status != PJ_SUCCESS) {
        PJ_LOG(2, (THIS_FILE, "Failed to handle the network change: %d; re-registering instead", status));
        pjsua_acc_set_registration(self.accountId, PJ_TRUE);
    }
}

- (BOOL)isRegistered {
    if (!self.started || self.accountId == PJSUA_INVALID_ID) return NO;
    RedezRegisterThread();
    pjsua_acc_info info;
    if (pjsua_acc_get_info(self.accountId, &info) != PJ_SUCCESS) return NO;
    return info.status / 100 == 2 && info.expires > 0;
}

// MARK: Extension status (BLF)

- (void)setBLFTargets:(NSArray<NSString *> *)uris {
    NSMutableArray<NSString *> *unique = [NSMutableArray array];
    for (NSString *u in uris) {
        if (u.length > 0 && ![unique containsObject:u]) [unique addObject:u];
    }
    if (unique.count > PJSUA_MAX_BUDDIES) {
        [unique removeObjectsInRange:NSMakeRange(PJSUA_MAX_BUDDIES, unique.count - PJSUA_MAX_BUDDIES)];
    }
    self.blfTargets = unique;
    [self syncBLF];
}

/// Makes the pjsua buddies match blfTargets (main thread). Subscriptions are only created when the account is registered.
- (void)syncBLF {
    if (!self.started || self.registrationPending || self.accountId == PJSUA_INVALID_ID) return;
    if (!self.isRegistered) return;   // Called again from RedezOnRegState2 after a 2xx
    RedezRegisterThread();

    if (self.blfAccountId != self.accountId || self.blfNeedsRebuild) {
        if (self.blfBuddies.count > 0) {
            PJ_LOG(3, (THIS_FILE, "BLF: %s; rebuilding %lu subscription(s)",
                       self.blfNeedsRebuild ? "network changed" : "account changed",
                       (unsigned long)self.blfBuddies.count));
        }
        [self removeAllBLF];
        self.blfNeedsRebuild = NO;
        self.blfAccountId = self.accountId;
    }

    // Remove subscriptions that are no longer in the list
    for (NSString *uri in self.blfBuddies.allKeys) {
        if (![self.blfTargets containsObject:uri]) {
            pjsua_buddy_del((pjsua_buddy_id)self.blfBuddies[uri].intValue);
            [self.blfBuddies removeObjectForKey:uri];
            [self.blfLastSent removeObjectForKey:uri];
            [self.blfPendingTicks removeObjectForKey:uri];
        }
    }
    // Add extensions that aren't subscribed yet
    for (NSString *uri in self.blfTargets) {
        if (self.blfBuddies[uri] != nil) continue;
        [self addBLFBuddy:uri];
    }
}

/// Creates one dialog event subscription (sends SUBSCRIBE right away). Failures are reported to the UI as "subscription terminated".
- (BOOL)addBLFBuddy:(NSString *)uri {
    pjsua_buddy_config cfg;
    pjsua_buddy_config_default(&cfg);
    cfg.uri = RedezPjStr(uri);                 // pjsua_buddy_add copies the string
    cfg.subscribe = PJ_FALSE;                // Don't use presence (PIDF)
    cfg.subscribe_dlg_event = PJ_TRUE;       // Use dialog events instead: Asterisk hints report ringing / on a call
    cfg.acc_id = self.accountId;
    pjsua_buddy_id bid = PJSUA_INVALID_ID;
    pj_status_t status = pjsua_buddy_add(&cfg, &bid);
    self.blfLastSent[uri] = [NSDate date];
    [self.blfPendingTicks removeObjectForKey:uri];
    if (status == PJ_SUCCESS) {
        self.blfBuddies[uri] = @(bid);
        PJ_LOG(4, (THIS_FILE, "BLF: subscribing to %s (buddy %d)", uri.UTF8String, bid));
        return YES;
    }
    PJ_PERROR(2, (THIS_FILE, status, "BLF: could not subscribe to %s", uri.UTF8String));
    RedezPjsuaBLFInfo *info = [RedezPjsuaBLFInfo new];
    info.uri = uri;
    info.subscriptionState = @"TERMINATED";
    info.dialogState = @""; info.direction = @""; info.remoteIdentity = @"";
    char buf[PJ_ERR_MSG_SIZE];
    pj_strerror(status, buf, sizeof(buf));
    info.terminationReason = [NSString stringWithUTF8String:buf] ?: @"";
    [self notifyBLF:info];
    return NO;
}

- (void)removeAllBLF {
    if (!self.started) return;
    RedezRegisterThread();
    for (NSNumber *bid in self.blfBuddies.allValues) {
        pjsua_buddy_del((pjsua_buddy_id)bid.intValue);
    }
    [self.blfBuddies removeAllObjects];
    [self.blfLastSent removeAllObjects];
    [self.blfPendingTicks removeAllObjects];
    self.blfAccountId = PJSUA_INVALID_ID;
}

- (void)refreshBLF {
    if (!self.started || self.registrationPending) return;
    RedezRegisterThread();
    if (self.blfNeedsRebuild || self.blfBuddies.count != self.blfTargets.count) {
        [self syncBLF];
        return;
    }
    for (NSNumber *bid in self.blfBuddies.allValues) {
        // pjsua won't resend for an active subscription; a terminated one is resubscribed right away
        pjsua_buddy_update_dlg_event((pjsua_buddy_id)bid.intValue);
    }
}

/// Refreshes one buddy's dialog event subscription in its existing dialog.
/// Locks the same way as pjsua's internal lock_buddy(): try-lock PJSUA first, then try-lock the dialog,
/// and release and retry if that fails, to avoid a deadlock with a PJSIP thread that holds the dialog lock and is waiting for the PJSUA lock.
static RedezBLFRefreshOutcome RedezRefreshBuddyDlgEvent(pjsua_buddy_id bid, int *termCode) {
    *termCode = 0;
    if (!pjsua_buddy_is_valid(bid)) return RedezBLFRefreshOutcomeNeedsRecreate;
    for (unsigned retry = 0; retry < 50; ++retry) {
        if (PJSUA_TRY_LOCK() != PJ_SUCCESS) { pj_thread_sleep(retry / 10); continue; }
        pjsua_buddy *buddy = &pjsua_var.buddy[bid];
        pjsip_dialog *dlg = buddy->dlg;
        pjsip_evsub *sub = buddy->sub;
        *termCode = buddy->term_code;
        if (buddy->uri.slen == 0 || dlg == NULL || sub == NULL) {
            PJSUA_UNLOCK();
            return RedezBLFRefreshOutcomeNeedsRecreate;
        }
        if (pjsip_dlg_try_inc_lock(dlg) != PJ_SUCCESS) {
            PJSUA_UNLOCK();
            pj_thread_sleep(retry / 10);
            continue;
        }
        PJSUA_UNLOCK();

        RedezBLFRefreshOutcome outcome;
        if (buddy->sub != sub) {
            outcome = RedezBLFRefreshOutcomeBusy;   // The subscription was replaced while we were getting the lock; leave it for next time
        } else {
            switch (pjsip_evsub_get_state(sub)) {
                case PJSIP_EVSUB_STATE_ACCEPTED:
                case PJSIP_EVSUB_STATE_PENDING:
                case PJSIP_EVSUB_STATE_ACTIVE: {
                    pjsip_tx_data *tdata = NULL;
                    pj_status_t status = pjsip_dlg_event_initiate(sub, RedezBLFRefreshExpires, &tdata);
                    if (status == PJ_SUCCESS) status = pjsip_dlg_event_send_request(sub, tdata);
                    if (status != PJ_SUCCESS) {
                        PJ_PERROR(3, (THIS_FILE, status, "BLF: buddy %d could not send the refresh SUBSCRIBE", bid));
                    }
                    outcome = status == PJ_SUCCESS ? RedezBLFRefreshOutcomeSent : RedezBLFRefreshOutcomeFailed;
                    break;
                }
                case PJSIP_EVSUB_STATE_TERMINATED:
                    outcome = RedezBLFRefreshOutcomeNeedsRecreate;
                    break;
                default:   // NULL / SENT: the first SUBSCRIBE is still waiting for a response
                    outcome = RedezBLFRefreshOutcomePending;
                    break;
            }
        }
        pjsip_dlg_dec_lock(dlg);
        return outcome;
    }
    return RedezBLFRefreshOutcomeBusy;
}

- (RedezPjsuaBLFRefreshResult *)resubscribeBLF {
    RedezPjsuaBLFRefreshResult *result = [RedezPjsuaBLFRefreshResult new];
    result.recreated = @[]; result.failed = @[];
    if (!self.started || self.registrationPending || self.accountId == PJSUA_INVALID_ID) return result;
    if (!self.isRegistered) return result;
    RedezRegisterThread();

    // The account or network changed, or some extensions aren't subscribed yet: sync first (new subscriptions bring a NOTIFY anyway)
    if (self.blfNeedsRebuild || self.blfAccountId != self.accountId ||
        self.blfBuddies.count != self.blfTargets.count) {
        NSSet *before = [NSSet setWithArray:self.blfBuddies.allKeys];
        [self syncBLF];
        for (NSString *uri in self.blfBuddies.allKeys) {
            if (![before containsObject:uri]) result.sent += 1;
        }
    }

    NSMutableArray<NSString *> *recreated = [NSMutableArray array];
    NSMutableArray<NSString *> *failed = [NSMutableArray array];
    NSDate *now = [NSDate date];
    for (NSString *uri in self.blfTargets) {
        NSNumber *bidNumber = self.blfBuddies[uri];
        if (bidNumber == nil) { [failed addObject:uri]; continue; }   // syncBLF couldn't create it
        NSDate *last = self.blfLastSent[uri];
        if (last && [now timeIntervalSinceDate:last] < RedezBLFMinResubscribeGap) continue;

        pjsua_buddy_id bid = (pjsua_buddy_id)bidNumber.intValue;
        int termCode = 0;
        RedezBLFRefreshOutcome outcome = RedezRefreshBuddyDlgEvent(bid, &termCode);
        BOOL recreate = NO;
        switch (outcome) {
            case RedezBLFRefreshOutcomeSent:
                self.blfLastSent[uri] = now;
                [self.blfPendingTicks removeObjectForKey:uri];
                result.sent += 1;
                break;
            case RedezBLFRefreshOutcomePending: {
                NSInteger ticks = self.blfPendingTicks[uri].integerValue + 1;
                self.blfPendingTicks[uri] = @(ticks);
                recreate = ticks >= 2;   // Still waiting twice in a row: the PBX may not have received it, so subscribe again
                break;
            }
            case RedezBLFRefreshOutcomeNeedsRecreate: {
                // Explicitly rejected by the PBX (no hint, etc.): use a longer gap instead of resending every time
                BOOL rejected = termCode == 403 || termCode == 404 || termCode == 489;
                recreate = !rejected || !last || [now timeIntervalSinceDate:last] >= RedezBLFRejectedRetryGap;
                break;
            }
            case RedezBLFRefreshOutcomeFailed:
                recreate = YES;
                break;
            case RedezBLFRefreshOutcomeBusy:
                break;
        }
        if (recreate) {
            PJ_LOG(3, (THIS_FILE, "BLF: recreating the subscription to %s", uri.UTF8String));
            pjsua_buddy_del(bid);
            [self.blfBuddies removeObjectForKey:uri];
            if ([self addBLFBuddy:uri]) {
                [recreated addObject:uri];
                result.sent += 1;
            } else {
                [failed addObject:uri];
            }
        }
    }
    result.recreated = recreated;
    result.failed = failed;
    return result;
}

- (void)notifyBLF:(RedezPjsuaBLFInfo *)info {
    id<RedezPjsuaDelegate> d = self.delegate;
    if ([d respondsToSelector:@selector(pjsuaBLFChanged:)]) [d pjsuaBLFChanged:info];
}

// MARK: Calls

// MARK: Voicemail (MWI)

- (BOOL)checkVoicemail {
    if (!self.started || self.accountId == PJSUA_INVALID_ID || self.registrationPending) return NO;
    RedezRegisterThread();
    pjsua_acc_info info;
    if (pjsua_acc_get_info(self.accountId, &info) != PJ_SUCCESS || info.status / 100 != 2) return NO;
    // pjsua has no public API to refresh MWI right away: after mwi_expires changes, pjsua_acc_modify is forced to resend SUBSCRIBE
    // (or recreate a terminated subscription). Other settings stay the same, so registration isn't affected.
    pj_pool_t *pool = pjsua_pool_create("redezmwi", 1024, 1024);
    if (!pool) return NO;
    pjsua_acc_config cfg;
    BOOL ok = NO;
    if (pjsua_acc_get_config(self.accountId, pool, &cfg) == PJ_SUCCESS) {
        cfg.mwi_enabled = PJ_TRUE;
        cfg.mwi_expires = (cfg.mwi_expires == RedezMWIExpires) ? RedezMWIExpires + 1 : RedezMWIExpires;
        pj_status_t status = pjsua_acc_modify(self.accountId, &cfg);
        ok = (status == PJ_SUCCESS);
        if (!ok) PJ_LOG(2, (THIS_FILE, "Voicemail subscription refresh failed: %d", status));
    }
    pj_pool_release(pool);
    return ok;
}

- (NSInteger)makeCall:(NSString *)uri error:(NSError **)error {
    if (!self.started || self.accountId == PJSUA_INVALID_ID) {
        if (error) *error = RedezSimpleError(4, @"尚未設定帳號", @"No account is set up");
        return -1;
    }
    RedezRegisterThread();
    pjsua_call_setting opt;
    pjsua_call_setting_default(&opt);
    opt.aud_cnt = 1;
    opt.vid_cnt = 0;
    pj_str_t dst = RedezPjStr(uri);
    PJ_LOG(3, (THIS_FILE, "Dialing: %s (account %d)", uri.UTF8String, self.accountId));
    pjsua_call_id callId = PJSUA_INVALID_ID;
    pj_status_t status = pjsua_call_make_call(self.accountId, &dst, &opt, NULL, NULL, &callId);
    if (status != PJ_SUCCESS) {
        if (error) *error = RedezError(status, @"撥號失敗", @"Call failed");
        return -1;
    }
    return callId;
}

- (BOOL)answerCall:(NSInteger)callId error:(NSError **)error {
    if (!self.started) return NO;
    RedezRegisterThread();
    pj_status_t status = pjsua_call_answer((pjsua_call_id)callId, 200, NULL, NULL);
    if (status != PJ_SUCCESS) {
        if (error) *error = RedezError(status, @"接聽失敗", @"Answer failed");
        return NO;
    }
    return YES;
}

- (BOOL)hangupCall:(NSInteger)callId error:(NSError **)error {
    if (!self.started) return NO;
    RedezRegisterThread();
    if (!pjsua_call_is_active((pjsua_call_id)callId)) return YES;
    pj_status_t status = pjsua_call_hangup((pjsua_call_id)callId, 0, NULL, NULL);
    if (status != PJ_SUCCESS) {
        if (error) *error = RedezError(status, @"掛斷失敗", @"Hang up failed");
        return NO;
    }
    return YES;
}

- (BOOL)setHold:(BOOL)hold call:(NSInteger)callId error:(NSError **)error {
    if (!self.started) return NO;
    RedezRegisterThread();
    pj_status_t status = hold
        ? pjsua_call_set_hold((pjsua_call_id)callId, NULL)
        : pjsua_call_reinvite((pjsua_call_id)callId, PJSUA_CALL_UNHOLD, NULL);
    if (status != PJ_SUCCESS) {
        if (error) *error = RedezError(status, hold ? @"保留失敗" : @"取消保留失敗", hold ? @"Hold failed" : @"Resume failed");
        return NO;
    }
    return YES;
}

- (void)setMuted:(BOOL)muted call:(NSInteger)callId {
    @synchronized (self.mutedCalls) {
        if (muted) [self.mutedCalls addObject:@(callId)];
        else [self.mutedCalls removeObject:@(callId)];
    }
    if (!self.started) return;
    RedezRegisterThread();
    pjsua_conf_port_id slot = pjsua_call_get_conf_port((pjsua_call_id)callId);
    if (slot == PJSUA_INVALID_ID) return;
    // Conference bridge port 0 is the sound device: disconnecting microphone → call mutes the call
    if (muted) pjsua_conf_disconnect(0, slot);
    else pjsua_conf_connect(0, slot);
}

- (void)sendDTMF:(NSString *)digits call:(NSInteger)callId {
    if (!self.started || digits.length == 0) return;
    RedezRegisterThread();
    pjsua_call_send_dtmf_param param;
    pjsua_call_send_dtmf_param_default(&param);
    param.method = PJSUA_DTMF_METHOD_RFC2833;
    param.digits = RedezPjStr(digits);
    pjsua_call_send_dtmf((pjsua_call_id)callId, &param);
}

- (void)setSoundDeviceActive:(BOOL)active {
    if (!self.started) return;
    RedezRegisterThread();
    if (active) {
        pj_status_t status = pjsua_set_snd_dev(PJMEDIA_AUD_DEFAULT_CAPTURE_DEV,
                                               PJMEDIA_AUD_DEFAULT_PLAYBACK_DEV);
        if (status != PJ_SUCCESS) {
            PJ_PERROR(1, (THIS_FILE, status, "Failed to open the audio device"));
        }
    } else {
        pjsua_set_no_snd_dev();
    }
}

// MARK: SIP MESSAGE

- (BOOL)sendMessage:(NSString *)text to:(NSString *)uri error:(NSError **)error {
    return [self sendMessage:text to:uri token:0 error:error];
}

- (BOOL)sendMessage:(NSString *)text to:(NSString *)uri token:(NSInteger)token error:(NSError **)error {
    if (!self.started || self.accountId == PJSUA_INVALID_ID) {
        if (error) *error = RedezSimpleError(4, @"尚未設定帳號", @"No account is set up");
        return NO;
    }
    RedezRegisterThread();
    pj_str_t to = RedezPjStr(uri);
    pj_str_t body = RedezPjStr(text);
    pj_status_t status = pjsua_im_send(self.accountId, &to, NULL, &body, NULL, (void *)(intptr_t)token);
    if (status != PJ_SUCCESS) {
        if (error) *error = RedezError(status, @"傳送訊息失敗", @"Failed to send message");
        return NO;
    }
    return YES;
}

@end

// MARK: - Callback implementations

static void RedezOnRegState2(pjsua_acc_id acc_id, pjsua_reg_info *info) {
    // Don't report the result of unregistering (expires=0) to the UI:
    // it only comes from pjsua_acc_del (re-registering or signing out, which PjsipSIPEngine already reports itself) and
    // pjsua_handle_ip_change (which unregisters and then registers again when the network changes).
    // If it were reported as "signed out", the standby check would wrongly register again, triggering another unregister in an endless loop.
    if (!info->renew) {
        PJ_LOG(4, (THIS_FILE, "Account %d unregister result: %d (not reported)", acc_id,
                   info->cbparam ? info->cbparam->code : 0));
        return;
    }
    struct pjsip_regc_cbparam *p = info->cbparam;
    NSInteger code = p ? p->code : 0;
    NSInteger expires = p ? (NSInteger)p->expiration : 0;
    NSString *reason = p ? RedezString(&p->reason) : @"";
    if (p && p->status != PJ_SUCCESS && reason.length == 0) {
        char buf[PJ_ERR_MSG_SIZE];
        pj_strerror(p->status, buf, sizeof(buf));
        reason = [NSString stringWithUTF8String:buf] ?: @"";
    }
    RedezPjsua *s = RedezPjsua.shared;
    dispatch_async(dispatch_get_main_queue(), ^{
        // Late callback for an account that was deleted (or while a new one is being prepared): ignore
        if (s.registrationPending || acc_id != s.accountId) return;
        [s notify:^(id<RedezPjsuaDelegate> d) {
            [d pjsuaRegistrationChangedWithCode:code reason:reason logReason:reason expires:expires];
        }];
        // Create BLF subscriptions (or rebuild them after a network change) only once registered
        if (code / 100 == 2 && expires > 0) [s syncBLF];
    });
}

static void RedezOnIncomingCall(pjsua_acc_id acc_id, pjsua_call_id call_id, pjsip_rx_data *rdata) {
    PJ_UNUSED_ARG(acc_id);
    PJ_UNUSED_ARG(rdata);
    // The UI handles one call at a time: answer 486 Busy Here if there's already a call
    if (pjsua_call_get_count() > 1) {
        pjsua_call_answer(call_id, 486, NULL, NULL);
        return;
    }
    pjsua_call_info ci;
    if (pjsua_call_get_info(call_id, &ci) != PJ_SUCCESS) return;
    NSString *remote = RedezString(&ci.remote_info);
    [RedezPjsua.shared notify:^(id<RedezPjsuaDelegate> d) {
        [d pjsuaCall:call_id changedPhase:RedezPjsuaCallPhaseIncoming
              remote:remote lastCode:0 lastReason:@"" logReason:@""];
    }];
    pjsua_call_answer(call_id, 180, NULL, NULL);   // Answer 180 Ringing
}

static void RedezOnCallState(pjsua_call_id call_id, pjsip_event *e) {
    pjsua_call_info ci;
    if (pjsua_call_get_info(call_id, &ci) != PJ_SUCCESS) return;

    RedezPjsuaCallPhase phase;
    switch (ci.state) {
        case PJSIP_INV_STATE_CALLING:      phase = RedezPjsuaCallPhaseCalling; break;
        case PJSIP_INV_STATE_INCOMING:     phase = RedezPjsuaCallPhaseIncoming; break;
        case PJSIP_INV_STATE_EARLY:        phase = RedezPjsuaCallPhaseEarly; break;
        case PJSIP_INV_STATE_CONNECTING:   phase = RedezPjsuaCallPhaseConnecting; break;
        case PJSIP_INV_STATE_CONFIRMED:    phase = RedezPjsuaCallPhaseConfirmed; break;
        case PJSIP_INV_STATE_DISCONNECTED: phase = RedezPjsuaCallPhaseDisconnected; break;
        default: return;
    }
    if (phase == RedezPjsuaCallPhaseDisconnected) {
        RedezPjsua *s = RedezPjsua.shared;
        @synchronized (s.mutedCalls) { [s.mutedCalls removeObject:@(call_id)]; }
    }
    NSString *remote = RedezString(&ci.remote_info);
    NSString *reason = RedezString(&ci.last_status_text);
    NSString *logReason = reason;
    NSInteger code = ci.last_status;
    if (phase == RedezPjsuaCallPhaseDisconnected && code == PJSIP_SC_REQUEST_TIMEOUT) {
        // Tell the two kinds of 408 apart: a local timer expired (no response from the PBX at all, usually an address or transport problem),
        // or the PBX itself answered 408 (usually the called extension didn't respond).
        BOOL localTimeout = (e != NULL && e->type == PJSIP_EVENT_TSX_STATE &&
                             e->body.tsx_state.type == PJSIP_EVENT_TIMER);
        logReason = [reason stringByAppendingString:
                     localTimeout ? @" (no response from PBX, local timeout)" : @" (PBX replied: callee did not answer)"];
        reason = [reason stringByAppendingString:
                  localTimeout ? RedezTr(@"（PBX 無回應，本機逾時）", @" (no response from PBX, local timeout)") : RedezTr(@"（PBX 回覆，被叫端無回應）", @" (PBX replied: callee did not answer)")];
        PJ_LOG(2, (THIS_FILE, "Call %d ended: 408, %s", call_id,
                   localTimeout ? "local timeout (no response from the PBX)" : "PBX replied 408"));
    }
    [RedezPjsua.shared notify:^(id<RedezPjsuaDelegate> d) {
        [d pjsuaCall:call_id changedPhase:phase remote:remote lastCode:code lastReason:reason logReason:logReason];
    }];
}

static void RedezOnCallMediaState(pjsua_call_id call_id) {
    pjsua_call_info ci;
    if (pjsua_call_get_info(call_id, &ci) != PJ_SUCCESS) return;

    BOOL held;
    switch (ci.media_status) {
        case PJSUA_CALL_MEDIA_ACTIVE:
            // Connect to the conference bridge: call → speaker, and microphone → call unless muted
            if (ci.conf_slot != PJSUA_INVALID_ID) {
                pjsua_conf_connect(ci.conf_slot, 0);
                if (![RedezPjsua.shared isMuted:call_id]) pjsua_conf_connect(0, ci.conf_slot);
            }
            held = NO;
            break;
        case PJSUA_CALL_MEDIA_LOCAL_HOLD:
        case PJSUA_CALL_MEDIA_REMOTE_HOLD:
            held = YES;
            break;
        default:
            return;
    }
    [RedezPjsua.shared notify:^(id<RedezPjsuaDelegate> d) {
        [d pjsuaCall:call_id mediaHeld:held];
    }];
}

static void RedezOnPager2(pjsua_call_id call_id, const pj_str_t *from, const pj_str_t *to,
                        const pj_str_t *contact, const pj_str_t *mime_type,
                        const pj_str_t *body, pjsip_rx_data *rdata, pjsua_acc_id acc_id) {
    PJ_UNUSED_ARG(call_id); PJ_UNUSED_ARG(to); PJ_UNUSED_ARG(contact);
    PJ_UNUSED_ARG(mime_type); PJ_UNUSED_ARG(rdata); PJ_UNUSED_ARG(acc_id);
    NSString *fromStr = RedezString(from);
    NSString *bodyStr = RedezString(body);
    [RedezPjsua.shared notify:^(id<RedezPjsuaDelegate> d) {
        [d pjsuaMessageFrom:fromStr body:bodyStr];
    }];
}

/// BLF: dialog event subscription state changed (PJSIP thread, dialog lock held).
static void RedezOnBuddyDlgEventState(pjsua_buddy_id buddy_id) {
    pjsua_buddy_dlg_event_info info;
    if (pjsua_buddy_get_dlg_event_info(buddy_id, &info) != PJ_SUCCESS) return;
    RedezPjsuaBLFInfo *blf = [RedezPjsuaBLFInfo new];
    blf.uri = RedezString(&info.uri);
    blf.subscriptionState = info.sub_state_name ? (@(info.sub_state_name) ?: @"") : @"NULL";
    blf.dialogState = RedezString(&info.dialog_state);
    blf.hasDialog = info.dialog_state.slen > 0 || info.dialog_id.slen > 0;
    blf.direction = RedezString(&info.dialog_direction);
    blf.remoteIdentity = RedezString(&info.remote_identity);
    blf.terminationCode = info.sub_term_code;
    blf.terminationReason = RedezString(&info.sub_term_reason);
    PJ_LOG(4, (THIS_FILE, "BLF %s: subscription=%s dialog=%s direction=%s", blf.uri.UTF8String,
               blf.subscriptionState.UTF8String, blf.dialogState.UTF8String, blf.direction.UTF8String));
    RedezPjsua *s = RedezPjsua.shared;
    dispatch_async(dispatch_get_main_queue(), ^{
        // Late callback for a buddy that was removed (or whose id was reused): ignore
        NSNumber *current = s.blfBuddies[blf.uri];
        if (current == nil || current.intValue != buddy_id) return;
        [s notifyBLF:blf];
    });
}

/// Voicemail: message-summary NOTIFY received (PJSIP thread).
/// mwi_info->evsub is NULL when the PBX sent it on its own (unsolicited).
static void RedezOnMWIInfo(pjsua_acc_id acc_id, pjsua_mwi_info *mwi_info) {
    if (!mwi_info || !mwi_info->rdata || !mwi_info->rdata->msg_info.msg) return;
    pjsip_msg_body *body = mwi_info->rdata->msg_info.msg->body;
    NSString *text = @"";
    if (body && body->data && body->len > 0) {
        text = [[NSString alloc] initWithBytes:body->data length:body->len
                                      encoding:NSUTF8StringEncoding] ?: @"";
    }
    BOOL solicited = mwi_info->evsub != NULL;
    PJ_LOG(4, (THIS_FILE, "Voicemail NOTIFY (%s): %s", solicited ? "subscribed" : "unsolicited",
               [text stringByReplacingOccurrencesOfString:@"\r\n" withString:@" | "].UTF8String));
    RedezPjsua *s = RedezPjsua.shared;
    dispatch_async(dispatch_get_main_queue(), ^{
        if (acc_id != s.accountId) return;
        id<RedezPjsuaDelegate> d = s.delegate;
        if ([d respondsToSelector:@selector(pjsuaVoicemailSummary:solicited:)]) {
            [d pjsuaVoicemailSummary:text solicited:solicited];
        }
    });
}

/// Voicemail subscription state changed (PJSIP thread, dialog lock held).
static void RedezOnMWIState(pjsua_acc_id acc_id, pjsip_evsub *evsub) {
    if (!evsub) return;
    const char *name = pjsip_evsub_get_state_name(evsub);
    NSString *state = name ? (@(name) ?: @"") : @"NULL";
    NSString *reason = @"";
    if (pjsip_evsub_get_state(evsub) == PJSIP_EVSUB_STATE_TERMINATED) {
        const pj_str_t *r = pjsip_evsub_get_termination_reason(evsub);
        if (r) reason = RedezString(r);
    }
    PJ_LOG(4, (THIS_FILE, "Voicemail subscription: %s %s", state.UTF8String, reason.UTF8String));
    RedezPjsua *s = RedezPjsua.shared;
    dispatch_async(dispatch_get_main_queue(), ^{
        if (acc_id != s.accountId) return;
        id<RedezPjsuaDelegate> d = s.delegate;
        if ([d respondsToSelector:@selector(pjsuaVoicemailSubscriptionState:reason:)]) {
            [d pjsuaVoicemailSubscriptionState:state reason:reason];
        }
    });
}

/// Final response received for a SIP MESSAGE we sent (PJSIP thread).
static void RedezOnPagerStatus(pjsua_call_id call_id, const pj_str_t *to, const pj_str_t *body,
                             void *user_data, pjsip_status_code status, const pj_str_t *reason) {
    PJ_UNUSED_ARG(call_id); PJ_UNUSED_ARG(to); PJ_UNUSED_ARG(body);
    NSInteger token = (NSInteger)(intptr_t)user_data;
    if (token <= 0 || status < 200) return;
    NSString *why = reason ? RedezString(reason) : @"";
    PJ_LOG(4, (THIS_FILE, "Message %ld response: %d %s", (long)token, status, why.UTF8String));
    RedezPjsua *s = RedezPjsua.shared;
    dispatch_async(dispatch_get_main_queue(), ^{
        id<RedezPjsuaDelegate> d = s.delegate;
        if ([d respondsToSelector:@selector(pjsuaMessageStatus:code:reason:)]) {
            [d pjsuaMessageStatus:token code:status reason:why];
        }
    });
}
