import SwiftUI
import UIKit
import UniformTypeIdentifiers

enum AppPalette {
    static let accent = Color(red: 0.27, green: 0.35, blue: 0.86)
    static let bg = Color(uiColor: .systemGroupedBackground)
    static let card = Color(uiColor: .secondarySystemGroupedBackground)
}

struct Notice: Equatable {
    enum Kind: Equatable { case ok, err, info }
    let kind: Kind
    let text: String
}

struct NoticeBanner: View {
    let notice: Notice

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: icon)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(color)
                .padding(.top, 1)
            Text(notice.text)
                .font(.footnote)
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(10)
        .background(color.opacity(0.13), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .listRowInsets(EdgeInsets(top: 6, leading: 14, bottom: 6, trailing: 14))
        .listRowBackground(Color.clear)
    }

    private var color: Color {
        switch notice.kind {
        case .ok: return .green
        case .err: return .red
        case .info: return .blue
        }
    }

    private var icon: String {
        switch notice.kind {
        case .ok: return "checkmark.circle.fill"
        case .err: return "exclamationmark.triangle.fill"
        case .info: return "info.circle.fill"
        }
    }
}

enum TagTone {
    case green, red, orange, blue, gray, purple

    var fg: Color {
        switch self {
        case .green: return .green
        case .red: return .red
        case .orange: return .orange
        case .blue: return .blue
        case .gray: return .secondary
        case .purple: return .purple
        }
    }
}

struct TagView: View {
    let text: String
    var tone: TagTone = .blue

    var body: some View {
        Text(text)
            .font(.caption2.weight(.semibold))
            .lineLimit(1)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(tone.fg.opacity(0.15), in: Capsule())
            .foregroundStyle(tone.fg)
    }
}

/// 生成 / 发布等操作后的短暂提示条（显示在页面顶部）
struct ToastBanner: View {
    let text: String
    let kind: Notice.Kind

    var body: some View {
        NoticeBanner(notice: Notice(kind: kind, text: text))
    }
}

func copyToPasteboard(_ text: String) {
    UIPasteboard.general.string = text
}

/// 时长选择：数量 + 单位（分钟 / 小时 / 天 / 周 / 月 / 年）
struct DurationPickerView: View {
    @Binding var amount: Int
    @Binding var unitMinutes: Int

    static let units: [(label: String, minutes: Int)] = [
        ("分钟", 1), ("小时", 60), ("天", 1440), ("周", 10080), ("月", 43200), ("年", 525600)
    ]

    var totalMinutes: Int { max(1, amount) * max(1, unitMinutes) }

    var body: some View {
        HStack(spacing: 12) {
            TextField("数量", value: $amount, format: .number)
                .keyboardType(.numberPad)
                .textFieldStyle(.roundedBorder)
                .frame(width: 84)
            Picker("单位", selection: $unitMinutes) {
                ForEach(Self.units, id: \.minutes) { u in
                    Text(u.label).tag(u.minutes)
                }
            }
            .pickerStyle(.menu)
            .labelsHidden()
            Spacer(minLength: 0)
            Text("= \(AdminFmt.deltaName(totalMinutes))")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .onChange(of: amount) { _, v in
            if v < 1 { amount = 1 }
            if v > 60000 { amount = 60000 }
        }
    }
}

/// 批量加减时长弹层
struct DeltaPickerSheet: View {
    let title: String
    let sign: Int
    let onApply: (Int) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var amount = 1
    @State private var unit = 1440

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    DurationPickerView(amount: $amount, unitMinutes: $unit)
                    Text(sign > 0
                         ? "将为选中记录增加 \(AdminFmt.deltaName(amount * unit))；已过期的记录从当前时间起算。"
                         : "将为选中记录减少 \(AdminFmt.deltaName(amount * unit))；到期时间最少减到当前时间（不会小于 0），未激活卡密时长最少保留 1 分钟。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                Section {
                    Button {
                        onApply(amount * unit)
                        dismiss()
                    } label: {
                        Text(sign > 0 ? "确认增加" : "确认减少")
                            .frame(maxWidth: .infinity)
                            .fontWeight(.semibold)
                    }
                }
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium])
    }
}

/// 通用「粘贴 / 文件导入」弹层（用于导入配置、导入项目备份）
struct TextImportSheet: View {
    let title: String
    let hint: String
    let actionTitle: String
    let onImport: (String) throws -> String
    var onDone: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var input = ""
    @State private var notice: Notice?
    @State private var showFile = false

    var body: some View {
        NavigationStack {
            Form {
                if let notice = notice {
                    Section { NoticeBanner(notice: notice) }
                }
                Section {
                    TextEditor(text: $input)
                        .font(.system(.footnote, design: .monospaced))
                        .frame(minHeight: 200)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                } header: {
                    Text("粘贴内容")
                } footer: {
                    Text(hint).font(.footnote)
                }
                Section {
                    Button {
                        if let s = UIPasteboard.general.string { input = s }
                    } label: {
                        Label("从剪贴板粘贴", systemImage: "doc.on.clipboard")
                    }
                    Button {
                        showFile = true
                    } label: {
                        Label("从文件导入（.json / .txt）", systemImage: "folder")
                    }
                }
                Section {
                    Button {
                        do {
                            let msg = try onImport(input)
                            notice = Notice(kind: .ok, text: msg)
                            input = ""
                            onDone(msg)
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { dismiss() }
                        } catch let e as AdminError {
                            notice = Notice(kind: .err, text: e.message)
                        } catch {
                            notice = Notice(kind: .err, text: error.localizedDescription)
                        }
                    } label: {
                        Text(actionTitle).frame(maxWidth: .infinity).fontWeight(.semibold)
                    }
                    .disabled(input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
            }
            .fileImporter(isPresented: $showFile, allowedContentTypes: [.json, .plainText, .text, .data]) { result in
                if case .success(let url) = result {
                    let ok = url.startAccessingSecurityScopedResource()
                    defer { if ok { url.stopAccessingSecurityScopedResource() } }
                    if let data = try? Data(contentsOf: url), let text = String(data: data, encoding: .utf8) {
                        input = text
                    } else {
                        notice = Notice(kind: .err, text: "无法读取该文件（请确认为 UTF-8 文本）")
                    }
                }
            }
        }
    }
}

/// 顶部项目切换菜单（各标签页共用）
struct ProjectSwitcherMenu: View {
    @Environment(AdminStore.self) private var store

    var body: some View {
        Menu {
            ForEach(store.projects) { p in
                Button {
                    store.selectProject(p.key)
                } label: {
                    if p.key == store.activeKey {
                        Label("\(p.appName) · \(p.cardPrefix)（\(p.repoBranch)）", systemImage: "checkmark.circle.fill")
                    } else {
                        Label("\(p.appName) · \(p.cardPrefix)（\(p.repoBranch)）", systemImage: "circle")
                    }
                }
            }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "shippingbox.fill").font(.caption)
                Text(store.activeDef?.appName ?? "选择项目").font(.headline)
                Text(store.activeDef?.cardPrefix ?? "").font(.caption.weight(.bold))
                    .padding(.horizontal, 5).padding(.vertical, 1)
                    .background(AppPalette.accent.opacity(0.15), in: Capsule())
                    .foregroundStyle(AppPalette.accent)
                Image(systemName: "chevron.down").font(.caption2.weight(.bold)).foregroundStyle(.secondary)
            }
            .foregroundStyle(.primary)
        }
    }
}

/// 导航栏「签名发布」小按钮（各标签页共用）：点击立即签名发布；橙点=有未发布改动，红点=自动发布失败
struct PublishToolbarButton: View {
    @Environment(AdminStore.self) private var store
    @State private var resultText = ""
    @State private var showResult = false

    var body: some View {
        let key = store.activeKey ?? ""
        let st = store.state(for: key)
        let busy = store.publishingKeys.contains(key)
        let pending = store.autoPublishKeys.contains(key)
        let failed = store.autoPublishError(for: key) != nil
        Button {
            guard let k = store.activeKey else { return }
            Task {
                let r = await store.publish(key: k)
                resultText = r.message
                showResult = true
            }
        } label: {
            HStack(spacing: 4) {
                if busy {
                    ProgressView().controlSize(.mini)
                } else {
                    Image(systemName: "arrow.up.circle.fill")
                        .font(.caption)
                    Text("发布")
                        .font(.caption.weight(.semibold))
                    if st.dirty {
                        Circle()
                            .fill(failed ? Color.red : Color.orange)
                            .frame(width: 6, height: 6)
                    }
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(AppPalette.accent.opacity(0.13), in: Capsule())
            .foregroundStyle(AppPalette.accent)
        }
        .buttonStyle(.plain)
        .disabled(busy || store.activeKey == nil)
        .accessibilityLabel("签名发布")
        .alert("签名发布", isPresented: $showResult) {
            Button("好的", role: .cancel) { }
        } message: {
            Text(resultText)
        }
    }
}

extension View {
    /// 让 NavigationStack 标题栏显示项目切换菜单与「签名发布」小按钮
    func projectToolbar() -> some View {
        toolbar {
            ToolbarItem(placement: .principal) { ProjectSwitcherMenu() }
            ToolbarItem(placement: .topBarTrailing) { PublishToolbarButton() }
        }
    }
}
