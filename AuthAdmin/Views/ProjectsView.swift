import SwiftUI

struct ProjectsView: View {
    @Environment(AdminStore.self) private var store
    @State private var notice: Notice?
    @State private var syncing = false
    @State private var showImport = false

    var body: some View {
        NavigationStack {
            List {
                if let notice = notice {
                    NoticeBanner(notice: notice)
                }
                Section {
                    ForEach(store.projects) { p in
                        projectRow(p)
                    }
                } header: {
                    Text("授权项目（\(store.projects.count)）")
                } footer: {
                    Text("点击项目切换当前项目；卡密、设备、运营三个页面均作用于当前项目。")
                }

                Section {
                    Button {
                        syncNow()
                    } label: {
                        HStack(spacing: 8) {
                            if syncing {
                                ProgressView()
                            } else {
                                Image(systemName: "arrow.triangle.2.circlepath")
                            }
                            Text(syncing ? "正在扫描 GitHub 仓库与分支…" : "同步 GitHub 分支（自动增 / 删项目）")
                            Spacer()
                        }
                    }
                    .disabled(syncing)
                } header: {
                    Text("多项目分支同步")
                } footer: {
                    Text("扫描 GitHub 上包含 auth.json 的分支：发现新分支自动新增授权项目（沿用同仓库项目的私钥、前缀与 Token，并自动拉取云端清单）；分支被删除或移除 auth.json 后自动移除对应项目。检查失败的仓库会跳过，不会误删。")
                }

                Section {
                    ShareLink(item: store.exportConfigText(), preview: SharePreview("授权管理台配置", image: Image(systemName: "doc.text"))) {
                        Label("导出全部配置（迁移到新手机）", systemImage: "square.and.arrow.up")
                    }
                    Button {
                        showImport = true
                    } label: {
                        Label("导入 / 更新配置文件", systemImage: "square.and.arrow.down")
                    }
                } header: {
                    Text("配置与备份")
                } footer: {
                    Text("导出的配置包含所有项目的授权私钥、GitHub Token 与卡密 / 设备记录，仅用于自己换机迁移，切勿发给他人或上传到公开仓库。")
                }

                Section {
                    HStack {
                        Text("数据保存位置")
                        Spacer()
                        Text("仅本机 App 沙盒").foregroundStyle(.secondary)
                    }
                    .font(.footnote)
                } header: {
                    Text("关于")
                } footer: {
                    Text("授权管理台 1.0.1 · 与电脑端后台共用同一套授权协议（ECDSA P-256 签名清单与卡密，卡密前缀与各 App 内置公钥一一对应）。")
                }
            }
            .navigationTitle("项目")
            .navigationBarTitleDisplayMode(.inline)
            .projectToolbar()
            .sheet(isPresented: $showImport) {
                ConfigImportView(isInitial: false).environment(store)
            }
        }
    }

    private func projectRow(_ p: ProjectDef) -> some View {
        let st = store.state(for: p.key)
        let active = p.key == store.activeKey
        return Button {
            store.selectProject(p.key)
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Image(systemName: active ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle(active ? AppPalette.accent : Color.secondary)
                    Text(p.appName).font(.headline).foregroundStyle(.primary)
                    TagView(text: p.cardPrefix, tone: .blue)
                    Spacer()
                }
                HStack(spacing: 6) {
                    Image(systemName: "chevron.left.forwardslash.chevron.right")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Text("\(p.repoFull) @ \(p.repoBranch)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                HStack(spacing: 6) {
                    TagView(text: "卡密 \(st.cards.count)", tone: .gray)
                    TagView(text: "设备 \(st.devices.count)", tone: .gray)
                    if st.free {
                        TagView(text: "免费模式", tone: .green)
                    } else {
                        TagView(text: "收费模式", tone: .orange)
                    }
                    if st.trialMin > 0 {
                        TagView(text: "试用 \(AdminFmt.trialName(st.trialMin))", tone: .purple)
                    }
                }
                if st.dirty {
                    TagView(text: "有未发布改动", tone: .red)
                }
            }
            .padding(.vertical, 2)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func syncNow() {
        guard !syncing else { return }
        syncing = true
        notice = Notice(kind: .info, text: "正在扫描 GitHub 仓库与分支…")
        Task {
            let r = await store.syncProjects()
            syncing = false
            notice = Notice(kind: r.ok ? .ok : .err, text: r.message)
        }
    }
}
