import Foundation

/// Constants shared by the app and its privileged helper.
enum HelperConstants {
    static let machServiceName = "com.abdelillah.BootBaker.Helper"
    static let plistName = "com.abdelillah.BootBaker.Helper.plist"
    static let appIdentifier = "com.abdelillah.BootBaker"
    static let helperIdentifier = "com.abdelillah.BootBaker.Helper"
    static let teamID = "S9BZ85Q3P3"
    /// Bump whenever the XPC interface or helper behaviour changes, so the app re-registers the helper.
    static let protocolVersion = 3

    static func signingRequirement(identifier: String) -> String {
        "anchor apple generic and identifier \"\(identifier)\" and certificate leaf[subject.OU] = \"\(teamID)\""
    }
}

/// What the root helper offers. Deliberately tiny: it only writes a raw image to an external whole disk.
@objc protocol BootBakerHelperProtocol {
    func protocolVersion(reply: @escaping (Int) -> Void)
    /// Writes `source` byte-for-byte to `/dev/r<bsdName>`. Reply carries an error message, or nil on success.
    /// The app opens the image itself: a daemon may be denied access to folders such as Downloads, and
    /// this way root never opens a path chosen by someone else. `registryID` pins the confirmed drive.
    func writeImage(_ source: FileHandle, toDisk bsdName: String, registryID: UInt64, verify: Bool, reply: @escaping (String?) -> Void)
    func cancel()
}

/// Exported by the app so the helper can report progress.
@objc protocol BootBakerHelperClientProtocol {
    func progress(phase: String, done: Int64, total: Int64)
}
