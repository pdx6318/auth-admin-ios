import SwiftUI

struct IssueCardsView: View {
    let key: String
    var onIssued: (() -> Void)?

    @Environment(AdminStore.self) private var store
    @Environment(\.dismiss) private var dismiss

    enum IssueType: String, CaseIterable {
        case trial1h = "试用 1 小时"
        case day = "天卡（24 小时）"
        case week = "周卡（7 天）"
        case month = "月卡（30 天）"
        case custom = "自定义分钟数"
    }

    @State private var type: IssueType = .day
    @State private var customMinutes = ""
    @State private var count = 1
    @State private var device = ""
    @State private var note = ""
    @State private var notice: Notice?
    @State private var created: [AdminCard] = []

    private var minutes: Int? {
        switch type {
        case .trial1h: return 60
        case .day: return 1440
        case .week: return 10080
        case .month: return 43200
        case .custom:
            let v = Int(customMinutes.trimmingCharacters(in: .whitespaces)) ?? 0
            return v > 0 ? v : nil
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                if let notice = notice {
                    Section { NoticeBanner(notice: notice) }
                }
                Section {
                    Picker("卡密类型", selection: $type) {
                        ForEach(IssueType.allCases, id: \.self) { t in
                            Text(t.rawValue).tag(t)
                        }
                    }
                    if type == .custom {
                        HStack {
                            TextField("分钟数", text: $customMinutes)
                                .keyboardType(.numberPad)
                            Text("分钟").foregroundStyle(.secondary)
                        }
                    }
                    Stepper(value: $count, in: 1...50) {
                        HStack {
                            Text("生成数量")
                            Spacer()
                            Text("\(count) 张").foregroundStyle(.secondary)
                        }
                    }
                    TextField("限定设备码（可选，8 位大写字母/数字）", text: $device)
                        .textInputAutocapitalization(.characters)
                        .autocorrectionDisabled()
                        .onChange(of: device) { _, v in
                            let u = v.uppercased()
                            if u != v { device = u }
                        }
                    TextField("备注（可选）", text: $note)
                } header: {
                    Text("生成卡密")
                } footer: {
                    Text("卡密从用户在手机上激活成功那一刻开始计时。前缀 \(store.def(for: key)?.cardPrefix ?? "")；卡密格式：前缀.卡密ID.时长分钟.设备码|0.签发时间.签名。")
                }

                Section {
                    Button {
                        issue()
                    } label: {
                        HStack {
                            Spacer()
                            Image(systemName: "key.fill")
                            Text("生成卡密").fontWeight(.semibold)
                            Spacer()
                        }
                    }
                }

                if !created.isEmpty {
                    Section {
                        ForEach(created) { c in
                            VStack(alignment: .leading, spacing: 6) {
                                Text(c.raw)
                                    .font(.system(.caption, design: .monospaced))
                                    .textSelection(.enabled)
                                    .lineLimit(4)
                                HStack(spacing: 6) {
                                    TagView(text: AdminFmt.typeName(c.minutes), tone: .blue)
                                    Text("ID \(c.id)").font(.caption2).foregroundStyle(.secondary)
                                    Spacer()
                                    Button {
                                        copyToPasteboard(c.raw)
                                        notice = Notice(kind: .ok, text: "已复制卡密 \(c.id)")
                                    } label: {
                                        Label("复制", systemImage: "doc.on.doc").font(.caption)
                                    }
                                }
                            }
                            .padding(.vertical, 2)
                        }
                        Button {
                            copyToPasteboard(created.map { $0.raw }.joined(separator: "\n"))
                            notice = Notice(kind: .ok, text: "已复制全部 \(created.count) 张卡密")
                        } label: {
                            Label("复制全部卡密", systemImage: "doc.on.doc.fill")
                                .frame(maxWidth: .infinity)
                        }
                    } header: {
                        Text("刚生成的卡密（\(created.count) 张）")
                    } footer: {
                        Text("已保存到本机列表并标记为「未发布改动」。请到「运营 → 授权清单发布」签名并发布到 GitHub 后，卡密才会在 App 上生效。")
                    }
                }
            }
            .navigationTitle("生成卡密")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
            }
        }
    }

    private func issue() {
        guard let mins = minutes else {
            notice = Notice(kind: .err, text: "请填写正确的分钟数")
            return
        }
        let dev = device.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        do {
            let list = try store.issueCards(
                key: key, minutes: mins, count: count, device: dev,
                note: note.trimmingCharacters(in: .whitespacesAndNewlines)
            )
            created = list
            notice = Notice(kind: .ok, text: "已生成 \(list.count) 张卡密并保存（未发布），复制后请到「运营」发布清单。")
            onIssued?()
        } catch let e as AdminError {
            notice = Notice(kind: .err, text: e.message)
        } catch {
            notice = Notice(kind: .err, text: "生成失败：\(error.localizedDescription)")
        }
    }
}
