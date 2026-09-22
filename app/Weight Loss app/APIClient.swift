//
//  APIClient.swift
//  Light: Weight Loss Tracker
//
//  Networking + sync layer that connects the app to the Flask/MongoDB backend.
//
//  Design: the app's existing `@AppStorage` values (weightHistoryCSV,
//  currentWeightKg, progress-<date>.jpg files, …) remain the *local cache* the
//  UI reads from, so the app stays instant and works offline. `SyncManager`
//  pushes changes up to the server and pulls the server's copy back down into
//  that same cache. Weights are canonical in kilograms; timestamps are UTC.
//

import Foundation
import PostHog
import Security

// MARK: - Backend configuration

enum Backend {
    static let baseURL = URL(string: "https://weight-loss-app-backend.vercel.app")!
}

// MARK: - Auth token store

/// The JWT returned by signup/login. Persisted in UserDefaults so the user stays
/// signed in across launches. Cleared on sign-out / account deletion.
enum AuthToken {
    private static let key = "authToken"
    static var value: String? {
        get { UserDefaults.standard.string(forKey: key) }
        set { UserDefaults.standard.set(newValue, forKey: key) }
    }
    static var isAuthenticated: Bool { !(value ?? "").isEmpty }
}

/// The backend's account id for the signed-in user.
///
/// Kept so analytics can be keyed on an opaque identifier. A distinct id
/// propagates into every event, session recording, cohort and export, so it must
/// not itself be a personal identifier — the name and email travel as
/// properties instead, where they stay searchable but can be scrubbed.
enum AuthUserID {
    private static let key = "authUserId"
    static var value: String? {
        get { UserDefaults.standard.string(forKey: key) }
        set { UserDefaults.standard.set(newValue, forKey: key) }
    }
}

// MARK: - Pending signup

/// Credentials for an account that hasn't been created on the server yet.
///
/// Onboarding can finish while the device is offline. Signup fails, no token is
/// stored, and since every sync path is gated on having one, the account would
/// otherwise never be created — the user's weigh-ins would live only on the
/// device, forever. Holding the credentials lets a later sync finish the job.
///
/// Kept in the Keychain, not UserDefaults: this is a password, and UserDefaults
/// is plaintext on disk and swept up in backups. `AfterFirstUnlock` so a retry
/// triggered by regained connectivity works with the screen locked. Cleared as
/// soon as the account exists — or when retrying it can never succeed.
enum PendingSignup {
    struct Credentials {
        let email: String
        let password: String
        let onboarding: [String: Any]
    }

    private static let service = "com.light.pending-signup"
    private static let account = "signup"

    private static var baseQuery: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: account]
    }

    static func save(email: String, password: String, onboarding: [String: Any]) {
        let payload: [String: Any] = ["email": email, "password": password,
                                      "onboarding": onboarding]
        guard JSONSerialization.isValidJSONObject(payload),
              let data = try? JSONSerialization.data(withJSONObject: payload) else { return }
        SecItemDelete(baseQuery as CFDictionary)   // replace any earlier attempt
        var insert = baseQuery
        insert[kSecValueData as String] = data
        insert[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        SecItemAdd(insert as CFDictionary, nil)
    }

    static func load() -> Credentials? {
        var query = baseQuery
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let email = json["email"] as? String, !email.isEmpty,
              let password = json["password"] as? String else { return nil }
        return Credentials(email: email, password: password,
                           onboarding: json["onboarding"] as? [String: Any] ?? [:])
    }

    static func clear() {
        SecItemDelete(baseQuery as CFDictionary)
    }
}

// MARK: - DTOs (decoded with .convertFromSnakeCase)

struct AuthResponse: Decodable { let token: String; let user: UserDTO? }

struct MeResponse: Decodable { let user: UserDTO? }

/// `POST /auth/check-email`. `deleted` flags the soft-deleted case, which can
/// neither sign up (409, the email index is unique) nor log in (401) — the app
/// says so rather than letting the user loop.
struct EmailCheck: Decodable {
    let exists: Bool
    let deleted: Bool
}

struct UserDTO: Decodable {
    let id: String?
    let email: String?
    let name: String?
    let gender: String?
    let heightCm: Double?
    let currentWeightKg: Double?
    let startWeightKg: Double?
    let goalWeightKg: Double?
    // Onboarding answers the device posts and then forgets. `/me` has always
    // returned them; decoding them is what lets `ProfileCache` compute BMI, age,
    // and pace against the goal date the user committed to during onboarding.
    let birthDate: String?    // "yyyy-MM-dd"
    let goalDate: String?     // "yyyy-MM-dd"
    let createdAt: String?    // ISO-8601 UTC
}

struct WeightLogDTO: Decodable {
    let id: String?
    let weightKg: Double
    let weightLbs: Double?
    let imageId: String?
    let loggedAt: String?
}

private struct WeightListResponse: Decodable { let logs: [WeightLogDTO] }
private struct ChatResponse: Decodable { let reply: String; let model: String? }
struct ChatMessageDTO: Decodable { let role: String; let text: String; let createdAt: String? }
private struct ChatHistoryResponse: Decodable { let messages: [ChatMessageDTO] }

/// `reason` is a machine-readable failure code, currently sent only by the
/// referral routes. It exists because "already used" and "invalid code" need
/// different UI *and* different retry behaviour, and matching on the human
/// message would break the moment it's translated.
private struct APIErrorResponse: Decodable { let error: String?; let reason: String? }

private struct ReferralValidateResponse: Decodable { let valid: Bool }
private struct ReferralApplyResponse: Decodable { let status: String; let rewardDays: Int? }

// MARK: - API client

final class LightAPI {
    static let shared = LightAPI()
    private init() {}

    enum APIError: Error, LocalizedError {
        case noToken
        case network(String)
        case http(Int, String)
        /// A rejection the server tagged with a `reason` code — see
        /// `ReferralApplyFailure`. Kept separate from `.http` so the existing
        /// `catch .http(409, _)` in the signup path keeps meaning what it meant.
        case reason(String, String)

        var errorDescription: String? {
            switch self {
            case .noToken:          return String(localized: "You are not signed in.")
            case .network(let m):   return m
            case .http(_, let m):   return m
            case .reason(_, let m): return m
            }
        }
    }

    private let session: URLSession = {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 30
        config.waitsForConnectivity = true
        return URLSession(configuration: config)
    }()

    private var decoder: JSONDecoder {
        let d = JSONDecoder()
        d.keyDecodingStrategy = .convertFromSnakeCase
        return d
    }

    // MARK: Request plumbing

    private func makeRequest(path: String, method: String, body: Data?,
                             contentType: String?, auth: Bool) throws -> URLRequest {
        var req = URLRequest(url: Backend.baseURL.appendingPathComponent(path))
        req.httpMethod = method
        if let contentType { req.setValue(contentType, forHTTPHeaderField: "Content-Type") }
        // Tell the backend which language the app is running in, so server-side
        // text (notably the AI coach's replies) can match the user's language.
        req.setValue(Self.acceptLanguageHeader, forHTTPHeaderField: "Accept-Language")
        if auth {
            guard let token = AuthToken.value, !token.isEmpty else { throw APIError.noToken }
            req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        req.httpBody = body
        return req
    }

    /// The language the app resolved to at launch (one of the bundle's
    /// localizations, so it's always `en`, `de`, `fr`, `ja` or `ko`), plus an
    /// English fallback. Computed once — the value can't change while running.
    private static let acceptLanguageHeader: String = {
        let active = Bundle.main.preferredLocalizations.first ?? "en"
        return active.hasPrefix("en") ? "en" : "\(active), en;q=0.8"
    }()

    /// Number of *extra* attempts after the first, for transient failures.
    private let maxRetries = 2

    @discardableResult
    private func send(_ req: URLRequest) async throws -> Data {
        var attempt = 0
        while true {
            do {
                let (data, resp) = try await session.data(for: req)
                guard let http = resp as? HTTPURLResponse else {
                    throw APIError.network(String(localized: "No response from server"))
                }
                if (200..<300).contains(http.statusCode) { return data }

                // Transient server errors (e.g. Render cold start) — back off and retry.
                if [502, 503, 504].contains(http.statusCode), attempt < maxRetries {
                    attempt += 1
                    try? await Task.sleep(nanoseconds: Self.backoffNanos(attempt))
                    continue
                }
                let body = try? decoder.decode(APIErrorResponse.self, from: data)
                let msg = body?.error ?? LFormat("Request failed (%lld)", http.statusCode)
                if let reason = body?.reason { throw APIError.reason(reason, msg) }
                throw APIError.http(http.statusCode, msg)
            } catch let urlError as URLError {
                // Retry flaky connections/timeouts; fail fast when truly offline.
                if attempt < maxRetries, Self.isRetryable(urlError) {
                    attempt += 1
                    try? await Task.sleep(nanoseconds: Self.backoffNanos(attempt))
                    continue
                }
                throw APIError.network(urlError.localizedDescription)
            }
        }
    }

    /// Exponential-ish backoff: 1s, then 2s.
    private static func backoffNanos(_ attempt: Int) -> UInt64 {
        UInt64(attempt) * 1_000_000_000
    }

    private static func isRetryable(_ error: URLError) -> Bool {
        switch error.code {
        case .timedOut, .cannotConnectToHost, .cannotFindHost,
             .networkConnectionLost, .dnsLookupFailed:
            return true
        default:
            return false   // .notConnectedToInternet etc. — surface offline immediately
        }
    }

    // MARK: Auth

    func signup(email: String, password: String, onboarding: [String: Any]) async throws -> AuthResponse {
        let payload: [String: Any] = ["email": email, "password": password, "onboarding": onboarding]
        let body = try JSONSerialization.data(withJSONObject: payload)
        let req = try makeRequest(path: "auth/signup", method: "POST", body: body,
                                  contentType: "application/json", auth: false)
        return try decoder.decode(AuthResponse.self, from: try await send(req))
    }

    func login(email: String, password: String) async throws -> AuthResponse {
        let body = try JSONSerialization.data(withJSONObject: ["email": email, "password": password])
        let req = try makeRequest(path: "auth/login", method: "POST", body: body,
                                  contentType: "application/json", auth: false)
        return try decoder.decode(AuthResponse.self, from: try await send(req))
    }

    /// Whether this address already has an account, so onboarding can offer
    /// sign-in instead of asking a returning user to invent a second password.
    func checkEmail(_ email: String) async throws -> EmailCheck {
        let body = try JSONSerialization.data(withJSONObject: ["email": email])
        let req = try makeRequest(path: "auth/check-email", method: "POST", body: body,
                                  contentType: "application/json", auth: false)
        return try decoder.decode(EmailCheck.self, from: try await send(req))
    }

    func deleteAccount() async throws {
        let req = try makeRequest(path: "auth/delete", method: "POST", body: nil,
                                  contentType: nil, auth: true)
        try await send(req)
    }

    /// The signed-in user's profile. Used to recover the account id for installs
    /// that authenticated before it was stored locally.
    func me() async throws -> UserDTO? {
        let req = try makeRequest(path: "me", method: "GET", body: nil,
                                  contentType: nil, auth: true)
        return try decoder.decode(MeResponse.self, from: try await send(req)).user
    }

    // MARK: Weight logs

    func logWeight(weightKg: Double, imageData: Data?) async throws {
        if let imageData {
            let boundary = "Boundary-\(UUID().uuidString)"
            let body = multipartBody(boundary: boundary, weightKg: weightKg, imageData: imageData)
            let req = try makeRequest(path: "weight", method: "POST", body: body,
                                      contentType: "multipart/form-data; boundary=\(boundary)", auth: true)
            try await send(req)
        } else {
            let body = try JSONSerialization.data(withJSONObject: ["weight_kg": weightKg])
            let req = try makeRequest(path: "weight", method: "POST", body: body,
                                      contentType: "application/json", auth: true)
            try await send(req)
        }
    }

    func listWeights() async throws -> [WeightLogDTO] {
        let req = try makeRequest(path: "weight", method: "GET", body: nil, contentType: nil, auth: true)
        return try decoder.decode(WeightListResponse.self, from: try await send(req)).logs
    }

    func imageData(imageId: String) async throws -> Data {
        let req = try makeRequest(path: "weight/image/\(imageId)", method: "GET", body: nil,
                                  contentType: nil, auth: true)
        return try await send(req)
    }

    // MARK: AI coach

    func chat(message: String) async throws -> String {
        let body = try JSONSerialization.data(withJSONObject: ["message": message])
        let req = try makeRequest(path: "chat", method: "POST", body: body,
                                  contentType: "application/json", auth: true)
        return try decoder.decode(ChatResponse.self, from: try await send(req)).reply
    }

    func chatHistory() async throws -> [ChatMessageDTO] {
        let req = try makeRequest(path: "chat/history", method: "GET", body: nil, contentType: nil, auth: true)
        return try decoder.decode(ChatHistoryResponse.self, from: try await send(req)).messages
    }

    // MARK: Feedback

    /// Submit a problem report or feature request. `type` is "problem" or "feature".
    func submitFeedback(type: String, message: String) async throws {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
        let build   = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?"
        let payload: [String: Any] = [
            "type": type,
            "message": message,
            "app_version": "\(version) (\(build))",
        ]
        let body = try JSONSerialization.data(withJSONObject: payload)
        let req = try makeRequest(path: "feedback", method: "POST", body: body,
                                  contentType: "application/json", auth: true)
        try await send(req)
    }

    // MARK: Referrals

    /// This user's code plus their referral history. Generates the code
    /// server-side on first call, which is how accounts that predate the feature
    /// get one.
    func referralInfo() async throws -> ReferralInfo {
        let req = try makeRequest(path: "referrals/me", method: "GET", body: nil,
                                  contentType: nil, auth: true)
        return try decoder.decode(ReferralInfo.self, from: try await send(req))
    }

    /// Does this code exist? Unauthenticated, because the account-creation screen
    /// needs to answer that *before* there's an account.
    ///
    /// Purely for instant feedback — it establishes nothing. The referral is only
    /// real once `applyReferral` binds it server-side.
    func validateReferral(code: String) async throws -> Bool {
        let body = try JSONSerialization.data(withJSONObject: ["code": code])
        let req = try makeRequest(path: "referrals/validate", method: "POST", body: body,
                                  contentType: "application/json", auth: false)
        return try decoder.decode(ReferralValidateResponse.self, from: try await send(req)).valid
    }

    /// Bind this account to a referrer's code. Throws `APIError.reason` for every
    /// rejection the UI needs to distinguish.
    @discardableResult
    func applyReferral(code: String) async throws -> String {
        let body = try JSONSerialization.data(withJSONObject: ["code": code])
        let req = try makeRequest(path: "referrals/apply", method: "POST", body: body,
                                  contentType: "application/json", auth: true)
        return try decoder.decode(ReferralApplyResponse.self, from: try await send(req)).status
    }

    /// Tell the backend which RevenueCat customer this account is, so the
    /// purchase webhook can find its way back to a user.
    func linkRevenueCat(appUserID: String) async throws {
        let body = try JSONSerialization.data(withJSONObject: ["app_user_id": appUserID])
        let req = try makeRequest(path: "revenuecat/link", method: "POST", body: body,
                                  contentType: "application/json", auth: true)
        try await send(req)
    }

    // MARK: Multipart helper

    private func multipartBody(boundary: String, weightKg: Double, imageData: Data) -> Data {
        var body = Data()
        body.appendString("--\(boundary)\r\n")
        body.appendString("Content-Disposition: form-data; name=\"weight_kg\"\r\n\r\n")
        body.appendString("\(weightKg)\r\n")
        body.appendString("--\(boundary)\r\n")
        body.appendString("Content-Disposition: form-data; name=\"image\"; filename=\"progress.jpg\"\r\n")
        body.appendString("Content-Type: image/jpeg\r\n\r\n")
        body.append(imageData)
        body.appendString("\r\n")
        body.appendString("--\(boundary)--\r\n")
        return body
    }
}

private extension Data {
    mutating func appendString(_ string: String) {
        if let data = string.data(using: .utf8) { append(data) }
    }
}

// MARK: - Sync manager

/// Bridges the server with the app's local `@AppStorage`/file cache. Because
/// `@AppStorage` is backed by `UserDefaults.standard`, writing the same keys here
/// updates any observing view automatically.
@MainActor
final class SyncManager {
    static let shared = SyncManager()
    private init() {}

    private let defaults = UserDefaults.standard

    /// Called when onboarding finishes: create the account (or log in if it
    /// already exists) and store the auth token. Fire-and-forget — the app is
    /// already usable from its local cache regardless of the network result.
    func completeOnboarding(email: String, password: String, onboarding: [String: Any]) {
        // Record the credentials *before* trying: if the device is offline the
        // attempt below fails, and this is what lets a later sync finish signup
        // instead of stranding the account.
        PendingSignup.save(email: email, password: password, onboarding: onboarding)
        Task { await attemptPendingSignup() }
    }

    /// Sign in to an existing account and restore it onto this device.
    ///
    /// Distinct from `completeOnboarding`, which *creates* an account and seeds
    /// the cache from the answers just given. Here the server is the source of
    /// truth: the local cache is rebuilt from `GET /weight` and `GET /me`, and
    /// any onboarding answers entered on the way to this screen are discarded —
    /// signing in means restoring the account you already have, not overwriting
    /// it with a second opinion.
    ///
    /// Throws so the caller can show the failure inline; nothing is persisted
    /// unless the login actually succeeds.
    func signIn(email: String, password: String) async throws {
        let resp = try await LightAPI.shared.login(email: email, password: password)

        // Any half-finished signup from a previous attempt is now moot — this
        // device is authenticated as a real account. A referral code typed on the
        // way here goes with it: signing in restores an account that already has
        // whatever referral it has, and the server would reject a second one.
        PendingSignup.clear()
        ReferralStore.pendingCode = nil
        applyAuth(resp, profile: [:])

        defaults.set(email, forKey: "userEmail")
        if let name = resp.user?.name, !name.isEmpty {
            defaults.set(name, forKey: "userName")
        }
        if let start = resp.user?.startWeightKg, start > 0 { defaults.set(start, forKey: "startWeightKg") }
        if let goal  = resp.user?.goalWeightKg,  goal > 0  { defaults.set(goal,  forKey: "goalWeightKg") }
        if let user = resp.user { ProfileCache.update(from: user) }

        await syncRevenueCatIdentity()

        // Pull the history and photos before the app renders, so a returning
        // user doesn't get a blank Home for a beat.
        await refresh()
    }

    /// Guards against a second attempt starting while one is in flight — both
    /// sync entry points (Home appearing, connectivity returning) can fire at once.
    private var isSigningUp = false

    /// Create the account for an onboarding that finished without one.
    ///
    /// Safe to call on every sync: it no-ops when nothing is pending or the app is
    /// already authenticated. The credentials are only discarded on a terminal
    /// outcome — success, or a rejection that retrying could never fix — so a
    /// transient failure keeps them for next time.
    private func attemptPendingSignup() async {
        guard !AuthToken.isAuthenticated, !isSigningUp,
              let pending = PendingSignup.load() else { return }
        isSigningUp = true
        defer { isSigningUp = false }

        do {
            let resp = try await LightAPI.shared.signup(
                email: pending.email, password: pending.password, onboarding: pending.onboarding)
            applyAuth(resp, profile: pending.onboarding)
            PendingSignup.clear()
            await postAuthSetup()
        } catch LightAPI.APIError.http(409, _) {
            // Email taken: either an earlier attempt actually succeeded and we
            // never saw the reply, or the address belongs to an existing account.
            // Logging in settles both cases.
            do {
                let resp = try await LightAPI.shared.login(
                    email: pending.email, password: pending.password)
                applyAuth(resp, profile: pending.onboarding)
                PendingSignup.clear()
                await postAuthSetup()
            } catch LightAPI.APIError.http(401, _) {
                // Right email, wrong password — the address is someone else's, or
                // belongs to a soft-deleted account. No amount of retrying helps,
                // so stop holding the password.
                NSLog("Light signup: email already in use by another account; giving up")
                PendingSignup.clear()
            } catch {
                NSLog("Light signup: login retry deferred (\(error.localizedDescription))")
            }
        } catch LightAPI.APIError.http(let status, let message) where [400, 422].contains(status) {
            // The request body itself was rejected, so it will be rejected the same
            // way every time. Only these two are treated as permanent: a 404 or 429
            // can mean a stale deploy or rate limiting rather than a bad request,
            // and discarding the credentials there would strand the account for good.
            NSLog("Light signup rejected (\(status)): \(message)")
            PendingSignup.clear()
        } catch {
            // Offline, timeout, or a 5xx — keep the credentials and try again on
            // the next sync.
            NSLog("Light signup queued for retry: \(error.localizedDescription)")
        }
    }

    /// Everything that has to happen the moment an account exists, in order.
    ///
    /// Identity first: the referral can only ever pay out if RevenueCat's customer
    /// is tied to this account *before* the paywall is reached, because the
    /// purchase webhook is what triggers the reward and it has nothing else to
    /// match on. Applying the queued code second means the referral is on record
    /// before the user can possibly buy.
    private func postAuthSetup() async {
        await syncRevenueCatIdentity()
        await applyPendingReferral()
    }

    /// Persist the credentials from a successful signup/login and tell analytics
    /// who this is.
    ///
    /// This is the only place PostHog is identified, and it deliberately runs
    /// *after* auth succeeds, because the distinct id is the backend account id.
    /// Onboarding events fire before this against the anonymous id; `identify`
    /// merges them into this identity, so nothing is lost.
    private func applyAuth(_ resp: AuthResponse, profile: [String: Any]) {
        AuthToken.value = resp.token
        guard let id = resp.user?.id, !id.isEmpty else { return }
        AuthUserID.value = id
        PostHogSDK.shared.identify(id, userProperties: Self.analyticsProperties(
            profile: profile, email: resp.user?.email
        ))
    }

    /// Profile fields sent to analytics as *properties*, never as the key.
    private static func analyticsProperties(profile: [String: Any], email: String?) -> [String: Any] {
        var props: [String: Any] = [:]
        for key in ["name", "gender", "height_cm", "start_weight_kg", "goal_weight_kg"] {
            if let value = profile[key] { props[key] = value }
        }
        if let email, !email.isEmpty { props["email"] = email }
        return props
    }

    /// Re-key analytics for installs that authenticated before the account id was
    /// stored locally — they were identified by *name*, which isn't unique or
    /// stable. Runs once: the first sync after this build resolves the real id
    /// via `/me`, and `identify` merges the old identity into it.
    func identifyIfNeeded() async {
        guard AuthToken.isAuthenticated, AuthUserID.value == nil else { return }
        guard let user = try? await LightAPI.shared.me(),
              let id = user.id, !id.isEmpty else { return }
        AuthUserID.value = id

        var profile: [String: Any] = [:]
        if let name = user.name           { profile["name"] = name }
        if let gender = user.gender       { profile["gender"] = gender }
        if let height = user.heightCm     { profile["height_cm"] = height }
        if let start = user.startWeightKg { profile["start_weight_kg"] = start }
        if let goal = user.goalWeightKg   { profile["goal_weight_kg"] = goal }
        PostHogSDK.shared.identify(id, userProperties: Self.analyticsProperties(
            profile: profile, email: user.email
        ))
    }

    /// Key holding weigh-ins that haven't been confirmed by the server yet,
    /// so they survive going offline (or app relaunch) and get retried later.
    private let pendingKey = "pendingWeightPushesCSV"   // "yyyy-MM-dd:kg,..."

    /// Queue a weigh-in and try to push it now. The local cache was already
    /// updated optimistically by the caller, so the UI never waits on this.
    func pushWeight(kg: Double) {
        // Queue even when unauthenticated: the account may not exist yet if
        // onboarding finished offline. `flushPending` is what waits for a token,
        // so these upload once signup completes instead of being dropped.
        guard !DemoData.isActive else { return }   // never upload sample weigh-ins
        var pending = pendingMap()
        pending[Self.localDateKey(Date())] = kg   // one entry per day, latest wins
        savePending(pending)
        Task { await flushPending() }
    }

    /// Retry every queued weigh-in. Successful ones leave the queue; failures stay
    /// for the next attempt (app foreground or connectivity restored).
    func flushPending() async {
        guard AuthToken.isAuthenticated else { return }
        for (dateKey, kg) in pendingMap() {
            let imageData = Self.progressPhotoData(forDateKey: dateKey)
            do {
                try await LightAPI.shared.logWeight(weightKg: kg, imageData: imageData)
                var pending = pendingMap()
                pending.removeValue(forKey: dateKey)
                savePending(pending)
            } catch {
                NSLog("Light weight push queued for retry: \(error.localizedDescription)")
            }
        }
    }

    /// Flush anything queued, then pull the server's copy back into the cache.
    /// Called on Home appear and whenever connectivity is restored.
    func syncPending() async {
        // Sample-data mode (Xcode runs): a sync would replace the sample history
        // with the server's, so stay entirely offline from the account.
        guard !DemoData.isActive else { return }
        // An onboarding that finished offline has no account yet. Create it first,
        // or everything below stays gated off permanently.
        await attemptPendingSignup()
        guard AuthToken.isAuthenticated else { return }
        await identifyIfNeeded()
        // Before anything else that touches the subscription: make sure
        // RevenueCat knows who this customer is, or the purchase webhook has no
        // way to map back to an account and no referral can ever pay out.
        await syncRevenueCatIdentity()
        await applyPendingReferral()
        await flushPending()
        await refresh()
    }

    // MARK: Referral

    /// Send the code typed during onboarding, once there's an account to attach
    /// it to.
    ///
    /// Same terminal-vs-retryable split as `attemptPendingSignup`: a settled
    /// answer about the code (invalid, self, already used, already subscribed)
    /// clears the queue, while a timeout or a 5xx keeps it for the next sync. A
    /// stale deploy that 404s the route falls in the second bucket, so the code
    /// survives until the backend catches up.
    func applyPendingReferral() async {
        guard AuthToken.isAuthenticated,
              let code = ReferralStore.pendingCode, !code.isEmpty else { return }

        do {
            let status = try await LightAPI.shared.applyReferral(code: code)
            ReferralStore.pendingCode = nil
            ReferralStore.appliedCode = code
            ReferralStore.appliedStatus = ReferralState(rawValue: status) ?? .pending
            PostHogSDK.shared.capture("referral_applied", properties: ["status": status])
        } catch LightAPI.APIError.reason(let reason, let message) {
            let failure = ReferralApplyFailure(reason: reason)
            if failure.isTerminal {
                ReferralStore.pendingCode = nil
                // The server already had a code for this account — it wins, and
                // the next /referrals/me will tell us which one.
                if failure == .alreadyUsed { ReferralStore.appliedCode = code }
                NSLog("Light referral rejected (\(reason)): \(message)")
                PostHogSDK.shared.capture("referral_apply_failed", properties: ["reason": reason])
            }
        } catch {
            NSLog("Light referral queued for retry: \(error.localizedDescription)")
        }
    }

    // MARK: RevenueCat identity

    /// Point RevenueCat's customer at this account, and tell the backend the id
    /// it settled on.
    ///
    /// The app used to `configure` without an app user id, which left every
    /// customer anonymous (`$RCAnonymousID:…`). That was invisible until now —
    /// the app only ever asked "is the entitlement active?", and an anonymous
    /// customer answers that fine. It stops being fine the moment a *server*
    /// needs to know whose purchase it just saw.
    ///
    /// `logIn` is what fixes it, and it's safe for existing subscribers: moving
    /// from an anonymous id to an identified one transfers the purchases and
    /// keeps the anonymous id as an alias. The backend matches on aliases too, so
    /// installs that bought before this shipped still resolve.
    func syncRevenueCatIdentity() async {
        guard AuthToken.isAuthenticated, let userID = AuthUserID.value, !userID.isEmpty else { return }

        let resolved = await RevenueCatIdentity.identify(as: userID)
        guard let resolved, resolved != ReferralStore.linkedRevenueCatID else { return }

        do {
            try await LightAPI.shared.linkRevenueCat(appUserID: resolved)
            ReferralStore.linkedRevenueCatID = resolved
        } catch {
            // Retried on the next sync. The webhook can still map via the account
            // id itself in the normal case, so this is a fallback, not the path.
            NSLog("Light RevenueCat link deferred: \(error.localizedDescription)")
        }
    }

    /// Pull the server's weight history into the local cache.
    func refresh() async {
        guard AuthToken.isAuthenticated, !DemoData.isActive else { return }
        await refreshProfile()
        guard let logs = try? await LightAPI.shared.listWeights(), !logs.isEmpty else { return }
        rebuildCache(from: logs)
        await downloadMissingPhotos(from: logs)
    }

    /// Cache the profile fields onboarding collects but doesn't keep locally —
    /// height, birth date, goal date. Insights needs them for BMI, age, and
    /// pace-vs-plan. Runs on every sync (unlike `identifyIfNeeded`, which is
    /// gated on a missing account id and so fires at most once), and failure is
    /// silent: a stale or absent cache just means those insights stay locked.
    private func refreshProfile() async {
        guard let user = try? await LightAPI.shared.me() else { return }
        ProfileCache.update(from: user)
    }

    private func pendingMap() -> [String: Double] {
        var map: [String: Double] = [:]
        for entry in (defaults.string(forKey: pendingKey) ?? "").split(separator: ",") {
            let parts = entry.split(separator: ":", maxSplits: 1)
            if parts.count == 2, let kg = Double(parts[1]) { map[String(parts[0])] = kg }
        }
        return map
    }

    private func savePending(_ map: [String: Double]) {
        defaults.set(map.map { "\($0.key):\($0.value)" }.joined(separator: ","), forKey: pendingKey)
    }

    /// Soft-delete the account on the server, then forget the local token.
    func deleteAccount() async {
        try? await LightAPI.shared.deleteAccount()
        AuthToken.value = nil
        AuthUserID.value = nil
        PendingSignup.clear()
        ReferralStore.clear()
    }

    // MARK: Cache reconciliation

    private func rebuildCache(from logs: [WeightLogDTO]) {
        let sorted = logs.sorted { ($0.loggedAt ?? "") < ($1.loggedAt ?? "") }

        var historyParts: [String] = []
        var dateOrder: [String] = []
        var seenDates = Set<String>()

        for log in sorted {
            guard let iso = log.loggedAt, let date = Self.parseServerDate(iso) else { continue }
            let key = Self.localDateKey(date)
            // Same CSV format the app already uses; readers keep the last entry per date.
            historyParts.append("\(key):\(log.weightKg)")
            if seenDates.insert(key).inserted { dateOrder.append(key) }
        }
        guard !historyParts.isEmpty else { return }

        defaults.set(historyParts.joined(separator: ","), forKey: "weightHistoryCSV")
        defaults.set(dateOrder.joined(separator: ","), forKey: "weightLogDatesCSV")
        if let last = sorted.last { defaults.set(last.weightKg, forKey: "currentWeightKg") }
        if sorted.count >= 2 { defaults.set(sorted[sorted.count - 2].weightKg, forKey: "previousWeightKg") }
    }

    private func downloadMissingPhotos(from logs: [WeightLogDTO]) async {
        let fm = FileManager.default
        let docs = fm.urls(for: .documentDirectory, in: .userDomainMask)[0]
        for log in logs {
            guard let imageId = log.imageId,
                  let iso = log.loggedAt,
                  let date = Self.parseServerDate(iso) else { continue }
            let url = docs.appendingPathComponent("progress-\(Self.localDateKey(date)).jpg")
            if fm.fileExists(atPath: url.path) { continue }
            if let data = try? await LightAPI.shared.imageData(imageId: imageId) {
                try? data.write(to: url)
            }
        }
    }

    // MARK: Date + file helpers

    private static func progressPhotoData(forDateKey dateKey: String) -> Data? {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let url = docs.appendingPathComponent("progress-\(dateKey).jpg")
        return try? Data(contentsOf: url)
    }

    /// Parse the server's UTC ISO string (e.g. "2026-07-05T09:06:14.108291+00:00")
    /// leniently — we only need the instant, ignoring fractional seconds.
    static func parseServerDate(_ s: String) -> Date? {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
        return f.date(from: String(s.prefix(19)))
    }

    /// Local-timezone `yyyy-MM-dd` key — matches how the rest of the app buckets days.
    static func localDateKey(_ date: Date) -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: date)
    }
}
