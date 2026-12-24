import Foundation
import Observation
import CryptoKit

struct OpResult {
    let ok: Bool
    let message: String
    static func ok(_ m: String) -> OpResult { OpResult(ok: true, message: m) }
    static func fail(_ m: String) -> OpResult { OpResult(ok: false, message: m) }
}

enum GrantMode {
    case minutes
    case datetime
}

/// 授权管理台数据仓库：多项目管理、卡密签发、设备授权、清单签名发布、上报合并、配置/备份导入导出
@MainActor
@Observable
final class AdminStore {
    static let shared = AdminStore()
    static let maxCardMinutes = 60 * 24 * 366 * 10

    var projects: [ProjectDef] = []
    var states: [String: ProjectState] = [:]
    var activeKey: String?

    /// 正在签名发布的项目 key（工具栏按钮显示进度）
    var publishingKeys: Set<String> = []
    /// 改动后等待 30 秒自动发布的 key
    var autoPublishKeys: Set<String> = []
    /// 自动发布失败信息（按项目 key）
    var autoPublishErrors: [String: String] = [:]
    @ObservationIgnored private var autoPublishTasks: [String: Task<Void, Never>] = [:]

    @ObservationIgnored private var loaded = false

    private struct Persisted: Codable {
        var version: Int = 1
        var activeKey: String?
        var projects: [ProjectDef] = []
        var states: [String: ProjectState] = [:]
    }

    private var fileURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        let dir = base.appendingPathComponent("AuthAdmin", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("data.json")
    }

    // MARK: - 基础读取

    func bootstrap() {
        guard !loaded else { return }
        loaded = true
        if let data = try? Data(contentsOf: fileURL),
           let p = try? JSONDecoder().decode(Persisted.self, from: data), !p.projects.isEmpty {
            projects = p.projects
            states = p.states
            activeKey = p.activeKey.flatMap { k in p.projects.contains(where: { $0.key == k }) ? k : nil } ?? p.projects.first?.key
            for d in projects where states[d.key] == nil { states[d.key] = ProjectState() }
            return
        }
        // 若构建时内置了配置文件（AdminConfig.json），首次启动自动导入
        if let url = Bundle.main.url(forResource: "AdminConfig", withExtension: "json"),
           let data = try? Data(contentsOf: url) {
            _ = try? importConfig(data: data)
        }
    }

    func persistNow() {
        guard loaded else { return }
        let p = Persisted(version: 1, activeKey: activeKey, projects: projects, states: states)
        let enc = JSONEncoder()
        enc.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        if let data = try? enc.encode(p) {
            try? data.write(to: fileURL, options: .atomic)
        }
    }

    func def(for key: String) -> ProjectDef? {
        projects.first(where: { $0.key == key })
    }

    func state(for key: String) -> ProjectState {
        states[key] ?? ProjectState()
    }

    var activeDef: ProjectDef? {
        guard let k = activeKey else { return projects.first }
        return def(for: k) ?? projects.first
    }

    var activeState: ProjectState {
        guard let k = activeKey else { return ProjectState() }
        return state(for: k)
    }

    func selectProject(_ key: String) {
        guard projects.contains(where: { $0.key == key }) else { return }
        activeKey = key
        persistNow()
    }

    private func mutateState(_ key: String, markDirty: Bool = false, _ body: (inout ProjectState) -> Void) {
        var st = states[key] ?? ProjectState()
        body(&st)
        if markDirty { st.dirty = true }
        states[key] = st
    }

    /// 卡密 / 设备操作后调用：dict 下标写入在某些情况下不会触发 @Observable，统一整体回写一次
    private func touchState() {
        states = states
    }

    // MARK: - 改动后 30 秒自动签名发布

    func autoPublishError(for key: String) -> String? {
        autoPublishErrors[key]
    }

    /// 每次改动保存后调用：重新计时 30 秒，到期自动签名并发布到 GitHub（同一项目多次改动只发布一次）
    private func scheduleAutoPublish(key: String) {
        autoPublishTasks[key]?.cancel()
        autoPublishErrors.removeValue(forKey: key)
        autoPublishKeys.insert(key)
        autoPublishTasks[key] = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 30_000_000_000)
            guard !Task.isCancelled else { return }
            guard let self else { return }
            self.autoPublishTasks[key] = nil
            guard let st = self.states[key], st.dirty else {
                self.autoPublishKeys.remove(key)
                return
            }
            guard let def = self.def(for: key),
                  !def.token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                self.autoPublishKeys.remove(key)
                self.autoPublishErrors[key] = "未配置 GitHub Token，改动已保存在本机，但未自动发布"
                return
            }
            let r = await self.publish(key: key)
            self.autoPublishKeys.remove(key)
            if r.ok {
                self.autoPublishErrors.removeValue(forKey: key)
            } else {
                self.autoPublishErrors[key] = r.message
            }
        }
    }

    func privateKey(for def: ProjectDef) -> P256.Signing.PrivateKey? {
        AdminCrypto.importPrivateKey(privB64: def.privB64, expectedPubB64: def.pubB64.isEmpty ? nil : def.pubB64)
    }

    private func cleanToken(_ raw: String) -> String {
        var t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        for prefix in ["Bearer ", "bearer ", "token ", "Token "] where t.hasPrefix(prefix) {
            t = String(t.dropFirst(prefix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return t
    }

    // MARK: - 配置导入 / 导出

    private func extractJSONData(_ text: String) throws -> Data {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.isEmpty { throw AdminError("内容为空，请先粘贴配置文本") }
        if !t.hasPrefix("{") {
            // 兼容整段 Base64（含 URL-safe）
            let compact = t.components(separatedBy: .whitespacesAndNewlines).joined()
                .replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
            if let d = Data(base64Encoded: compact), let s = String(data: d, encoding: .utf8), s.contains("{") {
                return try extractJSONData(s)
            }
        }
        if let r = t.range(of: "{") {
            let sub = String(t[r.lowerBound...])
            if let d = sub.data(using: .utf8), (try? JSONSerialization.jsonObject(with: d)) != nil { return d }
            if let last = sub.lastIndex(of: "}") {
                let sub2 = String(sub[...last])
                if let d = sub2.data(using: .utf8), (try? JSONSerialization.jsonObject(with: d)) != nil { return d }
            }
        }
        throw AdminError("内容不是有效的配置 JSON（请确认复制完整）")
    }

    @discardableResult
    func importConfigText(_ text: String) throws -> String {
        let data = try extractJSONData(text)
        return try importConfig(data: data)
    }

    @discardableResult
    func importConfig(data: Data) throws -> String {
        guard let obj = try? JSONSerialization.jsonObject(with: data),
              let root = obj as? [String: Any] else {
            throw AdminError("配置格式不正确")
        }
        let decoder = JSONDecoder()
        // 单项目备份（电脑端导出）
        if root["projects"] == nil, root["privB64"] != nil {
            let backup = try decoder.decode(ConfigFileImport.self, from: data)
            guard !projects.isEmpty else {
                throw AdminError("这是单个项目的备份文件，请先导入完整配置（含 projects 列表）后再导入项目备份")
            }
            let targetKey = activeKey ?? projects[0].key
            return try applyBackup(backup, to: targetKey)
        }
        let cfg = try decoder.decode(ConfigFileImport.self, from: data)
        guard let list = cfg.projects, !list.isEmpty else {
            throw AdminError("配置里没有项目（缺少 projects 字段）")
        }
        var added = 0
        var updated = 0
        for item in list {
            let repoName = (item.repoName ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let owner = (item.repoOwner ?? "").isEmpty ? "pdx6318" : (item.repoOwner ?? "pdx6318")
            let branch = ((item.repoBranch ?? "").isEmpty ? "main" : (item.repoBranch ?? "main")).trimmingCharacters(in: .whitespacesAndNewlines)
            let brandSlug = repoName.replacingOccurrences(of: "-auth", with: "")
            let slug = (item.slug ?? "").isEmpty ? "\(brandSlug)-\(branch)" : (item.slug ?? "\(brandSlug)-\(branch)")
            var def = ProjectDef(
                appName: (item.appName ?? "").isEmpty ? slug : (item.appName ?? slug),
                slug: slug,
                cardPrefix: (item.cardPrefix ?? "").trimmingCharacters(in: .whitespacesAndNewlines).uppercased(),
                repoOwner: owner,
                repoName: repoName,
                repoBranch: branch,
                reportTopic: item.reportTopic ?? "",
                reportHmacKey: item.reportHmacKey ?? "",
                privB64: item.privB64 ?? "",
                pubB64: item.pubB64 ?? "",
                token: cleanToken(item.token ?? "")
            )
            if !def.privB64.isEmpty {
                guard let pk = AdminCrypto.importPrivateKey(privB64: def.privB64, expectedPubB64: def.pubB64.isEmpty ? nil : def.pubB64) else {
                    throw AdminError("项目「\(def.appName)」的私钥与公钥不匹配或无法解析，请检查配置是否完整")
                }
                if def.pubB64.isEmpty { def.pubB64 = AdminCrypto.spkiB64(for: pk.publicKey) }
            }
            if let idx = projects.firstIndex(where: { $0.key == def.key }) {
                projects[idx] = def
                updated += 1
            } else {
                projects.append(def)
                added += 1
            }
            if states[def.key] == nil {
                var st = ProjectState()
                st.cards = item.cards ?? []
                st.devices = item.devices ?? []
                st.free = item.free ?? false
                st.trialMin = max(0, item.trialMin ?? 0)
                st.deviceNotes = item.deviceNotes ?? [:]
                states[def.key] = st
            }
        }
        if let a = cfg.active, projects.contains(where: { $0.key == a }) {
            activeKey = a
        } else if activeKey == nil || !projects.contains(where: { $0.key == activeKey ?? "" }) {
            activeKey = projects.first?.key
        }
        loaded = true
        touchState()
        persistNow()
        return "配置导入成功：新增 \(added) 个项目" + (updated > 0 ? "、更新 \(updated) 个" : "") + "，共 \(projects.count) 个项目"
    }

    // MARK: 单项目备份（与电脑端 auth-admin 备份 JSON 互通）

    private struct BackupSettings: Codable {
        var owner: String
        var repo: String
        var branch: String
        var free: Bool
        var trialMin: Int
    }

    private struct ProjectBackup: Codable {
        var app = "qianggou-auth-admin"
        var version = 4
        var exportedAt: Int64
        var privB64: String
        var pubB64: String
        var token: String
        var cards: [AdminCard]
        var devices: [AdminDevice]
        var settings: BackupSettings
        var appName: String
        var cardPrefix: String
        var reportTopic: String
        var reportHmacKey: String
        var deviceNotes: [String: String]? = nil
    }

    func exportBackupText(key: String) -> String? {
        guard let def = def(for: key) else { return nil }
        let st = state(for: key)
        let b = ProjectBackup(
            exportedAt: AdminFmt.nowMs(),
            privB64: def.privB64, pubB64: def.pubB64, token: def.token,
            cards: st.cards, devices: st.devices,
            settings: BackupSettings(owner: def.repoOwner, repo: def.repoName, branch: def.repoBranch, free: st.free, trialMin: st.trialMin),
            appName: def.appName, cardPrefix: def.cardPrefix,
            reportTopic: def.reportTopic, reportHmacKey: def.reportHmacKey,
            deviceNotes: st.deviceNotes
        )
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        guard let data = try? enc.encode(b) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    @discardableResult
    func importBackupText(_ text: String, key: String) throws -> String {
        let data = try extractJSONData(text)
        if let obj = try? JSONSerialization.jsonObject(with: data),
           let root = obj as? [String: Any], root["projects"] != nil {
            return try importConfig(data: data)
        }
        let backup = try JSONDecoder().decode(ConfigFileImport.self, from: data)
        guard backup.privB64 != nil || backup.cards != nil || backup.devices != nil else {
            throw AdminError("备份内容无法识别（缺少 privB64 / cards / devices）")
        }
        return try applyBackup(backup, to: key)
    }

    private func applyBackup(_ b: ConfigFileImport, to key: String) throws -> String {
        guard let localDef = def(for: key) else { throw AdminError("请先选择项目") }
        var def = localDef
        var st = state(for: key)
        if let priv = b.privB64, !priv.isEmpty {
            let pub = b.pubB64 ?? ""
            guard let pk = AdminCrypto.importPrivateKey(privB64: priv, expectedPubB64: pub.isEmpty ? nil : pub) else {
                throw AdminError("备份中的私钥无效或与公钥不匹配，请检查备份是否完整")
            }
            def.privB64 = priv.components(separatedBy: .whitespacesAndNewlines).joined()
            def.pubB64 = AdminCrypto.spkiB64(for: pk.publicKey)
        }
        if let s = b.settings {
            if let o = s.owner, !o.isEmpty { def.repoOwner = o }
            if let r = s.repo, !r.isEmpty { def.repoName = r }
            if let br = s.branch, !br.isEmpty { def.repoBranch = br }
            if let t = s.token, !t.isEmpty { def.token = cleanToken(t) }
            st.free = s.free ?? st.free
            if let tm = s.trialMin { st.trialMin = max(0, tm) }
        }
        if let cards = b.cards { st.cards = cards }
        if let devices = b.devices { st.devices = devices }
        if let notes = b.deviceNotes { st.deviceNotes = notes }
        st.dirty = true
        guard let idx = projects.firstIndex(where: { $0.key == key }) else { throw AdminError("项目不存在") }
        let oldKey = key
        projects[idx] = def
        if def.key != oldKey {
            states.removeValue(forKey: oldKey)
            if activeKey == oldKey { activeKey = def.key }
        }
        states[def.key] = st
        touchState()
        persistNow()
        scheduleAutoPublish(key: def.key)
        return "备份导入成功：已恢复私钥、\(def.token.isEmpty ? "" : "GitHub Token、")\(st.cards.count) 条卡密记录、\(st.devices.count) 台设备，运营开关（\(st.free ? "免费模式" : "收费模式") / 新用户试用 \(AdminFmt.trialName(st.trialMin))）。"
    }

    // MARK: 全部配置导出（迁移到新手机）

    private struct ConfigExportProject: Codable {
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
        var cards: [AdminCard]
        var devices: [AdminDevice]
        var free: Bool
        var trialMin: Int
        var deviceNotes: [String: String]? = nil
    }

    private struct ConfigExport: Codable {
        var app = "auth-admin-ios-config"
        var version = 1
        var active: String
        var projects: [ConfigExportProject]
    }

    func exportConfigText() -> String {
        let list: [ConfigExportProject] = projects.map { d in
            let s = state(for: d.key)
            return ConfigExportProject(
                appName: d.appName, slug: d.slug, cardPrefix: d.cardPrefix,
                repoOwner: d.repoOwner, repoName: d.repoName, repoBranch: d.repoBranch,
                reportTopic: d.reportTopic, reportHmacKey: d.reportHmacKey,
                privB64: d.privB64, pubB64: d.pubB64, token: d.token,
                cards: s.cards, devices: s.devices, free: s.free, trialMin: s.trialMin,
                deviceNotes: s.deviceNotes
            )
        }
        let cfg = ConfigExport(active: activeKey ?? projects.first?.key ?? "", projects: list)
        let enc = JSONEncoder()
        enc.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        guard let data = try? enc.encode(cfg), let text = String(data: data, encoding: .utf8) else { return "{}" }
        return text
    }

    // MARK: - 卡密

    func issueCards(key: String, minutes: Int, count: Int, device: String, note: String) throws -> [AdminCard] {
        guard let def = def(for: key) else { throw AdminError("项目不存在") }
        guard let pk = privateKey(for: def) else { throw AdminError("授权私钥缺失或与公钥不匹配，请重新导入配置") }
        guard minutes >= 1, minutes <= Self.maxCardMinutes else {
            throw AdminError("时长不正确（需为 1 ~ \(Self.maxCardMinutes) 分钟）")
        }
        let cnt = max(1, min(50, count))
        let dev = device.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        if !dev.isEmpty && !AdminFmt.validDevice(dev) {
            throw AdminError("设备码应为 8 位大写字母/数字（不含 I O 0 1）")
        }
        let prefix = def.cardPrefix.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard prefix.count == 3 else { throw AdminError("卡密前缀配置不正确（应为 3 位，如 QG1）") }
        let nowSec = Int64(Date().timeIntervalSince1970)
        let nowMs = AdminFmt.nowMs()
        var created: [AdminCard] = []
        var existing = Set(state(for: key).cards.map { $0.id })
        for _ in 0..<cnt {
            let id = AdminCrypto.randCardId(existing: existing)
            existing.insert(id)
            let devPart = dev.isEmpty ? "0" : dev
            let msg = "\(prefix).\(id).\(minutes).\(devPart).\(nowSec)"
            guard let sig = AdminCrypto.sign(msg, key: pk) else { throw AdminError("卡密签名失败") }
            created.append(AdminCard(id: id, minutes: minutes, device: dev, issued: nowSec,
                                     raw: msg + "." + sig, note: note, bind: "", revoke: false, createdAt: nowMs))
        }
        mutateState(key, markDirty: true) { st in
            st.cards.insert(contentsOf: created, at: 0)
        }
        persistNow()
        scheduleAutoPublish(key: key)
        return created
    }

    func updateCard(key: String, id: String, _ body: (inout AdminCard) -> Void) {
        mutateState(key, markDirty: true) { st in
            guard let idx = st.cards.firstIndex(where: { $0.id == id }) else { return }
            body(&st.cards[idx])
        }
        persistNow()
        scheduleAutoPublish(key: key)
    }

    func deleteCards(key: String, ids: Set<String>) {
        guard !ids.isEmpty else { return }
        mutateState(key, markDirty: true) { st in
            st.cards.removeAll { ids.contains($0.id) }
        }
        persistNow()
        scheduleAutoPublish(key: key)
    }

    func batchCardTime(key: String, ids: [String], deltaMinutes: Int, sign: Int) -> String {
        let now = AdminFmt.nowMs()
        let deltaMs = Int64(deltaMinutes) * 60000 * Int64(sign)
        var actCnt = 0, minCnt = 0
        mutateState(key, markDirty: true) { st in
            for id in ids {
                guard let idx = st.cards.firstIndex(where: { $0.id == id }) else { continue }
                var c = st.cards[idx]
                let exp = c.expireAt, act = c.activatedAt
                if exp > 0 || act > 0 {
                    var base = exp > 0 ? exp : act
                    if sign > 0 && base < now { base = now }
                    var ne = base + deltaMs
                    if sign > 0 && exp > 0 && exp < now { ne = now + deltaMs }
                    if ne < 0 { ne = 0 }
                    c.expireAt = ne
                    if act == 0 { c.activatedAt = now }
                    actCnt += 1
                } else {
                    var nm = c.minutes + deltaMinutes * sign
                    if nm < 1 { nm = 1 }
                    c.minutes = nm
                    minCnt += 1
                }
                st.cards[idx] = c
            }
        }
        persistNow()
        scheduleAutoPublish(key: key)
        return "已为 \(ids.count) 张选中卡密\(sign > 0 ? "增加" : "减少") \(AdminFmt.deltaName(deltaMinutes))：已激活改到期时间 \(actCnt) 张，未激活改激活时长 \(minCnt) 张。改动已保存，发布后生效。"
    }

    func batchCardRevoke(key: String, ids: [String], revoke: Bool) {
        mutateState(key, markDirty: true) { st in
            for id in ids {
                if let idx = st.cards.firstIndex(where: { $0.id == id }) {
                    st.cards[idx].revoke = revoke
                }
            }
        }
        persistNow()
        scheduleAutoPublish(key: key)
    }

    // MARK: - 设备直授

    func saveDeviceGrant(key: String, code rawCode: String, mode: GrantMode, minutes: Int, expireAt: Int64, note: String) throws -> String {
        let code = rawCode.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard AdminFmt.validDevice(code) else {
            throw AdminError("设备码应为 8 位大写字母/数字（不含 I O 0 1）")
        }
        let now = AdminFmt.nowMs()
        let existing = state(for: key).devices.first(where: { $0.code == code })
        var exp: Int64 = 0
        if mode == .datetime {
            guard expireAt > now else { throw AdminError("到期时间必须晚于现在") }
            exp = expireAt
        } else {
            guard minutes >= 1 else { throw AdminError("请填写正确的时长") }
            let base = (existing != nil && (existing?.exp ?? 0) > now) ? (existing?.exp ?? now) : now
            exp = base + Int64(minutes) * 60000
        }
        mutateState(key, markDirty: true) { st in
            if let idx = st.devices.firstIndex(where: { $0.code == code }) {
                st.devices[idx].exp = exp
                st.devices[idx].ban = false
                // 续期 / 调整授权时若未填写备注，保留之前改过的备注不变（要清除备注请用「改备注」留空保存）
                let keep = note.isEmpty
                    ? (!st.devices[idx].note.isEmpty ? st.devices[idx].note : (st.deviceNotes[code] ?? ""))
                    : note
                st.devices[idx].note = keep
                st.devices[idx].updatedAt = now
            } else {
                // 仅卡密设备转为设备直授时，沿用之前在本机保存的备注
                let inherited = note.isEmpty ? (st.deviceNotes[code] ?? "") : note
                st.devices.insert(AdminDevice(code: code, exp: exp, ban: false, activatedAt: now, note: inherited, updatedAt: now), at: 0)
            }
            st.deviceNotes.removeValue(forKey: code)
        }
        persistNow()
        scheduleAutoPublish(key: key)
        return "已保存：\(code) 授权至 \(AdminFmt.time(exp))（发布到 GitHub 后生效）"
    }

    func toggleDeviceBan(key: String, code: String) {
        mutateState(key, markDirty: true) { st in
            if let idx = st.devices.firstIndex(where: { $0.code == code }) {
                st.devices[idx].ban.toggle()
                st.devices[idx].updatedAt = AdminFmt.nowMs()
            }
        }
        persistNow()
        scheduleAutoPublish(key: key)
    }

    func deleteDevice(key: String, code: String) {
        mutateState(key, markDirty: true) { st in
            // 删除设备直授记录后若该设备还有已激活卡密，保留备注供设备列表继续显示
            if let d = st.devices.first(where: { $0.code == code }), !d.note.isEmpty {
                st.deviceNotes[code] = d.note
            }
            st.devices.removeAll { $0.code == code }
        }
        persistNow()
        scheduleAutoPublish(key: key)
    }

    // MARK: - 设备备注（独立编辑，不影响授权时长 / 状态）

    /// 直接设置一台设备的备注名称：设备直授写入设备记录并随清单发布；
    /// 仅卡密设备（未设备直授）写入本机 deviceNotes，同样在设备列表显示与搜索。
    /// 留空即清除备注。不限制字符与长度，也不改到期时间 / 停用状态。
    @discardableResult
    func setDeviceNote(key: String, code rawCode: String, note: String) -> String {
        let code = rawCode.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard !code.isEmpty else { return "设备码为空" }
        let n = note.trimmingCharacters(in: .whitespacesAndNewlines)
        let now = AdminFmt.nowMs()
        let hasDev = state(for: key).devices.contains { $0.code == code }
        mutateState(key, markDirty: hasDev) { st in
            if let idx = st.devices.firstIndex(where: { $0.code == code }) {
                st.devices[idx].note = n
                st.devices[idx].updatedAt = now
                st.deviceNotes.removeValue(forKey: code)
            } else if n.isEmpty {
                st.deviceNotes.removeValue(forKey: code)
            } else {
                st.deviceNotes[code] = n
            }
        }
        touchState()
        persistNow()
        if hasDev { scheduleAutoPublish(key: key) }
        if n.isEmpty {
            return "已清除 \(code) 的备注" + (hasDev ? "（保存后自动发布）" : "")
        }
        return "已保存 \(code) 的备注：\(n)" + (hasDev ? "（发布后同步到清单）" : "（仅卡密设备，备注只保存在本机管理台）")
    }

    /// 批量给多台设备写入同一备注（留空即清除这些设备的备注）
    @discardableResult
    func batchSetDeviceNote(key: String, codes: [String], note: String) -> String {
        let n = note.trimmingCharacters(in: .whitespacesAndNewlines)
        let now = AdminFmt.nowMs()
        var touchedDev = 0
        var touchedCards = 0
        mutateState(key, markDirty: false) { st in
            for raw in codes {
                let code = raw.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
                guard !code.isEmpty else { continue }
                if let idx = st.devices.firstIndex(where: { $0.code == code }) {
                    st.devices[idx].note = n
                    st.devices[idx].updatedAt = now
                    st.deviceNotes.removeValue(forKey: code)
                    touchedDev += 1
                } else if n.isEmpty {
                    st.deviceNotes.removeValue(forKey: code)
                } else {
                    st.deviceNotes[code] = n
                    touchedCards += 1
                }
            }
            if touchedDev > 0 { st.dirty = true }
        }
        touchState()
        persistNow()
        if touchedDev > 0 { scheduleAutoPublish(key: key) }
        let total = touchedDev + touchedCards
        return n.isEmpty
            ? "已清除 \(total) 台设备的备注"
            : "已为 \(total) 台设备设置备注「\(n)」" + (touchedDev > 0 ? "（设备直授部分保存后自动发布）" : "（仅保存在本机管理台）")
    }

    func batchDeviceTime(key: String, codes: [String], deltaMinutes: Int, sign: Int) -> String {
        let now = AdminFmt.nowMs()
        let deltaMs = Int64(deltaMinutes) * 60000 * Int64(sign)
        mutateState(key, markDirty: true) { st in
            for code in codes {
                guard let idx = st.devices.firstIndex(where: { $0.code == code }) else { continue }
                var base = st.devices[idx].exp
                if sign > 0 && base < now { base = now }
                var ne = base + deltaMs
                if ne < 0 { ne = 0 }
                st.devices[idx].exp = ne
                st.devices[idx].updatedAt = now
            }
        }
        persistNow()
        scheduleAutoPublish(key: key)
        return "已为 \(codes.count) 台选中设备\(sign > 0 ? "增加" : "减少") \(AdminFmt.deltaName(deltaMinutes)) 授权时长，发布后生效。"
    }

    func batchDeviceBan(key: String, codes: [String], ban: Bool) {
        let now = AdminFmt.nowMs()
        mutateState(key, markDirty: true) { st in
            for code in codes {
                if let idx = st.devices.firstIndex(where: { $0.code == code }) {
                    st.devices[idx].ban = ban
                    st.devices[idx].updatedAt = now
                }
            }
        }
        persistNow()
        scheduleAutoPublish(key: key)
    }

    func batchDeviceDelete(key: String, codes: [String]) {
        let set = Set(codes)
        mutateState(key, markDirty: true) { st in
            st.devices.removeAll { set.contains($0.code) }
        }
        persistNow()
        scheduleAutoPublish(key: key)
    }

    /// 设备列表视图：设备直授 + 已激活卡密绑定的设备
    func deviceRows(key: String) -> [DeviceRow] {
        let st = state(for: key)
        var map: [String: DeviceRow] = [:]
        var order: [String] = []
        func entry(_ code: String) -> DeviceRow {
            if map[code] == nil {
                map[code] = DeviceRow(code: code)
                order.append(code)
            }
            return map[code]!
        }
        for d in st.devices where !d.code.isEmpty {
            let code = d.code.uppercased()
            var e = entry(code)
            e.dev = d
            map[code] = e
        }
        for c in st.cards {
            let code = (c.bind.isEmpty ? c.device : c.bind).uppercased()
            guard AdminFmt.validDevice(code) else { continue }
            guard c.activatedAt > 0 || c.expireAt > 0 else { continue }
            var e = entry(code)
            e.cards.append(c)
            map[code] = e
        }
        for code in order {
            guard var e = map[code] else { continue }
            let sorted = e.cards.sorted { $0.expireAt > $1.expireAt }
            e.liveCard = sorted.first(where: { !$0.revoke })
            e.card = e.liveCard ?? sorted.first
            e.devExp = e.dev?.exp ?? 0
            e.cardExp = e.card?.expireAt ?? 0
            e.effectiveExp = max(e.devExp, e.cardExp)
            var regs: [Int64] = []
            if let da = e.dev?.activatedAt, da > 0 { regs.append(da) }
            for c in e.cards where c.activatedAt > 0 { regs.append(c.activatedAt) }
            e.registeredAt = regs.min() ?? 0
            if let d = e.dev {
                e.note = d.note
            } else {
                e.note = st.deviceNotes[code] ?? ""
            }
            map[code] = e
        }
        let withDev = order.filter { map[$0]?.dev != nil }
        let cardOnly = order.filter { map[$0]?.dev == nil }
            .sorted { (map[$0]?.effectiveExp ?? 0) > (map[$1]?.effectiveExp ?? 0) }
        return (withDev + cardOnly).compactMap { map[$0] }
    }

    // MARK: - 授权清单

    func buildPayload(key: String) -> [String: Any] {
        let st = state(for: key)
        var payload: [String: Any] = [
            "v": 1,
            "updatedAt": AdminFmt.nowMs(),
            "free": st.free,
            "trialMin": max(0, st.trialMin)
        ]
        var devices: [String: Any] = [:]
        for d in st.devices where !d.code.isEmpty {
            devices[d.code.uppercased()] = ["exp": d.exp, "ban": d.ban, "note": d.note]
        }
        var cards: [String: Any] = [:]
        for c in st.cards where !c.id.isEmpty {
            var o: [String: Any] = ["bind": c.bind, "revoke": c.revoke, "note": c.note, "min": c.minutes]
            if c.activatedAt > 0 { o["act"] = c.activatedAt }
            if c.expireAt > 0 { o["exp"] = c.expireAt }
            cards[c.id] = o
        }
        payload["devices"] = devices
        payload["cards"] = cards
        return payload
    }

    func buildManifestText(key: String) throws -> String {
        guard let def = def(for: key) else { throw AdminError("项目不存在") }
        guard let pk = privateKey(for: def) else {
            throw AdminError("授权私钥缺失或与公钥不匹配，请重新导入配置")
        }
        let payload = buildPayload(key: key)
        guard let pData = try? JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys]),
              let pStr = String(data: pData, encoding: .utf8) else { throw AdminError("生成授权清单失败") }
        guard let sig = AdminCrypto.sign(pStr, key: pk) else { throw AdminError("授权清单签名失败") }
        let obj: [String: Any] = ["p": AdminCrypto.encodeB64Url(pData), "s": sig]
        guard let data = try? JSONSerialization.data(withJSONObject: obj, options: []),
              let text = String(data: data, encoding: .utf8) else { throw AdminError("生成授权清单失败") }
        return text
    }

    func verifyManifestText(_ text: String, def: ProjectDef) throws -> (payload: [String: Any], updatedAt: Int64) {
        guard let obj = try? JSONSerialization.jsonObject(with: Data(text.utf8)),
              let root = obj as? [String: Any],
              let p = root["p"] as? String, let s = root["s"] as? String else {
            throw AdminError("清单格式不正确（缺少 p / s 字段）")
        }
        guard let pData = AdminCrypto.decodeB64Url(p), let payloadStr = String(data: pData, encoding: .utf8) else {
            throw AdminError("清单 payload 解码失败")
        }
        var pubB64 = def.pubB64
        if pubB64.isEmpty, let pk = privateKey(for: def) {
            pubB64 = AdminCrypto.spkiB64(for: pk.publicKey)
        }
        guard let pub = AdminCrypto.publicKey(spkiB64: pubB64) else { throw AdminError("项目公钥无效") }
        guard AdminCrypto.verify(message: payloadStr, signatureB64Url: s, pub: pub) else {
            throw AdminError("签名校验失败（可能不是本工具私钥签发的清单，或镜像缓存了旧文件）")
        }
        guard let pObj = try? JSONSerialization.jsonObject(with: Data(payloadStr.utf8)),
              let payload = pObj as? [String: Any] else {
            throw AdminError("清单 payload 不是合法 JSON")
        }
        let at = (payload["updatedAt"] as? NSNumber)?.int64Value ?? 0
        return (payload, at)
    }

    private func jBool(_ v: Any?) -> Bool {
        if let n = v as? NSNumber { return n.boolValue }
        if let b = v as? Bool { return b }
        return false
    }

    private func jInt64(_ v: Any?) -> Int64 {
        if let n = v as? NSNumber { return n.int64Value }
        if let s = v as? String { return Int64(s) ?? 0 }
        return 0
    }

    private func jString(_ v: Any?) -> String {
        if let s = v as? String { return s }
        return ""
    }

    /// 把远程清单里的卡密/设备合并进本机；overwrite=true 时用远端覆盖本机同 ID 记录并同步运营开关
    @discardableResult
    func applyRemotePayload(key: String, payload: [String: Any], overwrite: Bool) -> (addedCards: Int, addedDevices: Int, updated: Int) {
        var addedCards = 0
        var addedDevices = 0
        var updated = 0
        mutateState(key) { st in
            if overwrite {
                if payload["free"] != nil { st.free = jBool(payload["free"]) }
                if payload["trialMin"] != nil { st.trialMin = max(0, Int(jInt64(payload["trialMin"]))) }
            }
            let cards = payload["cards"] as? [String: Any] ?? [:]
            for (idRaw, v) in cards {
                let id = idRaw.uppercased()
                let rc = v as? [String: Any] ?? [:]
                if let idx = st.cards.firstIndex(where: { $0.id == id }) {
                    if overwrite {
                        var c = st.cards[idx]
                        var changed = false
                        let bind = jString(rc["bind"]).uppercased()
                        if c.bind != bind { c.bind = bind; changed = true }
                        let rev = jBool(rc["revoke"])
                        if c.revoke != rev { c.revoke = rev; changed = true }
                        if rc["note"] != nil {
                            let note = jString(rc["note"])
                            if c.note != note { c.note = note; changed = true }
                        }
                        if let m = rc["min"] as? NSNumber, m.intValue > 0, c.minutes != m.intValue {
                            c.minutes = m.intValue; changed = true
                        }
                        if rc["act"] != nil {
                            let av = jInt64(rc["act"])
                            if c.activatedAt != av { c.activatedAt = av; changed = true }
                        }
                        if rc["exp"] != nil {
                            let ev = jInt64(rc["exp"])
                            if c.expireAt != ev { c.expireAt = ev; changed = true }
                        }
                        if changed { st.cards[idx] = c; updated += 1 }
                    }
                } else {
                    let card = AdminCard(
                        id: id,
                        minutes: Int(jInt64(rc["min"])),
                        device: "",
                        issued: 0,
                        raw: "",
                        note: jString(rc["note"]),
                        bind: jString(rc["bind"]).uppercased(),
                        revoke: jBool(rc["revoke"]),
                        createdAt: 0,
                        activatedAt: jInt64(rc["act"]),
                        expireAt: jInt64(rc["exp"]),
                        remote: true
                    )
                    st.cards.insert(card, at: 0)
                    addedCards += 1
                }
            }
            let devices = payload["devices"] as? [String: Any] ?? [:]
            for (codeRaw, v) in devices {
                let code = codeRaw.uppercased()
                let rd = v as? [String: Any] ?? [:]
                let exp = jInt64(rd["exp"])
                let ban = jBool(rd["ban"])
                let note = jString(rd["note"])
                if let idx = st.devices.firstIndex(where: { $0.code == code }) {
                    if overwrite {
                        var d = st.devices[idx]
                        var changed = false
                        if d.exp != exp { d.exp = exp; changed = true }
                        if d.ban != ban { d.ban = ban; changed = true }
                        if rd["note"] != nil && d.note != note { d.note = note; changed = true }
                        if changed { st.devices[idx] = d; updated += 1 }
                    }
                } else {
                    st.devices.insert(AdminDevice(code: code, exp: exp, ban: ban, activatedAt: 0, note: note, updatedAt: 0, remote: true), at: 0)
                    addedDevices += 1
                }
            }
            if overwrite {
                st.dirty = false
                st.lastPullAt = AdminFmt.nowMs()
            }
        }
        touchState()
        persistNow()
        return (addedCards, addedDevices, updated)
    }

    /// 读取云端清单并验签合并（overwrite=true 覆盖本机同 ID 记录；false 仅补充本机缺少的）
    func fetchRemote(key: String, overwrite: Bool) async -> OpResult {
        guard let def = def(for: key) else { return .fail("项目不存在") }
        do {
            let got = try await AdminAPI.fetchRemoteManifest(def: def)
            let (payload, updatedAt) = try verifyManifestText(got.text, def: def)
            let merged = applyRemotePayload(key: key, payload: payload, overwrite: overwrite)
            let cardCnt = (payload["cards"] as? [String: Any])?.count ?? 0
            let devCnt = (payload["devices"] as? [String: Any])?.count ?? 0
            var msg = "远程清单校验通过（\(got.source) · 更新于 \(AdminFmt.time(updatedAt))）：云端卡密 \(cardCnt) 条、设备 \(devCnt) 台；本机新增卡密 \(merged.addedCards) 条、新增设备 \(merged.addedDevices) 台"
            if merged.updated > 0 { msg += "、更新状态 \(merged.updated) 条" }
            msg += overwrite ? "。已用云端状态覆盖本机同 ID 记录与运营开关" : "。仅补充本机缺少的记录，未覆盖本机改动"
            return .ok(msg)
        } catch let e as AdminError {
            return .fail(e.message)
        } catch {
            return .fail("读取失败：\(error.localizedDescription)")
        }
    }

    func publish(key: String) async -> OpResult {
        guard let def = def(for: key) else { return .fail("项目不存在") }
        if publishingKeys.contains(key) { return .fail("正在签名发布中，请稍候") }
        publishingKeys.insert(key)
        defer { publishingKeys.remove(key) }
        do {
            let text = try buildManifestText(key: key)
            let msg = try await AdminAPI.publishManifest(def: def, manifestText: text)
            mutateState(key) { st in
                st.dirty = false
                st.lastPublishAt = AdminFmt.nowMs()
            }
            autoPublishTasks[key]?.cancel()
            autoPublishTasks[key] = nil
            autoPublishKeys.remove(key)
            autoPublishErrors.removeValue(forKey: key)
            touchState()
            persistNow()
            return .ok(msg)
        } catch let e as AdminError {
            return .fail(e.message)
        } catch {
            return .fail("发布失败：\(error.localizedDescription)")
        }
    }

    // MARK: - 运营开关（免费模式 / 新用户试用）

    func toggleFree(key: String) async -> OpResult {
        guard def(for: key) != nil else { return .fail("项目不存在") }
        let next = !state(for: key).free
        mutateState(key, markDirty: true) { $0.free = next }
        touchState()
        persistNow()
        let r = await publish(key: key)
        if r.ok {
            return .ok((next ? "已开启免费模式（全员可用）并发布" : "已切回收费模式并发布") + "：" + r.message)
        }
        return .fail((next ? "已开启免费模式" : "已切回收费模式") + "，但发布失败（改动已保存在本机，可在「发布清单」重试）：" + r.message)
    }

    func setTrial(key: String, minutes: Int) async -> OpResult {
        guard def(for: key) != nil else { return .fail("项目不存在") }
        guard minutes >= 1, minutes <= 5_270_400 else { return .fail("请填写正确的试用时长（正整数，最多约 10 年）") }
        mutateState(key, markDirty: true) { $0.trialMin = minutes }
        touchState()
        persistNow()
        let r = await publish(key: key)
        if r.ok { return .ok("新用户免费试用已设为 \(AdminFmt.trialName(minutes)) 并发布：" + r.message) }
        return .fail("试用时长已设为 \(AdminFmt.trialName(minutes))，但发布失败（改动已保存在本机，可在「发布清单」重试）：" + r.message)
    }

    func closeTrial(key: String) async -> OpResult {
        guard def(for: key) != nil else { return .fail("项目不存在") }
        mutateState(key, markDirty: true) { $0.trialMin = 0 }
        touchState()
        persistNow()
        let r = await publish(key: key)
        if r.ok { return .ok("已关闭新用户免费试用并发布：" + r.message) }
        return .fail("已关闭新用户免费试用，但发布失败（改动已保存在本机，可在「发布清单」重试）：" + r.message)
    }

    // MARK: - App 上报（ntfy）

    func pullReports(key: String) async -> OpResult {
        guard let def = def(for: key) else { return .fail("项目不存在") }
        do {
            let raw = try await AdminAPI.fetchReports(topic: def.reportTopic)
            var reports: [RawReport] = []
            for rep in raw {
                guard !def.reportHmacKey.isEmpty else { continue }
                let expect = AdminCrypto.hmacHex(key: def.reportHmacKey, message: rep.body)
                guard AdminCrypto.hmacEqual(expect, rep.sig) else { continue }
                if !rep.cardId.isEmpty {
                    guard rep.cardId.count == 6, rep.cardId.allSatisfy({ AdminCrypto.base32Alphabet.contains($0) }) else { continue }
                    guard ["active", "blocked", "expired"].contains(rep.state) else { continue }
                } else {
                    guard (rep.state == "trial" || rep.state == "free"), AdminFmt.validDevice(rep.device) else { continue }
                }
                reports.append(rep)
            }
            reports.sort { $0.timeMs < $1.timeMs }
            var updated = 0
            var changedDevices = false
            var cardChanged = false
            mutateState(key) { st in
                let now = AdminFmt.nowMs()
                for rep in reports {
                    if rep.cardId.isEmpty {
                        let isTrial = rep.state == "trial" && rep.exp > 0
                        let isFree = rep.state == "free"
                        guard isTrial || isFree else { continue }
                        let regAt = rep.act > 0 ? rep.act : (rep.timeMs > 0 ? rep.timeMs : now)
                        if let idx = st.devices.firstIndex(where: { $0.code == rep.device }) {
                            if !(st.devices[idx].activatedAt > 0) && regAt > 0 {
                                st.devices[idx].activatedAt = regAt
                                updated += 1
                                changedDevices = true
                            }
                        } else {
                            let note = isFree ? "免费模式用户（自动登记）" : "新用户试用 \(rep.minutes) 分钟（自动登记）"
                            let d = AdminDevice(code: rep.device, exp: isFree ? 0 : rep.exp, ban: false,
                                                activatedAt: regAt, note: note,
                                                updatedAt: rep.timeMs > 0 ? rep.timeMs : now,
                                                fromReport: true, fromFree: isFree)
                            st.devices.insert(d, at: 0)
                            updated += 1
                            changedDevices = true
                        }
                        continue
                    }
                    guard let idx = st.cards.firstIndex(where: { $0.id == rep.cardId }) else { continue }
                    var c = st.cards[idx]
                    var changed = false
                    let dev = AdminFmt.validDevice(rep.device) ? rep.device : ""
                    if !dev.isEmpty && c.bind.isEmpty {
                        if c.device.isEmpty || c.device == dev { c.bind = dev; changed = true }
                    }
                    if rep.minutes > 0 && c.minutes == 0 { c.minutes = rep.minutes; changed = true }
                    if rep.act > 0 && c.activatedAt != rep.act { c.activatedAt = rep.act; changed = true }
                    if rep.exp > 0 && c.expireAt != rep.exp { c.expireAt = rep.exp; changed = true }
                    if rep.timeMs > 0 && c.reportAt != rep.timeMs { c.reportAt = rep.timeMs; changed = true }
                    if changed {
                        st.cards[idx] = c
                        updated += 1
                        cardChanged = true
                    }
                }
                if changedDevices || cardChanged {
                    st.dirty = true
                    st.lastPullAt = now
                }
            }
            touchState()
            persistNow()
            if changedDevices || cardChanged { scheduleAutoPublish(key: key) }
            if updated > 0 {
                return .ok("已从 App 上报更新 \(updated) 条记录" + (changedDevices ? "（含新用户试用 / 免费模式设备自动登记）" : "") + "，设备列表已同步，发布到 GitHub 后生效。")
            }
            if reports.isEmpty {
                return .ok("暂无 App 上报记录（用户打开 App 激活或联网后会自动上报；也可点击卡密 / 设备手动修改）")
            }
            return .ok("已拉取 \(reports.count) 条上报，但对应记录没有变化（或卡密不在本机列表里，可先读取云端清单）")
        } catch let e as AdminError {
            return .fail(e.message)
        } catch {
            return .fail("拉取上报失败：\(error.localizedDescription)")
        }
    }

    // MARK: - GitHub 设置 / 项目定义更新

    func updateGitSettings(key: String, owner: String, repo: String, branch: String, token: String) {
        guard let idx = projects.firstIndex(where: { $0.key == key }) else { return }
        var def = projects[idx]
        let oldKey = key
        def.repoOwner = owner.trimmingCharacters(in: .whitespacesAndNewlines)
        def.repoName = repo.trimmingCharacters(in: .whitespacesAndNewlines)
        let br = branch.trimmingCharacters(in: .whitespacesAndNewlines)
        def.repoBranch = br.isEmpty ? "main" : br
        def.token = cleanToken(token)
        projects[idx] = def
        if def.key != oldKey {
            if let st = states.removeValue(forKey: oldKey) { states[def.key] = st }
            if activeKey == oldKey { activeKey = def.key }
        }
        touchState()
        persistNow()
    }

    func updateAppName(key: String, name: String) {
        guard let idx = projects.firstIndex(where: { $0.key == key }) else { return }
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !n.isEmpty else { return }
        projects[idx].appName = n
        persistNow()
    }

    func token(for key: String) -> String {
        def(for: key)?.token ?? ""
    }

    // MARK: - 分支扫描：按 GitHub 分支自动增删授权项目

    func syncProjects() async -> OpResult {
        let token = projects.first(where: { !$0.token.isEmpty })?.token ?? ""
        guard !token.isEmpty else { return .fail("未配置 GitHub Token，无法扫描分支") }
        guard let owner = projects.first?.repoOwner, !owner.isEmpty else { return .fail("未配置 GitHub 用户名") }

        var repoNames = Set(projects.map { $0.repoName }.filter { !$0.isEmpty })
        let ownerRepos = await AdminAPI.listOwnerRepos(owner: owner, token: token)
        for r in ownerRepos where r.hasSuffix("-auth") { repoNames.insert(r) }

        var failedRepos: [String] = []
        var manifestBranches: [String: Set<String>] = [:]   // repo -> 有 auth.json 的分支
        var liveBranches: [String: Set<String>] = [:]       // repo -> 仓库当前所有分支
        for repo in repoNames.sorted() {
            guard let branches = await AdminAPI.listBranches(owner: owner, repo: repo, token: token) else {
                failedRepos.append(repo)
                continue
            }
            liveBranches[repo] = Set(branches)
            for b in branches {
                let has = await AdminAPI.branchHasManifest(owner: owner, repo: repo, branch: b, token: token)
                if has == true {
                    manifestBranches[repo, default: []].insert(b)
                } else if has == nil {
                    // 检查失败（网络 / 限流）：保守处理，既不新增也不删除该分支对应项目
                    manifestBranches[repo, default: []].insert("__unknown__" + b)
                    failedRepos.append("\(repo)@\(b)")
                }
            }
        }

        var added: [ProjectDef] = []
        for (repo, branches) in manifestBranches {
            for b in branches.sorted() where !b.hasPrefix("__unknown__") {
                if projects.contains(where: { $0.repoOwner == owner && $0.repoName == repo && $0.repoBranch == b }) { continue }
                guard let base = projects.first(where: { $0.repoName == repo }) else { continue }
                let brSlug = b.lowercased()
                    .replacingOccurrences(of: "[^a-z0-9]+", with: "-", options: .regularExpression)
                    .trimmingCharacters(in: CharacterSet(charactersIn: "-"))
                var slug = "\(base.slug)-\(brSlug.isEmpty ? "branch" : brSlug)"
                while projects.contains(where: { $0.slug == slug && $0.repoName == repo }) { slug += "-2" }
                let def = ProjectDef(
                    appName: base.appName, slug: slug, cardPrefix: base.cardPrefix,
                    repoOwner: owner, repoName: repo, repoBranch: b,
                    reportTopic: base.reportTopic, reportHmacKey: base.reportHmacKey,
                    privB64: base.privB64, pubB64: base.pubB64, token: base.token
                )
                projects.append(def)
                states[def.key] = ProjectState()
                added.append(def)
            }
        }

        var removed: [String] = []
        let toCheck = projects
        for def in toCheck {
            if failedRepos.contains(def.repoName) { continue }
            guard let live = liveBranches[def.repoName] else { continue }
            let stillLive = live.contains(def.repoBranch)
            let hasManifest = manifestBranches[def.repoName]?.contains(def.repoBranch) ?? false
            let unknown = manifestBranches[def.repoName]?.contains("__unknown__" + def.repoBranch) ?? false
            if unknown { continue }
            if !stillLive || !hasManifest {
                removed.append("\(def.appName)@\(def.repoBranch)")
                projects.removeAll { $0.key == def.key }
                states.removeValue(forKey: def.key)
                if activeKey == def.key { activeKey = projects.first?.key }
            }
        }
        if !added.isEmpty || !removed.isEmpty {
            if activeKey == nil || !projects.contains(where: { $0.key == activeKey ?? "" }) {
                activeKey = projects.first?.key
            }
            touchState()
            persistNow()
        }
        for def in added {
            _ = await fetchRemote(key: def.key, overwrite: true)
        }
        var parts: [String] = []
        if added.isEmpty && removed.isEmpty {
            parts.append("分支无变化（已检查仓库：\(liveBranches.keys.sorted().joined(separator: "、"))）")
        } else {
            if !added.isEmpty { parts.append("新增项目 \(added.count) 个：\(added.map { "\($0.appName)(\($0.repoName)@\($0.repoBranch))" }.joined(separator: "、"))") }
            if !removed.isEmpty { parts.append("移除项目 \(removed.count) 个：\(removed.joined(separator: "、"))") }
        }
        if !failedRepos.isEmpty { parts.append("部分仓库/分支检查失败已跳过：\(failedRepos.joined(separator: "、"))") }
        return .ok(parts.joined(separator: "；"))
    }
}
