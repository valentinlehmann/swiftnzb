//
//  CheckpointStore.swift
//  DownloadEngine
//
//  Persists which segments are done / permanently missing so a job survives app suspension or
//  relaunch and resumes without re-downloading. The on-disk `.part` files are authoritative; the
//  checkpoint is a fast index that lets the scheduler skip resolved work. Writes are atomic and
//  debounced.
//

import Foundation

/// Serializable resume state for one job.
public struct Checkpoint: Codable, Sendable {
    public var jobID: String
    public var completedSegmentIDs: Set<String>
    public var missingSegmentIDs: Set<String>

    public init(jobID: String, completedSegmentIDs: Set<String> = [], missingSegmentIDs: Set<String> = []) {
        self.jobID = jobID
        self.completedSegmentIDs = completedSegmentIDs
        self.missingSegmentIDs = missingSegmentIDs
    }

    /// Segments already resolved (won't be re-fetched).
    public var resolvedSegmentIDs: Set<String> { completedSegmentIDs.union(missingSegmentIDs) }
}

actor CheckpointStore {
    private let url: URL
    private var pendingSaveTask: Task<Void, Never>?
    private var lastWrite: ContinuousClock.Instant?
    private let debounce: Duration
    /// Even under a steady stream of completions (which keep resetting the debounce), never let
    /// the on-disk checkpoint fall more than this far behind — otherwise a mid-download kill
    /// re-downloads everything since the last quiet period.
    private let maxStaleness: Duration

    init(directory: URL, jobID: String, debounce: Duration = .seconds(2), maxStaleness: Duration = .seconds(10)) {
        self.url = directory.appendingPathComponent("checkpoint.json")
        self.debounce = debounce
        self.maxStaleness = maxStaleness
        // Count from the start: with no write yet, the staleness check never fired, and a download
        // whose segments kept completing reached disk only at its first pause.
        self.lastWrite = ContinuousClock().now
    }

    func load() -> Checkpoint? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(Checkpoint.self, from: data)
    }

    /// Coalesced save: writes after a short quiet period, but forces a write if the checkpoint has
    /// gone stale (so continuous progress still persists roughly every `maxStaleness`).
    func scheduleSave(_ checkpoint: Checkpoint) {
        let now = ContinuousClock().now
        if let last = lastWrite, now - last >= maxStaleness {
            pendingSaveTask?.cancel()
            pendingSaveTask = nil
            writeNow(checkpoint)
            return
        }
        pendingSaveTask?.cancel()
        let delay = debounce
        pendingSaveTask = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            await self?.writeNow(checkpoint)
        }
    }

    /// Immediate flush (call on pause / wind-down / backgrounding before suspension).
    func flush(_ checkpoint: Checkpoint) {
        pendingSaveTask?.cancel()
        pendingSaveTask = nil
        writeNow(checkpoint)
    }

    private func writeNow(_ checkpoint: Checkpoint) {
        lastWrite = ContinuousClock().now
        Self.write(checkpoint, to: url)
    }

    private static func write(_ checkpoint: Checkpoint, to url: URL) {
        guard let data = try? JSONEncoder().encode(checkpoint) else { return }
        let tmp = url.appendingPathExtension("tmp")
        do {
            try data.write(to: tmp, options: .atomic)
            if FileManager.default.fileExists(atPath: url.path) {
                _ = try? FileManager.default.replaceItemAt(url, withItemAt: tmp)
            } else {
                try FileManager.default.moveItem(at: tmp, to: url)
            }
        } catch {
            try? FileManager.default.removeItem(at: tmp)
        }
    }
}
