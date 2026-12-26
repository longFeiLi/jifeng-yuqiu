import Foundation

@main enum TechniqueTests {
    static func main() {
        func pose(_ height:Double?,scale:Double = 100,x:Double = 100) -> CourtPose {
            CourtPose(center:CGPoint(x:x,y:100),scale:scale,
                      wrist:height.map { CGPoint(x:x,y:200+$0*scale) },
                      shoulder:CGPoint(x:x,y:200))
        }
        let near = pose(0), far = pose(0,scale:50)
        assert(CourtPose.select([near,far],previous:nil,far:false)?.scale == 100)
        assert(CourtPose.select([near,far],previous:nil,far:true)?.scale == 50)
        assert(CourtPose.select([near],previous:nil,far:true) == nil)
        assert(CourtPose.select([near,near],previous:nil,far:false) == nil)
        assert(CourtPose.select([pose(0,x:500)],previous:near,far:false) == nil)
        assert(CourtPose.select([near,pose(0,x:110)],previous:near,far:false) == nil)
        let early = [-0.3,-0.1,0.4,0.8,0.2,-0.4,-0.2].map { pose($0) }
        let late = [-1.1,-0.9,0.1,0.6,0.2,-1.1,-1.2].map { pose($0) }
        let windows = [StrokeWindow(time:1,poses:early)!,StrokeWindow(time:4,poses:late)!]
        let tips = TechniqueTip.summarize(windows)
        assert(tips.count == 4 && tips.allSatisfy { $0.example.time == ($0.positive ? 1 : 4) })
        var hidden = early
        hidden[1] = pose(nil)
        assert(StrokeWindow(time:0,poses:hidden) == nil)
        assert(StrokeWindow(time:0,poses:Array(repeating:pose(0.5),count:7)) == nil)
        let track = ClipTimeline(start:Date(),length:100,delay:0,reports:[])
        let times = PoseReader.candidates(track:track,sounds:(0...100).map(Double.init),match:nil)
        assert(times.count == 12 && times.first == 1 && times.last == 99)
        print("PASS player ambiguity, tracking, occlusion, two strengths, two improvement cues, timestamps and sample limits")
    }
}
