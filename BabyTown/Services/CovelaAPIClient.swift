import Foundation

struct AppleAuthResponse: Decodable {
    let token: String
    let userId: String
    let isNewUser: Bool
}

struct EmailAuthResponse: Decodable {
    let token: String
    let userId: String
}

struct AccountDeleteResponse: Decodable {
    let success: Bool
}

enum CovelaAPIError: LocalizedError {
    case invalidURL
    case invalidResponse
    case unauthorized
    case server(String)

    var errorDescription: String? {
        switch self {
        case .invalidURL: return "Invalid API configuration."
        case .invalidResponse: return "Unexpected server response."
        case .unauthorized: return "Please sign in again."
        case .server(let message): return message
        }
    }
}

final class CovelaAPIClient {
    static let shared = CovelaAPIClient()

    private let session: URLSession
    private let decoder = JSONDecoder()

    init(session: URLSession = .shared) {
        self.session = session
    }

    func signInWithApple(
        identityToken: String,
        authorizationCode: String?,
        displayName: String?
    ) async throws -> AppleAuthResponse {
        var body: [String: Any] = ["identityToken": identityToken]
        if let authorizationCode { body["authorizationCode"] = authorizationCode }
        if let displayName, !displayName.isEmpty { body["displayName"] = displayName }

        return try await request(method: "POST", path: "auth/apple", body: body, token: nil)
    }

    func registerWithEmail(email: String, password: String, displayName: String?) async throws -> EmailAuthResponse {
        var body: [String: Any] = ["email": email, "password": password]
        if let displayName, !displayName.isEmpty { body["displayName"] = displayName }
        return try await request(method: "POST", path: "auth/register", body: body, token: nil)
    }

    func loginWithEmail(email: String, password: String) async throws -> EmailAuthResponse {
        let body: [String: Any] = ["email": email, "password": password]
        return try await request(method: "POST", path: "auth/login", body: body, token: nil)
    }

    func deleteAccount(token: String? = nil) async throws -> AccountDeleteResponse {
        try await request(method: "DELETE", path: "account", body: nil, token: token)
    }

    func signedMediaURL(forPath path: String, token: String? = nil) async throws -> URL {
        let authToken: String
        if let token {
            authToken = token
        } else if let sessionToken = await AuthService.shared.authToken {
            authToken = sessionToken
        } else {
            throw CovelaAPIError.unauthorized
        }

        let trimmed = path.hasPrefix("/") ? String(path.dropFirst()) : path

        struct SignedURLResponse: Decodable {
            let result: String
            let url: String?
        }

        var components = URLComponents(
            url: CovelaAPIConfig.baseURL.appendingPathComponent("media/signed-url"),
            resolvingAgainstBaseURL: false
        )
        components?.queryItems = [URLQueryItem(name: "path", value: trimmed)]
        guard let requestURL = components?.url else {
            throw CovelaAPIError.invalidURL
        }

        let response: SignedURLResponse = try await request(
            method: "GET",
            url: requestURL,
            body: nil,
            token: authToken
        )
        guard response.result == "OK", let urlString = response.url, let url = URL(string: urlString) else {
            throw CovelaAPIError.invalidResponse
        }
        return url
    }

    // MARK: - Generic authenticated methods

    func get<T: Decodable>(path: String, token: String? = nil) async throws -> T {
        try await request(method: "GET", path: path, body: nil, token: token)
    }

    func post<T: Decodable>(path: String, body: [String: Any] = [:], token: String? = nil) async throws -> T {
        try await request(method: "POST", path: path, body: body, token: token)
    }

    func patch<T: Decodable>(path: String, body: [String: Any], token: String? = nil) async throws -> T {
        try await request(method: "PATCH", path: path, body: body, token: token)
    }

    func delete<T: Decodable>(path: String, token: String? = nil) async throws -> T {
        try await request(method: "DELETE", path: path, body: nil, token: token)
    }

    func put<T: Decodable>(path: String, body: [String: Any], token: String? = nil) async throws -> T {
        try await request(method: "PUT", path: path, body: body, token: token)
    }

    /// Raw response for callers that must branch on the HTTP status (couple sync needs
    /// 403 / 404 / 409 distinctly). Never throws for a non-2xx status; throws only for
    /// transport failures (offline, timeout) or an unbuildable URL.
    struct RawResponse {
        let status: Int
        let data: Data

        var isSuccess: Bool { (200..<300).contains(status) }

        /// The `reason` field of a `{ result: "FAIL", reason }` error body, if any.
        var failureReason: String? {
            guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
            return object["reason"] as? String
        }

        func jsonObject() -> [String: Any]? {
            try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        }
    }

    func send(
        method: String,
        path: String,
        query: [URLQueryItem] = [],
        body: [String: Any]? = nil,
        token: String
    ) async throws -> RawResponse {
        var components = URLComponents(
            url: CovelaAPIConfig.baseURL.appendingPathComponent(path),
            resolvingAgainstBaseURL: false
        )
        if !query.isEmpty { components?.queryItems = query }
        guard let url = components?.url else { throw CovelaAPIError.invalidURL }

        var urlRequest = URLRequest(url: url)
        urlRequest.httpMethod = method
        urlRequest.timeoutInterval = 30
        urlRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
        urlRequest.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        if let body {
            urlRequest.httpBody = try JSONSerialization.data(withJSONObject: body)
        }

        let (data, response) = try await session.data(for: urlRequest)
        guard let http = response as? HTTPURLResponse else {
            throw CovelaAPIError.invalidResponse
        }
        #if DEBUG
        print("[CovelaAPIClient] \(method) \(url.path) -> \(http.statusCode)")
        #endif
        return RawResponse(status: http.statusCode, data: data)
    }

    // MARK: - Core request

    private func request<T: Decodable>(
        method: String,
        path: String,
        body: [String: Any]?,
        token: String?
    ) async throws -> T {
        let url = CovelaAPIConfig.baseURL.appendingPathComponent(path)
        return try await request(method: method, url: url, body: body, token: token)
    }

    private func request<T: Decodable>(
        method: String,
        url: URL,
        body: [String: Any]?,
        token: String?
    ) async throws -> T {
        var urlRequest = URLRequest(url: url)
        urlRequest.httpMethod = method
        urlRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let token {
            urlRequest.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }

        var bodyData: Data?
        if let body {
            bodyData = try JSONSerialization.data(withJSONObject: body)
            urlRequest.httpBody = bodyData
        }

        #if DEBUG
        // Path only (a query can carry media keys) and body key names, never values.
        print("[CovelaAPIClient] \(method) \(url.path) bodyKeys=\(Array((body ?? [:]).keys).sorted()) bodyBytes=\(bodyData?.count ?? 0) authed=\(token != nil)")
        #endif

        let (data, response) = try await session.data(for: urlRequest)
        guard let http = response as? HTTPURLResponse else {
            throw CovelaAPIError.invalidResponse
        }

        // BAB-82: never log the response body. Auth answers carry the session token and
        // others carry names, emails and media keys; this used to print in Release too.
        #if DEBUG
        let reason = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["reason"] as? String
        print("[CovelaAPIClient] \(url.path) -> status=\(http.statusCode) bytes=\(data.count) reason=\(reason ?? "-")")
        #endif

        if (200..<300).contains(http.statusCode) {
            do {
                return try decoder.decode(T.self, from: data)
            } catch {
                throw CovelaAPIError.invalidResponse
            }
        }

        if token != nil, http.statusCode == 401 {
            throw CovelaAPIError.unauthorized
        }

        if let serverError = try? decoder.decode([String: String].self, from: data),
           let message = serverError["error"] {
            throw CovelaAPIError.server(message)
        }

        throw CovelaAPIError.server("Request failed (\(http.statusCode)).")
    }
}
