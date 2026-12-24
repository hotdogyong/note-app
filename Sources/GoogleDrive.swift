import SwiftUI
import UIKit
import AuthenticationServices
import CryptoKit
import Security

// GoogleDrive.swift（v12.17.11，使用者：用「檔案」選 Google 雲端硬碟的資料夾有點卡 → App 直接連 Google 雲端硬碟）
// ・登入：ASWebAuthenticationSession＋PKCE（iOS 類型的 OAuth 用戶端沒有密碼），權限只要 drive.file
//   （只看得到、改得到這個 App 自己建的檔案；別的檔案完全碰不到）。refresh token 放鑰匙圈。
// ・用戶端 ID：Google 發給這個 App 的編號（不是密碼），寫在 builtInClientID。寫了之後設定裡只有一顆「用 Google 帳號登入」，
//   按下去直接出 Google 的登入畫面（v12.17.70，使用者要的）。沒寫的時候才會出現貼編號的欄位。
//   編號是使用者自己的 Google 帳號在 Google Cloud「個人模式」建的（iOS 類型、com.yuan.noteapp）：只有那個帳號登得進來，不會 7 天失效。
// ・上傳：先開一個 resumable 上傳，再用背景 URLSession 把 zip 傳上去（App 跑到背景也會繼續傳）。
// ・放在雲端硬碟最上層的「筆記軟體備份」資料夾（App 自己建），只留最近 7 份（只刪自己建的）。
// ・「檔案」選資料夾的方式留著當備案（Backup.swift）。

/// 鑰匙圈：只存 refresh token
enum Keychain {
    nonisolated static let service = "com.yuan.noteapp.google"

    nonisolated static func save(_ value: String, account: String) {
        let base: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                   kSecAttrService as String: service,
                                   kSecAttrAccount as String: account]
        SecItemDelete(base as CFDictionary)
        var add = base
        add[kSecValueData as String] = Data(value.utf8)
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        SecItemAdd(add as CFDictionary, nil)
    }

    nonisolated static func load(account: String) -> String? {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                kSecAttrService as String: service,
                                kSecAttrAccount as String: account,
                                kSecReturnData as String: true,
                                kSecMatchLimit as String: kSecMatchLimitOne]
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        return String(data: d, encoding: .utf8)
    }

    nonisolated static func delete(account: String) {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                kSecAttrService as String: service,
                                kSecAttrAccount as String: account]
        SecItemDelete(q as CFDictionary)
    }
}

/// 登入視窗要掛在哪個畫面上
final class AuthAnchor: NSObject, ASWebAuthenticationPresentationContextProviding {
    nonisolated func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        MainActor.assumeIsolated {
            let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            return scenes.flatMap(\.windows).first(where: \.isKeyWindow) ?? scenes.first?.windows.first ?? UIWindow()
        }
    }
}

struct DriveError: Error, Sendable {
    let message: String
    init(_ m: String) { message = m }
}

@MainActor
final class GoogleDrive: ObservableObject {
    static let shared = GoogleDrive()

    /// Google 發給這個 App 的編號（用戶端 ID）；空的話設定裡會多一個貼編號的欄位
    nonisolated static let builtInClientID = "733788844239-j0dfh25alk87o0v4hqp6jaoeuclbh9se.apps.googleusercontent.com"
    nonisolated static let scope = "https://www.googleapis.com/auth/drive.file"
    nonisolated static let folderName = "筆記軟體備份"
    nonisolated static let sessionID = "com.yuan.noteapp.drive-upload"
    private let clientKey = "googleClientID"
    private let folderKey = "driveFolderID"
    private let tokenAccount = "refresh"

    @Published var clientID: String {
        didSet { UserDefaults.standard.set(clientID.trimmingCharacters(in: .whitespacesAndNewlines), forKey: clientKey) }
    }
    @Published private(set) var connected: Bool
    @Published var progress: Double?          // 上傳中：0～1
    @Published var message = ""

    private var accessToken: String?
    private var accessExpiry = Date.distantPast
    private let anchor = AuthAnchor()
    private var authSession: ASWebAuthenticationSession?
    private lazy var uploader = DriveUploader()

    private init() {
        clientID = UserDefaults.standard.string(forKey: "googleClientID") ?? Self.builtInClientID
        connected = Keychain.load(account: "refresh") != nil
        if connected { _ = uploader }               // 背景上傳的工作階段要早點接回來，才收得到之前沒傳完的結果
    }

    var effectiveClientID: String {
        // 寫在 App 裡的優先：以前在設定裡貼過別的也不會用到
        guard Self.builtInClientID.isEmpty else { return Self.builtInClientID }
        return clientID.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// iOS 用戶端的回呼網址：把用戶端 ID 倒過來當 scheme
    var redirectScheme: String? {
        let id = effectiveClientID
        guard id.hasSuffix(".apps.googleusercontent.com") else { return nil }
        let prefix = id.replacingOccurrences(of: ".apps.googleusercontent.com", with: "")
        return "com.googleusercontent.apps." + prefix
    }

    var redirectURI: String? { redirectScheme.map { $0 + ":/oauth2redirect" } }

    // MARK: 登入

    nonisolated static func base64URL(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }

    nonisolated static func pkce() -> (verifier: String, challenge: String) {
        var bytes = [UInt8](repeating: 0, count: 48)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        let verifier = base64URL(Data(bytes))
        let challenge = base64URL(Data(SHA256.hash(data: Data(verifier.utf8))))
        return (verifier, challenge)
    }

    func signIn() {
        guard let scheme = redirectScheme, let redirect = redirectURI else {
            message = "用戶端 ID 不對：應該長得像「1234-abcd.apps.googleusercontent.com」"
            return
        }
        let (verifier, challenge) = Self.pkce()
        var comps = URLComponents(string: "https://accounts.google.com/o/oauth2/v2/auth")!
        comps.queryItems = [
            URLQueryItem(name: "client_id", value: effectiveClientID),
            URLQueryItem(name: "redirect_uri", value: redirect),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "scope", value: Self.scope),
            URLQueryItem(name: "code_challenge", value: challenge),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            URLQueryItem(name: "access_type", value: "offline"),
            URLQueryItem(name: "prompt", value: "consent"),
        ]
        guard let url = comps.url else { return }
        message = "正在打開 Google 登入…"
        let session = ASWebAuthenticationSession(url: url, callbackURLScheme: scheme) { callback, error in
            let code = callback.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false)?.queryItems?
                .first(where: { $0.name == "code" })?.value }
            let denied = callback.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false)?.queryItems?
                .first(where: { $0.name == "error" })?.value }
            let cancelled = (error as? ASWebAuthenticationSessionError)?.code == .canceledLogin
            let errText = error?.localizedDescription
            Task { @MainActor in
                let drive = GoogleDrive.shared
                drive.authSession = nil
                if let code = code {
                    await drive.exchange(code: code, verifier: verifier, redirect: redirect)
                } else if cancelled {
                    drive.message = "取消登入"
                } else {
                    drive.message = "登入沒有成功：\(denied ?? errText ?? "不知道的原因")"
                }
            }
        }
        session.presentationContextProvider = anchor
        session.prefersEphemeralWebBrowserSession = false
        authSession = session
        if !session.start() { message = "打不開登入畫面" }
    }

    private func exchange(code: String, verifier: String, redirect: String) async {
        message = "登入中…"
        do {
            let json = try await Self.postForm("https://oauth2.googleapis.com/token", [
                "code": code, "client_id": effectiveClientID, "redirect_uri": redirect,
                "grant_type": "authorization_code", "code_verifier": verifier,
            ])
            guard let refresh = json["refresh_token"] as? String else {
                throw DriveError("Google 沒有給長期的登入（refresh token）。到 myaccount.google.com → 安全性 → 第三方存取權，移除這個 App 再登入一次")
            }
            Keychain.save(refresh, account: tokenAccount)
            accessToken = json["access_token"] as? String
            accessExpiry = Date().addingTimeInterval((json["expires_in"] as? Double ?? 3600) - 120)
            connected = true
            message = "已連上 Google 雲端硬碟"
            _ = try await folderID()
            message = "已連上 Google 雲端硬碟：備份會放在「\(Self.folderName)」資料夾"
        } catch let e as DriveError {
            message = e.message
        } catch {
            message = "登入沒有成功：\(error.localizedDescription)"
        }
    }

    func signOut() {
        if let refresh = Keychain.load(account: tokenAccount) {
            // 順便跟 Google 撤銷（失敗也沒關係）
            var r = URLRequest(url: URL(string: "https://oauth2.googleapis.com/revoke?token=" +
                                        (refresh.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? ""))!)
            r.httpMethod = "POST"
            URLSession.shared.dataTask(with: r).resume()
        }
        Keychain.delete(account: tokenAccount)
        accessToken = nil
        connected = false
        UserDefaults.standard.removeObject(forKey: folderKey)
        message = "已中斷連線（雲端上的備份還在）"
    }

    // MARK: 網路

    nonisolated static func postForm(_ url: String, _ fields: [String: String]) async throws -> [String: Any] {
        var r = URLRequest(url: URL(string: url)!)
        r.httpMethod = "POST"
        r.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        r.httpBody = fields.map { "\($0.key)=\($0.value.addingPercentEncoding(withAllowedCharacters: allowed) ?? "")" }
            .joined(separator: "&").data(using: .utf8)
        r.timeoutInterval = 30
        let (data, resp) = try await URLSession.shared.data(for: r)
        let json = (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        if code != 200 {
            let err = json["error"] as? String ?? "HTTP \(code)"
            throw DriveError(err == "invalid_grant" ? "invalid_grant" : "Google 回覆錯誤：\(err) \(json["error_description"] as? String ?? "")")
        }
        return json
    }

    /// 可以用的 access token（過期就用 refresh token 換新的）
    func token() async throws -> String {
        if let t = accessToken, Date() < accessExpiry { return t }
        guard let refresh = Keychain.load(account: tokenAccount) else {
            connected = false
            throw DriveError("還沒登入 Google")
        }
        do {
            let json = try await Self.postForm("https://oauth2.googleapis.com/token", [
                "client_id": effectiveClientID, "refresh_token": refresh, "grant_type": "refresh_token",
            ])
            guard let t = json["access_token"] as? String else { throw DriveError("Google 沒有給 access token") }
            accessToken = t
            accessExpiry = Date().addingTimeInterval((json["expires_in"] as? Double ?? 3600) - 120)
            return t
        } catch let e as DriveError where e.message == "invalid_grant" {
            Keychain.delete(account: tokenAccount)
            connected = false
            throw DriveError("Google 的登入失效了，請重新登入")
        }
    }

    private func api(_ method: String, _ url: String, json body: [String: Any]? = nil) async throws -> (Int, [String: Any], HTTPURLResponse?) {
        var r = URLRequest(url: URL(string: url)!)
        r.httpMethod = method
        let t = try await token()
        r.setValue("Bearer \(t)", forHTTPHeaderField: "Authorization")
        r.timeoutInterval = 30
        if let b = body {
            r.setValue("application/json; charset=UTF-8", forHTTPHeaderField: "Content-Type")
            r.httpBody = try JSONSerialization.data(withJSONObject: b)
        }
        let (data, resp) = try await URLSession.shared.data(for: r)
        let json = (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
        let http = resp as? HTTPURLResponse
        return (http?.statusCode ?? 0, json, http)
    }

    /// 「筆記軟體備份」資料夾（沒有或被丟進垃圾桶就重建）
    func folderID() async throws -> String {
        if let id = UserDefaults.standard.string(forKey: folderKey) {
            let (code, json, _) = try await api("GET", "https://www.googleapis.com/drive/v3/files/\(id)?fields=id,trashed")
            if code == 200, json["trashed"] as? Bool != true { return id }
        }
        let (code, json, _) = try await api("POST", "https://www.googleapis.com/drive/v3/files?fields=id",
                                            json: ["name": Self.folderName, "mimeType": "application/vnd.google-apps.folder"])
        guard code == 200, let id = json["id"] as? String else {
            // 專案沒有啟用 Drive API 時 Google 回 403，訊息裡會寫 has not been used in project … or it is disabled
            let why = (json["error"] as? [String: Any])?["message"] as? String ?? ""
            if code == 403, why.contains("has not been used") || why.contains("disabled") {
                throw DriveError("Google 那邊還沒打開「雲端硬碟」的功能（Google Drive API），打開後等一分鐘再試")
            }
            throw DriveError("建不了雲端的資料夾（HTTP \(code)）")
        }
        UserDefaults.standard.set(id, forKey: folderKey)
        return id
    }

    /// 只留最近 7 份（drive.file 只看得到自己建的，不會動到別的檔案）
    func prune() async {
        guard connected, let folder = try? await folderID() else { return }
        var comps = URLComponents(string: "https://www.googleapis.com/drive/v3/files")!
        comps.queryItems = [
            URLQueryItem(name: "q", value: "'\(folder)' in parents and trashed = false and name contains '\(BackupManager.prefix)'"),
            URLQueryItem(name: "orderBy", value: "createdTime desc"),
            URLQueryItem(name: "fields", value: "files(id,name)"),
            URLQueryItem(name: "pageSize", value: "100"),
        ]
        guard let url = comps.url?.absoluteString, let result = try? await api("GET", url), result.0 == 200,
              let files = result.1["files"] as? [[String: Any]] else { return }
        for f in files.dropFirst(BackupManager.keep) {
            if let id = f["id"] as? String {
                _ = try? await api("DELETE", "https://www.googleapis.com/drive/v3/files/\(id)")
            }
        }
    }

    // MARK: 上傳

    /// 開一個 resumable 上傳，交給背景 URLSession 傳（zip 會先搬到 App 自己的暫存夾，傳完刪掉）
    func upload(zip: URL) async throws {
        let size = (try? zip.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        let folder = try await folderID()
        var r = URLRequest(url: URL(string: "https://www.googleapis.com/upload/drive/v3/files?uploadType=resumable&fields=id,name,size")!)
        r.httpMethod = "POST"
        let t = try await token()
        r.setValue("Bearer \(t)", forHTTPHeaderField: "Authorization")
        r.setValue("application/json; charset=UTF-8", forHTTPHeaderField: "Content-Type")
        r.setValue("application/zip", forHTTPHeaderField: "X-Upload-Content-Type")
        r.setValue("\(size)", forHTTPHeaderField: "X-Upload-Content-Length")
        r.httpBody = try JSONSerialization.data(withJSONObject: ["name": zip.lastPathComponent, "parents": [folder]])
        r.timeoutInterval = 30
        let (_, resp) = try await URLSession.shared.data(for: r)
        guard let http = resp as? HTTPURLResponse, http.statusCode == 200,
              let location = http.value(forHTTPHeaderField: "Location"), let target = URL(string: location) else {
            throw DriveError("Google 雲端硬碟不讓上傳（HTTP \((resp as? HTTPURLResponse)?.statusCode ?? 0)）")
        }
        // 搬到不會被系統清掉的地方，背景傳完再刪
        let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("待上傳", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = dir.appendingPathComponent(zip.lastPathComponent)
        try? FileManager.default.removeItem(at: file)
        try FileManager.default.moveItem(at: zip, to: file)
        var put = URLRequest(url: target)
        put.httpMethod = "PUT"
        put.setValue("application/zip", forHTTPHeaderField: "Content-Type")
        progress = 0
        message = "上傳中…（App 到背景也會繼續傳）"
        uploader.start(put, file: file)
    }

    /// 背景上傳回報（DriveUploader 叫的）
    func uploadProgress(_ p: Double) { progress = p }

    func uploadFinished(ok: Bool, info: String) {
        progress = nil
        BackupManager.shared.driveUploadFinished(ok: ok, info: info)
        if ok { Task { await prune() } }
    }
}

/// 背景 URLSession 的代理（系統可能在別的執行緒叫，自己保護狀態）
final class DriveUploader: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var files: [Int: URL] = [:]
    private var bodies: [Int: Data] = [:]
    private var session: URLSession!

    override init() {
        super.init()
        let config = URLSessionConfiguration.background(withIdentifier: GoogleDrive.sessionID)
        config.isDiscretionary = false
        config.sessionSendsLaunchEvents = true
        session = URLSession(configuration: config, delegate: self, delegateQueue: nil)
    }

    func start(_ request: URLRequest, file: URL) {
        let task = session.uploadTask(with: request, fromFile: file)
        lock.lock(); files[task.taskIdentifier] = file; lock.unlock()
        task.resume()
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        lock.lock(); bodies[dataTask.taskIdentifier, default: Data()].append(data); lock.unlock()
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didSendBodyData bytesSent: Int64,
                    totalBytesSent: Int64, totalBytesExpectedToSend: Int64) {
        guard totalBytesExpectedToSend > 0 else { return }
        let p = Double(totalBytesSent) / Double(totalBytesExpectedToSend)
        Task { @MainActor in GoogleDrive.shared.uploadProgress(p) }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        lock.lock()
        let file = files.removeValue(forKey: task.taskIdentifier)
        let body = bodies.removeValue(forKey: task.taskIdentifier) ?? Data()
        lock.unlock()
        let code = (task.response as? HTTPURLResponse)?.statusCode ?? 0
        let size = (task.countOfBytesSent > 0 ? task.countOfBytesSent : 0)
        if let f = file { try? FileManager.default.removeItem(at: f) }
        // 系統重開 App 後才收到的（檔案位置不在記憶體裡）：清掉暫存夾裡留下來的
        if file == nil {
            let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("待上傳")
            try? FileManager.default.removeItem(at: dir)
        }
        let ok = error == nil && (code == 200 || code == 201)
        let info: String
        if ok {
            info = "\(BackupManager.sizeText(size))，放在 Google 雲端硬碟「\(GoogleDrive.folderName)」"
        } else {
            let detail = String(data: body.prefix(200), encoding: .utf8) ?? ""
            info = "上傳到 Google 雲端硬碟失敗：\(error?.localizedDescription ?? "HTTP \(code) \(detail)")"
        }
        Task { @MainActor in GoogleDrive.shared.uploadFinished(ok: ok, info: info) }
    }
}

/// 設定 → 備份 裡的「Google 雲端硬碟（直接上傳）」
struct GoogleDriveSection: View {
    @ObservedObject private var drive = GoogleDrive.shared
    @ObservedObject private var backup = BackupManager.shared

    var body: some View {
        Section {
            if drive.connected {
                HStack {
                    Label("已連上 Google 雲端硬碟", systemImage: "checkmark.icloud")
                    Spacer()
                    Text("「\(GoogleDrive.folderName)」").foregroundStyle(.secondary)
                }
                Toggle("每天自動備份一次", isOn: $backup.auto)
                Button {
                    backup.backupNow()
                } label: {
                    HStack {
                        Label("立即備份到 Google 雲端硬碟", systemImage: "arrow.up.to.line.circle")
                        if backup.running || drive.progress != nil { Spacer(); ProgressView() }
                    }
                }
                .disabled(backup.running || drive.progress != nil)
                if let p = drive.progress {
                    ProgressView(value: p) { Text("上傳 \(Int(p * 100))%").font(.footnote) }
                }
                Button("中斷連線", role: .destructive) { drive.signOut() }
            } else {
                if GoogleDrive.builtInClientID.isEmpty {
                    TextField("用戶端 ID（….apps.googleusercontent.com）", text: $drive.clientID)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .font(.footnote.monospaced())
                }
                Button {
                    drive.signIn()
                } label: {
                    Label("用 Google 帳號登入", systemImage: "person.crop.circle.badge.checkmark")
                }
                .disabled(drive.redirectScheme == nil)
            }
            if !drive.message.isEmpty {
                Text(drive.message).font(.footnote).foregroundStyle(.secondary)
            }
        } header: {
            Text("Google 雲端硬碟（直接上傳）")
        } footer: {
            Text("App 直接把整個 Notee 的資料壓成 zip 傳到你的 Google 雲端硬碟「\(GoogleDrive.folderName)」資料夾，只留最近 \(BackupManager.keep) 份。權限只有「這個 App 自己建的檔案」，看不到你雲端硬碟裡別的東西。密碼是打在 Google 自己的登入畫面上，App 拿不到。")
        }
    }
}
