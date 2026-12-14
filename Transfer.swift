import Foundation
import WatchConnectivity

final class Transfer: NSObject, WCSessionDelegate {
    static let shared = Transfer()
    static let changed = Notification.Name("RallyLocalChanged")
    func connect() {
        guard WCSession.isSupported() else { return }
        WCSession.default.delegate = self
        WCSession.default.activate()
    }
    func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState, error: Error?) {
        #if os(watchOS)
        if activationState == .activated { send() }
        #endif
    }
    #if os(watchOS)
    private let queue = DispatchQueue(label:"RallyTransfer")
    func send(replay: Bool = false) {
        queue.async {
            let session = WCSession.default
            guard session.activationState == .activated, session.isCompanionAppInstalled,
                  let files = try? Archive.files() else { return }
            let pending = Set(session.outstandingFileTransfers.compactMap { $0.file.metadata?["name"] as? String })
            for file in files {
                let name = file.lastPathComponent
                if !pending.contains(name) && (replay || !UserDefaults.standard.bool(forKey:name)) {
                    session.transferFile(file,metadata:["name":name])
                }
            }
        }
    }
    func session(_ session: WCSession, didReceiveUserInfo userInfo: [String:Any]) {
        if let name = userInfo["received"] as? String, name.hasSuffix(".json") {
            UserDefaults.standard.set(true,forKey:name)
        }
    }
    #else
    func sessionDidBecomeInactive(_ session: WCSession) {}
    func sessionDidDeactivate(_ session: WCSession) { session.activate() }
    func session(_ session: WCSession, didReceive file: WCSessionFile) {
        do {
            let r = try Archive.read(file.fileURL)
            try Archive.save(r)
            session.transferUserInfo(["received":r.game.id.uuidString+".json"])
            DispatchQueue.main.async { NotificationCenter.default.post(name:Self.changed,object:nil) }
        } catch {
            DispatchQueue.main.async { NotificationCenter.default.post(name:Self.changed,object:"接收失败，请从手表重传") }
        }
    }
    #endif
}
