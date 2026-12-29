import Foundation
import SharedModels

/// Helper programs that ship beside the server and run for one job, so their models leave memory when they exit.
enum LocalHelper {
    static func bundled(_ name: String, folder: String) -> URL? {
        guard let executable = Bundle.main.executableURL else { return nil }
        let macOS = executable.deletingLastPathComponent()
        let embedded = macOS.deletingLastPathComponent().appendingPathComponent("Helpers/\(folder)/\(name)")
        if FileManager.default.isExecutableFile(atPath: embedded.path) { return embedded }
        let sibling = macOS.appendingPathComponent(name)
        return FileManager.default.isExecutableFile(atPath: sibling.path) ? sibling : nil
    }

    static func run(_ executable: URL, _ arguments: [String], timeout: TimeInterval, task: String) async throws {
        let process = Process(); process.executableURL = executable; process.arguments = arguments
        process.standardInput = FileHandle.nullDevice; process.standardOutput = FileHandle.nullDevice; process.standardError = FileHandle.nullDevice
        process.qualityOfService = .utility
        try process.run()
        let deadline = Date().addingTimeInterval(timeout)
        do {
            while process.isRunning {
                try Task.checkCancellation()
                guard Date() < deadline else { throw PlatformError.media("\(task) timed out.") }
                try await Task.sleep(for: .milliseconds(250))
            }
        } catch {
            if process.isRunning { process.terminate(); if process.isRunning { _ = kill(process.processIdentifier, SIGKILL) } }
            throw error
        }
        guard process.terminationStatus == 0 else {
            throw PlatformError.media("\(task) failed (\(executable.lastPathComponent), exit \(process.terminationStatus)).")
        }
    }
}
