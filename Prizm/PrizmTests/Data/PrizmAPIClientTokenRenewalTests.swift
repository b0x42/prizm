import Foundation
import XCTest
@testable import Prizm

/// The server's access token expires while the vault stays unlocked. Authenticated requests
/// must renew it transparently rather than surface HTTP 401 to the user.
@MainActor
final class PrizmAPIClientTokenRenewalTests: XCTestCase {

    private let profileId = UUID()
    private var keychain: MockKeychainService!
    private var client: PrizmAPIClientImpl!

    override func setUp() async throws {
        try await super.setUp()
        RenewalServer.reset()
        keychain = MockKeychainService()
        keychain.seed(key: KeychainKey.activeProfileId, value: profileId.uuidString)
        keychain.seed(key: KeychainKey.profile(profileId, "accessToken"), value: "expired")
        keychain.seed(key: KeychainKey.profile(profileId, "refreshToken"), value: "refresh-1")

        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [RenewalURLProtocol.self]
        client = PrizmAPIClientImpl(
            session: URLSession(configuration: configuration),
            tokenStore: SessionTokenStoreImpl(keychain: keychain)
        )
        await client.activateSession(
            baseURL: URL(string: "https://vault.example.com")!,
            accessToken: "expired"
        )
    }

    func testExpiredToken_isRenewedPersistedAndRequestRetried() async throws {
        let folder = try await client.createFolder(encryptedName: "2.x")

        XCTAssertEqual(folder.id, "folder-1")
        XCTAssertEqual(RenewalServer.authorizations, ["Bearer expired", "Bearer fresh"])
        XCTAssertEqual(try stored("accessToken"), "fresh")
        XCTAssertEqual(try stored("refreshToken"), "refresh-2")
    }

    func testExpiredToken_isRenewedForRequestsWithoutResponseBody() async throws {
        try await client.deleteFolder(id: "folder-1")

        XCTAssertEqual(RenewalServer.authorizations, ["Bearer expired", "Bearer fresh"])
    }

    func testConcurrentRequests_renewOnlyOnce() async throws {
        let client = client!
        async let first = client.createFolder(encryptedName: "2.a")
        async let second = client.createFolder(encryptedName: "2.b")
        _ = try await (first, second)

        XCTAssertEqual(RenewalServer.renewalCount, 1)
    }

    func testRejectedRefreshToken_surfacesOriginal401WithoutRetrying() async throws {
        RenewalServer.renewalStatus = 400

        do {
            _ = try await client.createFolder(encryptedName: "2.x")
            XCTFail("Expected HTTP 401")
        } catch APIError.httpError(let status, _) {
            XCTAssertEqual(status, 401)
        }
        XCTAssertEqual(RenewalServer.authorizations, ["Bearer expired"])
        XCTAssertEqual(try stored("refreshToken"), "refresh-1")
    }

    func testStillUnauthorizedAfterRenewal_doesNotLoop() async throws {
        RenewalServer.acceptedToken = "never"

        do {
            _ = try await client.createFolder(encryptedName: "2.x")
            XCTFail("Expected HTTP 401")
        } catch APIError.httpError(let status, _) {
            XCTAssertEqual(status, 401)
        }
        XCTAssertEqual(RenewalServer.renewalCount, 1)
        XCTAssertEqual(RenewalServer.authorizations.count, 2)
    }

    func testSave_doesNotRestoreTokensOfRemovedProfile() throws {
        let key = KeychainKey.profile(profileId, "refreshToken")
        try keychain.delete(key: key)

        SessionTokenStoreImpl(keychain: keychain)
            .save(accessToken: "fresh", refreshToken: "refresh-2", for: profileId)

        XCTAssertThrowsError(try keychain.read(key: key))
    }

    func testUnauthorizedDescription_hidesServerPayload() {
        let message = APIError.httpError(statusCode: 401, body: #"{"error":{}}"#).errorDescription
        XCTAssertEqual(message, "Your session has expired. Sign in again to continue.")
    }

    private func stored(_ name: String) throws -> String? {
        String(data: try keychain.read(key: KeychainKey.profile(profileId, name)), encoding: .utf8)
    }
}

/// Minimal in-memory server: accepts one bearer token and issues it on refresh.
private nonisolated enum RenewalServer {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var _authorizations: [String] = []
    nonisolated(unsafe) private static var _renewalCount = 0
    nonisolated(unsafe) static var renewalStatus = 200
    nonisolated(unsafe) static var acceptedToken = "fresh"

    static var authorizations: [String] { lock.withLock { _authorizations } }
    static var renewalCount: Int { lock.withLock { _renewalCount } }

    static func reset() {
        lock.withLock {
            _authorizations = []
            _renewalCount = 0
            renewalStatus = 200
            acceptedToken = "fresh"
        }
    }

    static func respond(to request: URLRequest) -> (Int, String) {
        lock.withLock {
            if request.url?.path == "/identity/connect/token" {
                _renewalCount += 1
                return (renewalStatus, """
                {"access_token":"fresh","refresh_token":"refresh-2","token_type":"Bearer","expires_in":7200}
                """)
            }
            let authorization = request.value(forHTTPHeaderField: "Authorization") ?? ""
            _authorizations.append(authorization)
            guard authorization == "Bearer \(acceptedToken)" else { return (401, "{}") }
            return (200, #"{"id":"folder-1","name":"2.x","revisionDate":"2026-01-01T00:00:00Z"}"#)
        }
    }
}

private nonisolated final class RenewalURLProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let (status, body) = RenewalServer.respond(to: request)
        let response = HTTPURLResponse(
            url: request.url!, statusCode: status, httpVersion: nil,
            headerFields: ["Content-Type": "application/json"]
        )!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
