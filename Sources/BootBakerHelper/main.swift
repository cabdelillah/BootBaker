import Foundation

// BootBakerHelper: a launchd daemon (registered by the app with SMAppService) that runs as root.
// It accepts XPC connections only from the BootBaker app signed by the same team.

let delegate = HelperListenerDelegate()
let listener = NSXPCListener(machServiceName: HelperConstants.machServiceName)
listener.delegate = delegate
listener.resume()
HelperLog.write("helper started, pid \(getpid())")
dispatchMain()
