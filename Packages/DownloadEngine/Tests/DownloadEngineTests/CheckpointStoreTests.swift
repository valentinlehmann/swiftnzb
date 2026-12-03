import Testing
import Foundation
@testable import DownloadEngine

/// The checkpoint is what lets a killed download resume without starting over, so it has to reach
/// disk while segments keep completing, not only once they stop.
struct CheckpointStoreTests {
    @Test func steadyCompletionsStillWriteWithinTheStalenessLimit() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = CheckpointStore(directory: dir, jobID: "job",
                                    debounce: .milliseconds(300), maxStaleness: .milliseconds(600))
        // A completion every 100 ms keeps resetting the 300 ms debounce, as a running download does.
        var completed: Set<String> = []
        for i in 0..<15 {
            completed.insert("s\(i)")
            await store.scheduleSave(Checkpoint(jobID: "job", completedSegmentIDs: completed))
            try await Task.sleep(for: .milliseconds(100))
        }
        // 1.5 s of steady completions is well past the 600 ms limit: something must be on disk.
        let onDisk = await store.load()
        #expect(onDisk != nil)
        #expect((onDisk?.completedSegmentIDs.count ?? 0) >= 5)
    }
}
