import Foundation

// MARK: - 项目定义（含授权私钥与 GitHub Token，仅保存在本机）

struct ProjectDef: Codable, Identifiable, Hashable {
    var appName: String
    var slug: String
    var cardPrefix: String
    var repoOwner: String
    var repoName: String
    var repoBranch: String
    var reportTopic: String
    var reportHmacKey: String
    var privB64: String
    var pubB64: String
    var token: String

    var id: String { key }
    var key: String { "\(slug)@\(repoBranch)" }
    var repoFull: String { "\(repoOwner)/\(repoName)" }

    enum CodingKeys: String, CodingKey {
        case appName, slug, cardPrefix, repoOwner, repoName, repoBranch
        case reportTopic, reportHmacKey, privB64, pubB64, token
    }

    init(appName: String, slug: String, cardPrefix: String, repoOwner: String, repoName: String,
         repoBranch: String, reportTopic: String, reportHmacKey: String,
         privB64: String, pubB64: String, token: String) {
        self.appName = appName
        self.slug = slug
        self.cardPrefix = cardPrefix
        self.repoOwner = repoOwner
        self.repoName = repoName
        self.repoBranch = repoBranch
        self.reportTopic = reportTopic
        self.reportHmacKey = reportHmacKey
        self.privB64 = privB64
        self.pubB64 = pubB64
        self.token = token
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        appName = (try? c.decode(String.self, forKey: .appName)) ?? ""
        slug = (try? c.decode(String.self, forKey: .slug)) ?? ""
        cardPrefix = (try? c.decode(String.self, forKey: .cardPrefix)) ?? ""
        repoOwner = (try? c.decode(String.self, forKey: .repoOwner)) ?? ""
        repoName = (try? c.decode(String.self, forKey: .repoName)) ?? ""
        let br = (try? c.decode(String.self, forKey: .repoBranch)) ?? ""
        repoBranch = br.isEmpty ? "main" : br
        reportTopic = (try? c.decode(String.self, forKey: .reportTopic)) ?? ""
        reportHmacKey = (try? c.decode(String.self, forKey: .reportHmacKey)) ?? ""
        privB64 = (try? c.decode(String.self, forKey: .privB64)) ?? ""
        pubB64 = (try? c.decode(String.self, forKey: .pubB64)) ?? ""
        token = (try? c.decode(String.self, forKey: .token)) ?? ""
    }
}

// MARK: - 卡密 / 设备记录（字段与电脑端 admin-state.json 保持兼容）

struct AdminCard: Codable, Identifiable, Hashable {
    var id: String
    var minutes: Int = 0
    var device: String = ""
    var issued: Int64 = 0
    var raw: String = ""
    var note: String = ""
    var bind: String = ""
    var revoke: Bool = false
    var createdAt: Int64 = 0
    var activatedAt: Int64 = 0
    var expireAt: Int64 = 0
    var reportAt: Int64 = 0
    var remote: Bool = false

    enum CodingKeys: String, CodingKey {
        case id, minutes, device, issued, raw, note, bind, revoke, createdAt
        case activatedAt, expireAt, reportAt, remote
    }

    init(id: String, minutes: Int = 0, device: String = "", issued: Int64 = 0, raw: String = "",
         note: String = "", bind: String = "", revoke: Bool = false, createdAt: Int64 = 0,
         activatedAt: Int64 = 0, expireAt: Int64 = 0, reportAt: Int64 = 0, remote: Bool = false) {
        self.id = id
        self.minutes = minutes
        self.device = device
        self.issued = issued
        self.raw = raw
        self.note = note
        self.bind = bind
        self.revoke = revoke
        self.createdAt = createdAt
        self.activatedAt = activatedAt
        self.expireAt = expireAt
        self.reportAt = reportAt
        self.remote = remote
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = ((try? c.decode(String.self, forKey: .id)) ?? "").uppercased()
        minutes = (try? c.decode(Int.self, forKey: .minutes)) ?? 0
        device = (try? c.decode(String.self, forKey: .device)) ?? ""
        issued = (try? c.decode(Int64.self, forKey: .issued)) ?? 0
        raw = (try? c.decode(String.self, forKey: .raw)) ?? ""
        note = (try? c.decode(String.self, forKey: .note)) ?? ""
        bind = ((try? c.decode(String.self, forKey: .bind)) ?? "").uppercased()
        revoke = (try? c.decode(Bool.self, forKey: .revoke)) ?? false
        createdAt = (try? c.decode(Int64.self, forKey: .createdAt)) ?? 0
        activatedAt = (try? c.decode(Int64.self, forKey: .activatedAt)) ?? 0
        expireAt = (try? c.decode(Int64.self, forKey: .expireAt)) ?? 0
        reportAt = (try? c.decode(Int64.self, forKey: .reportAt)) ?? 0
        remote = (try? c.decode(Bool.self, forKey: .remote)) ?? false
    }
}

struct AdminDevice: Codable, Identifiable, Hashable {
    var code: String
    var exp: Int64 = 0
    var ban: Bool = false
    var activatedAt: Int64 = 0
    var note: String = ""
    var updatedAt: Int64 = 0
    var fromReport: Bool = false
    var fromFree: Bool = false
    var remote: Bool = false

    var id: String { code }

    enum CodingKeys: String, CodingKey {
        case code, exp, ban, activatedAt, note, updatedAt, fromReport, fromFree, remote
    }

    init(code: String, exp: Int64 = 0, ban: Bool = false, activatedAt: Int64 = 0, note: String = "",
         updatedAt: Int64 = 0, fromReport: Bool = false, fromFree: Bool = false, remote: Bool = false) {
        self.code = code
        self.exp = exp
        self.ban = ban
        self.activatedAt = activatedAt
        self.note = note
        self.updatedAt = updatedAt
        self.fromReport = fromReport
        self.fromFree = fromFree
        self.remote = remote
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        code = ((try? c.decode(String.self, forKey: .code)) ?? "").uppercased()
        exp = (try? c.decode(Int64.self, forKey: .exp)) ?? 0
        ban = (try? c.decode(Bool.self, forKey: .ban)) ?? false
        activatedAt = (try? c.decode(Int64.self, forKey: .activatedAt)) ?? 0
        note = (try? c.decode(String.self, forKey: .note)) ?? ""
        updatedAt = (try? c.decode(Int64.self, forKey: .updatedAt)) ?? 0
        fromReport = (try? c.decode(Bool.self, forKey: .fromReport)) ?? false
        fromFree = (try? c.decode(Bool.self, forKey: .fromFree)) ?? false
        remote = (try? c.decode(Bool.self, forKey: .remote)) ?? false
    }
}

// MARK: - 单个项目的运营状态

struct ProjectState: Codable {
    var cards: [AdminCard] = []
    var devices: [AdminDevice] = []
    var free: Bool = false
    var trialMin: Int = 0
    /// 有尚未发布到 GitHub 的本地改动
    var dirty: Bool = false
    var lastPullAt: Int64 = 0
    var lastPublishAt: Int64 = 0
    /// 仅卡密设备（未登记设备直授）的备注，按设备码保存；只保存在本机管理台，不写入授权清单
    var deviceNotes: [String: String] = [:]

    enum CodingKeys: String, CodingKey {
        case cards, devices, free, trialMin, dirty, lastPullAt, lastPublishAt, deviceNotes
    }

    init(cards: [AdminCard] = [], devices: [AdminDevice] = [], free: Bool = false, trialMin: Int = 0,
         dirty: Bool = false, lastPullAt: Int64 = 0, lastPublishAt: Int64 = 0,
         deviceNotes: [String: String] = [:]) {
        self.cards = cards
        self.devices = devices
        self.free = free
        self.trialMin = trialMin
        self.dirty = dirty
        self.lastPullAt = lastPullAt
        self.lastPublishAt = lastPublishAt
        self.deviceNotes = deviceNotes
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        cards = (try? c.decode([AdminCard].self, forKey: .cards)) ?? []
        devices = (try? c.decode([AdminDevice].self, forKey: .devices)) ?? []
        free = (try? c.decode(Bool.self, forKey: .free)) ?? false
        trialMin = (try? c.decode(Int.self, forKey: .trialMin)) ?? 0
        dirty = (try? c.decode(Bool.self, forKey: .dirty)) ?? false
        lastPullAt = (try? c.decode(Int64.self, forKey: .lastPullAt)) ?? 0
        lastPublishAt = (try? c.decode(Int64.self, forKey: .lastPublishAt)) ?? 0
        deviceNotes = (try? c.decode([String: String].self, forKey: .deviceNotes)) ?? [:]
    }
}

// MARK: - 配置文件解析（兼容「配置文本」与单项目备份）

struct ConfigProjectImport: Decodable {
    var appName: String?
    var slug: String?
    var cardPrefix: String?
    var repoOwner: String?
    var repoName: String?
    var repoBranch: String?
    var reportTopic: String?
    var reportHmacKey: String?
    var privB64: String?
    var pubB64: String?
    var token: String?
    var cards: [AdminCard]?
    var devices: [AdminDevice]?
    var free: Bool?
    var trialMin: Int?
    var deviceNotes: [String: String]?
}

struct ConfigFileImport: Decodable {
    var app: String?
    var active: String?
    var projects: [ConfigProjectImport]?
    var privB64: String?
    var pubB64: String?
    var cards: [AdminCard]?
    var devices: [AdminDevice]?
    var settings: ConfigSettingsImport?
    var deviceNotes: [String: String]?
}

struct ConfigSettingsImport: Decodable {
    var owner: String?
    var repo: String?
    var branch: String?
    var token: String?
    var free: Bool?
    var trialMin: Int?
}

// MARK: - 设备列表合并视图（设备直授 + 已激活卡密）

struct DeviceRow: Identifiable {
    let code: String
    var dev: AdminDevice?
    var cards: [AdminCard] = []
    var liveCard: AdminCard?
    var card: AdminCard?
    var devExp: Int64 = 0
    var cardExp: Int64 = 0
    var effectiveExp: Int64 = 0
    var registeredAt: Int64 = 0
    /// 设备备注：设备直授取 dev.note；仅卡密设备取本机保存的 deviceNotes
    var note: String = ""
    var id: String { code }
}

// MARK: - 卡密状态 / 工具

enum CardStatus {
    case unused, active, expired, revoked, remoteRecord

    var title: String {
        switch self {
        case .unused: return "未激活"
        case .active: return "使用中"
        case .expired: return "已到期"
        case .revoked: return "已作废"
        case .remoteRecord: return "远端记录"
        }
    }
}

enum AdminFmt {
    static func typeName(_ min: Int) -> String {
        if min <= 0 { return "类型未记录" }
        if min == 60 { return "试用 1 小时" }
        if min == 1440 { return "天卡" }
        if min == 10080 { return "周卡" }
        if min == 43200 { return "月卡" }
        if min % 1440 == 0 { return "\(min / 1440) 天卡" }
        if min % 60 == 0 { return "\(min / 60) 小时卡" }
        return "\(min) 分钟卡"
    }

    static func deltaName(_ min: Int) -> String {
        if min % 43200 == 0 && min > 0 { return "\(min / 43200) 个月" }
        if min % 10080 == 0 && min > 0 { return "\(min / 10080) 周" }
        if min % 1440 == 0 && min > 0 { return "\(min / 1440) 天" }
        if min % 60 == 0 && min > 0 { return "\(min / 60) 小时" }
        return "\(min) 分钟"
    }

    static func trialName(_ min: Int) -> String {
        if min <= 0 { return "关闭" }
        if min % 1440 == 0 { return "\(min / 1440) 天" }
        if min % 60 == 0 { return "\(min / 60) 小时" }
        return "\(min) 分钟"
    }

    static func time(_ ms: Int64) -> String {
        if ms <= 0 { return "-" }
        let date = Date(timeIntervalSince1970: Double(ms) / 1000.0)
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "yyyy-MM-dd HH:mm"
        return f.string(from: date)
    }

    static func remain(_ ms: Int64) -> String {
        if ms <= 0 { return "0 秒" }
        let s = ms / 1000
        let d = s / 86400
        let h = (s % 86400) / 3600
        let m = (s % 3600) / 60
        if d > 0 { return "\(d) 天 \(h) 小时" }
        if h > 0 { return "\(h) 小时 \(m) 分" }
        return "\(m) 分"
    }

    static func nowMs() -> Int64 {
        Int64(Date().timeIntervalSince1970 * 1000)
    }

    static func validDevice(_ raw: String) -> Bool {
        let s = raw.uppercased()
        guard s.count == 8 else { return false }
        for ch in s.unicodeScalars {
            let v = ch.value
            guard (v >= 65 && v <= 90) || (v >= 50 && v <= 57) else { return false }
            if v == 73 || v == 79 || v == 48 || v == 49 { return false } // I O 0 1
        }
        return true
    }
}
