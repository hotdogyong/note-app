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
// ・放在雲端硬碟最上層的「筆記軟體備份」資料夾（App 自己建），每一份都是整份，留最近 7 次的（只刪自己建的）。
// ・雲端空間不夠：先跳提示，新的不傳、舊的一份都不刪（v12.17.72，使用者要的；12.17.71 會自己刪最舊的）。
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
    /// 雲端空間不夠
    var noSpace = false
    init(_ m: String, noSpace: Bool = false) {
        message = m
        self.noSpace = noSpace
    }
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
    @Published private(set) var cloud: String?   // 雲端上有幾份、還剩多少（設定裡顯示）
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
        // 重裝 App 之後不記得資料夾的編號：先找以前建的那一個，不要又多一個（v12.17.75）
        if let old = try? await find("mimeType = 'application/vnd.google-apps.folder' and trashed = false").first(where: { $0.name == Self.folderName }) {
            UserDefaults.standard.set(old.id, forKey: folderKey)
            return old.id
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

    /// 雲端上自己放的備份，新的在前面（drive.file 只看得到自己建的，不會動到別的檔案）；問不到回 nil
    private func backups() async -> [(id: String, size: Int64)]? {
        guard connected, let folder = try? await folderID() else { return nil }
        var comps = URLComponents(string: "https://www.googleapis.com/drive/v3/files")!
        comps.queryItems = [
            URLQueryItem(name: "q", value: "'\(folder)' in parents and trashed = false and name contains '\(BackupManager.prefix)'"),
            URLQueryItem(name: "orderBy", value: "createdTime desc"),
            URLQueryItem(name: "fields", value: "files(id,name,size)"),
            URLQueryItem(name: "pageSize", value: "100"),
        ]
        guard let url = comps.url?.absoluteString, let result = try? await api("GET", url), result.0 == 200,
              let files = result.1["files"] as? [[String: Any]] else { return nil }
        // 名稱再看一次：只認自己取的檔名
        return files.compactMap { f in
            guard let id = f["id"] as? String, (f["name"] as? String)?.hasPrefix(BackupManager.prefix) == true else { return nil }
            return (id, (f["size"] as? String).flatMap(Int64.init) ?? 0)
        }
    }

    // MARK: 還原（v12.17.75）

    struct CloudFile: Identifiable, Hashable, Sendable {
        let id: String
        let name: String
        let size: Int64
    }

    /// 這個 App 放上去的檔案（drive.file 只看得到自己建的）
    private func find(_ query: String) async throws -> [CloudFile] {
        var comps = URLComponents(string: "https://www.googleapis.com/drive/v3/files")!
        comps.queryItems = [
            URLQueryItem(name: "q", value: query),
            URLQueryItem(name: "orderBy", value: "createdTime desc"),
            URLQueryItem(name: "fields", value: "files(id,name,size)"),
            URLQueryItem(name: "pageSize", value: "200"),
        ]
        let (code, json, _) = try await api("GET", comps.url!.absoluteString)
        guard code == 200, let files = json["files"] as? [[String: Any]] else { throw DriveError("問不到雲端上有哪些備份（HTTP \(code)）") }
        return files.compactMap { f in
            guard let id = f["id"] as? String, let name = f["name"] as? String else { return nil }
            return CloudFile(id: id, name: name, size: (f["size"] as? String).flatMap(Int64.init) ?? 0)
        }
    }

    /// 可以還原的備份，新的在前面。不限哪個資料夾：重裝過、自己搬過位置的也找得到
    func restorable() async throws -> [CloudFile] {
        try await find("trashed = false and mimeType != 'application/vnd.google-apps.folder'")
            .filter { $0.name.hasPrefix(BackupManager.prefix) && $0.name.hasSuffix(".zip") }
            .sorted { $0.name > $1.name }
    }

    /// 下載一份（一段一段抓，斷線、切到別的 App 會從斷掉的地方接著抓）
    func download(_ file: CloudFile, to url: URL, progress: @escaping @Sendable (Double) -> Void) async throws {
        try await RangeDownload.run(size: file.size, to: url, ready: {
            while await UIApplication.shared.applicationState == .background { try await Task.sleep(for: .seconds(1)) }
        }, progress: progress) { range in
            try await GoogleDrive.shared.piece(file.id, range)
        }
    }

    private func piece(_ id: String, _ range: ClosedRange<Int64>) async throws -> RangeDownload.Reply {
        guard let url = URL(string: "https://www.googleapis.com/drive/v3/files/\(id)?alt=media") else { throw DownloadProblem(message: "雲端上找不到這一份了") }
        var r = URLRequest(url: url)
        let t: String
        do { t = try await token() } catch let e as DriveError { throw DownloadProblem(message: e.message) }
        r.setValue("Bearer \(t)", forHTTPHeaderField: "Authorization")
        r.setValue("bytes=\(range.lowerBound)-\(range.upperBound)", forHTTPHeaderField: "Range")
        r.timeoutInterval = 60
        r.cachePolicy = .reloadIgnoringLocalCacheData
        let (data, resp) = try await URLSession.shared.data(for: r)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        if code == 401 { accessExpiry = .distantPast }                 // 登入的憑證過期：下一次重抓前換新的
        return .init(status: code, data: data)
    }

    private func delete(_ id: String) async -> Bool {
        guard let r = try? await api("DELETE", "https://www.googleapis.com/drive/v3/files/\(id)") else { return false }
        return r.0 == 204 || r.0 == 200
    }

    /// 傳完：最近 7 次的整份留著，再舊的刪掉
    func prune() async {
        for old in (await backups() ?? []).dropFirst(BackupManager.keep) { _ = await delete(old.id) }
        await refreshCloud()
    }

    /// 雲端還剩多少、總共多少；沒有上限或問不到回 nil
    private func quota() async -> (left: Int64, limit: Int64)? {
        guard let r = try? await api("GET", "https://www.googleapis.com/drive/v3/about?fields=storageQuota"), r.0 == 200,
              let q = r.1["storageQuota"] as? [String: Any],
              let limit = (q["limit"] as? String).flatMap(Int64.init), let usage = (q["usage"] as? String).flatMap(Int64.init) else { return nil }
        return (limit - usage, limit)
    }

    /// 設定裡那一行：雲端上有幾份、還剩多少
    func refreshCloud() async {
        guard connected, !fake, let list = await backups() else { return }
        var text = list.isEmpty ? "雲端上還沒有備份" : "雲端上有 \(list.count) 份整份備份"
        if !MovieCloud.shared.known.isEmpty { text += "、\(MovieCloud.shared.known.count) 部影片" }
        if let q = await quota() { text += "，還剩 \(BackupManager.sizeText(max(q.left, 0)))（共 \(BackupManager.sizeText(q.limit))）" }
        cloud = text
    }

    /// 傳之前先看放不放得下。不夠：回傳要給使用者看的說明，新的不傳、舊的一份都不刪（v12.17.72，使用者要的）
    func spaceProblem(for size: Int64) async -> DriveError? {
        guard connected, let q = await quota(), !Self.fits(left: q.left, need: size) else { return nil }
        return DriveError(Self.noSpaceText(need: size, left: q.left, old: await backups()?.count), noSpace: true)
    }

    /// 要留給 Gmail 的空間：塞滿會收不到信
    nonisolated static let spare: Int64 = 500_000_000

    nonisolated static func fits(left: Int64, need size: Int64) -> Bool { left >= size + spare }

    /// need、left：問不到就不寫數字
    nonisolated static func noSpaceText(need: Int64?, left: Int64?, old: Int?) -> String {
        var text = "雲端空間不夠"
        if let need = need, let left = left { text = "這一份備份要 \(BackupManager.sizeText(need))，雲端只剩 \(BackupManager.sizeText(max(left, 0)))" }
        text += "，所以這次沒有備份。"
        text += old.map { $0 > 0 ? "雲端上原本的 \($0) 份備份都還在，沒有刪。" : "" } ?? "雲端上原本的備份沒有動。"
        return text + "\n\n雲端硬碟、Gmail、Google 相簿共用同一個空間，要留 \(BackupManager.sizeText(spare)) 才不會收不到信。清出空間之後，再按「立即備份」。"
    }

    /// 給截圖看連上之後的樣子（自動測試）
    func fakeForScreenshot() {
        fake = true
        connected = true
        cloud = "雲端上有 3 份整份備份，還剩 8.2 GB（共 15 GB）"
    }
    private var fake = false

    // MARK: 上傳

    /// 開一個 resumable 上傳，交給背景 URLSession 傳（zip 會先搬到 App 自己的暫存夾，傳完刪掉）
    /// wifiOnly：自動備份只用 Wi-Fi，傳到一半換成手機熱點就先停著等
    func upload(zip: URL, wifiOnly: Bool) async throws {
        let size = (try? zip.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        let folder = try await folderID()
        BackupManager.shared.lastBytes = Int64(size)
        if let problem = await spaceProblem(for: Int64(size)) { throw problem }
        let target = try await openUpload(name: zip.lastPathComponent, type: "application/zip", size: Int64(size), folder: folder)
        // 搬到不會被系統清掉的地方，背景傳完再刪
        let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("待上傳", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = dir.appendingPathComponent(zip.lastPathComponent)
        try? FileManager.default.removeItem(at: file)
        try FileManager.default.moveItem(at: zip, to: file)
        progress = 0
        message = "上傳中…（App 到背景也會繼續傳）"
        uploader.start(Self.put(target, type: "application/zip", wifiOnly: wifiOnly), file: file)
    }

    /// 跟 Google 開一個上傳，拿到要傳去的網址
    private func openUpload(name: String, type: String, size: Int64, folder: String) async throws -> URL {
        var r = URLRequest(url: URL(string: "https://www.googleapis.com/upload/drive/v3/files?uploadType=resumable&fields=id,name,size")!)
        r.httpMethod = "POST"
        let t = try await token()
        r.setValue("Bearer \(t)", forHTTPHeaderField: "Authorization")
        r.setValue("application/json; charset=UTF-8", forHTTPHeaderField: "Content-Type")
        r.setValue(type, forHTTPHeaderField: "X-Upload-Content-Type")
        r.setValue("\(size)", forHTTPHeaderField: "X-Upload-Content-Length")
        r.httpBody = try JSONSerialization.data(withJSONObject: ["name": name, "parents": [folder]])
        r.timeoutInterval = 30
        let (answer, resp) = try await URLSession.shared.data(for: r)
        if String(decoding: answer.prefix(2000), as: UTF8.self).contains("storageQuotaExceeded") {
            throw DriveError(Self.noSpaceText(need: nil, left: nil, old: nil), noSpace: true)
        }
        guard let http = resp as? HTTPURLResponse, http.statusCode == 200,
              let location = http.value(forHTTPHeaderField: "Location"), let target = URL(string: location) else {
            throw DriveError("Google 雲端硬碟不讓上傳（HTTP \((resp as? HTTPURLResponse)?.statusCode ?? 0)）")
        }
        return target
    }

    private static func put(_ target: URL, type: String, wifiOnly: Bool) -> URLRequest {
        var put = URLRequest(url: target)
        put.httpMethod = "PUT"
        put.setValue(type, forHTTPHeaderField: "Content-Type")
        put.allowsExpensiveNetworkAccess = !wifiOnly
        put.allowsConstrainedNetworkAccess = !wifiOnly
        return put
    }

    // MARK: 影片（v12.17.80；MovieCloud.swift）

    /// 雲端上的影片，一部一個檔
    func movies() async throws -> [CloudFile] {
        try await find("trashed = false and name contains '\(MovieCloud.prefix)'").filter { MovieCloud.id($0.name) != nil }
    }

    func deleteMovie(_ id: String) async -> Bool {
        guard let r = try? await api("DELETE", "https://www.googleapis.com/drive/v3/files/\(id)") else { return false }
        return [200, 204, 404].contains(r.0)                    // 404：本來就不在了
    }

    /// 交給系統的影片還在傳
    func sendingMovie() async -> Bool { await uploader.sendingMovie() }

    /// 傳一部影片：直接從 App 裡的那個檔傳，傳完不刪
    func upload(movie i: MovieInfo, file: URL, wifiOnly: Bool) async throws {
        let size = Movies.size(file)
        guard size > 0 else { throw DriveError("讀不到影片的檔案") }
        let folder = try await folderID()
        if let q = await quota(), !Self.fits(left: q.left, need: size) {
            throw DriveError(MovieCloud.noSpaceText(need: size, left: q.left), noSpace: true)
        }
        let type = i.ext == "mov" ? "video/quicktime" : "video/mp4"
        let target = try await openUpload(name: MovieCloud.fileName(i), type: type, size: size, folder: folder)
        uploader.start(Self.put(target, type: type, wifiOnly: wifiOnly), movie: i.id, file: file)
    }

    /// 背景上傳回報（DriveUploader 叫的）
    func uploadProgress(_ p: Double) { progress = p }

    func uploadFinished(ok: Bool, info: String, noSpace: Bool) {
        progress = nil
        BackupManager.shared.driveUploadFinished(ok: ok, info: info, noSpace: noSpace)
        if ok {
            Task {
                await prune()
                await MovieCloud.shared.sync(automatic: BackupManager.shared.driveAutomatic)      // 筆記好了，接著傳影片（v12.17.80）
            }
        }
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
        config.timeoutIntervalForResource = 6 * 24 * 3600      // 大的影片等 Wi-Fi：Google 給的網址一個星期內有效
        session = URLSession(configuration: config, delegate: self, delegateQueue: nil)
    }

    func start(_ request: URLRequest, file: URL) {
        let task = session.uploadTask(with: request, fromFile: file)
        lock.lock(); files[task.taskIdentifier] = file; lock.unlock()
        task.resume()
    }

    /// 影片：從原本的檔直接傳，傳完不可以刪。編號記在工作的說明裡，App 重開後還認得出來（v12.17.80）
    private static let movieMark = "video:"

    func start(_ request: URLRequest, movie id: String, file: URL) {
        let task = session.uploadTask(with: request, fromFile: file)
        task.taskDescription = Self.movieMark + id
        task.resume()
    }

    private static func movie(_ task: URLSessionTask) -> String? {
        guard let t = task.taskDescription, t.hasPrefix(movieMark) else { return nil }
        return String(t.dropFirst(movieMark.count))
    }

    func sendingMovie() async -> Bool { await session.allTasks.contains { Self.movie($0) != nil && $0.state == .running } }

    private func movieDone(_ id: String, task: URLSessionTask, body: Data, error: Error?) {
        let code = (task.response as? HTTPURLResponse)?.statusCode ?? 0
        let file = error == nil && (code == 200 || code == 201) ? (try? JSONSerialization.jsonObject(with: body) as? [String: Any])?["id"] as? String : nil
        let noSpace = String(decoding: body.prefix(2000), as: UTF8.self).contains("storageQuotaExceeded")
        let why = noSpace ? "雲端空間不夠。雲端上原本的都沒有刪。" : (error?.localizedDescription ?? "Google 回覆 HTTP \(code)") + "。下次備份會再試。"
        Task { @MainActor in MovieCloud.shared.uploaded(id, file: file, why: why, noSpace: noSpace) }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        lock.lock(); bodies[dataTask.taskIdentifier, default: Data()].append(data); lock.unlock()
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didSendBodyData bytesSent: Int64,
                    totalBytesSent: Int64, totalBytesExpectedToSend: Int64) {
        guard totalBytesExpectedToSend > 0 else { return }
        let p = Double(totalBytesSent) / Double(totalBytesExpectedToSend)
        if Self.movie(task) != nil {
            Task { @MainActor in MovieCloud.shared.progress = p }
            return
        }
        Task { @MainActor in GoogleDrive.shared.uploadProgress(p) }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        lock.lock()
        let file = files.removeValue(forKey: task.taskIdentifier)
        let body = bodies.removeValue(forKey: task.taskIdentifier) ?? Data()
        lock.unlock()
        if let id = Self.movie(task) { return movieDone(id, task: task, body: body, error: error) }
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
        let noSpace = !ok && String(decoding: body.prefix(2000), as: UTF8.self).contains("storageQuotaExceeded")
        if noSpace {
            info = GoogleDrive.noSpaceText(need: nil, left: nil, old: nil)
        } else if ok {
            info = "\(BackupManager.sizeText(size))，放在 Google 雲端硬碟「\(GoogleDrive.folderName)」"
        } else {
            let detail = String(data: body.prefix(200), encoding: .utf8) ?? ""
            info = "上傳到 Google 雲端硬碟失敗：\(error?.localizedDescription ?? "HTTP \(code) \(detail)")"
        }
        Task { @MainActor in GoogleDrive.shared.uploadFinished(ok: ok, info: info, noSpace: noSpace) }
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
                if let cloud = drive.cloud {
                    Text(cloud).font(.footnote).foregroundStyle(.secondary)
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
            Text("每次都是整份：全部的筆記本、白板、手寫、圖片、PDF 和設定壓成一個檔，放到雲端硬碟的「\(GoogleDrive.folderName)」。最近 \(BackupManager.keep) 次的整份都會留著，再舊的才刪。雲端空間不夠時會先跳提示：新的不傳，舊的一份都不刪。自動備份只用 Wi-Fi，不會用手機熱點的流量。\n\n權限只有「這個 App 自己放的檔案」，看不到你雲端硬碟裡別的東西。密碼是打在 Google 自己的登入畫面上，App 拿不到。")
        }
        .task(id: drive.connected) { await drive.refreshCloud() }
    }
}
