import Foundation
import CryptoKit

/// HTTP verbs supported by the PicACG request layer.
nonisolated enum HTTPMethod: String, Sendable {
    case get = "GET"
    case post = "POST"
    case put = "PUT"
    case delete = "DELETE"
}

/// Transport, authentication, and payload failures exposed to app features.
nonisolated enum APIError: Error, Equatable, Sendable {
    case invalidURL
    case networkError(Error)
    case invalidResponse
    case serverError(Int, String)
    case unauthorized
    case emptyData
    case encodingError(String)
    case decodingError(String)
    
    static func == (lhs: APIError, rhs: APIError) -> Bool {
        switch (lhs, rhs) {
        case (.invalidURL, .invalidURL): return true
        case (.invalidResponse, .invalidResponse): return true
        case (.unauthorized, .unauthorized): return true
        case (.emptyData, .emptyData): return true
        case let (.encodingError(l), .encodingError(r)): return l == r
        case let (.serverError(l1, l2), .serverError(r1, r2)): return l1 == r1 && l2 == r2
        case let (.decodingError(l), .decodingError(r)): return l == r
        case let (.networkError(l), .networkError(r)):
            return (l as NSError).isEqual(r as NSError)
        default: return false
        }
    }

    var errorDescription: String? {
        switch self {
        case .invalidURL:
            return AppLocalization.text("api.invalidURL")
        case .networkError(let error):
            return AppLocalization.text("api.networkError", error.localizedDescription)
        case .invalidResponse:
            return AppLocalization.text("api.invalidResponse")
        case .serverError(let code, let msg):
            return AppLocalization.text("api.serverError", code, msg)
        case .unauthorized:
            return AppLocalization.text("api.unauthorized")
        case .emptyData:
            return AppLocalization.text("api.emptyData")
        case .encodingError(let msg):
            return AppLocalization.text("api.encodingError", msg)
        case .decodingError(let msg):
            return AppLocalization.text("api.decodingError", msg)
        }
    }
}

extension APIError: LocalizedError {}

/// Serializes signed PicACG requests and owns mutable session credentials.
actor APIClient {
    static let shared = APIClient()
    
    private let apiKey = "C69BAF41DA5ABD1FFEDC6D2FEA56B"
    private let secretKey = "~d}$Q7$eIni=V)9\\RK/P.RM4;9[7|@/CA}b~OW!3?EV`:<>M7pddUBL5n|0/*Cn"
    private let nonce = "4ce7a7aa759b40f794d189a88b84aba8"
    
    private var baseURL: String = "https://picaapi.picacomic.com/"
    private var token: String = ""
    private var sessionGeneration: UInt64 = 0
    private let session: URLSession
    // Debounce concurrent 401 responses so AppState receives only one
    // unauthorized notification within the recovery window.
    private var lastUnauthorizedNotificationAt: Date?
    
    private init() {
        let configuration = URLSessionConfiguration.default
        configuration.waitsForConnectivity = true
        configuration.timeoutIntervalForRequest = 20
        configuration.timeoutIntervalForResource = 60
        configuration.httpMaximumConnectionsPerHost = 4
        session = URLSession(configuration: configuration)
    }
    
    /// Replaces the API origin used to resolve relative endpoint paths.
    func setBaseURL(_ url: String) {
        self.baseURL = url
    }
    
    /// Installs or clears the bearer token for the current session owner.
    func setToken(_ token: String, generation: UInt64) {
        guard generation >= sessionGeneration else { return }
        sessionGeneration = generation
        self.token = token
        lastUnauthorizedNotificationAt = nil
    }

    private var defaultHeaders: [String: String] {
        [
            "accept": "application/vnd.picacomic.com.v1+json",
            "User-Agent": "okhttp/3.8.1",
            "Content-Type": "application/json; charset=UTF-8",
            "api-key": apiKey,
            "app-build-version": "45",
            "app-platform": "android",
            "app-uuid": "defaultUuid",
            "app-version": "2.2.1.3.3.4",
            "nonce": nonce,
            "app-channel": "1",
        ]
    }
    
    private func getSignature(url: String, timestamp: String, nonce: String, method: HTTPMethod) -> String {
        let key = (url + timestamp + nonce + method.rawValue + apiKey).lowercased()
        let keyData = Data(key.utf8)
        let secretData = Data(secretKey.utf8)
        let signature = HMAC<SHA256>.authenticationCode(for: keyData, using: SymmetricKey(data: secretData))
        return signature.map { String(format: "%02hhx", $0) }.joined()
    }
    
    private func getHeaders(url: String, method: HTTPMethod) -> [String: String] {
        let timestamp = String(Int(Date().timeIntervalSince1970))
        let signature = getSignature(url: url, timestamp: timestamp, nonce: nonce, method: method)
        var headers = defaultHeaders
        headers["time"] = timestamp
        headers["signature"] = signature
        headers["authorization"] = token
        headers["image-quality"] = AppImageQuality.stored.rawValue
        return headers
    }
    
    /// Sends a request without an HTTP body and decodes its response.
    /// `retry` defaults to the existing retry behavior; mutation callers can disable it.
    func request<T: Decodable & Sendable>(
        _ method: HTTPMethod,
        path: String,
        query: [String: String]? = nil,
        retry: Bool = true,
        expectedGeneration: UInt64? = nil
    ) async throws -> T {
        try await request(method, path: path, query: query, bodyData: nil, retry: retry, expectedGeneration: expectedGeneration)
    }

    /// Encodes an HTTP body, sends the signed request, and decodes its response.
    func request<T: Decodable & Sendable, Body: Encodable & Sendable>(
        _ method: HTTPMethod,
        path: String,
        query: [String: String]? = nil,
        body: Body,
        retry: Bool = true
    ) async throws -> T {
        let bodyData: Data
        do {
            bodyData = try JSONEncoder().encode(body)
        } catch {
            throw APIError.encodingError(error.localizedDescription)
        }
        return try await request(method, path: path, query: query, bodyData: bodyData, retry: retry)
    }

    private func request<T: Decodable & Sendable>(
        _ method: HTTPMethod,
        path: String,
        query: [String: String]?,
        bodyData: Data?,
        retry: Bool,
        expectedGeneration: UInt64? = nil
    ) async throws -> T {
        let generation = expectedGeneration ?? sessionGeneration
        let maxRetries = retry ? 3 : 1
        var lastError: Error?
        
        for attempt in 0..<maxRetries {
            guard generation == sessionGeneration else { throw CancellationError() }
            try Task.checkCancellation()
            do {
                return try await performRequest(method, path: path, query: query, bodyData: bodyData, generation: generation)
            } catch is CancellationError {
                throw CancellationError()
            } catch let error as APIError {
                lastError = error
                if case .serverError(let code, _) = error,
                   code >= 500 && code < 600,
                   attempt < maxRetries - 1 {
                    try? await Task.sleep(nanoseconds: UInt64(pow(2.0, Double(attempt))) * 1_000_000_000)
                    continue
                }
                throw error
            } catch let error as URLError {
                if error.code == .cancelled {
                    throw CancellationError()
                }
                lastError = APIError.networkError(error)
                if attempt < maxRetries - 1 {
                    try? await Task.sleep(nanoseconds: UInt64(pow(2.0, Double(attempt))) * 1_000_000_000)
                    continue
                }
            } catch {
                if error is CancellationError {
                    throw CancellationError()
                }
                lastError = APIError.networkError(error)
                if attempt < maxRetries - 1 {
                    try? await Task.sleep(nanoseconds: UInt64(pow(2.0, Double(attempt))) * 1_000_000_000)
                    continue
                }
            }
        }
        throw lastError ?? APIError.networkError(NSError(domain: "", code: -1))
    }
    
    private func performRequest<T: Decodable & Sendable>(
        _ method: HTTPMethod,
        path: String,
        query: [String: String]? = nil,
        bodyData: Data?,
        generation: UInt64
    ) async throws -> T {
        guard generation == sessionGeneration else { throw CancellationError() }
        #if DEBUG
        if ScreenshotMockMode.isEnabled {
            throw APIError.serverError(503, "Network disabled in screenshot mock mode")
        }
        #endif
        try Task.checkCancellation()

        guard let baseURL = URL(string: baseURL),
              let initialURL = URL(string: path, relativeTo: baseURL) else {
            throw APIError.invalidURL
        }

        let sortedQueryItems = (query ?? [:])
            .sorted { $0.key < $1.key }
            .map { URLQueryItem(name: $0.key, value: $0.value) }

        guard var components = URLComponents(url: initialURL, resolvingAgainstBaseURL: true) else {
            throw APIError.invalidURL
        }
        if !sortedQueryItems.isEmpty {
            components.queryItems = sortedQueryItems
        }
        guard let url = components.url else {
            throw APIError.invalidURL
        }

        let signaturePath: String = {
            let queryString = components.percentEncodedQuery ?? ""
            if queryString.isEmpty {
                return path
            }
            if path.contains("?") {
                return path
            }
            return "\(path)?\(queryString)"
        }()
        
        var request = URLRequest(url: url)
        request.httpMethod = method.rawValue
        request.timeoutInterval = 20
        
        let usedToken = !token.isEmpty
        let headers = getHeaders(url: signaturePath, method: method)
        for (key, value) in headers {
            request.setValue(value, forHTTPHeaderField: key)
        }
        
        if method != .get, let bodyData {
            request.httpBody = bodyData
        }
        
        let (data, response): (Data, URLResponse)
        do {
            (data, response) = try await session.data(for: request)
        } catch let error as URLError {
            if error.code == .cancelled {
                throw CancellationError()
            }
            throw APIError.networkError(error)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw APIError.networkError(error)
        }
        
        try Task.checkCancellation()
        
        guard let httpResponse = response as? HTTPURLResponse else {
            throw APIError.invalidResponse
        }
        
        switch httpResponse.statusCode {
        case 200:
            break
        case 400:
            if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let message = json["message"] as? String {
                throw APIError.serverError(400, message)
            }
            throw APIError.serverError(400, AppLocalization.text("api.badRequest"))
        case 401:
            guard generation == sessionGeneration, usedToken else { throw APIError.unauthorized }
            token = ""
            // Emit at most one unauthorized notification every five seconds.
            let now = Date()
            let shouldNotify: Bool = {
                if let last = lastUnauthorizedNotificationAt,
                   now.timeIntervalSince(last) < 5 {
                    return false
                }
                return true
            }()
            if shouldNotify {
                lastUnauthorizedNotificationAt = now
                Task { @MainActor in
                    NotificationCenter.default.post(name: .apiClientDidReceiveUnauthorized, object: generation)
                }
            }
            throw APIError.unauthorized
        default:
            throw APIError.serverError(httpResponse.statusCode, "HTTP \(httpResponse.statusCode)")
        }
        
        guard !data.isEmpty else {
            throw APIError.emptyData
        }
        
        do {
            let decoder = JSONDecoder()
            decoder.keyDecodingStrategy = .convertFromSnakeCase
            return try decoder.decode(T.self, from: data)
        } catch {
            throw APIError.decodingError(error.localizedDescription)
        }
    }
}

extension Notification.Name {
    static let apiClientDidReceiveUnauthorized = Notification.Name("apiClientDidReceiveUnauthorized")
}
