// Updating from GitHub releases: fetch the released source, build it here, swap it in. No UI.
import Foundation

struct Release: Equatable { var version: String; var source: URL }

struct UpdateError: LocalizedError { var errorDescription: String?; init(_ m: String) { errorDescription = m } }

/// "v1.10" -> "1.10"; nil for anything that isn't a plain version number.
func versionNumber(_ tag: String) -> String? {
    let v = tag.hasPrefix("v") || tag.hasPrefix("V") ? String(tag.dropFirst()) : tag
    return v.range(of: "^[0-9]+(\\.[0-9]+)*$", options: .regularExpression) != nil ? v : nil
}

func isNewer(_ a: String, than b: String) -> Bool { a.compare(b, options: .numeric) == .orderedDescending }

/// Automatic checks: once when the app opens, then once a day. A clock set back counts as due.
func checkDue(last: Date?, now: Date) -> Bool {
    guard let last else { return true }
    return now < last || now.timeIntervalSince(last) >= 86400
}

/// Reads GitHub's "latest release" answer.
func release(from data: Data) throws -> Release {
    let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    guard let tag = json?["tag_name"] as? String else { throw UpdateError("No release has been published yet.") }
    guard let version = versionNumber(tag) else { throw UpdateError("The latest release is tagged “\(tag)”, not a version number.") }
    guard let text = json?["tarball_url"] as? String, let source = URL(string: text) else { throw UpdateError("The release has no source to download.") }
    return Release(version: version, source: source)
}

func download(_ url: URL) async throws -> Data {
    var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 60)
    request.setValue("Localume", forHTTPHeaderField: "User-Agent")
    let (data, response) = try await URLSession.shared.data(for: request)
    if let http = response as? HTTPURLResponse, http.statusCode != 200 {
        throw UpdateError(http.statusCode == 404 ? "No release has been published yet." : "GitHub answered with error \(http.statusCode). Try again later.")
    }
    return data
}

@discardableResult
func run(_ tool: String, _ arguments: [String], in folder: URL? = nil, environment: [String: String] = [:]) throws -> Int32 {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: tool); p.arguments = arguments; p.currentDirectoryURL = folder
    p.environment = ProcessInfo.processInfo.environment.merging(environment) { $1 }
    p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
    try p.run(); p.waitUntilExit()
    return p.terminationStatus
}

/// Replaces `app` with a build of `release`. The old app is untouched unless the new one builds.
func install(_ release: Release, over app: URL, repository: String, progress: (String) -> Void) async throws {
    let files = FileManager.default
    guard app.pathExtension == "app", files.isWritableFile(atPath: app.deletingLastPathComponent().path) else {
        throw UpdateError("Move Localume to your Applications folder, then try again.")
    }
    guard try run("/usr/bin/xcode-select", ["-p"]) == 0 else { throw UpdateError("Apple's command line tools are missing. Run: xcode-select --install") }

    let work = files.temporaryDirectory.appendingPathComponent("localume-update-\(UUID().uuidString)")
    try files.createDirectory(at: work, withIntermediateDirectories: true)
    defer { try? files.removeItem(at: work) }

    progress("Downloading…")
    let archive = work.appendingPathComponent("source.tar.gz"), source = work.appendingPathComponent("source")
    try await download(release.source).write(to: archive)
    try files.createDirectory(at: source, withIntermediateDirectories: true)
    guard try run("/usr/bin/tar", ["-xzf", archive.path, "-C", source.path]) == 0 else { throw UpdateError("The download was damaged. Try again.") }
    // GitHub wraps everything in one folder
    let folders = [source] + ((try? files.contentsOfDirectory(at: source, includingPropertiesForKeys: nil)) ?? [])
    guard let root = folders.first(where: { files.fileExists(atPath: $0.appendingPathComponent("build.sh").path) }) else { throw UpdateError("The release has no build script.") }

    progress("Building… this takes a minute")
    let built = root.appendingPathComponent("build/Localume.app")
    guard try run("/bin/bash", ["build.sh"], in: root, environment: ["LOCALUME_VERSION": release.version, "LOCALUME_REPO": repository]) == 0,
          files.fileExists(atPath: built.path) else { throw UpdateError("The new version didn't build on this Mac. Your current one is unchanged.") }

    progress("Installing…")
    // Stage next to the old app's volume so the swap is a single step
    let stage = try files.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: app, create: true)
    defer { try? files.removeItem(at: stage) }
    let staged = stage.appendingPathComponent(app.lastPathComponent)
    try files.copyItem(at: built, to: staged)
    _ = try files.replaceItemAt(app, withItemAt: staged)
}
