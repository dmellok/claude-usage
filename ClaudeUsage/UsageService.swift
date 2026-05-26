import Foundation
import Security

private let oauthClientID = "9d1c250a-e61b-44d9-88ed-5944d1962f5e"
private let keychainService = "Claude Code-credentials"

enum UsageError: LocalizedError {
    case keychainNotFound
    case tokenParseError
    case httpError(Int)
    case tokenExpired
    case rateLimited(retryAfter: Int)
    case tokenRefreshFailed(String)

    var errorDescription: String? {
        switch self {
        case .keychainNotFound:
            "Keychain entry not found — is Claude Code logged in?"
        case .tokenParseError:
            "Could not parse OAuth token from keychain."
        case .httpError(let code):
            "API returned HTTP \(code)"
        case .tokenExpired:
            "Token expired. Run `claude` to refresh."
        case .rateLimited(let seconds):
            seconds >= 3600 ? "Rate limited — try again in \(seconds / 3600)h \((seconds % 3600) / 60)m"
            : seconds >= 60 ? "Rate limited — try again in \(seconds / 60)m"
            : "Rate limited — try again in \(seconds)s"
        case .tokenRefreshFailed(let reason):
            "Token refresh failed: \(reason)"
        }
    }
}

struct UsageData: Codable {
    var fiveHour: UsageWindow?
    var sevenDay: UsageWindow?
    var sevenDayOpus: UsageWindow?
    var sevenDaySonnet: UsageWindow?
    var sevenDayDesign: UsageWindow?
    var extraUsage: ExtraUsage?

    enum CodingKeys: String, CodingKey {
        case fiveHour = "five_hour"
        case sevenDay = "seven_day"
        case sevenDayOpus = "seven_day_opus"
        case sevenDaySonnet = "seven_day_sonnet"
        case sevenDayDesign = "seven_day_omelette"
        case extraUsage = "extra_usage"
    }
}

struct UsageWindow: Codable {
    var utilization: Double?
    var resetsAt: String?

    enum CodingKeys: String, CodingKey {
        case utilization
        case resetsAt = "resets_at"
    }
}

struct ExtraUsage: Codable {
    var isEnabled: Bool?
    var usedCredits: Double?
    var monthlyLimit: Double?
    var currency: String?
    var utilization: Double?

    enum CodingKeys: String, CodingKey {
        case isEnabled = "is_enabled"
        case usedCredits = "used_credits"
        case monthlyLimit = "monthly_limit"
        case currency
        case utilization
    }
}

@Observable
class UsageService {
    var usageData: UsageData?
    var error: String?
    var needsRelogin = false
    var isLoading = false
    var lastUpdated: Date?
    var logs: [String] = []

    private static let minimumInterval: TimeInterval = 180

    private var pollingInterval: TimeInterval {
        let minutes = UserDefaults.standard.double(forKey: "pollingInterval")
        return (minutes > 0 ? minutes : 10) * 60
    }

    init() {
        Task {
            await fetchUsage()
            while true {
                try? await Task.sleep(for: .seconds(pollingInterval))
                await fetchUsage()
            }
        }
    }

    private func log(_ message: String) {
        let ts = Date().formatted(date: .omitted, time: .standard)
        logs.append("[\(ts)] \(message)")
        if logs.count > 100 { logs.removeFirst() }
    }

    func fetchUsage(force: Bool = false) async {
        if isLoading {
            log("Skipped — fetch already in progress")
            return
        }
        if !force, let lastUpdated, Date().timeIntervalSince(lastUpdated) < Self.minimumInterval {
            log("Skipped — last fetch \(Int(Date().timeIntervalSince(lastUpdated)))s ago")
            return
        }

        isLoading = true
        error = nil
        needsRelogin = false
        log("Fetching usage\(force ? " (forced)" : "")…")

        do {
            let creds = try await readCredentials()
            log("Token acquired (\(creds.accessToken.prefix(8))…)")
            let data = try await fetchWithRetry(credentials: creds)
            usageData = data
            lastUpdated = Date()
            log("API success — 5h: \(data.fiveHour?.utilization ?? 0)%, 7d: \(data.sevenDay?.utilization ?? 0)%")

            if let jsonData = try? JSONEncoder().encode(data) {
                await publishMQTT(jsonData)
            }
        } catch is CancellationError {
            log("Cancelled")
        } catch {
            self.error = error.localizedDescription
            if case UsageError.tokenExpired = error { needsRelogin = true }
            if case UsageError.tokenRefreshFailed = error { needsRelogin = true }
            if case UsageError.keychainNotFound = error { needsRelogin = true }
            log("Error: \(error.localizedDescription)")
        }

        isLoading = false
    }

    // MARK: - Token Management

    struct Credentials {
        var accessToken: String
        var refreshToken: String
        var fullJSON: [String: Any]
    }

    private func readCredentials() async throws -> Credentials {
        let raw = try await runSecurity()

        guard let jsonData = raw.data(using: .utf8),
              let json = try JSONSerialization.jsonObject(with: jsonData) as? [String: Any],
              let claudeOAuth = json["claudeAiOauth"] as? [String: Any],
              let accessToken = claudeOAuth["accessToken"] as? String else {
            throw UsageError.tokenParseError
        }

        let oauthKeys = Array(claudeOAuth.keys).sorted()
        log("Keychain keys: \(oauthKeys.joined(separator: ", "))")

        guard let refreshToken = claudeOAuth["refreshToken"] as? String else {
            log("No refreshToken found in keychain — keys: \(oauthKeys)")
            throw UsageError.tokenParseError
        }

        return Credentials(accessToken: accessToken, refreshToken: refreshToken, fullJSON: json)
    }

    private func refreshAccessToken(credentials: Credentials) async throws -> String {
        log("Refreshing token (refresh=\(credentials.refreshToken.prefix(12))…)")

        let url = URL(string: "https://console.anthropic.com/v1/oauth/token")!
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.timeoutInterval = 10

        let body: [String: String] = [
            "grant_type": "refresh_token",
            "refresh_token": credentials.refreshToken,
            "client_id": oauthClientID
        ]
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        log("Refresh request: grant_type=refresh_token, client_id=\(oauthClientID.prefix(8))…")

        let (data, response) = try await URLSession.shared.data(for: request)

        guard let httpResponse = response as? HTTPURLResponse else {
            throw UsageError.tokenRefreshFailed("no response")
        }

        let responseBody = String(data: data, encoding: .utf8) ?? "(no body)"
        log("Refresh HTTP \(httpResponse.statusCode) — \(responseBody.prefix(150))")

        guard httpResponse.statusCode == 200 else {
            throw UsageError.tokenRefreshFailed("HTTP \(httpResponse.statusCode): \(responseBody.prefix(300))")
        }

        guard let responseJSON = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let newAccessToken = responseJSON["access_token"] as? String,
              let newRefreshToken = responseJSON["refresh_token"] as? String else {
            throw UsageError.tokenRefreshFailed("bad response format")
        }

        var updatedJSON = credentials.fullJSON
        if var claudeOAuth = updatedJSON["claudeAiOauth"] as? [String: Any] {
            claudeOAuth["accessToken"] = newAccessToken
            claudeOAuth["refreshToken"] = newRefreshToken
            updatedJSON["claudeAiOauth"] = claudeOAuth
        }

        let updatedData = try JSONSerialization.data(withJSONObject: updatedJSON)
        guard let updatedString = String(data: updatedData, encoding: .utf8) else {
            throw UsageError.tokenRefreshFailed("could not serialize updated credentials")
        }

        try await writeKeychain(updatedString)
        log("Token refreshed and saved (\(newAccessToken.prefix(8))…)")

        return newAccessToken
    }

    private func runSecurity() async throws -> String {
        try await withCheckedThrowingContinuation { cont in
            DispatchQueue.global().async {
                do {
                    let process = Process()
                    process.executableURL = URL(fileURLWithPath: "/usr/bin/security")
                    process.arguments = ["find-generic-password", "-s", keychainService, "-w"]

                    let pipe = Pipe()
                    process.standardOutput = pipe
                    process.standardError = Pipe()

                    try process.run()
                    process.waitUntilExit()

                    guard process.terminationStatus == 0 else {
                        cont.resume(throwing: UsageError.keychainNotFound)
                        return
                    }

                    let data = pipe.fileHandleForReading.readDataToEndOfFile()
                    guard let output = String(data: data, encoding: .utf8)?
                        .trimmingCharacters(in: .whitespacesAndNewlines), !output.isEmpty else {
                        cont.resume(throwing: UsageError.keychainNotFound)
                        return
                    }
                    cont.resume(returning: output)
                } catch {
                    cont.resume(throwing: UsageError.keychainNotFound)
                }
            }
        }
    }

    private func writeKeychain(_ value: String) async throws {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            DispatchQueue.global().async {
                do {
                    let add = Process()
                    add.executableURL = URL(fileURLWithPath: "/usr/bin/security")
                    add.arguments = ["add-generic-password", "-U", "-s", keychainService, "-w", value]
                    add.standardOutput = Pipe()
                    add.standardError = Pipe()
                    try add.run()
                    add.waitUntilExit()

                    guard add.terminationStatus == 0 else {
                        cont.resume(throwing: UsageError.tokenRefreshFailed("keychain write failed"))
                        return
                    }
                    cont.resume()
                } catch {
                    cont.resume(throwing: UsageError.tokenRefreshFailed("keychain write error"))
                }
            }
        }
    }

    // MARK: - API

    private func fetchWithRetry(credentials: Credentials, attempt: Int = 0) async throws -> UsageData {
        do {
            return try await fetchFromAPI(token: credentials.accessToken)
        } catch UsageError.rateLimited(let retryAfter) {
            log("Rate limited (retry-after: \(retryAfter)s) — will retry on next poll")
            throw UsageError.rateLimited(retryAfter: retryAfter)
        } catch UsageError.tokenExpired {
            log("Token expired, attempting refresh…")
            let newToken = try await refreshAccessToken(credentials: credentials)
            let newCreds = try await readCredentials()
            return try await fetchFromAPI(token: newCreds.accessToken)
        }
    }

    private func publishMQTT(_ data: Data) async {
        let defaults = UserDefaults.standard
        guard defaults.bool(forKey: "mqttEnabled") else { return }

        let host = defaults.string(forKey: "mqttHost") ?? ""
        let port = defaults.integer(forKey: "mqttPort")
        let topic = defaults.string(forKey: "mqttTopic") ?? "claude/usage"
        let username = defaults.string(forKey: "mqttUsername")
        let password = defaults.string(forKey: "mqttPassword")

        guard !host.isEmpty, port > 0 else { return }

        do {
            try await MQTTPublisher.publish(
                host: host,
                port: UInt16(port),
                topic: topic,
                payload: data,
                username: username,
                password: password
            )
            log("MQTT published to \(topic)")
        } catch {
            log("MQTT error: \(error.localizedDescription)")
        }
    }

    private func fetchFromAPI(token: String) async throws -> UsageData {
        var request = URLRequest(url: URL(string: "https://api.anthropic.com/api/oauth/usage")!)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("oauth-2025-04-20", forHTTPHeaderField: "anthropic-beta")
        request.setValue("claude-code/2.1.119", forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.timeoutInterval = 8

        let (data, response) = try await URLSession.shared.data(for: request)

        guard let httpResponse = response as? HTTPURLResponse else {
            throw UsageError.httpError(0)
        }

        let body = String(data: data, encoding: .utf8) ?? "(no body)"
        log("HTTP \(httpResponse.statusCode) — \(body.prefix(200))")

        if httpResponse.statusCode == 401 {
            throw UsageError.tokenExpired
        }

        if httpResponse.statusCode == 429 {
            let headerValue = httpResponse.value(forHTTPHeaderField: "Retry-After")
                .flatMap(Int.init) ?? 0
            let retryAfter = max(headerValue, 5)
            throw UsageError.rateLimited(retryAfter: retryAfter)
        }

        guard httpResponse.statusCode == 200 else {
            throw UsageError.httpError(httpResponse.statusCode)
        }

        return try JSONDecoder().decode(UsageData.self, from: data)
    }
}
