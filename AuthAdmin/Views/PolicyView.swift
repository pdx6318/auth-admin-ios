import SwiftUI

private enum PolicyConfirm: String, Identifiable {
    case toggleFree, trialClose, fetchOverwrite
    var id: String { rawValue }
}

struct PolicyView: View {
    @Environment(AdminStore.self) private var store

    @State private var notice: Notice?
    @State private var repoNotice: Notice?
    @State private var backupNotice: Notice?
    @State private var busy: String?

    @State private var trialAmount = 1
    @State private var trialUnit = 1440

    @State private var owner = ""
    @State private var repo = ""
    @State private var branch = ""
    @State private var token = ""
    @State private var showToken = false
    @State private var appName = ""

    @State private var pendingConfirm: PolicyConfirm?
    @State private var showBackupImport = false
    @State private var loaded = false

    var body: some View {
        let key = store.activeKey ?? ""
        let st = store.state(for: key)
        let def = store.def(for: key)

        NavigationStack {
            Form {
                if let notice = notice {
                    Section { NoticeBanner(notice: notice) }
                }

                // MARK: 授权清单发布
                Section {
                    HStack(spacing: 6) {
                        if st.dirty {
                            TagView(text: "有未发布改动", tone: .orange)
                        } else {
                            TagView(text: "已与云端同步", tone: .green)
                        }
                        if store.autoPublishKeys.contains(key) {
                            TagView(text: "30 秒后自动发布", tone: .blue)
                        }
                        Spacer()
                        if st.lastPublishAt > 0 {
                            Text("上次发布 \(AdminFmt.time(st.lastPublishAt))")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                    if let err = store.autoPublishError(for: key) {
                        Text("自动发布失败：\(err)")
                            .font(.caption)
                            .foregroundStyle(.red)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Button {
                        publishNow()
                    } label: {
                        HStack(spacing: 6) {
                            if busy == "publish" || store.publishingKeys.contains(key) {
                                ProgressView().controlSize(.small)
                            }
                            Image(systemName: "arrow.up.circle.fill")
                            Text("签名并发布到 GitHub").fontWeight(.semibold)
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(busy != nil)

                    Button {
                        copyManifest()
                    } label: {
                        Label("生成并复制 auth.json（可到 GitHub 网页手动替换）", systemImage: "doc.on.doc")
                    }
                    .disabled(busy != nil)

                    Button {
                        pendingConfirm = .fetchOverwrite
                    } label: {
                        HStack(spacing: 8) {
                            if busy == "fetch" { ProgressView() }
                            Label("从 GitHub 读取现有清单（覆盖本机同 ID 记录）", systemImage: "arrow.down.doc")
                        }
                    }
                    .disabled(busy != nil)
                } header: {
                    Text("授权清单发布")
                } footer: {
                    Text("「签名并发布」会把当前项目的卡密、设备与运营开关打包成 auth.json，用项目私钥签名后写入 GitHub（\(def?.repoFull ?? "—") @ \(def?.repoBranch ?? "—")）。App 联网拉取并验签后生效，通常几十秒内；任何改动保存后 30 秒也会自动签名上传（连续改动合并为一次发布）。")
                }

                // MARK: App 上报
                Section {
                    Button {
                        refreshReports()
                    } label: {
                        HStack(spacing: 8) {
                            if busy == "reports" { ProgressView() }
                            Label("刷新 App 上报（设备 / 卡密 / 免费用户）", systemImage: "arrow.down.circle")
                            Spacer()
                        }
                    }
                    .disabled(busy != nil)
                } header: {
                    Text("App 上报")
                } footer: {
                    Text("从 ntfy 拉取 App 的激活 / 到期 / 停用 / 试用 / 免费模式上报（HMAC 校验）：自动填写卡密绑定设备与到期时间，自动登记新用户试用与免费模式用户，并刷新设备列表。")
                }

                // MARK: 收费 / 免费开关
                Section {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 6) {
                            Text(st.free ? "免费模式（全员可用）" : "收费模式（需卡密 / 授权）")
                                .font(.headline)
                            Spacer()
                            TagView(text: st.free ? "免费中" : "收费中", tone: st.free ? .green : .orange)
                        }
                        Text(st.free
                             ? "当前所有设备打开 App 即可直接使用，无需卡密（含已到期 / 已作废 / 已停用设备）。"
                             : "当前只有已激活卡密或后台授权的设备可用；未授权设备打开会停在授权页。")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    Button {
                        pendingConfirm = .toggleFree
                    } label: {
                        HStack(spacing: 8) {
                            if busy == "free" { ProgressView().tint(.white) }
                            Image(systemName: st.free ? "lock.open.fill" : "gift.fill")
                            Text(st.free ? "一键切回收费模式" : "一键开启免费（全员可用）").fontWeight(.semibold)
                            Spacer()
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(st.free ? Color.orange : AppPalette.accent)
                    .disabled(busy != nil)
                } header: {
                    Text("软件收费 / 免费开关")
                } footer: {
                    Text("切换会弹出确认，确认后自动签名并发布到 GitHub；App 联网同步后生效。")
                }

                // MARK: 新用户免费试用
                Section {
                    HStack {
                        Text("当前试用")
                        Spacer()
                        TagView(text: st.trialMin > 0 ? "试用中：\(AdminFmt.trialName(st.trialMin))" : "已关闭",
                                tone: st.trialMin > 0 ? .green : .red)
                    }
                    Text(st.trialMin > 0
                         ? "从未激活过的新设备首次打开 App 联网即自动免费使用 \(AdminFmt.trialName(st.trialMin))，仅领取一次。"
                         : "新设备打开 App 必须输入卡密或联系后台授权，不会自动发放试用。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    HStack(spacing: 8) {
                        TextField("数量", value: $trialAmount, format: .number)
                            .keyboardType(.numberPad)
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 72)
                        Picker("单位", selection: $trialUnit) {
                            Text("分钟").tag(1)
                            Text("小时").tag(60)
                            Text("天").tag(1440)
                        }
                        .pickerStyle(.menu)
                        .labelsHidden()
                        Spacer()
                        Button {
                            saveTrial()
                        } label: {
                            HStack(spacing: 6) {
                                if busy == "trial" { ProgressView().tint(.white) }
                                Text("设置并发布").fontWeight(.semibold)
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(busy != nil)
                    }
                    Button {
                        pendingConfirm = .trialClose
                    } label: {
                        Text("关闭试用").foregroundStyle(.red)
                    }
                    .disabled(st.trialMin <= 0 || busy != nil)
                } header: {
                    Text("新用户免费试用")
                } footer: {
                    Text("从未激活过的新设备首次联网自动获得一次试用时长；可随时开关或调整。设置 / 关闭后自动签名并发布到 GitHub。")
                }

                // MARK: GitHub 仓库
                Section {
                    HStack {
                        Text("用户名").frame(width: 64, alignment: .leading)
                        TextField("owner", text: $owner)
                            .multilineTextAlignment(.trailing)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                    }
                    HStack {
                        Text("仓库").frame(width: 64, alignment: .leading)
                        TextField("repo", text: $repo)
                            .multilineTextAlignment(.trailing)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                    }
                    HStack {
                        Text("分支").frame(width: 64, alignment: .leading)
                        TextField("main", text: $branch)
                            .multilineTextAlignment(.trailing)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("Token")
                            Spacer()
                            Button(showToken ? "隐藏" : "显示") { showToken.toggle() }
                                .font(.caption)
                        }
                        if showToken {
                            TextField("ghp_… / gho_…", text: $token)
                                .font(.system(.caption, design: .monospaced))
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                        } else {
                            SecureField("ghp_… / gho_…", text: $token)
                                .font(.system(.caption, design: .monospaced))
                                .textInputAutocapitalization(.never)
                        }
                    }
                    HStack(spacing: 10) {
                        Button("保存仓库设置") { saveRepoSettings() }
                            .buttonStyle(.bordered)
                            .disabled(busy != nil)
                        Button {
                            checkToken()
                        } label: {
                            HStack(spacing: 6) {
                                if busy == "token" { ProgressView() }
                                Text("检查 Token 是否有效")
                            }
                        }
                        .buttonStyle(.bordered)
                        .disabled(busy != nil)
                    }
                    if let repoNotice = repoNotice {
                        NoticeBanner(notice: repoNotice)
                    }
                } header: {
                    Text("GitHub 仓库")
                } footer: {
                    Text("Token 用于发布清单到 GitHub 与读取接口，只保存在本机。经典 Token 需勾选 repo（或 public_repo）；fine-grained Token 需在 Repository access 选中该仓库并把 Contents 设为 Read and write。")
                }

                // MARK: 项目信息
                Section {
                    HStack(spacing: 8) {
                        Text("项目名称").frame(width: 64, alignment: .leading)
                        TextField("名称", text: $appName)
                            .multilineTextAlignment(.trailing)
                        Button("保存") {
                            store.updateAppName(key: key, name: appName)
                            notice = Notice(kind: .ok, text: "项目名称已保存")
                        }
                        .font(.footnote.weight(.semibold))
                        .disabled(appName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || appName == (def?.appName ?? ""))
                    }
                    HStack {
                        Text("卡密前缀")
                        Spacer()
                        Text(def?.cardPrefix ?? "—")
                            .font(.system(.subheadline, design: .monospaced).weight(.bold))
                    }
                    HStack {
                        Text("公钥（与 App 内置一致）")
                            .font(.subheadline)
                        Spacer()
                        Button("复制") {
                            copyToPasteboard(def?.pubB64 ?? "")
                            notice = Notice(kind: .ok, text: "已复制公钥")
                        }
                        .font(.footnote.weight(.semibold))
                    }
                    if let d = def, !d.pubB64.isEmpty {
                        Text(d.pubB64)
                            .font(.system(.caption2, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                    }
                    HStack {
                        Text("上报主题")
                        Spacer()
                        Text(def?.reportTopic ?? "—")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                } header: {
                    Text("项目信息")
                } footer: {
                    Text("卡密前缀与公钥必须与 App 内置的 LicenseConfig 一致，不能随意修改；修改前缀会导致已发卡密与 App 校验不通过。")
                }

                // MARK: 备份与迁移
                Section {
                    if let backup = store.exportBackupText(key: key) {
                        ShareLink(item: backup, preview: SharePreview("\(def?.appName ?? "项目") 授权备份", image: Image(systemName: "doc.text"))) {
                            Label("导出项目备份（含私钥 / Token / 卡密 / 设备）", systemImage: "square.and.arrow.up")
                        }
                    }
                    Button {
                        showBackupImport = true
                    } label: {
                        Label("导入项目备份（电脑端导出的备份 txt / json）", systemImage: "square.and.arrow.down")
                    }
                    if let backupNotice = backupNotice {
                        NoticeBanner(notice: backupNotice)
                    }
                } header: {
                    Text("备份与迁移")
                } footer: {
                    Text("项目备份与电脑端授权后台「导出完整备份」格式互通：电脑端导出后发到手机，可在这里导入恢复（覆盖当前项目的卡密 / 设备列表）；本机导出的备份也可拿到电脑端「密钥与备份 → 导入备份」恢复。备份含密钥，请妥善保存，勿发给他人。")
                }
            }
            .navigationTitle("运营")
            .navigationBarTitleDisplayMode(.inline)
            .projectToolbar()
            .onAppear {
                if !loaded {
                    loaded = true
                    loadFields()
                }
            }
            .onChange(of: store.activeKey) { _, _ in
                notice = nil
                repoNotice = nil
                backupNotice = nil
                loadFields()
            }
            .sheet(isPresented: $showBackupImport) {
                TextImportSheet(
                    title: "导入项目备份",
                    hint: "粘贴电脑端授权后台「导出完整备份」得到的文本或 JSON（也可以从文件导入 txt / json）。导入会覆盖当前项目（\(def?.appName ?? "")）的卡密与设备列表，并恢复私钥、Token 与运营开关。",
                    actionTitle: "导入到当前项目",
                    onImport: { text in
                        try store.importBackupText(text, key: key)
                    },
                    onDone: { msg in
                        backupNotice = Notice(kind: .ok, text: msg)
                        loadFields()
                    }
                )
                .environment(store)
            }
            .confirmationDialog(confirmTitle(st: st), isPresented: Binding(
                get: { pendingConfirm != nil },
                set: { if !$0 { pendingConfirm = nil } }
            ), titleVisibility: .visible) {
                if let c = pendingConfirm {
                    switch c {
                    case .toggleFree:
                        Button(st.free ? "确认切回收费模式并发布" : "确认开启免费模式并发布") { runConfirm(c) }
                    case .trialClose:
                        Button("确认关闭试用并发布", role: .destructive) { runConfirm(c) }
                    case .fetchOverwrite:
                        Button("确认从云端覆盖本机", role: .destructive) { runConfirm(c) }
                    }
                }
                Button("取消", role: .cancel) { pendingConfirm = nil }
            }
        }
    }

    private func confirmTitle(st: ProjectState) -> String {
        guard let c = pendingConfirm else { return "" }
        switch c {
        case .toggleFree:
            return st.free
                ? "一键切回收费模式：未授权、已到期、已作废、已停用的设备会在 App 联网同步后恢复锁定。确定并立即签名发布到 GitHub？"
                : "一键开启免费模式：所有未被单独停用的设备（含未授权 / 已到期 / 已作废）打开 App 都无需卡密直接使用；已停用的设备联网同步后仍会锁定。确定并立即签名发布到 GitHub？"
        case .trialClose:
            return "关闭新用户免费试用？关闭后新设备必须输入卡密或由后台授权才能使用。确定并立即签名发布到 GitHub？"
        case .fetchOverwrite:
            return "从 GitHub 读取现有清单并覆盖本机？将用云端同 ID 卡密 / 设备的状态与运营开关覆盖本机记录（本机尚未发布的改动会丢失）。"
        }
    }

    private func loadFields() {
        guard let def = store.activeDef else { return }
        owner = def.repoOwner
        repo = def.repoName
        branch = def.repoBranch
        token = def.token
        appName = def.appName
        let tm = store.activeState.trialMin
        if tm > 0 {
            if tm % 1440 == 0 {
                trialUnit = 1440
                trialAmount = tm / 1440
            } else if tm % 60 == 0 {
                trialUnit = 60
                trialAmount = tm / 60
            } else {
                trialUnit = 1
                trialAmount = tm
            }
        }
    }

    // MARK: - 操作

    private func runConfirm(_ c: PolicyConfirm) {
        pendingConfirm = nil
        guard let key = store.activeKey else { return }
        switch c {
        case .toggleFree:
            busy = "free"
            Task {
                let r = await store.toggleFree(key: key)
                busy = nil
                notice = Notice(kind: r.ok ? .ok : .err, text: r.message)
            }
        case .trialClose:
            busy = "trial"
            Task {
                let r = await store.closeTrial(key: key)
                busy = nil
                notice = Notice(kind: r.ok ? .ok : .err, text: r.message)
            }
        case .fetchOverwrite:
            busy = "fetch"
            Task {
                let r = await store.fetchRemote(key: key, overwrite: true)
                busy = nil
                notice = Notice(kind: r.ok ? .ok : .err, text: r.message)
            }
        }
    }

    private func saveTrial() {
        guard let key = store.activeKey else { return }
        let amt = trialAmount
        let mins = amt * trialUnit
        guard amt >= 1 else {
            notice = Notice(kind: .err, text: "请填写正确的试用时长（正整数）")
            return
        }
        busy = "trial"
        Task {
            let r = await store.setTrial(key: key, minutes: mins)
            busy = nil
            notice = Notice(kind: r.ok ? .ok : .err, text: r.message)
        }
    }

    private func publishNow() {
        guard let key = store.activeKey else { return }
        busy = "publish"
        notice = Notice(kind: .info, text: "正在签名并发布到 GitHub…")
        Task {
            let r = await store.publish(key: key)
            busy = nil
            notice = Notice(kind: r.ok ? .ok : .err, text: r.message)
        }
    }

    private func copyManifest() {
        guard let key = store.activeKey else { return }
        do {
            let text = try store.buildManifestText(key: key)
            copyToPasteboard(text)
            let repoFull = store.def(for: key)?.repoFull ?? ""
            notice = Notice(kind: .ok, text: "已生成并复制 auth.json 内容（\(text.count) 字符），可到 GitHub 网页替换 \(repoFull) 仓库里的 auth.json")
        } catch let e as AdminError {
            notice = Notice(kind: .err, text: e.message)
        } catch {
            notice = Notice(kind: .err, text: "生成失败：\(error.localizedDescription)")
        }
    }

    private func refreshReports() {
        guard let key = store.activeKey else { return }
        busy = "reports"
        notice = Notice(kind: .info, text: "正在拉取 App 上报…")
        Task {
            let r = await store.pullReports(key: key)
            busy = nil
            notice = Notice(kind: r.ok ? .ok : .err, text: r.message)
        }
    }

    private func saveRepoSettings() {
        guard let key = store.activeKey else { return }
        store.updateGitSettings(key: key, owner: owner, repo: repo, branch: branch, token: token)
        loadFields()
        repoNotice = Notice(kind: .ok, text: "仓库设置已保存（\(store.activeDef?.repoFull ?? "") @ \(store.activeDef?.repoBranch ?? "")）")
    }

    private func checkToken() {
        busy = "token"
        repoNotice = Notice(kind: .info, text: "正在检查 Token…")
        let t = token
        Task {
            do {
                let msg = try await AdminAPI.checkToken(t)
                busy = nil
                repoNotice = Notice(kind: .ok, text: msg)
            } catch let e as AdminError {
                busy = nil
                repoNotice = Notice(kind: .err, text: e.message)
            } catch {
                busy = nil
                repoNotice = Notice(kind: .err, text: "检查失败：\(error.localizedDescription)")
            }
        }
    }
}
