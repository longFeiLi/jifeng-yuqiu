import Foundation
let start = Date(timeIntervalSince1970:1700000000)
for seconds: Double in [1,3600,10800,11340] {
    let end = start.addingTimeInterval(seconds)
    let game = Game(id:UUID(),start:start,end:end,duration:seconds,energy:seconds/11.25)
    let report = Demo.report(start,end,[game])
    let r = Recording(game:game,report:report)
    let data = try JSONEncoder().encode(r)
    let read = try JSONDecoder().decode(Recording.self,from:data)
    assert(read.game.id == game.id)
    let hours = read.report.hours
    assert(hours.count == Int(ceil(seconds/3600)))
    assert(hours.flatMap{$0.beats}.count == report.total.beats.count)
    assert(abs(hours.reduce(0){ $0 + ($1.kcal ?? 0) } - game.energy!) < 0.0001)
    if seconds == 11340 { assert(hours.last!.end.timeIntervalSince(hours.last!.start) == 540) }
}
let t = start.addingTimeInterval(3600)
let r = Report(start:start,end:t.addingTimeInterval(60),beats:[Beat(time:t,bpm:153)],burns:[Burn(start:t.addingTimeInterval(-30),end:t.addingTimeInterval(30),kcal:8)])
assert(r.hours[0].mean == nil && r.hours[1].mean == 153 && r.hours[0].kcal == 4 && r.hours[1].kcal == 4)
print("PASS: segments, boundaries, no pulse, energy, Codable")

var detector = StrokeDetector()
func frame(_ offset: Double, _ g: Double, _ speed: Double, _ roll: Double) -> Stroke? {
    detector.ingest(.init(time:start.addingTimeInterval(offset),g:g,angular:speed,roll:roll,down:1))
}
assert(frame(0,0.1,2,0)==nil)
assert(frame(1,2,12,1)==nil)
assert(frame(1.02,4,20,2)==nil)
let smash = frame(1.2,0,0,0)!
assert(smash.forehand && smash.smash && abs(smash.speed-43.2)<0.01)
assert(frame(1.25,4,22,1)==nil && detector.flush()==nil)
assert(frame(2,2,10,-1)==nil && frame(2.03,2,11,-2)==nil)
let back = detector.flush()!
assert(!back.forehand && !back.smash)
let three = start.addingTimeInterval(10800)
let match = Game(id:UUID(),start:start,end:three,duration:10800,energy:960)
var demo = Demo.report(start,three,[match])
demo.healthID = UUID()
let full = demo.total
assert(full.shots.count == demo.hours.reduce(0){ $0+$1.shots.count })
assert(full.smashes == demo.windows(full,seconds:300).reduce(0){ $0+$1.smashes })
assert(demo.windows(full,seconds:60).count == 180)
assert(r.closest(to:t.addingTimeInterval(-10))?.bpm == 153)
assert(r.closest(to:t.addingTimeInterval(11)) == nil)
let data = try JSONEncoder().encode(Recording(game:match,report:demo))
let restored = try JSONDecoder().decode(Recording.self,from:data)
assert(restored.report.healthID == demo.healthID && restored.report.total.shots.count == full.shots.count)
print("PASS: swing detection, 3-hour alignment, nearest pulse, local recording")
for offset in [4.0,4.02] {
    _ = detector.ingest(.init(time:start.addingTimeInterval(offset),g:3,angular:14,roll:2,down:-1.5))
}
let high = detector.flush()!
assert(high.clear == true && !high.smash && high.overhead)
let stats = CourtStats.single(full,motion:true)
assert(stats.percent == 300 && stats.swings == full.shots.count)
assert(stats.forehand == full.forehands && stats.high == full.overheads)
assert(stats.smash == full.smashes && stats.fastest == full.fastest && stats.longest == full.longest)
assert(stats.clear == full.shots.filter { $0.clear == true }.count && stats.mean == full.mean)
assert(stats.low == full.low && stats.peak == full.peak && stats.kcal == full.kcal)
let midnight = Calendar.current.startOfDay(for:start)
let before = midnight.addingTimeInterval(-60), after = midnight.addingTimeInterval(60)
let overnight = Report(start:before,end:after,beats:[Beat(time:midnight,bpm:142)],
                       burns:[Burn(start:before,end:after,kcal:10)])
var day = CourtStats()
day.include(overnight,on:midnight)
assert(day.duration == 60 && day.kcal == 5 && day.swings == nil && day.mean == 142)
day.include(demo,on:start)
var split = CourtStats()
let edge = start.addingTimeInterval(1)
split.include(Slice(start:start,end:edge,beats:[],kcal:1,shots:[smash]),motion:true)
split.include(Slice(start:edge,end:start.addingTimeInterval(11340),beats:[],kcal:1007,shots:[back]),motion:true)
assert(split.percent == 315 && split.games == 2 && split.longest == 1 && split.kcal == 1008)
assert(split.swings == 2 && split.forehand == 1 && split.smash == 1 && split.mean == nil)
print("PASS: daily goal, ten metrics, heart rates, midnight and multi-game boundaries")

// A long continuous movement must not turn into a stream of false hits.
var sustained = StrokeDetector()
var hits = [Stroke]()
for i in 0..<100 {
    if let shot = sustained.ingest(.init(time:start.addingTimeInterval(Double(i)/50),g:4,angular:18,roll:2,down:1)) { hits.append(shot) }
}
assert(hits.count == 1)
for i in 100..<120 {
    _ = sustained.ingest(.init(time:start.addingTimeInterval(Double(i)/50),g:0,angular:0,roll:0,down:0))
}
for i in 120..<140 {
    if let shot = sustained.ingest(.init(time:start.addingTimeInterval(Double(i)/50),g:2,angular:12,roll:-2,down:1)) { hits.append(shot) }
}
assert(hits.count == 2 && !hits[1].forehand)
var adjusted = r
adjusted.reconcileEnergy(samples:[],total:6)
assert(adjusted.total.kcal == 6 && adjusted.hours[0].kcal == 3 && adjusted.hours[1].kcal == 3)
adjusted.reconcileEnergy(samples:[Burn(start:start,end:t,kcal:4)],total:5)
assert(adjusted.total.kcal == 5 && adjusted.hours[0].kcal == 5)
print("PASS: sustained motion, rearming and Apple Health energy reconciliation")
let tmp = try Archive.draft()
try data.write(to:tmp)
let wrongName = try? Archive.receive(tmp,name:"wrong.json")
assert(wrongName == nil)
for _ in 0..<2 {
    let received = try Archive.receive(tmp,name:match.id.uuidString+".json")
    assert(received == match.id)
}
let files = try Archive.files()
let phone = try Archive.read(Archive.url(match.id))
assert(files.count == 1 && phone.report.total.shots.count == full.shots.count && phone.report.total.kcal == full.kcal)
try FileManager.default.removeItem(at:tmp)
try FileManager.default.removeItem(at:Archive.url(match.id))
print("PASS: reject mismatched ID, repeat delivery, disk readback")
let march = Calendar.current.date(from:DateComponents(year:2026,month:3,day:1))!
let crossing = Game(id:UUID(),start:march.addingTimeInterval(-120),end:march.addingTimeInterval(180),duration:300,energy:nil)
let marchTotal = MonthTotal([crossing],date:march)
assert(marchTotal.count == 1 && marchTotal.seconds == 180)
assert(MonthTotal([crossing],date:march.addingTimeInterval(-1)).seconds == 120)
print("PASS: month boundary")

// A wrist speed peak can precede or follow the acceleration-qualified frames.
func peakTest(_ offsets:[(Double,Double,Double)]) -> Stroke? {
    var d = StrokeDetector()
    for (offset,g,angular) in offsets {
        let f = StrokeDetector.Frame(time:start.addingTimeInterval(offset),g:g,angular:angular,roll:1,down:1)
        _ = d.ingest(f)
    }
    return d.flush()
}
let beforePeak = peakTest([(0,1,25),(0.01,4,20),(0.03,3,18)])!
let afterPeak = peakTest([(0,3,18),(0.02,4,20),(0.03,1,30)])!
assert(beforePeak.smash && beforePeak.angularPeak == 25 && beforePeak.gatedAngularPeak == 20)
assert(afterPeak.smash && abs(afterPeak.speed - 64.8) < 0.001)
assert(peakTest([(0,3,18),(0.02,4,20),(0.03,0,0),(0.04,1,36)])?.angularPeak == 20)
assert(peakTest([(0,3,18),(0.02,4,20),(0.055,1,37)])?.angularPeak == 20)
assert(peakTest([(0,3,18),(0.01,4,20)]) == nil)
assert(peakTest([(0,0.5,28),(0.02,0.8,36)]) == nil)
let fastNonSmash = peakTest([(0,2,31),(0.02,2,33)])!
assert(!fastNonSmash.smash)
var speeds = CourtStats()
speeds.include(Slice(start:start,end:edge,beats:[],kcal:nil,shots:[fastNonSmash]),motion:true)
assert(speeds.averageSmashSpeed == nil && speeds.fastestSmash == nil)
speeds.include(Slice(start:edge,end:three,beats:[],kcal:nil,shots:[beforePeak,afterPeak]),motion:true)
assert(speeds.fastest == fastNonSmash.speed && speeds.fastestSmash == afterPeak.speed)
assert(speeds.averageSmashSpeed == (beforePeak.speed + afterPeak.speed)/2)
let peakData = try JSONEncoder().encode(afterPeak)
let reread = try JSONDecoder().decode(Stroke.self,from:peakData)
assert(reread.angularPeak == 30 && reread.gatedAngularPeak == 20)
print("PASS: offset rotation peaks, gaps, short impulses, smash subset and saved peak metadata")

let rhythm = SessionRhythm(demo)
assert(rhythm.duration == 10800 && rhythm.heart.count == full.beats.count)
assert(rhythm.swings?.count == full.shots.count && rhythm.smashes?.count == full.smashes)
assert(rhythm.smashes == full.shots.filter(\.smash).map { [$0.time.timeIntervalSince(start),$0.speed] })
assert(abs((rhythm.energy.last?.last ?? -1) - (full.kcal ?? 0)) < 0.0001)
let emptyRhythm = SessionRhythm(Report(start:start,end:t,beats:[],burns:[]))
assert(emptyRhythm.energy.isEmpty && emptyRhythm.heart.isEmpty && emptyRhythm.swings == nil && emptyRhythm.smashes == nil)
let overlap = Report(start:start,end:start.addingTimeInterval(100),beats:[],burns:[
    Burn(start:start.addingTimeInterval(-10),end:start.addingTimeInterval(10),kcal:20),
    Burn(start:start.addingTimeInterval(5),end:start.addingTimeInterval(10),kcal:10),
    Burn(start:start.addingTimeInterval(50),end:start.addingTimeInterval(50),kcal:5),
    Burn(start:start.addingTimeInterval(90),end:start.addingTimeInterval(110),kcal:20)
],strokes:[])
let aligned = SessionRhythm(overlap)
assert(aligned.energy == [[0,0],[5,5],[10,20],[50,20],[50,25],[90,25],[100,35]])
assert(aligned.swings?.isEmpty == true && aligned.smashes?.isEmpty == true)
print("PASS: continuous full session timeline, event timestamps, energy overlap and gaps")

do {
    let shot = Stroke(time:start.addingTimeInterval(2),forehand:true,overhead:true,smash:true,speed:178)
    let beat = Beat(time:start.addingTimeInterval(3),bpm:135)
    let source = Report(start:start,end:start.addingTimeInterval(25),beats:[beat],burns:[],strokes:[shot])
    let track = ClipTimeline(start:start,length:20,delay:0.5,reports:[source])
    assert(track.matched && track.hasMotion && track.shots.count == 1)
    assert(track.seconds(shot.time) == 2.5 && track.nearby(3.5) == 135 && track.nearby(16) == nil)
    let csv = String(decoding:track.csv(marks:[2.55]),as:UTF8.self)
    assert(csv.contains("2.500,0.500,手表挥拍,,正手杀球,178.000"))
    assert(csv.contains("2.550,0.500,手动击球,,,"))
    assert(csv.contains("3.500,0.500,心率,135.000"))
    let before = ClipTimeline(start:start,length:2,delay:0,reports:[source])
    let after = ClipTimeline(start:start.addingTimeInterval(2),length:3,delay:0,reports:[source])
    assert(before.shots.isEmpty && after.shots.count == 1 && after.seconds(shot.time) == 0)
    let none = ClipTimeline(start:start,length:3,delay:-1,reports:[])
    assert(!none.matched && !none.hasMotion && none.nearby(0) == nil)
    print("PASS clip alignment, separate marks, CSV, adjacent clips and missing samples")
}

do {
    var detector = ImpactDetector()
    var pcm = [Int16](repeating:0,count:16000*5)
    for start in [3200,3840,14400,26000,40500,61000] {
        for j in 0..<160 { pcm[start+j] = j%2 == 0 ? 12400 : -12400 }
    }
    for i in stride(from:0,to:pcm.count,by:1024) {
        let part = Array(pcm[i..<min(i+1024,pcm.count)])
        part.withUnsafeBufferPointer { detector.consume($0,at:Double(i)/16000) }
    }
    assert(detector.times.count == 5)
    let wrist = [0.5,1.93,2.73,4.66,5.89,7.33,10.1]
    let sounds = (wrist.map { $0+0.36 } + [0.1,2.12,9.9]).sorted()
    let delay = ImpactMatch.offset(wrist:wrist,sounds:sounds)!
    assert(abs(delay-0.36)<0.01)
    let match = ImpactMatch(wrist:wrist.map{$0+delay},sounds:sounds)
    assert(match.paired.count == 7 && match.unpairedSounds.count == 3)
    assert(ImpactMatch(wrist:[0.92,1.01],sounds:[1.0]).paired == [1:0])
    assert(ImpactMatch.offset(wrist:wrist,sounds:[]) == nil)
    assert(ImpactMatch.offset(wrist:wrist,sounds:(sounds + wrist.map{$0-0.4}).sorted()) == nil)
    print("PASS audio transient detection, echo rejection, stable and ambiguous offsets, one-to-one matching")
}
