import Foundation
import Vision
import AVFoundation

// Coordinates are measured in image pixels, with the origin at the bottom left.
struct CourtPose {
    let center:CGPoint
    let scale:Double
    let wrist:CGPoint?
    let shoulder:CGPoint

    init?(observation:VNHumanBodyPoseObservation,size:CGSize) {
        guard let joints = try? observation.recognizedPoints(.all) else { return nil }
        func point(_ joint:VNHumanBodyPoseObservation.JointName)->CGPoint? {
            guard let p = joints[joint],p.confidence >= 0.45 else { return nil }
            return CGPoint(x:p.location.x*size.width,y:p.location.y*size.height)
        }
        guard let neck = point(.neck),let hip = point(.root),let arm = point(.rightShoulder) else { return nil }
        let height = neck.y-hip.y
        guard height >= max(32,size.height*0.065) else { return nil }
        self.init(center:hip,scale:height,wrist:point(.rightWrist),shoulder:arm)
    }

    init(center:CGPoint,scale:Double,wrist:CGPoint?,shoulder:CGPoint) {
        self.center = center
        self.scale = scale
        self.wrist = wrist
        self.shoulder = shoulder
    }
    var wristHeight:Double? { wrist.map { ($0.y-shoulder.y)/scale } }

    static func select(_ poses:[CourtPose],previous:CourtPose?,far:Bool)->CourtPose? {
        if let previous {
            func distance(_ p:CourtPose)->Double {
                hypot(p.center.x-previous.center.x,p.center.y-previous.center.y)/previous.scale
            }
            let plausible = poses.filter {
                (0.68...1.46).contains($0.scale/previous.scale) && distance($0)<1.25
            }.sorted { distance($0)<distance($1) }
            guard let first = plausible.first else { return nil }
            if plausible.count > 1 && distance(plausible[1])-distance(first)<0.45 { return nil }
            return first
        }
        let sorted = poses.sorted { far ? $0.scale < $1.scale : $0.scale > $1.scale }
        guard let first = sorted.first else { return nil }
        if far && sorted.count < 2 { return nil }
        if sorted.count > 1 && abs(sorted[1].scale/first.scale-1)<0.20 { return nil }
        return first
    }
}

struct StrokeWindow:Identifiable {
    var id:Double { time }
    let time:Double
    let ready:Double
    let finish:Double
    let preview:CGImage?
    let marker:CGPoint

    // Only compare apparent overhead movements with visible preparation
    // and follow-through. Missing frames never count as poor technique.
    init?(time:Double,poses:[CourtPose],preview:CGImage? = nil) {
        guard poses.count == 7 else { return nil }
        let before = poses.prefix(2).compactMap(\.wristHeight)
        let during = poses[2...4].compactMap(\.wristHeight)
        let after = poses.suffix(2).compactMap(\.wristHeight)
        guard before.count == 2,after.count == 2,let peak = during.max(),peak > 0.24,
              peak - min(before[0],after[1]) > 0.38 else { return nil }
        self.time = time
        ready = before.max()!
        finish = after.max()!
        self.preview = preview
        marker = poses[3].center
    }
}

struct TechniqueTip:Identifiable {
    let title:String
    let detail:String
    let positive:Bool
    let example:StrokeWindow
    var id:String { title }

    static func summarize(_ windows:[StrokeWindow])->[TechniqueTip] {
        guard !windows.isEmpty else { return [] }
        var result = [TechniqueTip]()
        let early = windows.filter { $0.ready >= -0.35 }
        let late = windows.filter { $0.ready < -0.75 }
        let reset = windows.filter { $0.finish >= -0.5 }
        let low = windows.filter { $0.finish < -0.95 }
        if let best = early.max(by:{ $0.ready < $1.ready }) {
            result.append(Self(title:"准备时右手已经抬起",detail:"\(early.count) 拍在挥拍前约 0.3 秒，手腕已接近肩高。可以把这拍当作提前举拍的对照。",positive:true,example:best))
        }
        if let best = reset.max(by:{ $0.finish < $1.finish }) {
            result.append(Self(title:"随挥后右手回到胸前高度",detail:"\(reset.count) 拍在挥拍后约半秒，手腕已回到胸部高度或更高。留意这时如何衔接下一拍。",positive:true,example:best))
        }
        if let sample = late.min(by:{ $0.ready < $1.ready }) {
            result.append(Self(title:"试试更早举拍",detail:"\(late.count) 拍在挥拍前的两个画面里，右手仍接近腰部。如果当时来得及准备，试试移动时就抬起持拍手，比较出手是否更从容。",positive:false,example:sample))
        }
        if let sample = low.min(by:{ $0.finish < $1.finish }) {
            result.append(Self(title:"检查随挥后的还原",detail:"\(low.count) 拍在挥拍后约半秒，右手仍在腰部附近或更低。若回合还在继续，试试随挥结束后把拍带回身前，准备下一拍。",positive:false,example:sample))
        }
        return result
    }
}

enum PoseReader {
    static func candidates(track:ClipTimeline,sounds:[Double]?,match:ImpactMatch?)->[Double] {
        let times:[Double]
        if !track.shots.isEmpty {
            let matched = match.map { result in result.paired.values.map { result.sounds[$0] }.sorted() } ?? []
            times = matched.count >= 3 ? matched : track.shots.map { track.seconds($0.time) }
        } else { times = sounds ?? [] }
        var distinct = [Double]()
        for t in times where t >= 0.5 && t+0.65 < track.length {
            if t-(distinct.last ?? -2) >= 1.15 { distinct.append(t) }
        }
        guard distinct.count > 12 else { return distinct }
        return (0..<12).map { distinct[$0*(distinct.count-1)/11] }
    }

    static func window(_ generator:AVAssetImageGenerator,time:Double,far:Bool) async throws -> StrokeWindow? {
        var poses = [CourtPose]()
        var preview:CGImage?
        for delta in [-0.42,-0.26,-0.10,0,0.10,0.36,0.56] {
            try Task.checkCancellation()
            let frame = try await generator.image(at:CMTime(seconds:time+delta,preferredTimescale:600))
            guard abs(frame.actualTime.seconds-time-delta) < 0.08 else { return nil }
            let image = frame.image
            let size = CGSize(width:image.width,height:image.height)
            let pose:CourtPose? = try autoreleasepool {
                let request = VNDetectHumanBodyPoseRequest()
                try VNImageRequestHandler(cgImage:image,options:[:]).perform([request])
                let people = (request.results ?? []).compactMap { CourtPose(observation:$0,size:size) }
                return CourtPose.select(people,previous:poses.last,far:far)
            }
            guard let pose else { return nil }
            poses.append(pose)
            if delta == 0 { preview = image }
        }
        return StrokeWindow(time:time,poses:poses,preview:preview)
    }
}
