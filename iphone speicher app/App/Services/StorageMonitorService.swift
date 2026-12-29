import Foundation

@MainActor
final class StorageMonitorService: ObservableObject {
    @Published private(set) var stats: StorageStats = .empty
    @Published var totalFreedBytesLifetime: Int64
    @Published var pendingRecentlyDeletedBytes: Int64
    @Published var pendingRecentlyDeletedCount: Int

    private enum Keys {
        static let totalFreed = "qc_lifetime_freed_bytes"
        static let pendingTrashBytes = "qc_pending_trash_bytes"
        static let pendingTrashCount = "qc_pending_trash_count"
    }

    init() {
        self.totalFreedBytesLifetime = (UserDefaults.standard.object(forKey: Keys.totalFreed) as? NSNumber)?.int64Value ?? 0
        self.pendingRecentlyDeletedBytes = (UserDefaults.standard.object(forKey: Keys.pendingTrashBytes) as? NSNumber)?.int64Value ?? 0
        self.pendingRecentlyDeletedCount = UserDefaults.standard.integer(forKey: Keys.pendingTrashCount)
        refreshStorage()
    }

    func refreshStorage() {
        let homeURL = URL(fileURLWithPath: NSHomeDirectory())
        do {
            let values = try homeURL.resourceValues(forKeys: [
                .volumeTotalCapacityKey,
                .volumeAvailableCapacityForImportantUsageKey,
                .volumeAvailableCapacityKey
            ])

            let total = Int64(values.volumeTotalCapacity ?? 0)
            let availableImportant = values.volumeAvailableCapacityForImportantUsage
            let availableBasic = values.volumeAvailableCapacity.map { Int64($0) }
            let available = availableImportant ?? availableBasic ?? 0

            if total > 0 {
                stats = StorageStats(totalBytes: total, availableBytes: max(0, min(total, available)))
                return
            }
        } catch {
            // Fall through to FileManager attributes fallback
        }

        if let attrs = try? FileManager.default.attributesOfFileSystem(forPath: NSHomeDirectory()),
           let totalNum = attrs[.systemSize] as? NSNumber,
           let freeNum = attrs[.systemFreeSize] as? NSNumber {
            stats = StorageStats(totalBytes: totalNum.int64Value, availableBytes: freeNum.int64Value)
        }
    }

    func recordDeletion(bytes: Int64, count: Int) {
        guard count > 0 else { return }
        totalFreedBytesLifetime += max(0, bytes)
        pendingRecentlyDeletedBytes += max(0, bytes)
        pendingRecentlyDeletedCount += count

        UserDefaults.standard.set(totalFreedBytesLifetime, forKey: Keys.totalFreed)
        UserDefaults.standard.set(pendingRecentlyDeletedBytes, forKey: Keys.pendingTrashBytes)
        UserDefaults.standard.set(pendingRecentlyDeletedCount, forKey: Keys.pendingTrashCount)
        refreshStorage()
    }

    func recordCompressionSavings(bytesSaved: Int64) {
        guard bytesSaved > 0 else { return }
        totalFreedBytesLifetime += bytesSaved
        UserDefaults.standard.set(totalFreedBytesLifetime, forKey: Keys.totalFreed)
        refreshStorage()
    }

    func markRecentlyDeletedEmptied() {
        pendingRecentlyDeletedBytes = 0
        pendingRecentlyDeletedCount = 0
        UserDefaults.standard.set(Int64(0), forKey: Keys.pendingTrashBytes)
        UserDefaults.standard.set(0, forKey: Keys.pendingTrashCount)
        refreshStorage()
    }
}
