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
        if activationState == .activated { send(); refreshCamera() }
        #endif
    }
    #if os(watchOS)
    func session(_ session:WCSession,didReceiveMessage message:[String:Any]) {
        if message["cameraChanged"] as? Bool == true { refreshCamera() }
    }
    private func refreshCamera() {
        Task { @MainActor in WatchCamera.shared.request() }
    }
    func session(_ session:WCSession,didReceiveApplicationContext applicationContext:[String:Any]) {
        refreshCamera()
    }
    private func status(_ text: String) {
        DispatchQueue.main.async { NotificationCenter.default.post(name:Self.changed,object:text) }
    }
    func sessionReachabilityDidChange(_ session: WCSession) {
        if session.isReachable { send() }; refreshCamera()
    }
    func sessionCompanionAppInstalledDidChange(_ session: WCSession) { send() }
    func session(_ session: WCSession, didFinish fileTransfer: WCSessionFileTransfer, error: Error?) {
        if error != nil { status("传输失败 · 可重传"); return }
        if let name = fileTransfer.file.metadata?["name"] as? String, !UserDefaults.standard.bool(forKey:name) {
            status("已发送 · 等待手机确认")
        }
    }
    private let queue = DispatchQueue(label:"RallyTransfer")
    func send(replay: Bool = false) {
        queue.async {
            let session = WCSession.default
            guard session.activationState == .activated, session.isCompanionAppInstalled,
                  let files = try? Archive.files() else { self.status("等待手机连接或安装"); return }
            if replay { for file in files { UserDefaults.standard.removeObject(forKey:file.lastPathComponent) } }
            let count = files.filter { !UserDefaults.standard.bool(forKey:$0.lastPathComponent) }.count
            self.status(count == 0 ? (files.isEmpty ? "" : "手机已确认全部记录") : "待手机确认 \(count) 场")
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
            guard UUID(uuidString:String(name.dropLast(5))) != nil else { return }
            UserDefaults.standard.set(true,forKey:name)
            queue.async {
                guard let files = try? Archive.files() else { return }
                let count = files.filter { !UserDefaults.standard.bool(forKey:$0.lastPathComponent) }.count
                self.status(count == 0 ? "手机已确认全部记录" : "待手机确认 \(count) 场")
            }
        }
    }
    #else
    func session(_ session:WCSession,didReceiveMessage message:[String:Any],replyHandler:@escaping ([String:Any])->Void) {
        DispatchQueue.main.async {
            let camera = MatchCamera.shared
            if let action = message["action"] as? String,let version = message["revision"] as? String {
                camera.command(action,version:version)
            }
            replyHandler(camera.status)
        }
    }
    func sessionDidBecomeInactive(_ session: WCSession) {}
    func sessionDidDeactivate(_ session: WCSession) { session.activate() }
    func session(_ session: WCSession, didReceive file: WCSessionFile) {
        do {
            let id = try Archive.receive(file.fileURL,name:file.metadata?["name"] as? String)
            session.transferUserInfo(["received":id.uuidString+".json"])
            DispatchQueue.main.async { NotificationCenter.default.post(name:Self.changed,object:nil) }
        } catch {
            DispatchQueue.main.async { NotificationCenter.default.post(name:Self.changed,object:"接收失败，请从手表重传") }
        }
    }
    #endif
}
