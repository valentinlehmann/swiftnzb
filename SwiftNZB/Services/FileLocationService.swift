//
//  FileLocationService.swift
//  SwiftNZB
//
//  Resolves the on-disk folders the app uses. Everything lives under the app's Documents
//  container so completed downloads are visible in the Files app (UIFileSharingEnabled +
//  LSSupportsOpeningDocumentsInPlace).
//

import Foundation

struct FileLocationService {
    static let shared = FileLocationService()

    private var documents: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }

    /// In-progress scratch (sparse `.part` files + checkpoints), one subfolder per job.
    var incompleteFolder: URL { documents.appendingPathComponent("incomplete", isDirectory: true) }

    /// Finished output, visible to the user in Files.
    var completeFolder: URL { documents.appendingPathComponent("complete", isDirectory: true) }

    /// Imported `.nzb` files we keep for re-queue / resume.
    var nzbFolder: URL { documents.appendingPathComponent("nzb", isDirectory: true) }

    /// Engine working directory for a job (scratch files + checkpoint).
    func workingDirectory(forJobID id: UUID) -> URL {
        incompleteFolder.appendingPathComponent(id.uuidString, isDirectory: true)
    }

    /// Where a finished job's files are: the folder recorded when it completed (empty = the shared
    /// folder of the flat layout), else what `mode` would use today.
    func outputFolder(for job: DownloadJob, mode: FolderMode) -> URL {
        guard let relative = job.completedFolderRelativePath else { return completedDirectory(for: job, mode: mode) }
        // Flat-layout jobs finished before the shared folder was recorded as "" carry its own name,
        // which would point at complete/complete.
        let legacyShared = relative == completeFolder.lastPathComponent
            && !FileManager.default.fileExists(atPath: completeFolder.appendingPathComponent(relative).path)
        return relative.isEmpty || legacyShared ? completeFolder : completeFolder.appendingPathComponent(relative, isDirectory: true)
    }

    /// Destination folder for a completed job, honoring the folder-mode preference.
    func completedDirectory(for job: DownloadJob, mode: FolderMode) -> URL {
        switch mode {
        case .flat: return completeFolder
        case .perJobSubfolder:
            return completeFolder.appendingPathComponent(sanitized(job.name), isDirectory: true)
        }
    }

    /// The Files app's link to a folder in the app container. `shareddocuments:` is the scheme Files
    /// answers to for a path inside a sharing-enabled container, which is where downloads live
    /// (`UIFileSharingEnabled`).
    func filesAppURL(for folder: URL) -> URL? {
        guard var components = URLComponents(url: folder, resolvingAgainstBaseURL: false) else { return nil }
        components.scheme = "shareddocuments"
        return components.url
    }

    func ensureBaseFolders() {
        for url in [incompleteFolder, completeFolder, nzbFolder] {
            try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        }
    }

    @discardableResult
    func ensureDirectory(_ url: URL) -> URL {
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    func removeWorkingDirectory(forJobID id: UUID) {
        try? FileManager.default.removeItem(at: workingDirectory(forJobID: id))
    }

    /// Free space available for the app to use, in bytes (the value iOS reports for
    /// "important" usage — what's realistically usable, accounting for purgeable space).
    func availableCapacityBytes() -> Int64? {
        let values = try? documents.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        return values?.volumeAvailableCapacityForImportantUsage
    }

    /// A folder name from an untrusted NZB title or file name.
    func sanitized(_ name: String) -> String {
        let illegal = CharacterSet(charactersIn: "/\\:*?\"<>|")
        var cleaned = name.components(separatedBy: illegal).joined(separator: "_")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        // No "." or "..": "complete/.." is Documents itself, so a job named ".." moved its files over
        // the app's own folders. Leading dots go too, so a name can't be hidden.
        while cleaned.hasPrefix(".") { cleaned.removeFirst() }
        // A name is at most 255 bytes; a longer one failed every move and the files were lost.
        // Bytes, not Characters, and room left for a " (2)" suffix.
        while cleaned.utf8.count > 200 { cleaned.removeLast() }
        return cleaned.isEmpty ? "Download" : cleaned
    }
}
