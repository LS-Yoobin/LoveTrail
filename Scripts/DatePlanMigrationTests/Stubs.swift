import Foundation
import SwiftUI

// Stand-ins for what DatePlanStore and DatePlan touch. Every path lives in a temporary
// folder: the real CovelaUserScope would use ~/Documents on a Mac.

enum TestEnv {
    nonisolated(unsafe) static var root = FileManager.default.temporaryDirectory
        .appendingPathComponent("covela-dateplan-tests-\(UUID().uuidString)")
    nonisolated(unsafe) static var userId: String? = nil
    nonisolated(unsafe) static var defaults: [String: UserDefaults] = [:]
}

enum CovelaUserScope {
    static var legacyDocumentsDirectory: URL {
        try? FileManager.default.createDirectory(at: TestEnv.root, withIntermediateDirectories: true)
        return TestEnv.root
    }
    static var documentsDirectory: URL {
        let dir = TestEnv.root.appendingPathComponent("CovelaUserData/\(TestEnv.userId ?? "anonymous")")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }
}

final class AuthService {
    static let shared = AuthService()
    var isSignedIn: Bool { TestEnv.userId != nil }
}

final class DataPersistenceManager {
    static let shared = DataPersistenceManager()
    var currentScopeDefaults: UserDefaults {
        let id = TestEnv.userId ?? "anonymous"
        if let d = TestEnv.defaults[id] { return d }
        let d = UserDefaults(suiteName: "covela.dateplan.tests.\(UUID().uuidString)")!
        TestEnv.defaults[id] = d
        return d
    }
}

enum DatePlansSyncResource { static let isNetworkSyncEnabled = false }
final class CoupleSyncEngine {
    static let shared = CoupleSyncEngine()
    func localDidChange() {}
}

enum BabyTownTheme {
    static let plannerStopStartGradient = LinearGradient(colors: [.red], startPoint: .top, endPoint: .bottom)
    static let plannerStopEndGradient = LinearGradient(colors: [.red], startPoint: .top, endPoint: .bottom)
    static let accentGradient = LinearGradient(colors: [.red], startPoint: .top, endPoint: .bottom)
    static let plannerStopStart = Color.red
    static let plannerStopEnd = Color.red
    static let accent = Color.red
}

final class StoreManager {
    static let shared = StoreManager()
    var isForeverUnlocked = false
}
