import Foundation

struct AdminError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

struct ManifestFetchResult {
    let text: String
    let source: String
    let updatedAt: Int64
}

/// App 激活 / 试用 / 免费模式上报条目（ntfy 消息 `DXREP1|...`）
struct RawReport {
    let cardId: String
    let device: String
    let act: Int64
    let exp: Int64
    let minutes: Int
    let state: String
    let body: String
    let sig: String
    let timeMs: Int64
}

/// 管理台网络层：GitHub 清单读写、Token 检查、ntfy 上报拉取、分支扫描
enum AdminAPI {
    static let userAgent = "AuthAdmin-iOS/1.0"

    // MARK: - 读取远程清单（多源并发：GitHub API / 实时反代 / CDN 兜底）

    private struct SourceSpec {
        let url: String
        let headers: [String: String]
        let cdn: Bool
        let tag: String
    }

    private enum FetchOutcome: Sendable {
        case ok(text: String, source: String, updatedAt: Int64, cdn: Bool)
        case fail
        case timeout
    }

    private static func sources(for def: ProjectDef) -> [SourceSpec] {
        let owner = def.repoOwner
        let repo = def.repoName
        let branch = def.repoBranch.isEmpty ? "main" : def.repoBranch
        let ownerEnc = owner.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? owner
        let repoEnc = repo.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? repo
        let branchEnc = branch.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? branch
        let branchQ = branch.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? branch
        var list: [SourceSpec] = []

        let token = def.token.trimmingCharacters(in: .whitespacesAndNewlines)
        if !token.isEmpty {
            let api = "https://api.github.com/repos/\(ownerEnc)/\(repoEnc)/contents/auth.json?ref=\(branchQ)"
            list.append(SourceSpec(url: api, headers: [
                "Authorization": "Bearer \(token)",
                "Accept": "application/vnd.github.raw+json",
                "X-GitHub-Api-Version": "2022-11-28"
            ], cdn: false, tag: "GitHub API"))
        }

        let raw = "https://raw.githubusercontent.com/\(ownerEnc)/\(repoEnc)/\(branchEnc)/auth.json"
        let live = [
            raw,
            "https://gh-proxy.org/\(raw)",
            "https://hk.gh-proxy.com/\(raw)",
            "https://gh-proxy.com/\(raw)",
            "https://ghproxy.net/\(raw)",
            "https://raw.gitmirror.com/\(ownerEnc)/\(repoEnc)/\(branchEnc)/auth.json)"
        ]
        for (i, u) in live.enumerated() {
            list.append(SourceSpec(url: u, headers: [:], cdn: false, tag: i == 0 ? "raw.githubusercontent" : "实时镜像"))
        }
        let cdnList = [
            "https://fastly.jsdelivr.net/gh/\(ownerEnc)/\(repoEnc)@\(branchEnc)/auth.json",
            "https://gcore.jsdelivr.net/gh/\(ownerEnc)/\(repoEnc)@\(branchEnc)/auth.json",
            "https://testingcf.jsdelivr.net/gh/\(ownerEnc)/\(repoEnc)@\(branchEnc)/auth.json",
            "https://cdn.jsdelivr.net/gh/\(ownerEnc)/\(repoEnc)@\(branchEnc)/auth.json"
        ]
        for u in cdnList {
            list.append(SourceSpec(url: u, headers: [:], cdn: true, tag: "jsDelivr CDN"))
        }
        return list
    }

    private static func fetchText(_ spec: SourceSpec, timeout: TimeInterval = 7) async -> String? {
        let sep = spec.url.contains("?") ? "&" : "?"
        let stamp = AdminFmt.nowMs()
        guard let url = URL(string: spec.url + sep + "_=\(stamp)") else { return nil }
        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData, timeoutInterval: timeout)
        req.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        req.setValue("no-cache", forHTTPHeaderField: "Cache-Control")
        if spec.headers.isEmpty {
            req.setValue("application/json, text/plain, */*", forHTTPHeaderField: "Accept")
        }
        for (k, v) in spec.headers { req.setValue(v, forHTTPHeaderField: k) }
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              let http = resp as? HTTPURLResponse, http.statusCode == 200,
              data.count > 2, data.count <= 2 * 1024 * 1024,
              let text = String(data: data, encoding: .utf8) else { return nil }
        return text
    }

    /// 清单 payload 的 updatedAt（毫秒）；非法清单返回 nil
    static func manifestUpdatedAt(_ text: String) -> Int64? {
        guard let obj = try? JSONSerialization.jsonObject(with: Data(text.utf8)),
              let root = obj as? [String: Any],
              let p = root["p"] as? String, let s = root["s"] as? String, !s.isEmpty,
              let pd = AdminCrypto.decodeB64Url(p),
              let payloadStr = String(data: pd, encoding: .utf8),
              let pObj = try? JSONSerialization.jsonObject(with: Data(payloadStr.utf8)),
              let payload = pObj as? [String: Any] else { return nil }
        return (payload["updatedAt"] as? NSNumber)?.int64Value ?? 0
    }

    /// 多源并发读取：实时源（GitHub API / 直连 / 反代）优先，收到首个实时源后再等 1.5 秒取最新；CDN 仅兜底
    static func fetchRemoteManifest(def: ProjectDef) async throws -> ManifestFetchResult {
        let specs = sources(for: def)
        return try await withThrowingTaskGroup(of: FetchOutcome.self) { group in
            for spec in specs {
                group.addTask {
                    guard let text = await fetchText(spec) else { return .fail }
                    guard let at = manifestUpdatedAt(text) else { return .fail }
                    return .ok(text: text, source: spec.tag, updatedAt: at, cdn: spec.cdn)
                }
            }
            group.addTask {
                try? await Task.sleep(nanoseconds: 8_000_000_000)
                return .timeout
            }
            var bestLive: (String, String, Int64)?
            var bestCdn: (String, String, Int64)?
            var done = 0
            var settleArmed = false
            while done < specs.count {
                guard let outcome = try await group.next() else { break }
                switch outcome {
                case .timeout:
                    group.cancelAll()
                    done = specs.count
                case .fail:
                    done += 1
                case .ok(let text, let source, let at, let cdn):
                    done += 1
                    if cdn {
                        if bestCdn == nil || at > bestCdn!.2 { bestCdn = (text, source, at) }
                    } else {
                        if bestLive == nil {
                            bestLive = (text, source, at)
                            if !settleArmed {
                                settleArmed = true
                                group.addTask {
                                    try? await Task.sleep(nanoseconds: 1_500_000_000)
                                    return .timeout
                                }
                            }
                        } else if at > bestLive!.2 {
                            bestLive = (text, source, at)
                        }
                    }
                }
            }
            group.cancelAll()
            if let b = bestLive { return ManifestFetchResult(text: b.0, source: b.1, updatedAt: b.2) }
            if let b = bestCdn { return ManifestFetchResult(text: b.0, source: b.1, updatedAt: b.2) }
            throw AdminError("无法读取远程清单（所有镜像与 GitHub API 均未返回有效 auth.json，请检查网络 / Token / 仓库分支）")
        }
    }

    // MARK: - 发布清单到 GitHub

    static func publishManifest(def: ProjectDef, manifestText: String) async throws -> String {
        let token = def.token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty else {
            throw AdminError("未填写 GitHub Token，无法发布到 GitHub（请到「运营 → GitHub 仓库」填写，或改用导出备份）")
        }
        guard !def.repoOwner.isEmpty, !def.repoName.isEmpty else {
            throw AdminError("请先填写 GitHub 用户名与仓库名")
        }
        let branch = def.repoBranch.isEmpty ? "main" : def.repoBranch
        let api = "https://api.github.com/repos/\(def.repoOwner)/\(def.repoName)/contents/auth.json"
        let jsonHeaders: [String: String] = [
            "Authorization": "Bearer \(token)",
            "Accept": "application/vnd.github+json",
            "X-GitHub-Api-Version": "2022-11-28",
            "Content-Type": "application/json"
        ]

        func fetchExistingSha() async throws -> (status: Int, sha: String?) {
            let branchQ = branch.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? branch
            guard let url = URL(string: api + "?ref=\(branchQ)&_=\(AdminFmt.nowMs())") else { throw AdminError("仓库地址无效") }
            var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData, timeoutInterval: 15)
            req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
            req.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
            guard let (data, resp) = try? await URLSession.shared.data(for: req), let http = resp as? HTTPURLResponse else {
                throw AdminError("无法连接 GitHub API，请检查网络后重试")
            }
            if http.statusCode == 200, let obj = try? JSONSerialization.jsonObject(with: data),
               let dict = obj as? [String: Any] {
                return (200, dict["sha"] as? String)
            }
            return (http.statusCode, nil)
        }

        var (getStatus, sha) = try await fetchExistingSha()
        if getStatus == 404 {
            // 仓库或分支不存在：尝试自动创建公开仓库（需要 Token 具备建库权限）
            if let url = URL(string: "https://api.github.com/user/repos") {
                var req = URLRequest(url: url, timeoutInterval: 15)
                req.httpMethod = "POST"
                req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
                req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
                req.setValue("application/json", forHTTPHeaderField: "Content-Type")
                let body: [String: Any] = [
                    "name": def.repoName,
                    "description": "\(def.appName) 授权清单（App 联网校验用，请勿删除）",
                    "private": false,
                    "auto_init": true
                ]
                req.httpBody = try? JSONSerialization.data(withJSONObject: body)
                if let (_, resp) = try? await URLSession.shared.data(for: req), let http = resp as? HTTPURLResponse,
                   http.statusCode == 201 || http.statusCode == 200 {
                    try? await Task.sleep(nanoseconds: 1_500_000_000)
                    (getStatus, sha) = try await fetchExistingSha()
                }
            }
        }
        if getStatus == 401 {
            throw AdminError("Token 无效、已过期或已被撤销（HTTP 401）：请在 GitHub 重新生成 Token")
        }
        if getStatus == 403 {
            throw AdminError("Token 无权访问该仓库（HTTP 403）：请检查 Token 权限与仓库名 \(def.repoFull)")
        }
        if getStatus != 200 && getStatus != 404 && getStatus != 0 {
            throw AdminError("读取现有清单失败 HTTP \(getStatus)")
        }

        var body: [String: Any] = [
            "message": "update auth.json",
            "content": Data(manifestText.utf8).base64EncodedString(),
            "branch": branch
        ]
        if let s = sha, !s.isEmpty { body["sha"] = s }
        guard let url = URL(string: api) else { throw AdminError("仓库地址无效") }
        var put = URLRequest(url: url, timeoutInterval: 20)
        put.httpMethod = "PUT"
        for (k, v) in jsonHeaders { put.setValue(v, forHTTPHeaderField: k) }
        put.httpBody = try? JSONSerialization.data(withJSONObject: body)
        guard let (data, resp) = try? await URLSession.shared.data(for: put), let http = resp as? HTTPURLResponse else {
            throw AdminError("发布失败：网络异常，请重试")
        }
        if http.statusCode == 200 || http.statusCode == 201 {
            return "已发布到 \(def.repoFull)（\(branch) 分支）。App 联网同步后生效（保持网络畅通后重开 App 或回到前台）。"
        }
        let errText = String(data: data, encoding: .utf8) ?? ""
        switch http.statusCode {
        case 401:
            throw AdminError("Token 无效、已过期或已被撤销（HTTP 401）：请重新生成 Token 后再发布")
        case 403:
            throw AdminError("Token 没有该仓库的写入权限（HTTP 403）：经典 Token 需勾选 repo 或 public_repo；fine-grained Token 需选中 \(def.repoFull) 并把 Contents 设为 Read and write")
        case 409:
            throw AdminError("发布冲突（HTTP 409）：仓库里的 auth.json 刚被其他操作修改，请再点一次发布")
        case 404:
            throw AdminError("仓库 \(def.repoFull) 不存在或 Token 无权写入（HTTP 404）：请确认仓库已建好且为公开仓库")
        default:
            throw AdminError("发布失败 HTTP \(http.statusCode)：\(errText.prefix(160))")
        }
    }

    // MARK: - Token 检查

    static func checkToken(_ rawToken: String) async throws -> String {
        let token = rawToken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty else { throw AdminError("请先填写 GitHub Token") }
        guard let url = URL(string: "https://api.github.com/user") else { throw AdminError("地址无效") }
        var req = URLRequest(url: url, timeoutInterval: 15)
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        guard let (data, resp) = try? await URLSession.shared.data(for: req), let http = resp as? HTTPURLResponse else {
            throw AdminError("无法连接 GitHub，请检查网络")
        }
        if http.statusCode == 401 {
            throw AdminError("Token 无效、已过期或已被撤销（HTTP 401）：请重新生成并复制完整 Token")
        }
        guard http.statusCode == 200, let obj = try? JSONSerialization.jsonObject(with: data),
              let u = obj as? [String: Any] else {
            throw AdminError("检查失败 HTTP \(http.statusCode)")
        }
        let login = u["login"] as? String ?? ""
        let extra: String
        if let scopes = http.value(forHTTPHeaderField: "x-oauth-scopes") {
            extra = "（权限范围：\(scopes.isEmpty ? "无" : scopes)，需包含 repo 或 public_repo）"
        } else {
            extra = "（fine-grained Token：请确认已选中目标仓库并把 Contents 设为 Read and write）"
        }
        return "Token 有效：登录账号 \(login)\(extra)"
    }

    // MARK: - App 上报（ntfy）

    static func fetchReports(topic: String) async throws -> [RawReport] {
        let t = topic.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { throw AdminError("未配置上报主题") }
        let stamp = AdminFmt.nowMs()
        guard let url = URL(string: "https://ntfy.sh/\(t)/json?poll=1&since=all&_=\(stamp)") else {
            throw AdminError("上报地址无效")
        }
        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData, timeoutInterval: 15)
        req.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        guard let (data, resp) = try? await URLSession.shared.data(for: req), let http = resp as? HTTPURLResponse else {
            throw AdminError("拉取上报失败：无法连接 ntfy.sh，请检查网络")
        }
        guard http.statusCode == 200, let text = String(data: data, encoding: .utf8) else {
            throw AdminError("拉取上报失败 HTTP \(http.statusCode)")
        }
        var out: [RawReport] = []
        for line in text.components(separatedBy: .newlines) {
            let s = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if s.isEmpty { continue }
            guard let d = s.data(using: .utf8),
                  let evObj = try? JSONSerialization.jsonObject(with: d),
                  let ev = evObj as? [String: Any],
                  (ev["event"] as? String) == "message",
                  let msg = ev["message"] as? String else { continue }
            let parts = msg.components(separatedBy: "|")
            guard parts.count == 8, parts[0] == "DXREP1" else { continue }
            let body = parts[0..<7].joined(separator: "|")
            let timeMs = ((ev["time"] as? NSNumber)?.int64Value ?? 0) * 1000
            out.append(RawReport(
                cardId: parts[1].uppercased(),
                device: parts[2].uppercased(),
                act: Int64(parts[3]) ?? 0,
                exp: Int64(parts[4]) ?? 0,
                minutes: Int(parts[5]) ?? 0,
                state: parts[6],
                body: body,
                sig: parts[7],
                timeMs: timeMs
            ))
        }
        return out
    }

    // MARK: - GitHub 分支扫描（自动增删授权项目）

    private static func getJSON(_ url: URL, token: String, timeout: TimeInterval = 15) async -> (Int, Any?) {
        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData, timeoutInterval: timeout)
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        req.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
        guard let (data, resp) = try? await URLSession.shared.data(for: req), let http = resp as? HTTPURLResponse else {
            return (0, nil)
        }
        let obj = try? JSONSerialization.jsonObject(with: data)
        return (http.statusCode, obj)
    }

    static func listOwnerRepos(owner: String, token: String) async -> [String] {
        guard let url = URL(string: "https://api.github.com/users/\(owner)/repos?per_page=100&type=owner") else { return [] }
        let (status, obj) = await getJSON(url, token: token)
        guard status == 200, let arr = obj as? [[String: Any]] else { return [] }
        return arr.compactMap { $0["name"] as? String }
    }

    static func listBranches(owner: String, repo: String, token: String) async -> [String]? {
        guard let url = URL(string: "https://api.github.com/repos/\(owner)/\(repo)/branches?per_page=100") else { return nil }
        let (status, obj) = await getJSON(url, token: token)
        guard status == 200, let arr = obj as? [[String: Any]] else { return nil }
        return arr.compactMap { $0["name"] as? String }
    }

    /// true 分支有 auth.json；false 没有（404）；nil 检查失败（网络 / 权限 / 限流），不应当作删除依据
    static func branchHasManifest(owner: String, repo: String, branch: String, token: String) async -> Bool? {
        let branchQ = branch.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? branch
        guard let url = URL(string: "https://api.github.com/repos/\(owner)/\(repo)/contents/auth.json?ref=\(branchQ)") else { return nil }
        let (status, _) = await getJSON(url, token: token)
        if status == 200 { return true }
        if status == 404 { return false }
        return nil
    }
}
