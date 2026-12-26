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
        print("PASS solo selection, ambiguous tap, occlusion, slot swap, gap, resume")
        print("PASS full and half court calibration, invalid corners, frame lookup, no audio-only contacts")
    }
}
