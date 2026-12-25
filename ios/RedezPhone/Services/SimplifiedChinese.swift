import Foundation

/// 簡體中文介面：把 tr() 的繁體中文原文轉成簡體中文。
/// Simplified Chinese UI: converts the Traditional Chinese source text of tr() to Simplified Chinese.
///
/// 做法 How it works:
/// 1. 先套用整句對照（例如通話「保留」要翻成「保持」，但「帳號會保留」不變）。
///    Whole-string overrides first (e.g. call "hold" 保留 → 保持, while "keep" 保留 stays).
/// 2. 再把台灣用語換成大陸用語（設定→设置、網路→网络、伺服器→服务器…）。
///    Then replace Taiwan terms with Mainland terms (settings, network, server …).
/// 3. 最後用系統 ICU 的 "Hant-Hans" 轉換逐字轉成簡體字。
///    Finally the system ICU "Hant-Hans" transform converts the remaining characters.
///
/// 新增介面文字時只要照常寫 tr("繁體", "English")；若簡體用語不同，在下面的表格加一筆即可。
/// New UI text still uses tr("繁體", "English"); add an entry below only when the Mainland term differs.
enum SimplifiedChinese {
    /// 整句對照（完全相同才套用）/ Whole-string overrides (exact match only)
    static let wholeStrings: [String: String] = [
        "保留": "保持",
        "保留中": "保持中",
        "保留失敗": "保持失败",
        "取消保留失敗": "取消保持失败",
    ]

    /// 台灣用語 → 大陸用語（長的詞先套用）/ Taiwan term → Mainland term (longer terms applied first)
    static let terms: [(String, String)] = [
        // 介面與裝置 / UI and device
        ("鎖定畫面", "锁屏界面"), ("多工畫面", "多任务界面"), ("畫面", "界面"), ("介面", "界面"),
        ("螢幕", "屏幕"), ("鍵盤", "键盘"), ("按鈕", "按钮"), ("鈕", "按钮"), ("分頁", "标签页"),
        ("圖示", "图标"), ("選單", "菜单"), ("剪貼簿", "剪贴板"), ("檔案", "文件"), ("清單", "列表"),
        ("背景", "后台"), ("前景", "前台"), ("記憶體", "内存"), ("擴充功能", "扩展功能"),
        ("整合", "集成"), ("跳出", "弹出"), ("重新整理", "刷新"), ("讀取中", "加载中"),
        ("檢視", "查看"), ("欄位", "字段"), ("辨識", "识别"), ("即時", "实时"),
        (" QR Code ", "二维码"), (" QR Code", "二维码"), ("QR Code ", "二维码"), ("QR Code", "二维码"),
        // 網路與連線 / Network and connection
        ("區域網路", "局域网"), ("區網", "局域网"), ("行動網路", "移动网络"), ("網路", "网络"),
        ("伺服器", "服务器"), ("傳輸協定", "传输协议"), ("協定", "协议"), ("位址", "地址"),
        ("埠號", "端口"), ("連線", "连接"), ("逾時", "超时"), ("回應", "响应"), ("遠端", "远程"),
        ("佈建", "配置"), ("透過", "通过"),
        // 帳號與設定 / Account and settings
        ("帳號", "账号"), ("預設值", "默认值"), ("預設", "默认"), ("設定", "设置"),
        ("使用者", "用户"), ("登出", "退出登录"), ("儲存", "保存"), ("存取", "访问"),
        ("支援", "支持"), ("資料", "数据"), ("資訊", "信息"), ("取得", "获取"), ("執行", "运行"),
        // 通話與訊息 / Calls and messages
        ("聯絡人", "联系人"), ("訊息", "消息"), ("傳送", "发送"), ("送出", "发送"), ("重送", "重发"),
        ("紀錄", "记录"), ("擴音", "免提"), ("響鈴", "振铃"), ("閒置", "空闲"), ("燈號", "指示灯"),
        ("轉接", "转接"), ("非作用中", "非活动"), ("作用中", "活动中"),
        // 標點 / Punctuation
        ("「", "“"), ("」", "”"), ("『", "‘"), ("』", "’"),
    ].sorted { $0.0.count > $1.0.count }

    private static let lock = NSLock()
    private static var cache: [String: String] = [:]

    /// 繁體 → 簡體（有快取）/ Traditional → Simplified (cached)
    static func convert(_ text: String) -> String {
        lock.lock()
        if let hit = cache[text] { lock.unlock(); return hit }
        lock.unlock()

        let result = uncachedConvert(text)

        lock.lock()
        if cache.count > 4000 { cache.removeAll() }   // 避免含變數的字串無限增長 / bound strings with variables
        cache[text] = result
        lock.unlock()
        return result
    }

    private static func uncachedConvert(_ text: String) -> String {
        if let whole = wholeStrings[text] { return whole }
        var s = text
        for (tw, cn) in terms where s.contains(tw) {
            s = s.replacingOccurrences(of: tw, with: cn)
        }
        // ICU 繁簡轉換；系統不支援時保留原文 / ICU conversion; keep the text if unavailable
        return s.applyingTransform(StringTransform("Hant-Hans"), reverse: false) ?? s
    }
}
