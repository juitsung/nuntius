#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// pjsua 通話階段（對應 pjsip_inv_state，簡化給 Swift 使用）。
typedef NS_ENUM(NSInteger, RedezPjsuaCallPhase) {
    RedezPjsuaCallPhaseCalling = 0,     ///< 已送出 INVITE
    RedezPjsuaCallPhaseIncoming,        ///< 收到 INVITE
    RedezPjsuaCallPhaseEarly,           ///< 1xx（對方響鈴中）
    RedezPjsuaCallPhaseConnecting,      ///< 2xx，等待 ACK
    RedezPjsuaCallPhaseConfirmed,       ///< 通話中
    RedezPjsuaCallPhaseDisconnected     ///< 通話結束
};

/// 傳輸協定（數值與 Swift 端 SIPTransport 對應）。
typedef NS_ENUM(NSInteger, RedezPjsuaTransport) {
    RedezPjsuaTransportUDP = 0,
    RedezPjsuaTransportTCP,
    RedezPjsuaTransportTLS
};

/// 分機狀態（BLF）：一次 dialog 事件（RFC 4235，Event: dialog）訂閱的最新內容。
/// 字串都是 PBX NOTIFY 中的原始值，對應燈號的邏輯在 Swift 端（BLFState.fromDialogInfo）。
@interface RedezPjsuaBLFInfo : NSObject
/// 訂閱目標 URI（與 setBLFTargets: 傳入的字串相同）
@property (nonatomic, copy) NSString *uri;
/// 訂閱狀態名稱：NULL / SENT / ACCEPTED / PENDING / ACTIVE / TERMINATED
@property (nonatomic, copy) NSString *subscriptionState;
/// NOTIFY 內是否含有 <dialog> 元素（沒有代表分機閒置）
@property (nonatomic) BOOL hasDialog;
/// <dialog><state>：trying / proceeding / early / confirmed / terminated
@property (nonatomic, copy) NSString *dialogState;
/// <dialog direction>：initiator / recipient
@property (nonatomic, copy) NSString *direction;
/// <remote><identity>（響鈴時通常是來電者）
@property (nonatomic, copy) NSString *remoteIdentity;
/// 訂閱終止時的 SIP 狀態碼（例如 404、489）與原因
@property (nonatomic) NSInteger terminationCode;
@property (nonatomic, copy) NSString *terminationReason;
@end

/// 分機狀態定期更新（resubscribeBLF）的結果，URI 與 setBLFTargets: 傳入的字串相同。
@interface RedezPjsuaBLFRefreshResult : NSObject
/// 已送出 SUBSCRIBE（訂閱更新或重新建立）的數量
@property (nonatomic) NSInteger sent;
/// 訂閱已終止／卡住而重新建立的 URI
@property (nonatomic, copy) NSArray<NSString *> *recreated;
/// 無法送出 SUBSCRIBE 的 URI
@property (nonatomic, copy) NSArray<NSString *> *failed;
@end

/// pjsua 事件回呼。所有方法都在主執行緒呼叫。
@protocol RedezPjsuaDelegate <NSObject>
/// 註冊狀態改變。code 為 SIP 狀態碼；expires 為 0 代表已登出。
- (void)pjsuaRegistrationChangedWithCode:(NSInteger)code
                                  reason:(NSString *)reason
                                 expires:(NSInteger)expires;
/// 通話狀態改變（含來電）。lastCode/lastReason 為最後收到的 SIP 狀態。
- (void)pjsuaCall:(NSInteger)callId
     changedPhase:(RedezPjsuaCallPhase)phase
           remote:(NSString *)remote
         lastCode:(NSInteger)lastCode
       lastReason:(NSString *)lastReason;
/// 媒體狀態改變：held 為 YES 表示本端或對方保留中。
- (void)pjsuaCall:(NSInteger)callId mediaHeld:(BOOL)held;
/// 收到 SIP MESSAGE。from 為原始 From 標頭值，例如 "1002" <sip:1002@pbx>。
- (void)pjsuaMessageFrom:(NSString *)from body:(NSString *)body;
@optional
/// 送出的 SIP MESSAGE 收到最終回應。token 為 sendMessage:to:token:error: 傳入的值；
/// code 為 SIP 狀態碼（2xx 代表 PBX 已接受），reason 為原因文字。
- (void)pjsuaMessageStatus:(NSInteger)token code:(NSInteger)code reason:(NSString *)reason;
/// 分機狀態（BLF）訂閱內容改變（收到 NOTIFY、訂閱成功或終止）。
- (void)pjsuaBLFChanged:(RedezPjsuaBLFInfo *)info;
/// 語音信箱（MWI，RFC 3842）：收到 message-summary NOTIFY。
/// body 為原始內容，例如 "Messages-Waiting: yes\r\nVoice-Message: 2/5 (0/0)"；
/// solicited 為 YES 表示來自本機送出的 SUBSCRIBE，NO 為 PBX 主動送來（Asterisk mailbox= 設定）。
- (void)pjsuaVoicemailSummary:(NSString *)body solicited:(BOOL)solicited;
/// 語音信箱訂閱狀態改變：state 為 SENT / ACCEPTED / PENDING / ACTIVE / TERMINATED；
/// 終止時 reason 為 PBX 回覆或終止原因（例如 Not Found、Bad Event），可能為空字串。
- (void)pjsuaVoicemailSubscriptionState:(NSString *)state reason:(NSString *)reason;
@end

/// pjsua C API 的精簡 Objective-C 包裝。pjsua 是全域單例，所以這個類別也是單例。
/// 所有方法都可以從任何執行緒呼叫（內部會呼叫 pj_thread_register）。
@interface RedezPjsua : NSObject

@property (class, nonatomic, readonly) RedezPjsua *shared;
@property (nonatomic, weak, nullable) id<RedezPjsuaDelegate> delegate;

- (instancetype)init NS_UNAVAILABLE;

/// 建立並啟動 pjsua（UDP/TCP 傳輸、舊 Asterisk 相容編碼、不開音訊裝置）。
- (BOOL)startWithUserAgent:(NSString *)userAgent error:(NSError **)error;

/// NAT 穿透設定，於下一次 registerIdentity 時套用。
/// stunServer：STUN 伺服器（host[:port]），nil 或空字串代表不使用 STUN。
/// ice：是否啟用 ICE（舊版 Asterisk 多半不支援，預設關閉）。
/// rewrite：依 PBX 回傳的 rport/received 自動修正 Contact、Via 與 SDP 位址。
/// keepAlive：UDP NAT keep-alive 間隔（秒），0 為關閉。
- (void)configureNATWithSTUNServer:(nullable NSString *)stunServer
                               ice:(BOOL)ice
                    rewriteContact:(BOOL)rewrite
                  keepAliveSeconds:(NSInteger)keepAlive;

/// 註冊帳號（Digest 驗證）。proxy 為外撥代理 URI，可為 nil。
/// 會先在背景依 NAT 設定準備 SIP UDP 傳輸（STUN 設定改變時重建），再於主執行緒新增帳號。
/// 回傳 NO 只代表參數或狀態立即可判斷的錯誤；之後的失敗以 delegate 註冊狀態（code 0）回報。
- (BOOL)registerIdentity:(NSString *)identity
               registrar:(NSString *)registrar
                   proxy:(nullable NSString *)proxy
                authUser:(NSString *)authUser
                password:(NSString *)password
               transport:(RedezPjsuaTransport)transport
                   error:(NSError **)error;
/// 登出並刪除帳號。
- (void)unregister;
@property (nonatomic, readonly) BOOL hasAccount;

/// 立即重新送出 REGISTER（回到前景、定時檢查時使用）。
- (void)refreshRegistration;
/// 網路變更（Wi‑Fi 切換、IP 改變）時呼叫：重建連線並重新註冊。
- (void)handleNetworkChange;
/// 目前 pjsua 帳號是否處於已註冊（2xx 且尚未過期）。
@property (nonatomic, readonly) BOOL isRegistered;

/// 分機狀態（BLF）：設定要訂閱 dialog 事件的 URI 清單（主執行緒呼叫）。
/// 已註冊時立即增刪訂閱；否則等註冊成功（2xx）後再訂閱。
/// 登出、換帳號時訂閱會先移除；網路變更後於重新註冊成功時重建。
- (void)setBLFTargets:(NSArray<NSString *> *)uris;
/// 讓已終止（例如 PBX 重開機）的訂閱立即重新送出 SUBSCRIBE（回到前景、重新註冊時使用）。
- (void)refreshBLF;
/// 分機狀態定期更新（主執行緒呼叫）：
/// • 訂閱有效：在原 dialog 內送出更新的 SUBSCRIBE（Expires 縮短為 300 秒），PBX 會回 NOTIFY 帶目前狀態
/// • 訂閱已終止或沒有訂閱：刪除後重新建立（新的 SUBSCRIBE）
/// • SUBSCRIBE 送出後遲遲沒有回應（連續兩次更新仍在等待）：重新建立
/// 尚未註冊時不做任何事。
- (RedezPjsuaBLFRefreshResult *)resubscribeBLF;

/// 語音信箱（MWI）：立即重新送出 message-summary SUBSCRIBE，PBX 會回 NOTIFY 帶目前留言數。
/// 訂閱已終止時會重新建立。尚未註冊時回傳 NO。
- (BOOL)checkVoicemail;

/// 撥號，回傳 pjsua call id；失敗回傳 -1。
- (NSInteger)makeCall:(NSString *)uri error:(NSError **)error;
- (BOOL)answerCall:(NSInteger)callId error:(NSError **)error;
- (BOOL)hangupCall:(NSInteger)callId error:(NSError **)error;
/// 保留（re-INVITE a=sendonly）／取消保留（re-INVITE + UNHOLD）。
- (BOOL)setHold:(BOOL)hold call:(NSInteger)callId error:(NSError **)error;
/// 靜音：在會議橋（conference bridge）層中斷麥克風 → 通話的連線。
- (void)setMuted:(BOOL)muted call:(NSInteger)callId;
/// 以 RFC 2833 送出 DTMF。
- (void)sendDTMF:(NSString *)digits call:(NSInteger)callId;

/// CallKit 啟用音訊工作階段時開啟音訊裝置；停用時關閉。
- (void)setSoundDeviceActive:(BOOL)active;

/// 送出 SIP MESSAGE（text/plain）。
- (BOOL)sendMessage:(NSString *)text to:(NSString *)uri error:(NSError **)error;
/// 送出 SIP MESSAGE，並在 PBX 回應時以 pjsuaMessageStatus:code:reason: 回報（token 大於 0 才回報）。
- (BOOL)sendMessage:(NSString *)text to:(NSString *)uri token:(NSInteger)token error:(NSError **)error;

@end

NS_ASSUME_NONNULL_END
