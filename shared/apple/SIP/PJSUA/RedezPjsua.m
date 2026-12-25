#import "RedezPjsua.h"
// PJSIP 標頭檔的 Doxygen 註解有些與宣告不符，略過這類文件警告
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdocumentation"
#pragma clang diagnostic ignored "-Wdocumentation-deprecated-sync"
#include <pjsua-lib/pjsua.h>
// 分機狀態定期更新需要取得 buddy 的 dialog 與訂閱（pjsua 公開 API 在訂閱有效時不會重送 SUBSCRIBE）
#include <pjsua-lib/pjsua_internal.h>
#pragma clang diagnostic pop

#define THIS_FILE "RedezPjsua.m"

// MARK: - 小工具

static NSString *RedezString(const pj_str_t *s) {
    if (s == NULL || s->ptr == NULL || s->slen <= 0) return @"";
    NSString *str = [[NSString alloc] initWithBytes:s->ptr
                                             length:(NSUInteger)s->slen
                                           encoding:NSUTF8StringEncoding];
    return str ?: @"";
}

/// 注意：pj_str() 只保存指標，不複製內容；呼叫端須確保字串在使用期間有效。
static pj_str_t RedezPjStr(NSString *s) {
    return pj_str((char *)s.UTF8String);
}

/// 依介面語言選字串（與 Swift 的 tr() 相同規則：UserDefaults「appLanguage」，跟隨系統時看系統偏好語言）
/// Pick a string for the UI language (same rule as Swift's tr(): UserDefaults "appLanguage"; "system" follows the preferred language)
static NSString *RedezTr(NSString *zh, NSString *en) {
    NSString *lang = [NSUserDefaults.standardUserDefaults stringForKey:@"appLanguage"];
    BOOL english;
    if ([lang isEqualToString:@"en"]) english = YES;
    else if ([lang isEqualToString:@"zh-TW"]) english = NO;
    else if ([lang isEqualToString:@"zh-Hans"]) english = NO;
    else english = ![NSLocale.preferredLanguages.firstObject.lowercaseString hasPrefix:@"zh"];
    // 简体中文：由繁體原文轉換 / Simplified Chinese: converted from the Traditional text
    if (!english) {
        NSString *sys = NSLocale.preferredLanguages.firstObject.lowercaseString ?: @"";
        BOOL followSystem = lang.length == 0 || [lang isEqualToString:@"system"];
        BOOL hans = [lang isEqualToString:@"zh-Hans"] ||
            (followSystem && ([sys hasPrefix:@"zh-hans"] || [sys hasPrefix:@"zh-cn"] || [sys hasPrefix:@"zh-sg"]));
        if (hans) return [zh stringByApplyingTransform:@"Hant-Hans" reverse:NO] ?: zh;
    }
    return english ? en : zh;
}

static NSError *RedezError(pj_status_t status, NSString *what) {
    char buf[PJ_ERR_MSG_SIZE];
    pj_strerror(status, buf, sizeof(buf));
    NSString *msg = [NSString stringWithFormat:RedezTr(@"%@：%s", @"%@: %s"), what, buf];
    return [NSError errorWithDomain:@"RedezPjsua"
                               code:status
                           userInfo:@{NSLocalizedDescriptionKey: msg}];
}

static NSError *RedezSimpleError(NSInteger code, NSString *msg) {
    return [NSError errorWithDomain:@"RedezPjsua"
                               code:code
                           userInfo:@{NSLocalizedDescriptionKey: msg}];
}

/// 從非 PJSIP 建立的執行緒（例如主執行緒、CallKit 佇列）呼叫 pjsua 前必須先註冊。
static void RedezRegisterThread(void) {
    if (!pj_thread_is_registered()) {
        static __thread pj_thread_desc desc;
        pj_thread_t *thread = NULL;
        pj_bzero(desc, sizeof(desc));
        pj_thread_register("redez", desc, &thread);
    }
}

// MARK: - pjsua 回呼（在 PJSIP 執行緒上執行，統一轉到主執行緒通知 delegate）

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

/// 定期更新時，在原 dialog 內送出的 SUBSCRIBE 的 Expires（秒）。
/// pjsua 第一次訂閱固定用 PJSIP_DLG_EVENT_DEFAULT_EXPIRES（600 秒，編譯時決定）；
/// 縮短後 pjsip 自動續訂也改用這個值，PBX 重開機遺失訂閱時能較快發現。
/// Asterisk chan_sip 接受 subminexpiry（預設 60）～ submaxexpiry（預設 3600）之間的值。
static const pj_uint32_t RedezBLFRefreshExpires = 300;
/// 語音信箱訂閱有效期（秒）。checkVoicemail 會在兩個值之間切換，讓 pjsua_acc_modify 強制更新訂閱。
static const unsigned RedezMWIExpires = 3600;
/// 同一個分機兩次送出 SUBSCRIBE 的最小間隔（秒）：上一個可能還在等 PBX 回應
static const NSTimeInterval RedezBLFMinResubscribeGap = 5;
/// 被 PBX 明確拒絕（404 沒有 hint、403、489 不支援 dialog 事件）的訂閱，重建的最小間隔（秒）
static const NSTimeInterval RedezBLFRejectedRetryGap = 300;

typedef NS_ENUM(NSInteger, RedezBLFRefreshOutcome) {
    RedezBLFRefreshOutcomeSent,          ///< 已在原 dialog 送出 SUBSCRIBE
    RedezBLFRefreshOutcomePending,       ///< 第一次 SUBSCRIBE 尚未收到回應
    RedezBLFRefreshOutcomeNeedsRecreate, ///< 訂閱已終止或不存在
    RedezBLFRefreshOutcomeBusy,          ///< 取不到鎖（PJSIP 執行緒正在處理），這次略過
    RedezBLFRefreshOutcomeFailed         ///< 無法送出 SUBSCRIBE
};

@interface RedezPjsua ()
@property (nonatomic) BOOL started;
@property (nonatomic) pjsua_acc_id accountId;
@property (nonatomic) pjsua_transport_id tcpTransport;
/// 被靜音的通話（pjsua call id）；媒體重新協商後仍需維持靜音。
@property (nonatomic, strong) NSMutableSet<NSNumber *> *mutedCalls;
// NAT 設定
@property (nonatomic, copy, nullable) NSString *stunServer;
@property (nonatomic) BOOL iceEnabled;
@property (nonatomic) BOOL rewriteContact;
@property (nonatomic) NSInteger keepAliveSeconds;
/// 準備 SIP UDP 傳輸（含 STUN 解析）的序列佇列；下列四個屬性只在此佇列上存取（start 時除外）。
@property (nonatomic, strong) dispatch_queue_t natQueue;
@property (atomic) pjsua_transport_id udpTransport;
/// 啟動時建立的基本 UDP 傳輸（不使用 STUN）；pjsua 要求 id 0 一直存在，永不關閉。
@property (atomic) pjsua_transport_id baseUDPTransport;
/// 目前 UDP 傳輸建立時使用且可用的 STUN 伺服器；nil 代表未使用 STUN。
@property (nonatomic, copy, nullable) NSString *transportSTUNServer;
@property (nonatomic) BOOL transportSTUNUsable;
/// 註冊世代與是否有尚未完成的註冊（只在主執行緒存取）。
@property (nonatomic) NSUInteger registrationGeneration;
@property (nonatomic) BOOL registrationPending;
// 分機狀態（BLF），只在主執行緒存取
/// 想要訂閱的 URI（保留順序）
@property (nonatomic, copy) NSArray<NSString *> *blfTargets;
/// 已建立的 pjsua buddy：URI → buddy id
@property (nonatomic, strong) NSMutableDictionary<NSString *, NSNumber *> *blfBuddies;
/// 這些 buddy 所屬的 pjsua 帳號
@property (nonatomic) pjsua_acc_id blfAccountId;
/// 網路變更後，等下一次註冊成功時重建所有訂閱（舊訂閱的 Via/Contact 已失效）
@property (nonatomic) BOOL blfNeedsRebuild;
/// 每個 URI 最後一次送出 SUBSCRIBE 的時間（定期更新用）
@property (nonatomic, strong) NSMutableDictionary<NSString *, NSDate *> *blfLastSent;
/// 連續幾次更新時仍在等第一次 SUBSCRIBE 的回應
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

// MARK: 啟動

- (BOOL)startWithUserAgent:(NSString *)userAgent error:(NSError **)error {
    if (self.started) return YES;

    pj_status_t status = pjsua_create();
    if (status != PJ_SUCCESS) {
        if (error) *error = RedezError(status, RedezTr(@"pjsua_create 失敗", @"pjsua_create failed"));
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
    cfg.cb.on_pager_status = &RedezOnPagerStatus;   // 送出訊息的結果（PBX 回 2xx 或錯誤）
    cfg.cb.on_buddy_dlg_event_state = &RedezOnBuddyDlgEventState;   // BLF（RFC 4235 dialog 事件）
    cfg.cb.on_mwi_info = &RedezOnMWIInfo;           // 語音信箱留言通知（RFC 3842 message-summary）
    cfg.cb.on_mwi_state = &RedezOnMWIState;
    cfg.enable_unsolicited_mwi = PJ_TRUE;         // 接受 PBX 主動送來的 NOTIFY（chan_sip mailbox= 設定）
    cfg.stun_srv_cnt = 0;                 // 預設不用 STUN；由 configureNAT 動態設定
    cfg.stun_ignore_failure = PJ_TRUE;    // STUN 失敗時仍可繼續註冊（改用本機位址）
    cfg.stun_try_ipv6 = PJ_FALSE;
    cfg.use_srtp = PJMEDIA_SRTP_DISABLED; // 舊 Asterisk chan_sip 不支援 SRTP
    cfg.max_calls = 4;

    pjsua_logging_config log;
    pjsua_logging_config_default(&log);
    log.level = 4;
#if DEBUG
    // DEBUG 版：完整 SIP 封包（REGISTER/INVITE 與回應）輸出到 Xcode 主控台，方便排查 408 等問題
    log.console_level = 4;
    log.msg_logging = PJ_TRUE;
#else
    log.console_level = 3;
    log.msg_logging = PJ_FALSE;
#endif

    pjsua_media_config media;
    pjsua_media_config_default(&media);
    media.enable_ice = PJ_FALSE;          // 不用 ICE
    media.no_vad = PJ_TRUE;               // 關閉靜音偵測，避免舊 PBX 收到斷續 RTP
    media.clock_rate = 16000;             // 支援 G.722 寬頻

    // 舊 Asterisk chan_sip 多半沒開 TCP（tcpenable=no）：
    // 關閉「UDP 請求超過 1300 bytes 自動改走 TCP」（RFC 3261 18.1.1），
    // 否則帶 SDP 的 INVITE 可能被改送到 PBX 的 TCP 5060 而收不到回應（408）。
    pjsip_cfg()->endpt.disable_tcp_switch = PJ_TRUE;

    status = pjsua_init(&cfg, &log, &media);
    if (status != PJ_SUCCESS) {
        pjsua_destroy();
        if (error) *error = RedezError(status, RedezTr(@"pjsua_init 失敗", @"pjsua_init failed"));
        return NO;
    }

    // 傳輸層：UDP 與 TCP；TLS 尚未支援（需要 OpenSSL）。
    pjsua_transport_config tcfg;
    pjsua_transport_config_default(&tcfg);
    tcfg.port = 0;                        // 由系統挑選本機連接埠
    pjsua_transport_id udp = PJSUA_INVALID_ID, tcp = PJSUA_INVALID_ID;
    status = pjsua_transport_create(PJSIP_TRANSPORT_UDP, &tcfg, &udp);
    if (status != PJ_SUCCESS) {
        pjsua_destroy();
        if (error) *error = RedezError(status, RedezTr(@"建立 UDP 傳輸失敗", @"Failed to create UDP transport"));
        return NO;
    }
    status = pjsua_transport_create(PJSIP_TRANSPORT_TCP, &tcfg, &tcp);
    if (status != PJ_SUCCESS) {
        PJ_LOG(2, (THIS_FILE, "建立 TCP 傳輸失敗，僅使用 UDP"));
        tcp = PJSUA_INVALID_ID;
    }

    status = pjsua_start();
    if (status != PJ_SUCCESS) {
        pjsua_destroy();
        if (error) *error = RedezError(status, RedezTr(@"pjsua_start 失敗", @"pjsua_start failed"));
        return NO;
    }

    // 音訊裝置交由 CallKit 控制：先不開，等 didActivate 再開。
    pjsua_set_no_snd_dev();
    [self configureCodecs];

    self.udpTransport = udp;
    self.baseUDPTransport = udp;
    self.tcpTransport = tcp;
    self.started = YES;
    return YES;
}

/// 舊版 Asterisk（chan_sip）相容：只開 PCMU、PCMA、G.722、GSM，依此優先順序。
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

/// pjsua_resolve_stun_servers 要求一定要有回呼；結果改看函式回傳值，這裡不需處理。
static void RedezIgnoreSTUNResult(const pj_stun_resolve_result *result) {
    PJ_UNUSED_ARG(result);
}

/// 依 STUN 設定準備 SIP UDP 傳輸，回傳 STUN 是否可用。只在 natQueue 上執行（可能阻塞數秒）。
///
/// pjsua 只在「建立 UDP 傳輸」時用 STUN 取得對外位址，所以 STUN 設定改變後必須另建 UDP 傳輸。
/// TCP 傳輸在 pjsua 2.17 不使用 STUN（只看 public_addr），不需重建。
///
/// 重要：啟動時建立的 UDP 傳輸（baseUDPTransport，pjsua id 0）絕對不能關閉——
/// pjsua_acc_add 會檢查 tpdata[0] 是否存在，關掉後會觸發 assert 直接閃退
/// （這正是「設定 STUN 後閃退」的原因）。
/// 因此：
///   - 未啟用 STUN、或 STUN 無法使用：一律使用基本傳輸 id 0（pjsua 一般行為，不指定 public_addr）。
///     基本傳輸建立時 pjsua 尚未設定任何 STUN 伺服器，所以它的位址就是本機 IP。
///   - STUN 可用：另建一個「STUN UDP 傳輸」；STUN 設定再變更時只關閉這個額外傳輸。
- (BOOL)prepareUDPTransportForSTUN:(nullable NSString *)wanted {
    NSString *current = self.transportSTUNServer;
    BOOL same = (wanted == nil && current == nil) || [wanted isEqualToString:current];
    if (same && self.udpTransport != PJSUA_INVALID_ID) {
        return self.transportSTUNUsable;
    }
    if (pjsua_call_get_count() > 0) {
        // 通話中切換傳輸會中斷通話：沿用目前傳輸，下次註冊再套用
        PJ_LOG(3, (THIS_FILE, "通話中，暫不套用新的 STUN 設定"));
        return self.transportSTUNUsable;
    }

    pjsua_transport_id newId = PJSUA_INVALID_ID;
    BOOL usable = NO;
    if (wanted.length > 0) {
        char buf[256];
        strlcpy(buf, wanted.UTF8String, sizeof(buf));
        pj_str_t srv = pj_str(buf);
        // 先自行解析並測試 STUN 伺服器：pjsua 設了 stun_ignore_failure 後，失敗也會回傳成功
        pj_status_t status = pjsua_resolve_stun_servers(1, &srv, PJ_TRUE, NULL, &RedezIgnoreSTUNResult);
        if (status == PJ_SUCCESS) {
            // pjsua_update_stun_servers 會以 pj_strdup 複製字串，buf 用區域變數即可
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
            PJ_PERROR(2, (THIS_FILE, status, "STUN 伺服器無法使用，改用本機位址：%s", buf));
        }
    }
    if (!usable) newId = self.baseUDPTransport;

    // 關閉舊的「STUN UDP 傳輸」（只關額外建立的，基本傳輸 id 0 永遠保留）。
    // 非強制關閉：剛送出的登出 REGISTER 仍可用舊傳輸送完。
    pjsua_transport_id oldId = self.udpTransport;
    if (oldId != PJSUA_INVALID_ID && oldId != self.baseUDPTransport && oldId != newId) {
        pjsua_transport_close(oldId, PJ_FALSE);
    }
    self.udpTransport = newId;
    // 失敗時記為 nil：下次註冊會重試同一個 STUN 伺服器
    self.transportSTUNServer = usable ? wanted : nil;
    self.transportSTUNUsable = usable;
    PJ_LOG(3, (THIS_FILE, "SIP UDP 傳輸 id=%d（STUN：%s）", newId, usable ? "使用" : "不使用"));
    return usable;
}

// MARK: 註冊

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
        if (error) *error = RedezSimpleError(1, RedezTr(@"SIP 引擎尚未啟動", @"SIP engine is not running"));
        return NO;
    }
    if (transport != RedezPjsuaTransportUDP && transport != RedezPjsuaTransportTCP) {
        // TODO: TLS 需要以 OpenSSL 重新建置 PJSIP 後再開啟。
        if (error) *error = RedezSimpleError(2, RedezTr(@"尚未支援 TLS，請改用 UDP 或 TCP", @"TLS is not supported yet; use UDP or TCP"));
        return NO;
    }
    RedezRegisterThread();

    [self unregister];   // 也會讓尚未完成的舊註冊失效
    NSUInteger generation = self.registrationGeneration;
    self.registrationPending = YES;

    // 在背景佇列準備 UDP 傳輸（STUN 解析可能阻塞數秒），完成後回主執行緒新增帳號。
    // 新增帳號的錯誤改由 delegate 的註冊狀態回報（code 0）。
    NSString *wanted = self.stunServer;
    NSString *identityCopy = [identity copy], *registrarCopy = [registrar copy];
    NSString *proxyCopy = [proxy copy], *authCopy = [authUser copy], *passwordCopy = [password copy];
    dispatch_async(self.natQueue, ^{
        RedezRegisterThread();
        BOOL stunUsable = [self prepareUDPTransportForSTUN:wanted];
        pjsua_transport_id udp = self.udpTransport;
        dispatch_async(dispatch_get_main_queue(), ^{
            if (generation != self.registrationGeneration) return;   // 已有較新的註冊或已登出
            self.registrationPending = NO;
            pjsua_transport_id tid = (transport == RedezPjsuaTransportUDP) ? udp : self.tcpTransport;
            NSError *addError = nil;
            if (![self addAccountWithIdentity:identityCopy registrar:registrarCopy proxy:proxyCopy
                                     authUser:authCopy password:passwordCopy transportId:tid
                                   stunUsable:stunUsable error:&addError]) {
                NSString *reason = addError.localizedDescription ?: RedezTr(@"新增帳號失敗", @"Failed to add account");
                [self notify:^(id<RedezPjsuaDelegate> d) {
                    [d pjsuaRegistrationChangedWithCode:0 reason:reason expires:0];
                }];
            }
        });
    });
    return YES;
}

/// 實際新增 pjsua 帳號（主執行緒）。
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
        if (error) *error = RedezSimpleError(3, RedezTr(@"此傳輸協定無法使用", @"This transport is unavailable"));
        return NO;
    }

    pjsua_acc_config acc;
    pjsua_acc_config_default(&acc);
    acc.id = RedezPjStr(identity);
    acc.reg_uri = RedezPjStr(registrar);
    // 待機穩定性：較短的註冊有效期與快速重試，避免 PBX 端註冊過期而回「分機不存在」
    acc.reg_timeout = 120;                 // 每 2 分鐘內更新一次註冊（Asterisk minexpiry 預設 60）
    acc.reg_retry_interval = 30;           // 註冊失敗後每 30 秒重試（pjsua 預設 300 秒太久）
    acc.reg_first_retry_interval = 5;      // 第一次重試只等 5 秒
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
    // NAT 穿透：STUN 只在伺服器確實可用時啟用（避免沿用 pjsua 內殘留的舊伺服器）
    BOOL useStun = stunUsable && self.stunServer.length > 0;
    acc.sip_stun_use = useStun ? PJSUA_STUN_USE_DEFAULT : PJSUA_STUN_USE_DISABLED;
    acc.media_stun_use = useStun ? PJSUA_STUN_USE_DEFAULT : PJSUA_STUN_USE_DISABLED;
    acc.allow_contact_rewrite = self.rewriteContact ? PJ_TRUE : PJ_FALSE;
    acc.allow_via_rewrite = self.rewriteContact ? PJ_TRUE : PJ_FALSE;
    acc.allow_sdp_nat_rewrite = self.rewriteContact ? PJ_TRUE : PJ_FALSE;
    acc.ka_interval = (unsigned)self.keepAliveSeconds;
    // ICE 預設關閉（舊 Asterisk 不支援）；SRTP、RTCP-mux 一律關閉
    acc.ice_cfg_use = PJSUA_ICE_CONFIG_USE_CUSTOM;
    pjsua_media_config mediaDefaults;
    pjsua_media_config_default(&mediaDefaults);
    pjsua_ice_config_from_media_config(NULL, &acc.ice_cfg, &mediaDefaults);
    acc.ice_cfg.enable_ice = self.iceEnabled ? PJ_TRUE : PJ_FALSE;
    acc.use_srtp = PJMEDIA_SRTP_DISABLED;
    acc.enable_rtcp_mux = PJ_FALSE;
    // 語音信箱：註冊成功後自動送出 SUBSCRIBE（Event: message-summary），每次註冊更新時若已終止會重建
    acc.mwi_enabled = PJ_TRUE;
    acc.mwi_expires = RedezMWIExpires;

    pjsua_acc_id accId = PJSUA_INVALID_ID;
    pj_status_t status = pjsua_acc_add(&acc, PJ_TRUE, &accId);  // pjsua 會複製設定內容
    if (status != PJ_SUCCESS) {
        if (error) *error = RedezError(status, RedezTr(@"新增帳號失敗", @"Failed to add account"));
        return NO;
    }
    self.accountId = accId;
    return YES;
}

- (void)unregister {
    self.registrationGeneration += 1;   // 取消尚在背景準備中的註冊
    self.registrationPending = NO;
    if (!self.started || self.accountId == PJSUA_INVALID_ID) return;
    RedezRegisterThread();
    // BLF buddy 綁定帳號：必須在刪除帳號之前移除（會送出 Expires: 0 的 SUBSCRIBE 取消訂閱）
    [self removeAllBLF];
    pjsua_acc_del(self.accountId);   // 會自動送出 expires=0 的 REGISTER
    self.accountId = PJSUA_INVALID_ID;
}

// MARK: 註冊維護

- (void)refreshRegistration {
    if (!self.started || self.accountId == PJSUA_INVALID_ID || self.registrationPending) return;
    RedezRegisterThread();
    pj_status_t status = pjsua_acc_set_registration(self.accountId, PJ_TRUE);
    if (status != PJ_SUCCESS) {
        PJ_LOG(2, (THIS_FILE, "重新送出 REGISTER 失敗：%d", status));
    }
    [self refreshBLF];
}

- (void)handleNetworkChange {
    if (!self.started || self.accountId == PJSUA_INVALID_ID || self.registrationPending) return;
    RedezRegisterThread();
    // 網路已變更：舊的 BLF 訂閱（dialog 的 Via/Contact/傳輸）不再可靠，註冊成功後重建
    if (self.blfBuddies.count > 0) self.blfNeedsRebuild = YES;
    pjsua_ip_change_param param;
    pjsua_ip_change_param_default(&param);
    pj_status_t status = pjsua_handle_ip_change(&param);
    if (status != PJ_SUCCESS) {
        PJ_LOG(2, (THIS_FILE, "處理網路變更失敗：%d，改為重新註冊", status));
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

// MARK: 分機狀態（BLF）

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

/// 讓 pjsua buddy 與 blfTargets 一致（主執行緒）。只在帳號已註冊時建立訂閱。
- (void)syncBLF {
    if (!self.started || self.registrationPending || self.accountId == PJSUA_INVALID_ID) return;
    if (!self.isRegistered) return;   // 等 RedezOnRegState2 收到 2xx 後再呼叫
    RedezRegisterThread();

    if (self.blfAccountId != self.accountId || self.blfNeedsRebuild) {
        if (self.blfBuddies.count > 0) {
            PJ_LOG(3, (THIS_FILE, "BLF：%s，重建 %lu 個訂閱",
                       self.blfNeedsRebuild ? "網路已變更" : "帳號已變更",
                       (unsigned long)self.blfBuddies.count));
        }
        [self removeAllBLF];
        self.blfNeedsRebuild = NO;
        self.blfAccountId = self.accountId;
    }

    // 移除已不在清單中的訂閱
    for (NSString *uri in self.blfBuddies.allKeys) {
        if (![self.blfTargets containsObject:uri]) {
            pjsua_buddy_del((pjsua_buddy_id)self.blfBuddies[uri].intValue);
            [self.blfBuddies removeObjectForKey:uri];
            [self.blfLastSent removeObjectForKey:uri];
            [self.blfPendingTicks removeObjectForKey:uri];
        }
    }
    // 新增尚未訂閱的分機
    for (NSString *uri in self.blfTargets) {
        if (self.blfBuddies[uri] != nil) continue;
        [self addBLFBuddy:uri];
    }
}

/// 建立一個 dialog 事件訂閱（會立即送出 SUBSCRIBE）。失敗時以「訂閱終止」回報給 UI。
- (BOOL)addBLFBuddy:(NSString *)uri {
    pjsua_buddy_config cfg;
    pjsua_buddy_config_default(&cfg);
    cfg.uri = RedezPjStr(uri);                 // pjsua_buddy_add 會複製字串
    cfg.subscribe = PJ_FALSE;                // 不用 presence（PIDF）
    cfg.subscribe_dlg_event = PJ_TRUE;       // 改用 dialog 事件：Asterisk hint 會回報響鈴／通話中
    cfg.acc_id = self.accountId;
    pjsua_buddy_id bid = PJSUA_INVALID_ID;
    pj_status_t status = pjsua_buddy_add(&cfg, &bid);
    self.blfLastSent[uri] = [NSDate date];
    [self.blfPendingTicks removeObjectForKey:uri];
    if (status == PJ_SUCCESS) {
        self.blfBuddies[uri] = @(bid);
        PJ_LOG(4, (THIS_FILE, "BLF：訂閱 %s（buddy %d）", uri.UTF8String, bid));
        return YES;
    }
    PJ_PERROR(2, (THIS_FILE, status, "BLF：無法訂閱 %s", uri.UTF8String));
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
        // 訂閱仍有效時 pjsua 不會重送；已終止時立即重新訂閱
        pjsua_buddy_update_dlg_event((pjsua_buddy_id)bid.intValue);
    }
}

/// 在原 dialog 內更新一個 buddy 的 dialog 事件訂閱。
/// 鎖的取得方式仿照 pjsua 內部的 lock_buddy()：先 try-lock PJSUA，再 try-lock dialog，
/// 取不到就放開重試，避免與持有 dialog 鎖、正在等 PJSUA 鎖的 PJSIP 執行緒互相等待。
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
            outcome = RedezBLFRefreshOutcomeBusy;   // 拿鎖期間訂閱被換掉，下次再說
        } else {
            switch (pjsip_evsub_get_state(sub)) {
                case PJSIP_EVSUB_STATE_ACCEPTED:
                case PJSIP_EVSUB_STATE_PENDING:
                case PJSIP_EVSUB_STATE_ACTIVE: {
                    pjsip_tx_data *tdata = NULL;
                    pj_status_t status = pjsip_dlg_event_initiate(sub, RedezBLFRefreshExpires, &tdata);
                    if (status == PJ_SUCCESS) status = pjsip_dlg_event_send_request(sub, tdata);
                    if (status != PJ_SUCCESS) {
                        PJ_PERROR(3, (THIS_FILE, status, "BLF：buddy %d 無法送出更新的 SUBSCRIBE", bid));
                    }
                    outcome = status == PJ_SUCCESS ? RedezBLFRefreshOutcomeSent : RedezBLFRefreshOutcomeFailed;
                    break;
                }
                case PJSIP_EVSUB_STATE_TERMINATED:
                    outcome = RedezBLFRefreshOutcomeNeedsRecreate;
                    break;
                default:   // NULL / SENT：第一次 SUBSCRIBE 還在等回應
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

    // 帳號／網路已變更，或有分機還沒建立訂閱：先同步（新建立的訂閱本身就會帶回 NOTIFY）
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
        if (bidNumber == nil) { [failed addObject:uri]; continue; }   // syncBLF 建立失敗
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
                recreate = ticks >= 2;   // 連續兩次都還在等：PBX 可能沒收到，重新訂閱
                break;
            }
            case RedezBLFRefreshOutcomeNeedsRecreate: {
                // PBX 明確拒絕（沒有 hint 等）時不要每次都重送，間隔拉長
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
            PJ_LOG(3, (THIS_FILE, "BLF：重新建立 %s 的訂閱", uri.UTF8String));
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

// MARK: 通話

// MARK: 語音信箱（MWI）

- (BOOL)checkVoicemail {
    if (!self.started || self.accountId == PJSUA_INVALID_ID || self.registrationPending) return NO;
    RedezRegisterThread();
    pjsua_acc_info info;
    if (pjsua_acc_get_info(self.accountId, &info) != PJ_SUCCESS || info.status / 100 != 2) return NO;
    // pjsua 沒有公開「立即更新 MWI」的 API：改變 mwi_expires 後 pjsua_acc_modify 會強制重送 SUBSCRIBE
    //（訂閱已終止則重建），其他設定不變，不會影響註冊。
    pj_pool_t *pool = pjsua_pool_create("redezmwi", 1024, 1024);
    if (!pool) return NO;
    pjsua_acc_config cfg;
    BOOL ok = NO;
    if (pjsua_acc_get_config(self.accountId, pool, &cfg) == PJ_SUCCESS) {
        cfg.mwi_enabled = PJ_TRUE;
        cfg.mwi_expires = (cfg.mwi_expires == RedezMWIExpires) ? RedezMWIExpires + 1 : RedezMWIExpires;
        pj_status_t status = pjsua_acc_modify(self.accountId, &cfg);
        ok = (status == PJ_SUCCESS);
        if (!ok) PJ_LOG(2, (THIS_FILE, "語音信箱更新訂閱失敗：%d", status));
    }
    pj_pool_release(pool);
    return ok;
}

- (NSInteger)makeCall:(NSString *)uri error:(NSError **)error {
    if (!self.started || self.accountId == PJSUA_INVALID_ID) {
        if (error) *error = RedezSimpleError(4, RedezTr(@"尚未設定帳號", @"No account is set up"));
        return -1;
    }
    RedezRegisterThread();
    pjsua_call_setting opt;
    pjsua_call_setting_default(&opt);
    opt.aud_cnt = 1;
    opt.vid_cnt = 0;
    pj_str_t dst = RedezPjStr(uri);
    PJ_LOG(3, (THIS_FILE, "撥號：%s（帳號 %d）", uri.UTF8String, self.accountId));
    pjsua_call_id callId = PJSUA_INVALID_ID;
    pj_status_t status = pjsua_call_make_call(self.accountId, &dst, &opt, NULL, NULL, &callId);
    if (status != PJ_SUCCESS) {
        if (error) *error = RedezError(status, RedezTr(@"撥號失敗", @"Call failed"));
        return -1;
    }
    return callId;
}

- (BOOL)answerCall:(NSInteger)callId error:(NSError **)error {
    if (!self.started) return NO;
    RedezRegisterThread();
    pj_status_t status = pjsua_call_answer((pjsua_call_id)callId, 200, NULL, NULL);
    if (status != PJ_SUCCESS) {
        if (error) *error = RedezError(status, RedezTr(@"接聽失敗", @"Answer failed"));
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
        if (error) *error = RedezError(status, RedezTr(@"掛斷失敗", @"Hang up failed"));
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
        if (error) *error = RedezError(status, hold ? RedezTr(@"保留失敗", @"Hold failed") : RedezTr(@"取消保留失敗", @"Resume failed"));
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
    // 會議橋 port 0 為音訊裝置：斷開「麥克風 → 通話」即為靜音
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
            PJ_PERROR(1, (THIS_FILE, status, "開啟音訊裝置失敗"));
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
        if (error) *error = RedezSimpleError(4, RedezTr(@"尚未設定帳號", @"No account is set up"));
        return NO;
    }
    RedezRegisterThread();
    pj_str_t to = RedezPjStr(uri);
    pj_str_t body = RedezPjStr(text);
    pj_status_t status = pjsua_im_send(self.accountId, &to, NULL, &body, NULL, (void *)(intptr_t)token);
    if (status != PJ_SUCCESS) {
        if (error) *error = RedezError(status, RedezTr(@"傳送訊息失敗", @"Failed to send message"));
        return NO;
    }
    return YES;
}

@end

// MARK: - 回呼實作

static void RedezOnRegState2(pjsua_acc_id acc_id, pjsua_reg_info *info) {
    // 取消註冊（expires=0）的結果不回報給 UI：
    // 來源只有 pjsua_acc_del（重新註冊／登出，PjsipSIPEngine 已自行回報）與
    // pjsua_handle_ip_change（網路變更時先取消再重新註冊）。
    // 若回報成「已登出」，待機檢查會誤判而重新註冊，又觸發新的取消註冊，形成循環。
    if (!info->renew) {
        PJ_LOG(4, (THIS_FILE, "帳號 %d 取消註冊結果：%d（不回報）", acc_id,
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
        // 已被刪除的舊帳號（或正在準備新帳號時）遲到的回呼：忽略
        if (s.registrationPending || acc_id != s.accountId) return;
        [s notify:^(id<RedezPjsuaDelegate> d) {
            [d pjsuaRegistrationChangedWithCode:code reason:reason expires:expires];
        }];
        // 註冊成功後才建立（或於網路變更後重建）BLF 訂閱
        if (code / 100 == 2 && expires > 0) [s syncBLF];
    });
}

static void RedezOnIncomingCall(pjsua_acc_id acc_id, pjsua_call_id call_id, pjsip_rx_data *rdata) {
    PJ_UNUSED_ARG(acc_id);
    PJ_UNUSED_ARG(rdata);
    // UI 一次只處理一通電話：已有通話時回 486 Busy Here
    if (pjsua_call_get_count() > 1) {
        pjsua_call_answer(call_id, 486, NULL, NULL);
        return;
    }
    pjsua_call_info ci;
    if (pjsua_call_get_info(call_id, &ci) != PJ_SUCCESS) return;
    NSString *remote = RedezString(&ci.remote_info);
    [RedezPjsua.shared notify:^(id<RedezPjsuaDelegate> d) {
        [d pjsuaCall:call_id changedPhase:RedezPjsuaCallPhaseIncoming
              remote:remote lastCode:0 lastReason:@""];
    }];
    pjsua_call_answer(call_id, 180, NULL, NULL);   // 回 180 Ringing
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
    NSInteger code = ci.last_status;
    if (phase == RedezPjsuaCallPhaseDisconnected && code == PJSIP_SC_REQUEST_TIMEOUT) {
        // 區分 408 來源：本機計時器逾時（PBX 完全沒回應，多半是位址/傳輸問題），
        // 或 PBX 主動回 408（多半是被叫分機沒回應）。
        BOOL localTimeout = (e != NULL && e->type == PJSIP_EVENT_TSX_STATE &&
                             e->body.tsx_state.type == PJSIP_EVENT_TIMER);
        reason = [reason stringByAppendingString:
                  localTimeout ? RedezTr(@"（PBX 無回應，本機逾時）", @" (no response from PBX, local timeout)") : RedezTr(@"（PBX 回覆，被叫端無回應）", @" (PBX replied: callee did not answer)")];
        PJ_LOG(2, (THIS_FILE, "通話 %d 結束：408，%s", call_id,
                   localTimeout ? "本機逾時（未收到 PBX 任何回應）" : "PBX 回覆 408"));
    }
    [RedezPjsua.shared notify:^(id<RedezPjsuaDelegate> d) {
        [d pjsuaCall:call_id changedPhase:phase remote:remote lastCode:code lastReason:reason];
    }];
}

static void RedezOnCallMediaState(pjsua_call_id call_id) {
    pjsua_call_info ci;
    if (pjsua_call_get_info(call_id, &ci) != PJ_SUCCESS) return;

    BOOL held;
    switch (ci.media_status) {
        case PJSUA_CALL_MEDIA_ACTIVE:
            // 接上會議橋：通話 → 喇叭；未靜音時 麥克風 → 通話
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

/// BLF：dialog 事件訂閱狀態改變（PJSIP 執行緒，持有 dialog lock）。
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
    PJ_LOG(4, (THIS_FILE, "BLF %s：訂閱=%s dialog=%s 方向=%s", blf.uri.UTF8String,
               blf.subscriptionState.UTF8String, blf.dialogState.UTF8String, blf.direction.UTF8String));
    RedezPjsua *s = RedezPjsua.shared;
    dispatch_async(dispatch_get_main_queue(), ^{
        // 已移除（或 id 已被重複使用）的 buddy 遲到的回呼：忽略
        NSNumber *current = s.blfBuddies[blf.uri];
        if (current == nil || current.intValue != buddy_id) return;
        [s notifyBLF:blf];
    });
}

/// 語音信箱：收到 message-summary NOTIFY（PJSIP 執行緒）。
/// mwi_info->evsub 為 NULL 代表 PBX 主動送來（unsolicited）。
static void RedezOnMWIInfo(pjsua_acc_id acc_id, pjsua_mwi_info *mwi_info) {
    if (!mwi_info || !mwi_info->rdata || !mwi_info->rdata->msg_info.msg) return;
    pjsip_msg_body *body = mwi_info->rdata->msg_info.msg->body;
    NSString *text = @"";
    if (body && body->data && body->len > 0) {
        text = [[NSString alloc] initWithBytes:body->data length:body->len
                                      encoding:NSUTF8StringEncoding] ?: @"";
    }
    BOOL solicited = mwi_info->evsub != NULL;
    PJ_LOG(4, (THIS_FILE, "語音信箱 NOTIFY（%s）：%s", solicited ? "訂閱" : "PBX 主動",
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

/// 語音信箱訂閱狀態改變（PJSIP 執行緒，持有 dialog lock）。
static void RedezOnMWIState(pjsua_acc_id acc_id, pjsip_evsub *evsub) {
    if (!evsub) return;
    const char *name = pjsip_evsub_get_state_name(evsub);
    NSString *state = name ? (@(name) ?: @"") : @"NULL";
    NSString *reason = @"";
    if (pjsip_evsub_get_state(evsub) == PJSIP_EVSUB_STATE_TERMINATED) {
        const pj_str_t *r = pjsip_evsub_get_termination_reason(evsub);
        if (r) reason = RedezString(r);
    }
    PJ_LOG(4, (THIS_FILE, "語音信箱訂閱：%s %s", state.UTF8String, reason.UTF8String));
    RedezPjsua *s = RedezPjsua.shared;
    dispatch_async(dispatch_get_main_queue(), ^{
        if (acc_id != s.accountId) return;
        id<RedezPjsuaDelegate> d = s.delegate;
        if ([d respondsToSelector:@selector(pjsuaVoicemailSubscriptionState:reason:)]) {
            [d pjsuaVoicemailSubscriptionState:state reason:reason];
        }
    });
}

/// 送出的 SIP MESSAGE 收到最終回應（PJSIP 執行緒）。
static void RedezOnPagerStatus(pjsua_call_id call_id, const pj_str_t *to, const pj_str_t *body,
                             void *user_data, pjsip_status_code status, const pj_str_t *reason) {
    PJ_UNUSED_ARG(call_id); PJ_UNUSED_ARG(to); PJ_UNUSED_ARG(body);
    NSInteger token = (NSInteger)(intptr_t)user_data;
    if (token <= 0 || status < 200) return;
    NSString *why = reason ? RedezString(reason) : @"";
    PJ_LOG(4, (THIS_FILE, "訊息 %ld 回應：%d %s", (long)token, status, why.UTF8String));
    RedezPjsua *s = RedezPjsua.shared;
    dispatch_async(dispatch_get_main_queue(), ^{
        id<RedezPjsuaDelegate> d = s.delegate;
        if ([d respondsToSelector:@selector(pjsuaMessageStatus:code:reason:)]) {
            [d pjsuaMessageStatus:token code:status reason:why];
        }
    });
}
