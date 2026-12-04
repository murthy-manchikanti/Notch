import CryptoKit
import Foundation

nonisolated enum UpdateInstaller {
    enum Failure: LocalizedError {
        case invalidDownload, invalidApp, readOnlyInstallation, diskImage, signature

        var errorDescription: String? {
            switch self {
            case .invalidDownload: return "The downloaded disk image did not match the release checksum."
            case .invalidApp: return "The disk image did not contain the expected version of Notch."
            case .readOnlyInstallation: return "Notch can’t replace itself at this location. Install the update from the release page."
            case .diskImage: return "The downloaded disk image could not be mounted."
            case .signature: return "The updated app’s code signature could not be verified."
            }
        }
    }

    static func install(_ release: ReleaseUpdate, asset: ReleaseUpdate.Asset, installed: String) async throws {
        let currentApp = Bundle.main.bundleURL
        let directory = currentApp.deletingLastPathComponent()
        guard currentApp.pathExtension == "app",
              FileManager.default.isWritableFile(atPath: directory.path) else {
            throw Failure.readOnlyInstallation
        }

        let (image, response) = try await URLSession.shared.download(from: asset.downloadURL)
        defer { try? FileManager.default.removeItem(at: image) }
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }

        try await Task.detached(priority: .userInitiated) {
            let stage = directory.appendingPathComponent(".notch-update-\(UUID().uuidString)", isDirectory: true)
            let files = FileManager.default
            try files.createDirectory(at: stage, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            var handedOff = false
            defer { if !handedOff { try? files.removeItem(at: stage) } }

            let stagedApp = try prepare(image: image, in: stage, release: release, asset: asset, installed: installed, currentApp: currentApp)
            try swap(stagedApp, with: currentApp)
            do {
                try relaunch(currentApp, thenRemove: stage)
                handedOff = true
            } catch {
                do {
                    try swap(stagedApp, with: currentApp)
                } catch {
                    // Keep the previous bundle on disk if the rollback also fails.
                    handedOff = true
                    throw NSError(domain: NSCocoaErrorDomain, code: NSFileWriteUnknownError, userInfo: [
                        NSLocalizedDescriptionKey: "The previous copy of Notch is at \(stagedApp.path)."
                    ])
                }
                throw error
            }
        }.value
    }

    static func prepare(image: URL, in stage: URL, release: ReleaseUpdate, asset: ReleaseUpdate.Asset,
                        installed: String, currentApp: URL) throws -> URL {
        let contents = try Data(contentsOf: image, options: .mappedIfSafe)
        let digest = SHA256.hash(data: contents).map { String(format: "%02x", $0) }.joined()
        guard digest == asset.sha256 else { throw Failure.invalidDownload }

        let mount = stage.appendingPathComponent("Volume", isDirectory: true)
        let files = FileManager.default
        try files.createDirectory(at: mount, withIntermediateDirectories: false)
        guard try run("/usr/bin/hdiutil", ["attach", "-readonly", "-nobrowse", "-mountpoint", mount.path, image.path]) else {
            throw Failure.diskImage
        }
        defer { _ = try? run("/usr/bin/hdiutil", ["detach", mount.path]) }

        let source = mount.appendingPathComponent("Notch.app", isDirectory: true)
        let values = try source.resourceValues(forKeys: [.isSymbolicLinkKey, .isDirectoryKey])
        let current = Bundle(url: currentApp)
        guard values.isSymbolicLink == false, values.isDirectory == true,
              let candidate = Bundle(url: source), let bundleID = current?.bundleIdentifier,
              candidate.bundleIdentifier == bundleID,
              let version = candidate.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
              ReleaseUpdate.isNewer(version, than: installed) == true,
              ReleaseUpdate.isNewer(version, than: release.version) == false,
              ReleaseUpdate.isNewer(release.version, than: version) == false else {
            throw Failure.invalidApp
        }

        let staged = stage.appendingPathComponent("Notch.app", isDirectory: true)
        try files.copyItem(at: source, to: staged)
        guard try run("/usr/bin/codesign", ["--verify", "--deep", "--strict", staged.path]) else {
            throw Failure.signature
        }
        return staged
    }

    static func swap(_ staged: URL, with current: URL) throws {
        // Both paths are on the same volume, so the running bundle is replaced atomically.
        guard renameatx_np(AT_FDCWD, staged.path, AT_FDCWD, current.path, UInt32(RENAME_SWAP)) == 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
    }

    private static func relaunch(_ app: URL, thenRemove stage: URL) throws {
        let helper = Process()
        helper.executableURL = URL(fileURLWithPath: "/bin/sh")
        helper.arguments = ["-c", """
            for attempt in $(/usr/bin/seq 1 100); do
                if ! kill -0 "$1" 2>/dev/null; then
                    /usr/bin/open -n "$2" && /bin/rm -rf -- "$3"
                    exit
                fi
                /bin/sleep 0.1
            done
            """, "notch-update", String(ProcessInfo.processInfo.processIdentifier), app.path, stage.path]
        try helper.run()
    }

    private static func run(_ executable: String, _ arguments: [String]) throws -> Bool {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        return process.terminationStatus == 0
    }
}
