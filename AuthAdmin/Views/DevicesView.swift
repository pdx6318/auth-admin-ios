import SwiftUI

func deviceStatus(_ row: DeviceRow, now: Int64, free: Bool) -> (String, TagTone) {
    if let d = row.dev, d.ban { return ("已停用", .red) }
    if let c = row.card, c.revoke { return ("卡密已作废", .red) }
    if row.effectiveExp > now { return ("正常", .green) }
    if let d = row.dev, d.fromFree, free { return ("免费中", .green) }
    return ("已到期", .orange)
}

private struct DeviceRef: Identifiable {
    let id: String
}

private struct DevDeltaReq: Identifiable {
    let id = UUID()
    let sign: Int
    let title: String
}

private struct GrantTarget: Identifiable {
    let id = UUID()
    let code: String
    let note: String
    let renew: Bool
}

private enum DeviceConfirm: String, Identifiable {
    case ban, recover, delete
    var id: String { rawValue }
}

private struct NoteEditReq: Identifiable {
    let id = UUID()
    let codes: [String]
    let initial: String
}

struct DevicesView: View {
    @Environment(AdminStore.self) private var store
    @State private var search = ""
    @State private var selectMode = false
    @State private var selected = Set<String>()
    @State private var grantTarget: GrantTarget?
    @State private var detailRef: DeviceRef?
    @State private var deltaReq: DevDeltaReq?
    @State private var pendingConfirm: DeviceConfirm?
    @State private var notice: Notice?
    @State private var refreshing = false
    @State private var noteReq: NoteEditReq?

    var body: some View {
        let key = store.activeKey ?? ""
        let st = store.state(for: key)
        let now = AdminFmt.nowMs()
        let rows = filtered(store.deviceRows(key: key))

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
                    if rows.isEmpty {
                        Text("还没有设备授权、免费模式用户或已激活的卡密设备。")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .padding(.vertical, 8)
                    } else {
                        ForEach(rows) { row in
                            deviceRow(row, now: now, free: st.free)
                                .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                                    Button {
                                        editNote(row)
                                    } label: {
                                        Label("改备注", systemImage: "pencil")
                                    }
                                    .tint(.blue)
                                }
                                .contextMenu {
                                    Button {
                                        editNote(row)
                                    } label: {
                                        Label(row.note.isEmpty ? "添加设备备注" : "编辑设备备注", systemImage: "pencil")
                                    }
                                    Button {
                                        copyToPasteboard(row.code)
                                        notice = Notice(kind: .ok, text: "已复制设备码 \(row.code)")
                                    } label: {
                                        Label("复制设备码", systemImage: "doc.on.doc")
                                    }
                                    if let d = row.dev {
                                        Button {
                                            store.toggleDeviceBan(key: key, code: row.code)
                                            notice = Notice(kind: .ok, text: d.ban ? "已恢复该设备（发布后生效）" : "已停用该设备，发布后联网同步即被锁定")
                                        } label: {
                                            Label(d.ban ? "恢复（解除停用）" : "停用该设备", systemImage: d.ban ? "checkmark.circle" : "nosign")
                                        }
                                    }
                                }
                        }
                    }
                } header: {
                    Text("设备列表（\(rows.count)）")
                } footer: {
                    Text("设备直授、新用户试用、免费模式用户（自动登记）与已激活卡密的设备合并展示；有效到期 = 设备直授到期与卡密到期中较晚者。设备左滑或长按即可改备注，点进详情也能改；右上角云朵可拉取 App 上报，加号可按设备直接授权。")
                }
            }
            .listStyle(.insetGrouped)
            .searchable(text: $search, placement: .navigationBarDrawer(displayMode: .always), prompt: "搜索设备码 / 备注 / 卡密 ID")
            .navigationTitle("设备")
            .navigationBarTitleDisplayMode(.inline)
            .projectToolbar()
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button(selectMode ? "完成" : "批量") {
                        selectMode.toggle()
                        if !selectMode { selected.removeAll() }
                    }
                    .disabled(st.devices.isEmpty)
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
                        grantTarget = GrantTarget(code: "", note: "", renew: false)
                    } label: {
                        Image(systemName: "plus.circle.fill")
                    }
                    .disabled(key.isEmpty)
                    .accessibilityLabel("按设备直接授权")
                }
            }
            .safeAreaInset(edge: .bottom) {
                if selectMode {
                    batchBar(devices: st.devices)
                }
            }
            .sheet(item: $grantTarget) { t in
                DeviceGrantView(key: key, prefillCode: t.code, prefillNote: t.note, isRenew: t.renew)
                    .environment(store)
            }
            .sheet(item: $detailRef) { ref in
                DeviceDetailView(key: key, code: ref.id).environment(store)
            }
            .sheet(item: $deltaReq) { req in
                DeltaPickerSheet(title: req.title, sign: req.sign) { mins in
                    applyDelta(req.sign, mins)
                }
                .environment(store)
            }
            .sheet(item: $noteReq) { req in
                DeviceNoteEditor(key: key, codes: req.codes, initialNote: req.initial)
                    .environment(store)
            }
            .confirmationDialog(dialogTitle, isPresented: Binding(
                get: { pendingConfirm != nil },
                set: { if !$0 { pendingConfirm = nil } }
            ), titleVisibility: .visible) {
                if let c = pendingConfirm {
                    switch c {
                    case .ban:
                        Button("确认批量停用（\(selected.count) 台）", role: .destructive) { runConfirm(c) }
                    case .recover:
                        Button("确认批量恢复（\(selected.count) 台）") { runConfirm(c) }
                    case .delete:
                        Button("确认删除（\(selected.count) 台）", role: .destructive) { runConfirm(c) }
                    }
                }
                Button("取消", role: .cancel) { pendingConfirm = nil }
            }
        }
    }

    private var dialogTitle: String {
        guard let c = pendingConfirm else { return "" }
        switch c {
        case .ban: return "批量停用选中的设备？发布后这些设备联网同步即被锁定。"
        case .recover: return "批量恢复正常选中的设备？"
        case .delete: return "删除选中的设备直授记录（已到期会立即失效，发布后生效；已激活卡密不受影响）。继续？"
        }
    }

    private func filtered(_ rows: [DeviceRow]) -> [DeviceRow] {
        let q = search.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        if q.isEmpty { return rows }
        return rows.filter { r in
            if r.code.contains(q) { return true }
            if let d = r.dev, d.note.uppercased().contains(q) { return true }
            if r.note.uppercased().contains(q) { return true }
            if r.cards.contains(where: { $0.id.contains(q) }) { return true }
            return false
        }
    }

    private func deviceRow(_ row: DeviceRow, now: Int64, free: Bool) -> some View {
        let status = deviceStatus(row, now: now, free: free)
        let canSelect = row.dev != nil
        return Button {
            if selectMode {
                guard canSelect else {
                    notice = Notice(kind: .info, text: "该设备来自已激活卡密（未登记设备直授），批量操作只作用于设备直授记录")
                    return
                }
                if selected.contains(row.code) {
                    selected.remove(row.code)
                } else {
                    selected.insert(row.code)
                }
            } else {
                detailRef = DeviceRef(id: row.code)
            }
        } label: {
            HStack(alignment: .top, spacing: 10) {
                if selectMode {
                    if canSelect {
                        Image(systemName: selected.contains(row.code) ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle(selected.contains(row.code) ? AppPalette.accent : Color.secondary)
                            .font(.title3)
                            .padding(.top, 1)
                    } else {
                        TagView(text: "卡", tone: .gray).padding(.top, 2)
                    }
                }
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 6) {
                        Text(row.code)
                            .font(.system(.subheadline, design: .monospaced).weight(.bold))
                        if row.dev == nil {
                            TagView(text: "仅卡密", tone: .gray)
                        }
                        Spacer(minLength: 4)
                        TagView(text: status.0, tone: status.1)
                    }
                    HStack(spacing: 4) {
                        Image(systemName: "calendar.badge.plus").font(.caption2)
                        Text("注册 \(row.registeredAt > 0 ? AdminFmt.time(row.registeredAt) : "—")").font(.caption)
                    }
                    .foregroundStyle(.secondary)

                    if row.effectiveExp > 0 {
                        HStack(spacing: 4) {
                            Image(systemName: "clock").font(.caption2)
                            Text("到期 \(AdminFmt.time(row.effectiveExp))（剩 \(AdminFmt.remain(row.effectiveExp - now))）")
                                .font(.caption)
                                .lineLimit(1)
                        }
                        .foregroundStyle(row.effectiveExp > now ? Color.secondary : Color.orange)
                    } else if let d = row.dev, d.fromFree {
                        Text(free ? "免费模式中，不设到期时间" : "免费模式已关闭，未设到期时间")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        Text("未设到期时间").font(.caption).foregroundStyle(.secondary)
                    }

                    if let card = row.card, row.dev != nil, row.cardExp > row.devExp {
                        Text("含卡密 \(card.id) 到期（设备直授 \(row.devExp > 0 ? AdminFmt.time(row.devExp) : "—")）")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    } else if row.dev == nil, let card = row.card {
                        Text("来自卡密 \(card.id) · 未设备直授")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    } else if let card = row.card, row.dev != nil, row.devExp > row.cardExp {
                        Text("设备直授到期晚于卡密 \(card.id)")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }

                    if !row.note.isEmpty {
                        HStack(alignment: .top, spacing: 4) {
                            Image(systemName: "note.text")
                                .font(.caption2)
                                .padding(.top, 1)
                            Text(row.note)
                                .font(.caption)
                                .lineLimit(3)
                        }
                        .foregroundStyle(.secondary)
                    }
                    if let card = row.card {
                        Text("卡密 \(card.id) 激活\(card.revoke ? "（已作废）" : "")\(card.note.isEmpty ? "" : " · \(card.note)")")
                            .font(.caption2)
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

    private var allSelected: Bool {
        guard let key = store.activeKey else { return false }
        let devices = store.state(for: key).devices
        return !devices.isEmpty && devices.allSatisfy { selected.contains($0.code) }
    }

    private func batchBar(devices: [AdminDevice]) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                Text("已选 \(selected.count) 台")
                    .font(.footnote.weight(.semibold))
                    .padding(.trailing, 2)
                Button(allSelected ? "取消全选" : "全选") {
                    if allSelected {
                        selected.removeAll()
                    } else {
                        selected = Set(devices.map { $0.code })
                    }
                }
                .buttonStyle(.bordered)
                .font(.footnote.weight(.semibold))

                Button {
                    guard requireSelection() else { return }
                    deltaReq = DevDeltaReq(sign: 1, title: "批量增加授权时长")
                } label: {
                    Label("时长", systemImage: "plus.circle")
                }
                .buttonStyle(.bordered)
                .font(.footnote.weight(.semibold))

                Button {
                    guard requireSelection() else { return }
                    deltaReq = DevDeltaReq(sign: -1, title: "批量减少授权时长")
                } label: {
                    Label("时长", systemImage: "minus.circle")
                }
                .buttonStyle(.bordered)
                .font(.footnote.weight(.semibold))

                Button {
                    guard requireSelection() else { return }
                    let picked = store.deviceRows(key: store.activeKey ?? "").filter { selected.contains($0.code) }
                    let notes = Set(picked.map { $0.note })
                    noteReq = NoteEditReq(codes: picked.map { $0.code }, initial: notes.count == 1 ? (picked.first?.note ?? "") : "")
                } label: {
                    Label("备注", systemImage: "pencil")
                }
                .buttonStyle(.bordered)
                .font(.footnote.weight(.semibold))

                Button(role: .destructive) {
                    guard requireSelection() else { return }
                    pendingConfirm = .ban
                } label: {
                    Label("停用", systemImage: "nosign")
                }
                .buttonStyle(.bordered)
                .font(.footnote.weight(.semibold))

                Button {
                    guard requireSelection() else { return }
                    pendingConfirm = .recover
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
            notice = Notice(kind: .err, text: "请先勾选要操作的设备")
            return false
        }
        return true
    }

    private func editNote(_ row: DeviceRow) {
        noteReq = NoteEditReq(codes: [row.code], initial: row.note)
    }

    private func applyDelta(_ sign: Int, _ minutes: Int) {
        guard let key = store.activeKey else { return }
        let codes = Array(selected)
        guard !codes.isEmpty else { return }
        let msg = store.batchDeviceTime(key: key, codes: codes, deltaMinutes: minutes, sign: sign)
        notice = Notice(kind: .ok, text: msg)
        selected.removeAll()
        selectMode = false
    }

    private func runConfirm(_ c: DeviceConfirm) {
        guard let key = store.activeKey else { return }
        let codes = Array(selected)
        pendingConfirm = nil
        guard !codes.isEmpty else { return }
        switch c {
        case .ban:
            store.batchDeviceBan(key: key, codes: codes, ban: true)
            notice = Notice(kind: .ok, text: "已批量停用 \(codes.count) 台设备（发布后生效）")
        case .recover:
            store.batchDeviceBan(key: key, codes: codes, ban: false)
            notice = Notice(kind: .ok, text: "已批量恢复 \(codes.count) 台设备（发布后生效）")
        case .delete:
            store.batchDeviceDelete(key: key, codes: codes)
            notice = Notice(kind: .ok, text: "已删除 \(codes.count) 台设备授权记录（发布后生效）")
        }
        selected.removeAll()
        selectMode = false
    }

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

// MARK: - 按设备直接授权 / 续期

struct DeviceGrantView: View {
    let key: String
    var prefillCode: String = ""
    var prefillNote: String = ""
    var isRenew: Bool = false

    @Environment(AdminStore.self) private var store
    @Environment(\.dismiss) private var dismiss

    enum Mode: String, CaseIterable {
        case minutes = "按时长顺延"
        case datetime = "指定到期时间"
    }

    @State private var code = ""
    @State private var mode: Mode = .minutes
    @State private var amount = 1
    @State private var unit = 1440
    @State private var expireDate = Date().addingTimeInterval(86400)
    @State private var note = ""
    @State private var notice: Notice?
    @State private var loaded = false

    private var existing: AdminDevice? {
        let c = code.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        return store.state(for: key).devices.first(where: { $0.code == c })
    }

    var body: some View {
        NavigationStack {
            Form {
                if let notice = notice {
                    Section { NoticeBanner(notice: notice) }
                }
                Section {
                    TextField("设备码（8 位大写字母/数字，不含 I O 0 1）", text: $code)
                        .font(.system(.body, design: .monospaced))
                        .textInputAutocapitalization(.characters)
                        .autocorrectionDisabled()
                        .onChange(of: code) { _, v in
                            let u = v.uppercased()
                            if u != v { code = u }
                        }
                    if let d = existing {
                        let now = AdminFmt.nowMs()
                        HStack {
                            Text("当前到期")
                            Spacer()
                            Text(d.exp > 0 ? "\(AdminFmt.time(d.exp))（\(d.exp > now ? "剩 \(AdminFmt.remain(d.exp - now))" : "已过期")）" : "—")
                                .foregroundStyle(.secondary)
                        }
                        .font(.footnote)
                        if d.ban {
                            Text("该设备当前为「已停用」，保存后将自动恢复为正常。")
                                .font(.footnote)
                                .foregroundStyle(.orange)
                        }
                    }
                } header: {
                    Text(isRenew ? "续期 / 调整设备授权" : "按设备直接授权")
                } footer: {
                    Text("买家把授权页上的设备码发给你，直接给他开通 / 续期：已有授权在原到期时间上顺延；已过期或新设备从现在起算。")
                }

                Section {
                    Picker("授权方式", selection: $mode) {
                        ForEach(Mode.allCases, id: \.self) { m in
                            Text(m.rawValue).tag(m)
                        }
                    }
                    .pickerStyle(.segmented)
                    if mode == .minutes {
                        DurationPickerView(amount: $amount, unitMinutes: $unit)
                    } else {
                        DatePicker("到期时间", selection: $expireDate, in: Date()..., displayedComponents: [.date, .hourAndMinute])
                    }
                } header: {
                    Text("授权时长")
                } footer: {
                    if mode == .minutes {
                        Text("将增加 \(AdminFmt.deltaName(amount * unit))。")
                    } else {
                        Text("到期时间必须晚于现在：\(AdminFmt.time(Int64(expireDate.timeIntervalSince1970 * 1000)))")
                    }
                }

                Section {
                    TextField("备注（留空则保留原备注，例如买家昵称）", text: $note, axis: .vertical)
                        .lineLimit(2...5)
                } header: {
                    Text("备注")
                } footer: {
                    if isRenew {
                        Text("不修改备注时保持之前设置的备注不变。")
                    }
                }

                Section {
                    Button {
                        save()
                    } label: {
                        HStack {
                            Spacer()
                            Image(systemName: "checkmark.seal.fill")
                            Text("保存设备授权").fontWeight(.semibold)
                            Spacer()
                        }
                    }
                }
            }
            .navigationTitle(isRenew ? "续期 / 调整授权" : "按设备直接授权")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
            }
            .onAppear {
                guard !loaded else { return }
                loaded = true
                if !prefillCode.isEmpty { code = prefillCode.uppercased() }
                if !prefillNote.isEmpty { note = prefillNote }
                let now = Date()
                if isRenew {
                    // 续期 / 调整授权默认直接修改到期时间，并带出当前到期时间
                    mode = .datetime
                    if let d = existing, d.exp > Int64(now.timeIntervalSince1970 * 1000) + 60_000 {
                        expireDate = Date(timeIntervalSince1970: Double(d.exp) / 1000.0)
                    } else {
                        expireDate = now.addingTimeInterval(86400)
                    }
                    if note.isEmpty, let d = existing, !d.note.isEmpty { note = d.note }
                }
            }
        }
    }

    private func save() {
        let c = code.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        do {
            let msg: String
            if mode == .minutes {
                msg = try store.saveDeviceGrant(
                    key: key, code: c, mode: .minutes, minutes: amount * unit, expireAt: 0,
                    note: note.trimmingCharacters(in: .whitespacesAndNewlines)
                )
            } else {
                msg = try store.saveDeviceGrant(
                    key: key, code: c, mode: .datetime, minutes: 0,
                    expireAt: Int64(expireDate.timeIntervalSince1970 * 1000),
                    note: note.trimmingCharacters(in: .whitespacesAndNewlines)
                )
            }
            notice = Notice(kind: .ok, text: msg)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { dismiss() }
        } catch let e as AdminError {
            notice = Notice(kind: .err, text: e.message)
        } catch {
            notice = Notice(kind: .err, text: "保存失败：\(error.localizedDescription)")
        }
    }
}

// MARK: - 设备详情

struct DeviceDetailView: View {
    let key: String
    let code: String

    @Environment(AdminStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var notice: Notice?
    @State private var showGrant = false
    @State private var confirmDelete = false
    @State private var grantNote = ""
    @State private var noteReq: NoteEditReq?

    private var row: DeviceRow? {
        store.deviceRows(key: key).first(where: { $0.code == code })
    }

    private var free: Bool {
        store.state(for: key).free
    }

    var body: some View {
        NavigationStack {
            Form {
                if let notice = notice {
                    Section { NoticeBanner(notice: notice) }
                }
                if let r = row {
                    let now = AdminFmt.nowMs()
                    let status = deviceStatus(r, now: now, free: free)
                    Section {
                        infoRow("设备码", r.code)
                        HStack {
                            Text("状态")
                            Spacer()
                            TagView(text: status.0, tone: status.1)
                        }
                        infoRow("注册时间", r.registeredAt > 0 ? AdminFmt.time(r.registeredAt) : "—")
                        if r.effectiveExp > 0 {
                            infoRow("有效到期", "\(AdminFmt.time(r.effectiveExp))（\(r.effectiveExp > now ? "剩 \(AdminFmt.remain(r.effectiveExp - now))" : "已到期")）")
                        } else if let d = r.dev, d.fromFree {
                            infoRow("有效到期", free ? "免费模式中，不设到期时间" : "免费模式已关闭，未设到期时间")
                        } else {
                            infoRow("有效到期", "—")
                        }
                        if let d = r.dev {
                            infoRow("设备直授到期", d.exp > 0 ? AdminFmt.time(d.exp) : "—")
                        } else {
                            infoRow("设备直授", "未登记（仅来自卡密）")
                        }
                    } header: {
                        Text("设备信息")
                    }

                    Section {
                        HStack(alignment: .top) {
                            Text(r.note.isEmpty ? "未填写备注" : r.note)
                                .foregroundStyle(r.note.isEmpty ? .secondary : .primary)
                                .textSelection(.enabled)
                            Spacer(minLength: 8)
                            Button {
                                noteReq = NoteEditReq(codes: [r.code], initial: r.note)
                            } label: {
                                Label(r.note.isEmpty ? "添加" : "修改", systemImage: "pencil")
                                    .font(.footnote.weight(.semibold))
                            }
                            .buttonStyle(.borderless)
                        }
                    } header: {
                        Text("设备备注")
                    } footer: {
                        Text(r.dev == nil
                             ? "该设备来自已激活卡密（未设备直授），备注只保存在本机管理台，不影响卡密使用。"
                             : "备注可随时修改，不会改变授权时长或状态；保存后自动发布到授权清单。")
                    }

                    if let card = r.card {
                        Section {
                            infoRow("卡密 ID", card.id)
                            infoRow("类型", AdminFmt.typeName(card.minutes))
                            let cs = cardStatus(card, now: now)
                            HStack {
                                Text("卡密状态")
                                Spacer()
                                TagView(text: cs.0, tone: cs.1)
                            }
                            infoRow("卡密到期", card.expireAt > 0 ? AdminFmt.time(card.expireAt) : "—")
                            infoRow("激活时间", card.activatedAt > 0 ? AdminFmt.time(card.activatedAt) : "—")
                            if !card.note.isEmpty { infoRow("备注", card.note) }
                        } header: {
                            Text("关联卡密")
                        } footer: {
                            Text("卡密作废 / 换绑后，原设备不能继续凭该卡密使用；只想给卡密续期，请在「卡密」页调整该卡密到期时间或让用户输入新卡密。")
                        }
                    }

                    Section {
                        if let d = r.dev {
                            Button {
                                // 用合并后的有效备注（含仅卡密设备保存的备注），避免续期时把备注清空
                                grantNote = r.note
                                showGrant = true
                            } label: {
                                Label("续期 / 调整授权", systemImage: "clock.arrow.circlepath")
                            }
                            Button {
                                store.toggleDeviceBan(key: key, code: code)
                                notice = Notice(kind: .ok, text: d.ban ? "已恢复该设备（发布后生效）" : "已停用该设备，发布后联网同步即被锁定")
                            } label: {
                                Label(d.ban ? "恢复（解除停用）" : "停用该设备",
                                      systemImage: d.ban ? "checkmark.circle" : "nosign")
                                    .foregroundStyle(d.ban ? Color.green : Color.red)
                            }
                            Button(role: .destructive) {
                                confirmDelete = true
                            } label: {
                                Label("删除设备直授记录", systemImage: "trash")
                            }
                        } else {
                            Button {
                                grantNote = r.note.isEmpty ? "卡密 \(r.card?.id ?? "") 激活" : r.note
                                showGrant = true
                            } label: {
                                Label("转为设备直授", systemImage: "person.crop.circle.badge.plus")
                            }
                            Text("该设备目前只来自已激活卡密。转为设备直授后会登记到设备列表，可独立续期、停用或删除（发布后生效）。")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                    }
                } else {
                    Text("该设备记录已不存在").foregroundStyle(.secondary)
                }
            }
            .navigationTitle("设备 \(code)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
            .sheet(isPresented: $showGrant) {
                DeviceGrantView(key: key, prefillCode: code, prefillNote: grantNote, isRenew: row?.dev != nil)
                    .environment(store)
            }
            .sheet(item: $noteReq) { req in
                DeviceNoteEditor(key: key, codes: req.codes, initialNote: req.initial)
                    .environment(store)
            }
            .confirmationDialog("删除该设备的直授记录？（已激活的卡密不受影响；已到期会立即失效，发布后生效）",
                                isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("删除设备直授记录", role: .destructive) {
                    store.deleteDevice(key: key, code: code)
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
            Text(value)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.trailing)
        }
    }
}


// MARK: - 设备备注编辑（单台 / 批量通用）

/// 直接编辑设备备注名称：打开即可改写，不要求先续期；留空保存即清除。
/// 可多行、不限字数、不改动授权时长与停用状态；设备直授备注随清单发布，仅卡密设备备注只存本机。
struct DeviceNoteEditor: View {
    let key: String
    /// 要改备注的设备码（1 台为单台编辑，多台为批量设置同一备注）
    let codes: [String]
    var initialNote: String = ""

    @Environment(AdminStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var loaded = false

    private var isBatch: Bool { codes.count > 1 }
    private var singleCode: String { codes.first ?? "" }
    private var cardOnlySingle: Bool {
        guard codes.count == 1 else { return false }
        return !store.state(for: key).devices.contains { $0.code == singleCode }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    if isBatch {
                        HStack {
                            Text("已选设备")
                            Spacer()
                            Text("\(codes.count) 台").foregroundStyle(.secondary)
                        }
                        Text(codes.joined(separator: "  "))
                            .font(.system(.caption, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                    } else {
                        HStack {
                            Text("设备码")
                            Spacer()
                            Text(singleCode)
                                .font(.system(.body, design: .monospaced).weight(.semibold))
                                .textSelection(.enabled)
                        }
                        if cardOnlySingle {
                            TagView(text: "仅卡密（未设备直授）", tone: .gray)
                        }
                    }
                } header: {
                    Text("设备")
                } footer: {
                    if isBatch {
                        Text("保存后会把下面填写的备注写入这 \(codes.count) 台设备（原备注会被覆盖）；留空保存即清除它们的备注。")
                    } else if cardOnlySingle {
                        Text("该设备来自已激活卡密，备注只保存在本机管理台，不影响卡密使用。")
                    } else {
                        Text("备注会随授权清单发布到 GitHub，可用于记录买家昵称、渠道等，列表顶部搜索框可直接搜备注。")
                    }
                }

                Section {
                    TextField("设备备注名称（可留空，支持多行）", text: $text, axis: .vertical)
                        .lineLimit(3...12)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    if !text.isEmpty {
                        HStack {
                            Spacer()
                            Text("\(text.count) 字")
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                        }
                    }
                } header: {
                    Text("备注名称")
                } footer: {
                    Text("只改备注，不会改变授权时长、到期时间与停用状态；保存后立即生效。")
                }
            }
            .navigationTitle(isBatch ? "批量改设备备注" : "编辑设备备注")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") { save() }
                        .fontWeight(.semibold)
                }
            }
            .onAppear {
                guard !loaded else { return }
                loaded = true
                text = initialNote
            }
        }
    }

    private func save() {
        if isBatch {
            _ = store.batchSetDeviceNote(key: key, codes: codes, note: text)
        } else {
            _ = store.setDeviceNote(key: key, code: singleCode, note: text)
        }
        dismiss()
    }
}
