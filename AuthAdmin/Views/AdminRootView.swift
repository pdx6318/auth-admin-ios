import SwiftUI
import UniformTypeIdentifiers

@main
struct AuthAdminApp: App {
    var body: some Scene {
        WindowGroup {
            AdminRootView()
        }
    }
}

struct AdminRootView: View {
    @State private var store = AdminStore.shared

    var body: some View {
        Group {
            if store.projects.isEmpty {
                ConfigImportView(isInitial: true)
            } else {
                MainTabView()
            }
        }
        .environment(store)
        .tint(AppPalette.accent)
        .onAppear { store.bootstrap() }
    }
}

struct MainTabView: View {
    @State private var tab = 0

    var body: some View {
        TabView(selection: $tab) {
            ProjectsView()
                .tabItem { Label("项目", systemImage: "shippingbox.fill") }
                .tag(0)
            CardsView()
                .tabItem { Label("卡密", systemImage: "key.fill") }
                .tag(1)
            DevicesView()
                .tabItem { Label("设备", systemImage: "iphone.gen3") }
                .tag(2)
            PolicyView()
                .tabItem { Label("运营", systemImage: "gearshape.2.fill") }
                .tag(3)
        }
    }
}

/// 首次启动 / 手动导入配置页
struct ConfigImportView: View {
    var isInitial: Bool = false

    @Environment(AdminStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var input = ""
    @State private var notice: Notice?
    @State private var showFile = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    header
                    if let notice = notice {
                        NoticeBanner(notice: notice)
                    }
                    stepsCard
                    inputCard
                    actionButtons
                }
                .padding(16)
            }
            .background(AppPalette.bg.ignoresSafeArea())
            .navigationTitle(isInitial ? "授权管理台" : "导入配置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if !isInitial {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("关闭") { dismiss() }
                    }
                }
            }
            .fileImporter(isPresented: $showFile, allowedContentTypes: [.json, .plainText, .text, .data]) { result in
                handleFile(result)
            }
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            Image(systemName: "key.horizontal.fill")
                .font(.title2.weight(.semibold))
                .foregroundStyle(.white)
                .frame(width: 46, height: 46)
                .background(AppPalette.accent, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            VStack(alignment: .leading, spacing: 3) {
                Text("授权管理台").font(.title2.weight(.bold))
                Text("抢购助手 · 卡密 / 设备 / 授权清单管理（iPhone 版）")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var stepsCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("使用前先导入配置（只需一次）", systemImage: "arrow.down.doc.fill")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(AppPalette.accent)
            step(1, "在电脑上运行「抢购助手iOS授权后台」里的「生成iOS管理台配置.bat」，会生成配置文本并复制到剪贴板（文件：ios-admin-config.txt）。")
            step(2, "把配置文本发到手机（例如微信「文件传输助手」发给自己），在手机上长按复制全部文本。")
            step(3, "回到这里点「从剪贴板粘贴」→「导入配置」。配置包含各项目的授权私钥与 GitHub Token，只保存在本机，请勿发给他人。")
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(AppPalette.card, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private func step(_ n: Int, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Text("\(n)")
                .font(.caption.weight(.bold))
                .foregroundStyle(.white)
                .frame(width: 18, height: 18)
                .background(AppPalette.accent, in: Circle())
            Text(text).font(.footnote).foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var inputCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("配置内容").font(.subheadline.weight(.semibold))
            ZStack(alignment: .topLeading) {
                if input.isEmpty {
                    Text("在此粘贴配置文本（{\"projects\":[...]} 或整段 Base64）")
                        .font(.footnote)
                        .foregroundStyle(.tertiary)
                        .padding(.top, 8)
                        .padding(.leading, 5)
                }
                TextEditor(text: $input)
                    .font(.system(.caption, design: .monospaced))
                    .frame(minHeight: 170)
                    .scrollContentBackground(.hidden)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
            }
            .padding(6)
            .background(Color(uiColor: .tertiarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            HStack(spacing: 10) {
                Button {
                    if let s = UIPasteboard.general.string {
                        input = s
                        notice = Notice(kind: .info, text: "已粘贴剪贴板内容（\(s.count) 字符）")
                    } else {
                        notice = Notice(kind: .err, text: "剪贴板为空")
                    }
                } label: {
                    Label("从剪贴板粘贴", systemImage: "doc.on.clipboard")
                        .font(.footnote.weight(.semibold))
                }
                .buttonStyle(.bordered)
                Button {
                    showFile = true
                } label: {
                    Label("从文件导入", systemImage: "folder")
                        .font(.footnote.weight(.semibold))
                }
                .buttonStyle(.bordered)
                Spacer()
            }
        }
        .padding(14)
        .background(AppPalette.card, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private var actionButtons: some View {
        Button {
            doImport()
        } label: {
            Text("导入配置并开始使用")
                .font(.headline)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 6)
        }
        .buttonStyle(.borderedProminent)
        .disabled(input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }

    private func doImport() {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty {
            notice = Notice(kind: .err, text: "请先粘贴配置文本")
            return
        }
        do {
            let msg = try store.importConfigText(text)
            notice = Notice(kind: .ok, text: msg)
            input = ""
            if !isInitial {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { dismiss() }
            }
        } catch let e as AdminError {
            notice = Notice(kind: .err, text: e.message)
        } catch {
            notice = Notice(kind: .err, text: "导入失败：\(error.localizedDescription)")
        }
    }

    private func handleFile(_ result: Result<URL, Error>) {
        guard case .success(let url) = result else { return }
        let ok = url.startAccessingSecurityScopedResource()
        defer { if ok { url.stopAccessingSecurityScopedResource() } }
        do {
            let data = try Data(contentsOf: url)
            if let text = String(data: data, encoding: .utf8) {
                input = text
                notice = Notice(kind: .info, text: "已读取文件 \(url.lastPathComponent)（\(text.count) 字符），请点「导入配置并开始使用」")
            } else {
                notice = Notice(kind: .err, text: "文件不是 UTF-8 文本")
            }
        } catch {
            notice = Notice(kind: .err, text: "读取文件失败：\(error.localizedDescription)")
        }
    }
}
