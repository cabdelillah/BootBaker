import Foundation

/// The wimlib-imagex binary bundled in Contents/Helpers (falls back to Homebrew when running unbundled).
enum Wimlib {
    static var executable: String? {
        let bundled = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/wimlib-imagex").path
        for candidate in [bundled, "/opt/homebrew/bin/wimlib-imagex", "/usr/local/bin/wimlib-imagex"]
        where FileManager.default.isExecutableFile(atPath: candidate) {
            return candidate
        }
        return nil
    }

    static func require() throws -> String {
        guard let exe = executable else {
            throw BakeError.failed("wimlib-imagex is missing from the app bundle.")
        }
        return exe
    }

    /// Edition list and version details from `wimlib-imagex info`.
    struct ImageInfo: Equatable {
        var editions: [String] = []
        var architecture: String?
        var build: Int?
        var majorVersion: Int?

        var isWindows11: Bool { (build ?? 0) >= 22000 }
    }

    static func parseInfo(_ text: String) -> ImageInfo {
        var info = ImageInfo()
        for raw in text.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard let colon = line.firstIndex(of: ":") else { continue }
            let key = line[..<colon].trimmingCharacters(in: .whitespaces)
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            switch key {
            case "Display Name": if !value.isEmpty { info.editions.append(value) }
            case "Architecture": info.architecture = info.architecture ?? value
            case "Build": info.build = info.build ?? Int(value)
            case "Major Version": info.majorVersion = info.majorVersion ?? Int(value)
            default: break
            }
        }
        if info.editions.isEmpty {
            // Some images have no Display Name; fall back to Name.
            for raw in text.split(whereSeparator: \.isNewline) {
                let line = raw.trimmingCharacters(in: .whitespaces)
                if line.hasPrefix("Name:") {
                    let v = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
                    if !v.isEmpty { info.editions.append(v) }
                }
            }
        }
        return info
    }

    /// Extracts a 0...1 fraction from a wimlib progress line such as
    /// "Writing resources from part 2 of 2: 2398 MiB of 4637 MiB (51%) written".
    static func parseProgress(_ line: String) -> Double? {
        if let r = line.range(of: #"([0-9]+) MiB of ([0-9]+) MiB"#, options: .regularExpression) {
            let nums = line[r].split(separator: " ").compactMap { Double($0) }
            if nums.count == 2, nums[1] > 0 { return min(1, nums[0] / nums[1]) }
        }
        if let r = line.range(of: #"\(([0-9]+)%\)"#, options: .regularExpression) {
            let digits = line[r].filter(\.isNumber)
            if let v = Double(digits) { return min(1, v / 100) }
        }
        return nil
    }
}
