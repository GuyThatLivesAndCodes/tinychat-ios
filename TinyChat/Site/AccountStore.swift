import Foundation
import Observation
import UIKit

/// Your guythatlives.net account: sign-in, the server's config, and the token (in the Keychain).
@MainActor
@Observable
final class AccountStore {
    private(set) var user: SiteUser?
    private(set) var config: SiteConfig?
    private(set) var configStatus: Status = .unknown
    /// Shown once when a dead token sends you back to sign-in.
    var notice: String?

    enum Status: Equatable { case unknown, loading, ok, notLive, failed(String) }

    @ObservationIgnored private var token: String?
    /// Called after sign-in / sign-out so chats and games can sync.
    @ObservationIgnored var onChange: (@MainActor () -> Void)?

    init() {
        token = Keychain.load()
        if let data = UserDefaults.standard.data(forKey: "site.user"), let u = try? JSONDecoder().decode(SiteUser.self, from: data) {
            user = token == nil ? nil : u
        }
        if let data = UserDefaults.standard.data(forKey: "site.config"), let c = try? JSONDecoder().decode(SiteConfig.self, from: data) {
            config = c
        }
    }

    var isSignedIn: Bool { token != nil && user != nil }
    var client: SiteClient { SiteClient(token: token) }
    /// The app is older than the server's API.
    var needsUpdate: Bool { (config?.api ?? 0) > SiteAPI.knownVersion }

    // MARK: Startup

    func start() async {
        await loadConfig()
        if token != nil { await refreshMe() }
    }

    func loadConfig() async {
        configStatus = .loading
        do {
            let c = try await client.decode(SiteConfig.self, "/api/app/config")
            config = c
            configStatus = .ok
            if let data = try? JSONEncoder().encode(c) { UserDefaults.standard.set(data, forKey: "site.config") }
            if token != nil, c.user == nil { signedOut(notice: "You were signed out. Sign in again to sync.") }
        } catch let e as SiteError where e.status == 404 {
            configStatus = .notLive
        } catch let e as SiteError where e.isAuth {
            signedOut(notice: "You were signed out. Sign in again to sync.")
        } catch {
            configStatus = .failed(error.localizedDescription)
        }
    }

    func refreshMe() async {
        guard token != nil else { return }
        do {
            let obj = try await client.json("/api/auth/me")
            if let u = Self.user(from: obj["user"]) { setUser(u) } else { signedOut(notice: "You were signed out. Sign in again to sync.") }
        } catch let e as SiteError where e.isAuth {
            signedOut(notice: "You were signed out. Sign in again to sync.")
        } catch {
            // Offline: keep the cached user.
        }
    }

    // MARK: Signing in

    enum LoginResult { case ok, needsCode }

    func login(email: String, password: String, code: String?) async throws -> LoginResult {
        var body: [String: Any] = ["email": email, "password": password, "device": Self.deviceName]
        if let code, !code.isEmpty { body["totp"] = code }
        let obj = try await SiteClient(token: nil).json("/api/app/login", method: "POST", body: body, retry: false)
        if obj["needsTotp"] as? Bool == true { return .needsCode }
        try adopt(obj)
        return .ok
    }

    func signup(name: String, email: String, password: String) async throws {
        let obj = try await SiteClient(token: nil).json("/api/app/signup", method: "POST",
                                                       body: ["name": name, "email": email, "password": password, "device": Self.deviceName], retry: false)
        try adopt(obj)
    }

    func logout() async {
        _ = try? await client.json("/api/app/logout", method: "POST", body: [:], retry: false)
        signedOut(notice: nil)
    }

    func updateName(_ name: String) async throws {
        let obj = try await client.json("/api/auth/profile", method: "POST", body: ["name": name])
        if let u = Self.user(from: obj["user"]) { setUser(u) }
    }

    /// Every old token stops working, so the new one is stored straight away.
    func changePassword(current: String, new: String) async throws {
        let obj = try await client.json("/api/auth/password", method: "POST", body: ["currentPassword": current, "newPassword": new], retry: false)
        if let t = obj["token"] as? String { token = t; Keychain.save(t) }
        if let u = Self.user(from: obj["user"]) { setUser(u) }
    }

    func deleteAccount(password: String, code: String?) async throws {
        var body: [String: Any] = ["password": password]
        if let code, !code.isEmpty { body["totp"] = code }
        _ = try await client.json("/api/auth/delete", method: "POST", body: body, retry: false)
        signedOut(notice: "Your account was deleted.")
    }

    /// Any call that comes back 401 lands here once; no loops.
    func handle(_ error: Error) {
        if let e = error as? SiteError, e.isAuth, token != nil {
            signedOut(notice: "You were signed out. Sign in again to sync.")
        }
    }

    // MARK: Internals

    private func adopt(_ obj: [String: Any]) throws {
        guard let t = obj["token"] as? String, let u = Self.user(from: obj["user"]) else {
            throw SiteError(status: 0, message: "The website didn't send a sign-in token.")
        }
        token = t
        Keychain.save(t)
        setUser(u)
        notice = nil
        Task { await loadConfig() }
        onChange?()
    }

    private func setUser(_ u: SiteUser) {
        user = u
        if let data = try? JSONEncoder().encode(u) { UserDefaults.standard.set(data, forKey: "site.user") }
    }

    private func signedOut(notice: String?) {
        let was = token != nil
        token = nil
        user = nil
        Keychain.delete()
        UserDefaults.standard.removeObject(forKey: "site.user")
        self.notice = notice
        if was { onChange?() }
    }

    private static func user(from any: Any?) -> SiteUser? {
        guard let d = any as? [String: Any], d["id"] != nil,
              let data = try? JSONSerialization.data(withJSONObject: d) else { return nil }
        return try? JSONDecoder().decode(SiteUser.self, from: data)
    }

    private static var deviceName: String { UIDevice.current.model + " (TinyChat app)" }
}
