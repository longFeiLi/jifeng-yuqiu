import Foundation
@main enum RallyTests {
    static func main() throws {
        let corners = [CGPoint(x:0.25,y:0.2),CGPoint(x:0.75,y:0.2),CGPoint(x:0.95,y:0.9),CGPoint(x:0.05,y:0.9)]
        let court = CourtMap(corners)!
        for (i,p) in corners.enumerated() {
            let q = court.floor(p)!
            assert(abs(q.x-([1,2].contains(i) ? 6.1:0))<0.001)
            assert(abs(q.y-(i>1 ? 13.4:0))<0.001)
        }
        assert(CourtMap(Array(corners.reversed())) == nil)
        let half = CourtMap(corners,usingNet:true)!
        assert(abs(half.floor(corners[2])!.y-6.7)<0.001)
        let empty = (0..<50).map { RallyFrame(time:Double($0)/30,ball:nil,players:[]) }
        let movie = MatchFilm(frames:empty,court:nil)
        assert(movie.exchanges(sounds:[0.1,0.4,0.9],map:nil).isEmpty)
        assert(movie.index(0.5)==15 && movie.index(18)==49)
        let flat = empty.map { RallyFrame(time:$0.time,ball:CGPoint(x:$0.time*0.1,y:0.5),players:[]) }
        assert(MatchFilm(frames:flat,court:nil).exchanges(sounds:[0.3,0.6],map:nil).isEmpty)
        func person(_ id:Int,_ x:Double) throws -> RacketPlayer {
            let json = """
            {"id":\(id),"tone":0.16,"foot":[\(x),0.69],"hip":[\(x),0.55],"shoulder":[\(x),0.47],"height":0.08}
            """
            return try JSONDecoder().decode(RacketPlayer.self,from:Data(json.utf8))
        }
        let a = try person(3,0.6),b = try person(4,0.66),moved = try person(3,0.645)
        let both = RallyFrame(time:0,ball:nil,players:[a,b])
        let partial = RallyFrame(time:0.1,ball:nil,players:[moved])
        let gap = RallyFrame(time:2,ball:nil,players:[moved])
        let film = MatchFilm(frames:[both,partial,gap],court:nil)
        assert(SoloTrack.pick(both,at:CGPoint(x:0.63,y:0.51),aspect:1.78) == nil)
        assert(SoloTrack.pick(both,at:CGPoint(x:0.66,y:0.51),aspect:1.78)?.id == 4)
        let hits = [0.1,2].map { RallyHit(time:$0,player:moved,kind:"点杀",audio:false,point:.zero) }
        let games = [Exchange(id:1,hits:hits,mode:"双打")]
        let first = SoloTrack(film:film,groups:games,seed:a,index:0,aspect:1.78)
        let second = SoloTrack(film:film,groups:games,seed:b,index:0,aspect:1.78)
        assert(first.hits.isEmpty && second.smashes.count == 1)
        assert(second.people[2] == nil)
        let resumed = SoloTrack(film:film,groups:games,seed:moved,index:2,aspect:1.78,prior:second)
        assert(resumed.hits.map(\.time) == [0.1,2])
        let rect = CourtMap([CGPoint.zero,CGPoint(x:1,y:0),CGPoint(x:1,y:1),CGPoint(x:0,y:1)])!
        assert(rect.projectedSpeed(from:.zero,to:CGPoint(x:0.1,y:0),dt:0.05,foot:a.foot,aspect:1.78) == 44)
        assert(rect.projectedSpeed(from:.zero,to:a.hip,dt:0,foot:a.foot,aspect:1.78) == nil)
        let grip = try JSONDecoder().decode(RacketPlayer.self,from:Data("""
        {"id":1,"hand":[0.5,0.5],"foot":[0.3,0.9],"hip":[0.3,0.7],"shoulder":[0.3,0.5],"height":0.2}
        """.utf8))
        let impact = RallyHit(time:2.0/30,player:grip,kind:"杀球",audio:true,point:CGPoint(x:152.0/256,y:0.5))
        let movieFrames = (0..<5).map { RallyFrame(time:Double($0)/30,ball:nil,players:[grip]) }
        let racketFilm = MatchFilm(frames:movieFrames,court:rect)
        let images = (0..<5).map { i -> HeadScan.Shot in
            let angle = Double(i-2)*0.78
            var pixels = [UInt8](repeating:0,count:256*256)
            for y in -36...36 {
                for x in -36...36 {
                    let u = Double(x)*cos(angle)+Double(y)*sin(angle)
                    let v = Double(y)*cos(angle)-Double(x)*sin(angle)
                    if (abs(v)<1.3 && (0...19).contains(u)) || abs(hypot(u-24,v*1.3)-5)<1.4 {
                        pixels[(128+y)*256+128+x] = 255
                    }
                }
            }
            return HeadScan.Shot(time:movieFrames[i].time,pixels:pixels)
        }
        let estimate = HeadScan.estimate(images,index:2,hit:impact,film:racketFilm,width:256,height:256)
        // 24 pixel radius, 1.56 radian sweep over two 30fps frames.
        let expected = 2*24*sin(0.78)*6.1/256*15*3.6
        assert(abs(Double(estimate ?? 0)-expected)<5)
        assert(HeadScan.estimate(Array(repeating:images[0],count:5),index:2,hit:impact,film:racketFilm,width:256,height:256) == nil)
        print("PASS synthetic racket sweep and stationary-frame rejection",estimate ?? 0)
        let narrow = CourtMap([CGPoint(x:0.5,y:0),CGPoint(x:0.9,y:0),CGPoint(x:0.9,y:1),CGPoint(x:0.5,y:1)])!
        let neighbour = try person(5,0.31)
        let flight = (0..<8).map { i in
            RallyFrame(time:Double(i)/30,ball:i<4 ? neighbour.shoulder : a.shoulder,players:[a,neighbour])
        }
        let raw = MatchFilm(frames:flight,court:narrow)
        let restricted = raw.roster(narrow)
        assert(restricted.frames.allSatisfy { $0.players.count == 1 && $0.players.first?.hip == a.hip })
        assert(restricted.frames.prefix(4).allSatisfy { $0.ball == nil })
        assert(restricted.frames.suffix(4).allSatisfy { $0.ball != nil })
        assert(raw.roster(nil).frames.allSatisfy { $0.ball == nil && $0.players.isEmpty })
        assert(games[0].count(at:0) == 0 && games[0].count(at:0.1) == 1 && games[0].count(at:2) == 2)
        print("PASS neighbouring court separation, uncalibrated footage, running rally count")
        let missed = MatchFilm(frames:[
            RallyFrame(time:0,ball:CGPoint(x:0.4,y:0.5),players:[]),
            RallyFrame(time:0.03,ball:nil,players:[]),
            RallyFrame(time:0.06,ball:CGPoint(x:0.5,y:0.5),players:[])
        ],court:nil)
        assert(missed.displayBall(at:1) == CGPoint(x:0.45,y:0.5))
        assert(missed.frames[1].ball == nil && missed.displayBall(at:3) == nil)
        let one = Exchange(id:1,hits:[hits[0]],mode:"双打")
        let two = Exchange(id:2,hits:[hits[1]],mode:"双打")
        let bothGroups = [one,two]
        assert(one.cutRange(in:bothGroups,duration:3) == 0...1.05)
        assert(two.cutRange(in:bothGroups,duration:3) == 1.05...3)
        print("PASS projection scale, invalid timestamps, clip boundaries and adjacent rallies")
        print("PASS solo selection, ambiguous tap, occlusion, slot swap, gap, resume")
        print("PASS full and half court calibration, invalid corners, frame lookup, no audio-only contacts")
    }
}
