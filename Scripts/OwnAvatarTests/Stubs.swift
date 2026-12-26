import Foundation
import SwiftUI
import UIKit

// Stand-ins for what the real DataPersistenceManager and couple sync
// files touch but these tests don't exercise. Persistence itself is the real code.

// MARK: - Auth

struct AuthUser: Equatable { let id: String; let email: String }

final class AuthService {
    static let shared = AuthService()
    private(set) var currentUser: AuthUser?
    var authToken: String? { currentUser.map { "test-token-\($0.id)" } }
    var isSignedIn: Bool { currentUser != nil }

    /// What the real `persistSession` / `signOut` → `accountDidChange` do.
    func switchAccount(to userId: String?) {
        let previous = currentUser?.id
        currentUser = userId.map { AuthUser(id: $0, email: "") }
        CovelaUserScope.setCurrentUserId(userId)
        guard previous != userId else { return }
        DataPersistenceManager.shared.prepareCurrentScope()
        NotificationCenter.default.post(name: .covelaAccountDidChange, object: nil)
    }
}

enum KeychainTokenStore {
    struct Session { let userId: String }
    static func load() -> Session? { nil }
}

// MARK: - Network

class CovelaAPIClient {
    static let shared = CovelaAPIClient()

    struct RawResponse {
        let status: Int
        let data: Data
        var isSuccess: Bool { (200..<300).contains(status) }
        var failureReason: String? { jsonObject()?["reason"] as? String }
        func jsonObject() -> [String: Any]? { try? JSONSerialization.jsonObject(with: data) as? [String: Any] }
    }

    func send(method: String, path: String, query: [URLQueryItem] = [], body: [String: Any]? = nil, token: String) async throws -> RawResponse {
        if FakeServer.shared.latencyNanos > 0 { try await Task.sleep(nanoseconds: FakeServer.shared.latencyNanos) }
        if FakeServer.shared.offlineAll { throw URLError(.notConnectedToInternet) }
        return try FakeServer.shared.handle(method: method, path: path, query: query, body: body, token: token)
    }

    func signedMediaURL(forPath path: String, token: String? = nil) async throws -> URL { URL(string: "https://media.test/\(path)")! }
}

enum CovelaMediaUploadError: LocalizedError {
    case notSignedIn, invalidResponse, network, rejected(String?), serializationFailed
    case httpError(Int, String)
}

final class CovelaMediaUploadClient {
    static let shared = CovelaMediaUploadClient()
    func uploadJPEGData(_ data: Data, filename: String = "photo.jpg", quality: Int = 80) async throws -> String {
        FakeServer.shared.uploadAttempts += 1
        if FakeServer.shared.offlineAll { throw CovelaMediaUploadError.network }
        return FakeServer.shared.storeMedia(data)
    }
    func uploadVideo(_ data: Data, filename: String) async throws -> String { FakeServer.shared.storeMedia(data) }
    func uploadSticker(_ data: Data, filename: String = "sticker.png") async throws -> String { FakeServer.shared.storeMedia(data) }
    func uploadVoiceMemo(_ data: Data, filename: String = "voice.m4a") async throws -> String { FakeServer.shared.storeMedia(data) }
}

/// Serves `https://media.test/<path>` from the fake server's media store.
final class FakeMediaURLProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { request.url?.host == "media.test" }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let data = FakeServer.media[String(request.url!.path.dropFirst())]
        let response = HTTPURLResponse(url: request.url!, statusCode: data == nil ? 404 : 200, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data ?? Data())
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

enum PreludeAPIClient { struct ServerCaptureSummary { let id: String; let photo_path: String? } }

// MARK: - Collaborators not under test

final class ArchiveService { static let shared = ArchiveService(); func refreshFromServer() async {} }
final class CoinLedgerSync { static let shared = CoinLedgerSync(); func reset() {} }
final class LettersSyncResource { static let shared = LettersSyncResource(); func reset() {} }
final class DatePlanStore {
    static let shared = DatePlanStore()
    func allPlans() -> [(id: UUID, title: String)] { [] }
    func deletePlan(id: UUID) {}
}
final class NotificationManager { static let shared = NotificationManager(); func refresh() {} }
enum BackgroundMusicImporter { static func clearImportedSong() {} }
enum CouplePlaylistStore { static func clearAll() {} }
enum LocalPolaroidStore {
    static func deleteAllFiles() {}
    static func storedEntryIDs() -> [UUID] { [] }
}

final class ThumbnailStore {
    static let shared = ThumbnailStore()
    func url(for id: UUID) -> URL { CovelaUserScope.documentsDirectory.appendingPathComponent("thumb-\(id.uuidString).jpg") }
    func image(for id: UUID) -> UIImage? { nil }
    func cache(_ image: UIImage, for id: UUID) {}
    func importLegacyData(_ data: Data, for id: UUID) {}
    func persistIfNeeded(for id: UUID) {}
    func fileData(for id: UUID) -> Data? { try? Data(contentsOf: url(for: id)) }
    func storeDownloadedJPEG(_ data: Data, for id: UUID) { try? data.write(to: url(for: id)) }
    func remove(for id: UUID) { try? FileManager.default.removeItem(at: url(for: id)) }
    func removeAll() {}
}

final class MomentVideoStore {
    static let shared = MomentVideoStore()
    func resolvedURL(for id: UUID, fileName: String?) -> URL? { nil }
    func storeDownloadedVideo(_ data: Data, for id: UUID) {}
    func url(for id: UUID) -> URL { CovelaUserScope.documentsDirectory.appendingPathComponent("\(id).mov") }
    func fileName(for id: UUID) -> String { "\(id).mov" }
    func removeAll() {}
}

enum HomeViewModel {
    static let foundingPrompts: Set<String> = ["When we first met", "When we became official"]
    static func isFoundingMoment(_ moment: Moment) -> Bool { moment.promptText.map(foundingPrompts.contains) ?? false }
}

enum ProfileGardenNoteLayout {
    static func noteWidth(for width: CGFloat) -> CGFloat { width }
    static func noteHeight(for width: CGFloat) -> CGFloat { width }
}

enum PlaceNameFormatting { static func displayName(raw: String?, isUserSet: Bool) -> String? { raw } }
extension UIImage {
    func preparedForPictureFrame(assetIdentifier: String?) -> UIImage { self }
    func sizeAspectFilling(_ target: CGSize) -> CGSize { target }
}
enum ProfileGardenLayout { static let profileSlotNormalizedY: CGFloat = 0.14 }
