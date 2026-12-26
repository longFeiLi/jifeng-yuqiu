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
        print("PASS full and half court calibration, invalid corners, frame lookup, no audio-only contacts")
    }
}
