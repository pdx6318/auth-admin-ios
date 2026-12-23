import SwiftUI

func cardStatus(_ c: AdminCard, now: Int64) -> (String, TagTone) {
    if c.revoke { return ("已作废", .red) }
    if c.expireAt > 0 {
        return c.expireAt > now ? ("使用中", .green) : ("已到期", .orange)
    }
    if c.activatedAt > 0 { return ("使用中", .green) }
    return ("未激活", .blue)
}

private struct CardRef: Identifiable {
    let id: String
}

private struct DeltaRequest: Identifiable {
    let id = UUID()
    let sign: Int
    let title: String
}

private enum CardConfirm: String, Identifiable {
    case revoke, restore, delete
    var id: String { rawValue }
}

struct CardsView: View {
    @Environment(AdminStore.self) private var store
    @State private var search = ""
    @State private var filter: CardFilter = .all
    @State private var selectMode = false
    @State private var selected = Set<String>()
    @State private var showIssue = false
    @State private var detailRef: CardRef?
    @State private var deltaReq: DeltaRequest?
    @State private var pendingConfirm: CardConfirm?
    @State private var notice: Notice?
    @State private var refreshing = false

    enum CardFilter: String, CaseIterable {
        case all = "全部"
        case unused = "未激活"
        case active = "使用中"
        case expired = "已到期"
        case revoked = "已作废"
    }

    var body: some View {
        let key = store.activeKey ?? ""
        let st = store.state(for: key)
        let now = AdminFmt.nowMs()
        let list = filtered(st.cards, now: now)

        NavigationStack {
            List {
                if let notice = notice {
                    NoticeBanner(notice: notice)
                }
                if st.dirty {
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.orange)
                        Text("有未发布改动尚未发布到 GitHub，App 联网同步后才生效。请到「运营 → 授权清单发布」。")
                            .font(.footnote)
                        Spacer(minLength: 0)
                    }
                    .padding(10)
                    .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .listRowInsets(EdgeInsets(top: 6, leading: 14, bottom: 6, trailing: 14))
                    .listRowBackground(Color.clear)
                }

                Section {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(CardFilter.allCases, id: \.self) { f in
                                let count = filtered(st.cards, now: now, filter: f).count
                                Button {
                                    filter = f
                                } label: {
                                    Text("\(f.rawValue) \(count)")
                                        .font(.footnote.weight(filter == f ? .semibold : .regular))
                                        .padding(.horizontal, 12)
                                        .padding(.vertical, 6)
                                        .background(filter == f ? AppPalette.accent : Color(uiColor: .tertiarySystemFill), in: Capsule())
                                        .foregroundStyle(filter == f ? Color.white : Color.primary)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.vertical, 2)
                    }
                    .listRowInsets(EdgeInsets(top: 4, leading: 14, bottom: 4, trailing: 14))
                    .listRowBackground(Color.clear)
                }

                Section {
                    if list.isEmpty {
                        Text(st.cards.isEmpty ? "还没有卡密记录，点右上角 + 生成卡密，或从云端读取清单。" : "没有符合筛选 / 搜索条件的卡密。")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .padding(.vertical, 8)
                    } else {
                        ForEach(list) { c in
                            cardRow(c, now: now)
                        }
                    }
                } header: {
                    Text("卡密列表（\(list.count) / \(st.cards.count)）")
                } footer: {
                    Text("点击卡密可查看 / 修改绑定设备、到期时间、备注与作废状态；右上角云朵按钮可拉取 App 上报（自动填写激活设备与到期时间）。改动发布到 GitHub 后生效。")
                }
            }
            .listStyle(.insetGrouped)
            .searchable(text: $search, placement: .navigationBarDrawer(displayMode: .always), prompt: "搜索卡密 ID / 设备码 / 备注")
            .navigationTitle("卡密")
            .navigationBarTitleDisplayMode(.inline)
            .projectToolbar()
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button(selectMode ? "完成" : "批量") {
                        selectMode.toggle()
                        if !selectMode { selected.removeAll() }
                    }
                    .disabled(st.cards.isEmpty)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        refreshReports()
                    } label: {
                        if refreshing { ProgressView() } else { Image(systemName: "arrow.down.circle") }
                    }
                    .disabled(refreshing || key.isEmpty)
                    .accessibilityLabel("刷新 App 上报")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        showIssue = true
                    } label: {
                        Image(systemName: "plus.circle.fill")
                    }
                    .disabled(key.isEmpty)
                    .accessibilityLabel("生成卡密")
                }
            }
            .safeAreaInset(edge: .bottom) {
                if selectMode {
                    batchBar(allCards: st.cards)
                }
            }
            .sheet(isPresented: $showIssue) {
                IssueCardsView(key: key).environment(store)
            }
            .sheet(item: $detailRef) { ref in
                CardDetailView(key: key, cardId: ref.id).environment(store)
            }
            .sheet(item: $deltaReq) { req in
                DeltaPickerSheet(title: req.title, sign: req.sign) { mins in
                    applyDelta(req.sign, mins)
                }
                .environment(store)
            }
            .confirmationDialog(dialogTitle, isPresented: Binding(
                get: { pendingConfirm != nil },
                set: { if !$0 { pendingConfirm = nil } }
            ), titleVisibility: .visible) {
                if let c = pendingConfirm {
                    switch c {
                    case .revoke:
                        Button("确认批量作废（\(selected.count) 张）", role: .destructive) { runConfirm(c) }
                    case .restore:
                        Button("确认批量恢复（\(selected.count) 张）") { runConfirm(c) }
                    case .delete:
                        Button("确认从本机删除（\(selected.count) 条）", role: .destructive) { runConfirm(c) }
                    }
                }
                Button("取消", role: .cancel) { pendingConfirm = nil }
            }
        }
    }

    private var dialogTitle: String {
        guard let c = pendingConfirm else { return "" }
        switch c {
        case .revoke: return "批量作废选中的卡密？发布后对应设备联网同步即被锁定。"
        case .restore: return "批量恢复正常选中的卡密？"
        case .delete: return "仅从本机列表删除选中的卡密记录（不影响已发出的卡密串与已发布清单）。继续？"
        }
    }

    // MARK: - 过滤

    private func filtered(_ cards: [AdminCard], now: Int64, filter: CardFilter? = nil) -> [AdminCard] {
        let f = filter ?? self.filter
        let q = search.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        return cards.filter { c in
            let match: Bool
            switch f {
            case .all: match = true
            case .unused: match = !c.revoke && c.activatedAt == 0 && c.expireAt == 0
            case .active: match = !c.revoke && (c.expireAt > now || (c.expireAt == 0 && c.activatedAt > 0))
            case .expired: match = !c.revoke && c.expireAt > 0 && c.expireAt <= now
            case .revoked: match = c.revoke
            }
            if !match { return false }
            if q.isEmpty { return true }
            return c.id.contains(q) || c.bind.contains(q) || c.device.contains(q) || c.note.uppercased().contains(q)
        }
    }

    // MARK: - 行

    private func cardRow(_ c: AdminCard, now: Int64) -> some View {
        let status = cardStatus(c, now: now)
        let dev = c.bind.isEmpty ? c.device : c.bind
        return Button {
            if selectMode {
                if selected.contains(c.id) { selected.remove(c.id) } else { selected.insert(c.id) }
            } else {
                detailRef = CardRef(id: c.id)
            }
        } label: {
            HStack(alignment: .top, spacing: 10) {
                if selectMode {
                    Image(systemName: selected.contains(c.id) ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle(selected.contains(c.id) ? AppPalette.accent : Color.secondary)
                        .font(.title3)
                        .padding(.top, 1)
                }
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 6) {
                        Text(c.id)
                            .font(.system(.subheadline, design: .monospaced).weight(.bold))
                        TagView(text: AdminFmt.typeName(c.minutes), tone: .blue)
                        Spacer(minLength: 4)
                        TagView(text: status.0, tone: status.1)
                    }
                    if !dev.isEmpty {
                        Label(dev, systemImage: "iphone")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        Text("未绑定设备（首次激活绑定）")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    if c.expireAt > 0 {
                        Text(c.expireAt > now
                             ? "到期 \(AdminFmt.time(c.expireAt))（剩 \(AdminFmt.remain(c.expireAt - now))）"
                             : "已于 \(AdminFmt.time(c.expireAt)) 到期")
                            .font(.caption)
                            .foregroundStyle(c.expireAt > now ? Color.secondary : Color.orange)
                    } else if c.activatedAt > 0 {
                        Text("激活于 \(AdminFmt.time(c.activatedAt))")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    if !c.note.isEmpty {
                        Text(c.note)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                }
                if !selectMode {
                    Image(systemName: "chevron.right")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.tertiary)
                        .padding(.top, 4)
                }
            }
            .padding(.vertical, 2)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: - 批量操作

    private var allSelected: Bool {
        guard let key = store.activeKey else { return false }
        let cards = store.state(for: key).cards
        return !cards.isEmpty && cards.allSatisfy { selected.contains($0.id) }
    }

    private func batchBar(allCards: [AdminCard]) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                Text("已选 \(selected.count)")
                    .font(.footnote.weight(.semibold))
                    .padding(.trailing, 2)
                Button(allSelected ? "取消全选" : "全选") {
                    if allSelected {
                        selected.removeAll()
                    } else {
                        selected = Set(allCards.map { $0.id })
                    }
                }
                .buttonStyle(.bordered)
                .font(.footnote.weight(.semibold))

                Button {
                    guard requireSelection() else { return }
                    deltaReq = DeltaRequest(sign: 1, title: "批量增加时长")
                } label: {
                    Label("时长", systemImage: "plus.circle")
                }
                .buttonStyle(.bordered)
                .font(.footnote.weight(.semibold))

                Button {
                    guard requireSelection() else { return }
                    deltaReq = DeltaRequest(sign: -1, title: "批量减少时长")
                } label: {
                    Label("时长", systemImage: "minus.circle")
                }
                .buttonStyle(.bordered)
                .font(.footnote.weight(.semibold))

                Button(role: .destructive) {
                    guard requireSelection() else { return }
                    pendingConfirm = .revoke
                } label: {
                    Label("作废", systemImage: "xmark.octagon")
                }
                .buttonStyle(.bordered)
                .font(.footnote.weight(.semibold))

                Button {
                    guard requireSelection() else { return }
                    pendingConfirm = .restore
                } label: {
                    Label("恢复", systemImage: "arrow.uturn.backward")
                }
                .buttonStyle(.bordered)
                .font(.footnote.weight(.semibold))

                Button(role: .destructive) {
                    guard requireSelection() else { return }
                    pendingConfirm = .delete
                } label: {
                    Label("删除", systemImage: "trash")
                }
                .buttonStyle(.bordered)
                .font(.footnote.weight(.semibold))
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
        }
        .background(.bar)
    }

    private func requireSelection() -> Bool {
        if selected.isEmpty {
            notice = Notice(kind: .err, text: "请先勾选要操作的卡密")
            return false
        }
        return true
    }

    private func applyDelta(_ sign: Int, _ minutes: Int) {
        guard let key = store.activeKey else { return }
        let ids = Array(selected)
        guard !ids.isEmpty else { return }
        let msg = store.batchCardTime(key: key, ids: ids, deltaMinutes: minutes, sign: sign)
        notice = Notice(kind: .ok, text: msg)
        selected.removeAll()
        selectMode = false
    }

    private func runConfirm(_ c: CardConfirm) {
        guard let key = store.activeKey else { return }
        let ids = Array(selected)
        pendingConfirm = nil
        guard !ids.isEmpty else { return }
        switch c {
        case .revoke:
            store.batchCardRevoke(key: key, ids: ids, revoke: true)
            notice = Notice(kind: .ok, text: "已批量作废 \(ids.count) 张卡密（发布后生效）")
        case .restore:
            store.batchCardRevoke(key: key, ids: ids, revoke: false)
            notice = Notice(kind: .ok, text: "已批量恢复 \(ids.count) 张卡密（发布后生效）")
        case .delete:
            store.deleteCards(key: key, ids: Set(ids))
            notice = Notice(kind: .ok, text: "已从本机列表删除 \(ids.count) 条卡密记录")
        }
        selected.removeAll()
        selectMode = false
    }

    // MARK: - 上报

    private func refreshReports() {
        guard let key = store.activeKey, !refreshing else { return }
        refreshing = true
        notice = Notice(kind: .info, text: "正在拉取 App 上报…")
        Task {
            let r = await store.pullReports(key: key)
            refreshing = false
            notice = Notice(kind: r.ok ? .ok : .err, text: r.message)
        }
    }
}

// MARK: - 卡密详情 / 编辑

struct CardDetailView: View {
    let key: String
    let cardId: String

    @Environment(AdminStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var bindText = ""
    @State private var noteText = ""
    @State private var hasExpiry = false
    @State private var expiryDate = Date().addingTimeInterval(86400)
    @State private var notice: Notice?
    @State private var confirmDelete = false
    @State private var loaded = false

    private var card: AdminCard? {
        store.state(for: key).cards.first(where: { $0.id == cardId })
    }

    var body: some View {
        NavigationStack {
            Form {
                if let notice = notice {
                    Section { NoticeBanner(notice: notice) }
                }
                if let c = card {
                    Section {
                        if c.raw.isEmpty {
                            Text("该记录来自远端同步，本机没有原始卡密串（如需补发请重新生成卡密）。")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        } else {
                            Text(c.raw)
                                .font(.system(.footnote, design: .monospaced))
                                .textSelection(.enabled)
                            Button {
                                copyToPasteboard(c.raw)
                                notice = Notice(kind: .ok, text: "已复制卡密")
                            } label: {
                                Label("复制卡密", systemImage: "doc.on.doc")
                            }
                        }
                    } header: {
                        Text("卡密串")
                    }

                    Section {
                        infoRow("卡密 ID", c.id)
                        infoRow("类型", AdminFmt.typeName(c.minutes))
                        infoRow("签发时间", c.issued > 0 ? AdminFmt.time(c.issued * 1000) : "—")
                        infoRow("激活时间", c.activatedAt > 0 ? AdminFmt.time(c.activatedAt) : "未激活")
                        infoRow("到期时间", c.expireAt > 0 ? AdminFmt.time(c.expireAt) : "—")
                        if c.reportAt > 0 { infoRow("最近上报", AdminFmt.time(c.reportAt)) }
                        let st = cardStatus(c, now: AdminFmt.nowMs())
                        HStack {
                            Text("状态")
                            Spacer()
                            TagView(text: st.0, tone: st.1)
                        }
                    } header: {
                        Text("信息")
                    }

                    Section {
                        TextField("8 位设备码（字母/数字，不含 I O 0 1）", text: $bindText)
                            .textInputAutocapitalization(.characters)
                            .autocorrectionDisabled()
                        Button("保存绑定设备") { saveBind(c) }
                        if !c.device.isEmpty {
                            Text("该卡密签发时限定设备：\(c.device)，只能绑定该设备")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                    } header: {
                        Text("绑定设备")
                    } footer: {
                        Text("留空保存表示解绑；绑定 / 解绑会写入授权清单，发布后 App 联网生效。")
                    }

                    Section {
                        Toggle("设置到期时间", isOn: $hasExpiry)
                        if hasExpiry {
                            DatePicker("到期时间", selection: $expiryDate, displayedComponents: [.date, .hourAndMinute])
                        }
                        Button("保存到期时间") { saveExpiry(c) }
                    } header: {
                        Text("到期时间")
                    } footer: {
                        Text("手动调整到期时间会写入授权清单，发布后 App 联网生效。关闭「设置到期时间」并保存可清除到期时间。")
                    }

                    Section {
                        TextField("备注", text: $noteText)
                        Button("保存备注") { saveNote(c) }
                    } header: {
                        Text("备注")
                    }

                    Section {
                        Button {
                            store.updateCard(key: key, id: cardId) { $0.revoke.toggle() }
                            notice = Notice(kind: .ok, text: c.revoke ? "已恢复正常（发布后生效）" : "已标记作废（发布后生效）")
                        } label: {
                            Label(c.revoke ? "恢复正常（取消作废）" : "标记作废",
                                  systemImage: c.revoke ? "arrow.uturn.backward.circle" : "xmark.octagon")
                                .foregroundStyle(c.revoke ? Color.green : Color.red)
                        }
                        Button(role: .destructive) {
                            confirmDelete = true
                        } label: {
                            Label("删除记录", systemImage: "trash")
                        }
                    }
                } else {
                    Text("该卡密记录已不存在").foregroundStyle(.secondary)
                }
            }
            .navigationTitle("卡密 \(cardId)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
            .onAppear { loadFields() }
            .confirmationDialog("仅从本机列表删除该卡密记录（不影响已发出的卡密串与已发布清单）。继续？",
                                isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("删除记录", role: .destructive) {
                    store.deleteCards(key: key, ids: [cardId])
                    dismiss()
                }
                Button("取消", role: .cancel) {}
            }
        }
    }

    private func infoRow(_ title: String, _ value: String) -> some View {
        HStack {
            Text(title)
            Spacer()
            Text(value).foregroundStyle(.secondary).multilineTextAlignment(.trailing)
        }
    }

    private func loadFields() {
        guard !loaded, let c = card else { return }
        loaded = true
        bindText = c.bind.isEmpty ? c.device : c.bind
        noteText = c.note
        hasExpiry = c.expireAt > 0
        expiryDate = c.expireAt > 0
            ? Date(timeIntervalSince1970: Double(c.expireAt) / 1000)
            : Date().addingTimeInterval(86400)
    }

    private func saveBind(_ c: AdminCard) {
        let v = bindText.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        if !v.isEmpty && !AdminFmt.validDevice(v) {
            notice = Notice(kind: .err, text: "设备码应为 8 位大写字母/数字（不含 I O 0 1）")
            return
        }
        if !v.isEmpty && !c.device.isEmpty && v != c.device {
            notice = Notice(kind: .err, text: "该卡密签发时已限定设备 \(c.device)，不能绑定其他设备")
            return
        }
        store.updateCard(key: key, id: cardId) { $0.bind = v }
        bindText = v
        notice = Notice(kind: .ok, text: v.isEmpty ? "已解绑（发布后生效）" : "已绑定 \(v)（发布后生效）")
    }

    private func saveExpiry(_ c: AdminCard) {
        if !hasExpiry {
            store.updateCard(key: key, id: cardId) { $0.expireAt = 0 }
            notice = Notice(kind: .ok, text: "已清除到期时间（发布后生效）")
            return
        }
        let ms = Int64(expiryDate.timeIntervalSince1970 * 1000)
        store.updateCard(key: key, id: cardId) { $0.expireAt = ms }
        notice = Notice(kind: .ok, text: "到期时间已设为 \(AdminFmt.time(ms))（发布后生效）")
    }

    private func saveNote(_ c: AdminCard) {
        let n = noteText.trimmingCharacters(in: .whitespacesAndNewlines)
        store.updateCard(key: key, id: cardId) { $0.note = n }
        noteText = n
        notice = Notice(kind: .ok, text: "备注已保存（发布后生效）")
    }
}
