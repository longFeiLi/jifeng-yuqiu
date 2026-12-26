import Foundation
import simd

// Normalized image coordinates (origin at the top left). Project only points on
// the floor. A shuttle's height cannot be recovered from a single pixel.
struct CourtMap:Codable,Equatable {
    let corners:[CGPoint] // far left, far right, near right, near left
    let half:Bool?
    init?(_ p:[CGPoint],usingNet:Bool = false) {
        guard p.count == 4 else { return nil }
        for i in 0..<4 {
            let a = p[i], b = p[(i+1)%4], c = p[(i+2)%4]
            guard (b.x-a.x)*(c.y-b.y)-(b.y-a.y)*(c.x-b.x)>0.008 else { return nil }
        }
        corners = p
        half = usingNet
    }
    func floor(_ point:CGPoint)->CGPoint? {
        let v = corners.map { SIMD3<Double>($0.x,$0.y,1) }
        let m = simd_double3x3(columns:(v[0],v[1],v[3]))
        let weights = m.inverse*v[2]
        let origin = v[0] * (-weights.x)
        let matrix = simd_double3x3(columns:(v[1]*weights.y-origin,v[3]*weights.z-origin,origin))
        let unit = matrix.inverse*SIMD3<Double>(point.x,point.y,1)
        guard abs(unit.z)>0.00001 else { return nil }
        return CGPoint(x:6.1*unit.x/unit.z,y:(half == true ? 6.7 : 13.4)*unit.y/unit.z)
    }
    func containsFoot(_ p:CGPoint)->Bool {
        guard let q = floor(p) else { return false }
        return (-0.12...6.22).contains(q.x) && (-0.25...13.65).contains(q.y)
    }

    // Find a pair of near-horizontal white baselines, then check both
    // sidelines and both inner singles lines for perspective consistency.
    static func detect(_ rgba:[UInt8])->CourtMap? {
        guard rgba.count == 512*288*4 else { return nil }
        var mask = [Bool](repeating:false,count:512*288)
        for i in mask.indices {
            let r = Int(rgba[4*i]),g = Int(rgba[4*i+1]),b = Int(rgba[4*i+2])
            mask[i] = min(r,g,b)>148 && max(r,g,b)-min(r,g,b)<55
        }
        struct Base { let y,l,r:Int }
        var lines = [Base]()
        for y in 40..<287 {
            var l = 0,prev = -20,hits = 0
            for x in 0...512 {
                if x<512 && (mask[y*512+x] || mask[(y+1)*512+x]) {
                    if x-prev > 8 { l = x; hits = 0 }
                    prev = x
                    hits += 1
                } else if x-prev == 8 || x == 512 {
                    if hits > 111 && prev-l>120 && hits*10 > (prev-l)*7 {
                        lines.append(Base(y:y,l:l,r:prev))
                    }
                    hits = 0
                }
            }
        }
        var best = 0.0, result:CourtMap?
        for a in lines {
            for b in lines where b.y-a.y>60 && b.r-b.l >= a.r-a.l-6 && b.l<a.l+20 && b.r>a.r-20 {
                var hits = 0
                for i in 1...32 {
                    let t = Double(i)/33
                    let y = Int((Double(a.y)+Double(b.y-a.y)*t).rounded())
                    let l = Double(a.l)+Double(b.l-a.l)*t
                    let r = Double(a.r)+Double(b.r-a.r)*t
                    for x in [l,r,l+0.0754*(r-l),r-0.0754*(r-l)] {
                        let u = Int(x.rounded())
                        if (max(0,u-3)...min(511,u+3)).contains(where:{ mask[y*512+$0] }) { hits += 1 }
                    }
                }
                let score = Double(hits)*sqrt(Double(b.y-a.y))
                if hits >= 91 && score > best {
                    best = score
                    result = CourtMap([CGPoint(x:a.l,y:a.y),CGPoint(x:a.r,y:a.y),CGPoint(x:b.r,y:b.y),CGPoint(x:b.l,y:b.y)].map {
                        CGPoint(x:$0.x/512,y:$0.y/288)
                    })
                }
            }
        }
        return result
    }
}

struct RallyHit:Identifiable {
    var id:Double { time }
    let time:Double
    let player:RacketPlayer?
    let kind:String
    let audio:Bool
    let point:CGPoint
}

struct Exchange:Identifiable {
    let id:Int
    let hits:[RallyHit]
    let mode:String
    func count(at time:Double)->Int { hits.prefix { $0.time <= time }.count }
    var start:Double { hits[0].time }
    var end:Double { hits.last!.time }
}

struct MatchFilm:Codable {
    let frames:[RallyFrame]
    let court:CourtMap?
    func index(_ t:Double)->Int {
        var a = 0,b = frames.count
        while a < b {
            let mid = (a+b)/2
            if frames[mid].time <= t { a = mid+1 } else { b = mid }
        }
        return max(0,a-1)
    }
    func exchanges(sounds:[Double],map:CourtMap?)->[Exchange] {
        let path = frames.filter { $0.ball != nil }
        guard path.count >= 5 else { return [] }
        var hits = [(RallyHit,Double)]()
        var soundIndex = 0
        let count = path.count
        for i in 2..<(count-2) {
            let frame = path[i],t = frame.time
            let before = path[i-2],after = path[i+2]
            let dt1 = t-before.time,dt2 = after.time-t
            guard dt1 > 0.004,dt2 > 0.004,dt1<0.30,dt2<0.30,
                  let p = frame.ball,let a = before.ball,let b = after.ball else { continue }
            let incoming = SIMD2((p.x-a.x)*1.78,p.y-a.y)/dt1
            let outgoing = SIMD2((b.x-p.x)*1.78,b.y-p.y)/dt2
            let v = simd_length(incoming),w = simd_length(outgoing)
            guard w>0.12,max(v,w)>0.22,max(v,w)<10 else { continue }
            let turn = 1-simd_dot(incoming,outgoing)/max(0.0001,v*w)
            let accel = simd_length(outgoing-incoming)
            if max(dt1,dt2)>0.19 && turn<1.3 { continue }
            let tail = path[(i+1)..<min(i+8,count)]
            if tail.count >= 5 && tail.allSatisfy({ item in
                guard let q = item.ball else { return false }
                return hypot((q.x-p.x)*1.78,q.y-p.y)<0.025
            }) { continue }
            let launch = v < 0.15 && w > 0.36 && (hits.isEmpty || t-(hits.last?.0.time ?? 0)>3.4)
            guard (turn>0.46 && accel>0.37) || launch || (accel>0.74 && w>v*1.65) else { continue }
            while soundIndex < sounds.count && sounds[soundIndex] < t-0.095 { soundIndex += 1 }
            let audio = soundIndex<sounds.count && abs(sounds[soundIndex]-t)<0.095
            let pos = index(t)
            var players = [Int:(RacketPlayer,Double)]()
            for f in frames[max(0,pos-3)...min(frames.count-1,pos+3)] where abs(f.time-t)<0.11 {
                for person in f.players {
                    let h = person.height
                    if let map,!map.containsFoot(person.foot) { continue }
                    func dist(_ q:CGPoint)->Double { hypot((p.x-q.x)*1.78,p.y-q.y)/h }
                    let wrist = [person.hand,person.left].compactMap{$0}.map(dist).min() ?? 10
                    let bothVisible = person.hand != nil && person.left != nil
                    let fallback = dist(person.shoulder)*0.78 + (bothVisible ? 1.25 : 0.66)
                    // A distant wrist has larger localization error relative to its
                    // apparent torso. Do not let a large, stationary foreground
                    // shoulder win over the opponent's extended hand.
                    let distance = min(wrist,fallback)*sqrt(min(1.6,max(0.55,h/0.1)))
                    if distance < 2.4 && distance < (players[person.id]?.1 ?? 2) { players[person.id] = (person,distance) }
                }
            }
            let ranked = players.values.sorted { $0.1 < $1.1 }
            guard let (player,distance) = ranked.first else { continue }
            let unique = ranked.count == 1 || ranked[1].1-distance > 0.27
            let prev = frames[index(t-0.105)].players.first { $0.id == player.id }
            func movement(_ a:CGPoint?,_ b:CGPoint?)->Double {
                guard let a,let b else { return 0 }
                return hypot((a.x-b.x)*1.78,a.y-b.y)/player.height
            }
            let swing = max(movement(prev?.hand,player.hand),movement(prev?.left,player.left))
            // Sound can support a visual event, never create one.
            guard swing>0.12 || audio || (turn>0.86 && distance<1.85) || (turn>1.3 && accel>1.15) else { continue }
            let height = (player.shoulder.y-p.y)/player.height
            let floor = map?.floor(player.foot)
            let atNet = floor.map { abs($0.y-6.7)<2.25 } ?? false
            let kind = Self.classify(height:height,vy:outgoing.y,speed:w,net:atNet,launch:launch,incoming:v,swing:swing)
            let score = turn+min(accel,2)*0.45-distance*0.42+(audio ? 0.8:0)+min(1,swing)
            let hit = RallyHit(time:t,player:unique ? player:nil,kind:kind,audio:audio,point:p)
            if let last = hits.last,t-last.0.time < 0.25 || (hit.player != nil && last.0.player?.id == hit.player?.id && t-last.0.time < 0.46) {
                if score>last.1 { hits[hits.count-1] = (hit,score) }
            } else { hits.append((hit,score)) }
        }
        var groups = [[RallyHit]]()
        for (hit,_) in hits {
            if let last = groups.last?.last,hit.time-last.time < 3.4 && !(hit.kind == "发球" && hit.time-last.time>1.7) {
                groups[groups.count-1].append(hit)
            } else { groups.append([hit]) }
        }
        // Use a match-wide prior. Occlusion for a few frames must not
        // turn a doubles game into singles mid-rally.
        let fullTeams = frames.filter { f in
            f.players.count == 4 && f.players.filter { $0.id <= 2 }.count == 2
        }.count
        let doubles = map != nil && fullTeams >= max(6,frames.count/10)
        let valid = groups.filter { group in
            guard group.count == 1 else { return true }
            return group[0].kind == "发球" && group[0].audio
        }
        return valid.enumerated().map { index,group in
            let first = self.index(group.first!.time),last = self.index(group.last!.time)
            let counts = frames[first...last].map { f in
                f.players.filter { player in
                    guard let q = map?.floor(player.foot) else { return true }
                    return (-1...7.1).contains(q.x) && (-1...14.9).contains(q.y)
                }.count
            }
            let four = counts.filter{$0==4}.count,two = counts.filter{$0==2}.count
            let mode = doubles || four*6 >= counts.count ? "双打" : two*5 >= counts.count && !counts.contains(where:{$0>=3}) ? "单打" : "待确认"
            // Two consecutive same-side contacts imply a missed observation
            // or an ambiguous hitter. Keep the trajectory but abstain on identity.
            var resolved = group
            for j in 1..<group.count {
                guard let a = group[j-1].player,let b = group[j].player,
                      (a.id<=2) == (b.id<=2) else { continue }
                let k = group[j].audio && !group[j-1].audio ? j-1 : j
                let h = group[k]
                resolved[k] = RallyHit(time:h.time,player:nil,kind:"待确认",audio:h.audio,point:h.point)
            }
            return Exchange(id:index+1,hits:resolved,mode:mode)
        }
    }
    static func classify(height:Double,vy:Double,speed:Double,net:Bool,launch:Bool,incoming:Double,swing:Double)->String {
        if launch && height < -0.4 { return "发球" }
        if height>0.15 {
            if vy < -0.38 { return "高远球" }
            if vy > 0.46 && speed>1.25 { return swing>0.54 ? "杀球" : "点杀" }
            if vy > 0.10 && speed<1.1 { return "吊球" }
        }
        if height<0 && vy < -0.42 { return "挑球" }
        if net {
            if incoming>0.9 && speed<0.48 { return "挡网" }
            if speed<0.32 && swing<0.4 { return "搓球" }
            if abs(vy)<0.42 && speed>0.4 { return "推球" }
        }
        if abs(vy)<0.38 && speed>0.58 { return "平抽" }
        return "待确认"
    }
}

extension MatchFilm {
    // Allocate two persistent slots per half instead of exposing transient
    // Vision IDs. Reject people on neighbouring courts before association.
    func roster(_ map:CourtMap?)->MatchFilm {
        struct Slot {
            var person:RacketPlayer
            var time:Double
            var tone:Double?
        }
        var slots = [Int:Slot]()
        var rows = [RallyFrame]()
        // Without a court there is no way to separate neighbouring matches.
        guard let map else {
            return MatchFilm(frames:frames.map { RallyFrame(time:$0.time,ball:nil,players:[]) },court:nil)
        }
        for frame in frames {
            var pairs = [(index:Int,id:Int,cost:Double)]()
            for (i,p) in frame.players.enumerated() {
                guard let point = map.floor(p.foot),map.containsFoot(p.foot) else { continue }
                let y = point.y
                let near = y >= 6.7
                for id in 1...4 {
                    let wrongSide = near != (id <= 2)
                    if wrongSide && abs(y-6.7)>0.55 { continue }
                    var cost = wrongSide ? 0.9 : 0.0
                    if let last = slots[id] {
                        let d = hypot((p.hip.x-last.person.hip.x)*1.78,p.hip.y-last.person.hip.y)
                        let dt = frame.time-last.time
                        cost += min(1.8,d/max(0.05,p.height+dt*0.35))
                        if p.id == last.person.id && dt<0.5 { cost -= 0.6 }
                        if let tone = last.tone,let current = p.tone {
                            cost += min(1.8,abs(current-tone)*3.2)
                        }
                    } else {
                        cost += 1.6 + (id%2 == 0 ? 0.05:0)
                    }
                    if cost < 2.3 { pairs.append((i,id,cost)) }
                }
            }
            var used = Set<Int>(),taken = Set<Int>(),people = [RacketPlayer]()
            for link in pairs.sorted(by:{ $0.cost < $1.cost }) {
                if used.contains(link.index) || taken.contains(link.id) { continue }
                var p = frame.players[link.index]
                used.insert(link.index)
                taken.insert(link.id)
                let prior = slots[link.id]?.tone
                var tone = prior ?? p.tone
                if let prior,let current = p.tone,abs(prior-current)<0.35 { tone = prior*0.94 + current*0.06 }
                slots[link.id] = Slot(person:p,time:frame.time,tone:tone)
                p.id = link.id
                people.append(p)
            }
            rows.append(RallyFrame(time:frame.time,ball:frame.ball,players:people))
        }
        // A heatmap peak may belong to a different match. Retain continuous
        // flight segments only near a racket reach on the calibrated court.
        var accepted = Set<Int>()
        var run = [Int]()
        var anchors = [Double]()
        func commit() {
            if run.count >= 3 && !anchors.isEmpty {
                var k = 0
                for i in run {
                    while k < anchors.count && anchors[k] < rows[i].time-1.1 { k += 1 }
                    if k < anchors.count && anchors[k] <= rows[i].time+1.1 { accepted.insert(i) }
                }
            }
            run.removeAll(keepingCapacity:true)
            anchors.removeAll(keepingCapacity:true)
        }
        for i in rows.indices {
            guard let ball = rows[i].ball else { continue }
            if let j = run.last,let old = rows[j].ball {
                let dt = rows[i].time-rows[j].time
                let distance = hypot((ball.x-old.x)*1.78,ball.y-old.y)
                if dt > 0.12 || distance > min(0.43,dt*10+0.018) { commit() }
            }
            func reach(_ p:RacketPlayer)->Double {
                func d(_ q:CGPoint)->Double { hypot((ball.x-q.x)*1.78,ball.y-q.y)/max(p.height,0.04) }
                return min([p.hand,p.left].compactMap{$0}.map(d).min() ?? 10,d(p.shoulder)+0.48)
            }
            let inside = rows[i].players.map(reach).min() ?? 10
            if frames[i].players.contains(where:{ !map.containsFoot($0.foot) && reach($0) < min(1.55,inside) }) {
                commit()
                continue
            }
            run.append(i)
            if inside < 1.65 { anchors.append(rows[i].time) }
        }
        commit()
        for i in rows.indices where !accepted.contains(i) {
            rows[i] = RallyFrame(time:rows[i].time,ball:nil,players:rows[i].players)
        }
        return MatchFilm(frames:rows,court:map)
    }
}

struct PlayerReport:Identifiable {
    let id:Int
    let hits:[RallyHit]
    let ready:[Double]
    let delayed:[Double]
    let low:[Double]
    var name:String { (id <= 2 ? "近端" : "远端")+" P\(id)" }
    init(id:Int,film:MatchFilm,groups:[Exchange]) {
        self.id = id
        hits = groups.flatMap(\.hits).filter { $0.player?.id == id }
        var early = [Double](),late = [Double](),after = [Double]()
        for h in hits {
            guard let p = h.player else { continue }
            func height(_ offset:Double)->Double? {
                let frame = film.frames[film.index(h.time+offset)]
                guard abs(frame.time-h.time-offset)<0.08,let player = frame.players.first(where:{$0.id == id}),
                      let wrist = player.hand else { return nil }
                return (wrist.y-player.shoulder.y)/player.height
            }
            if h.point.y < p.shoulder.y,let a = height(-0.27),let b = height(-0.38) {
                if max(a,b)<0.35 { early.append(h.time) }
                if min(a,b)>0.75 { late.append(h.time) }
            }
            if let a = height(0.43),let b = height(0.58),min(a,b)>0.98 { after.append(h.time) }
        }
        ready = early; delayed = late; low = after
    }
}

extension Exchange {
    static func table(_ groups:[Exchange],map:CourtMap?,solo:SoloTrack? = nil)->Data {
        let selected = solo.map { Set($0.hits.map(\.time)) }
        let posix = Locale(identifier:"en_US_POSIX")
        func decimal(_ value:Double)->String { String(format:"%.3f",locale:posix,value) }
        var text = "\u{FEFF}回合,模式估算,拍序,本回合估算拍数,视频秒,球员估算,技术推断,画面X比例,画面Y比例,站位X米,站位Y米,有同步声响\r\n"
        for group in groups {
            for (i,hit) in group.hits.enumerated() {
                if let selected,!selected.contains(hit.time) { continue }
                let foot = hit.player.flatMap { map?.floor($0.foot) }
                let position = foot.map { [decimal($0.x),decimal($0.y)] } ?? ["",""]
                let first = [String(group.id),group.mode,String(i+1),String(group.hits.count),decimal(hit.time)]
                let label = selected == nil ? (hit.player.map { "P\($0.id)" } ?? "待确认") : "所选球员"
                let detail = [label,hit.kind,decimal(hit.point.x),decimal(hit.point.y)]
                text += (first+detail+position+[hit.audio ? "是" : "否"]).joined(separator:",")+"\r\n"
            }
        }
        return Data(text.utf8)
    }
}

// A roster number belongs to a slot, not a person. Follow a tapped torso
// both ways in time. Never bridge a long gap using that number alone.
struct SoloTrack {
    let people:[Int:RacketPlayer]
    let hits:[RallyHit]
    let smashes:[RallyHit]
    static func pick(_ frame:RallyFrame,at point:CGPoint,aspect:Double)->RacketPlayer? {
        let ranked = frame.players.map { p in
            let x = (p.hip.x+p.shoulder.x)/2
            let y = (p.hip.y+p.shoulder.y)/2
            return (p,hypot((point.x-x)*aspect,point.y-y))
        }.sorted { $0.1 < $1.1 }
        guard let best = ranked.first,best.1 < max(0.058,best.0.height*1.32),
              ranked.count == 1 || ranked[1].1-best.1 > 0.018 else { return nil }
        return best.0
    }
    init(film:MatchFilm,groups:[Exchange],seed:RacketPlayer,index:Int,aspect:Double,prior:SoloTrack? = nil) {
        var found = prior?.people ?? [:]
        found[index] = seed
        for step in [-1,1] {
            var last = seed,previous = film.frames[index].time
            var i = index+step
            while film.frames.indices.contains(i) {
                let frame = film.frames[i], dt = abs(frame.time-previous)
                if dt > 0.85 { break }
                let h = max(last.height,0.05)
                var candidates = [(RacketPlayer,Double)]()
                for p in frame.players where (p.id <= 2) == (seed.id <= 2) {
                    let d = hypot((p.hip.x-last.hip.x)*aspect,p.hip.y-last.hip.y)
                    let color = abs((seed.tone ?? 0)-(p.tone ?? 0))
                    guard d < h*(0.49+dt*4),color < 0.31,dt < 0.32 || color < 0.15 else { continue }
                    candidates.append((p,d/h+color*1.5))
                }
                candidates.sort { $0.1 < $1.1 }
                if let best = candidates.first {
                    if candidates.count > 1 && candidates[1].1-best.1 < 0.23 { break }
                    // Require a reciprocal match. If the other player disappears,
                    // both tracks must not collapse onto the remaining torso.
                    let q = best.0.hip
                    func gap(_ p:RacketPlayer)->Double { hypot((q.x-p.hip.x)*aspect,q.y-p.hip.y) }
                    let previousFrame = film.frames[film.index(previous)]
                    if previousFrame.players.contains(where:{ $0.id != last.id && gap($0) <= gap(last)+0.14*h }) { break }
                    if dt > 0.15 && film.frames[i-step].players.contains(where:{ gap($0)<0.45*h }) { break }
                    if let existing = found[i],existing.id != best.0.id { break }
                    found[i] = best.0
                    last = best.0
                    previous = frame.time
                }
                i += step
            }
        }
        people = found
        hits = groups.flatMap(\.hits).filter { hit in
            guard let p = hit.player,let selected = found[film.index(hit.time)] else { return false }
            return p.id == selected.id && hypot((p.hip.x-selected.hip.x)*aspect,p.hip.y-selected.hip.y) < selected.height
        }
        smashes = hits.filter { $0.kind == "杀球" || $0.kind == "点杀" }
    }
}

extension Exchange {
    func cutRange(in groups:[Exchange],duration:Double)->ClosedRange<Double> {
        let before = groups.last { $0.end < start }?.end ?? 0
        let after = groups.first { $0.start > end }?.start ?? duration
        let a = max(0,start-1.5,before == 0 ? 0 : (before+start)/2)
        let b = min(duration,end+1.5,after == duration ? duration : (after+end)/2)
        return a...max(a,b)
    }
}

extension CourtMap {
    // Image-plane scale at the hitter's depth, along the court width.
    // The airborne shuttle itself must never be projected onto the floor.
    func projectedSpeed(from a:CGPoint,to b:CGPoint,dt:Double,foot:CGPoint,aspect:Double)->Int? {
        guard dt > 0.001,dt <= 0.16,let scale = imageScale(foot:foot,aspect:aspect) else { return nil }
        let speed = hypot((b.x-a.x)*aspect,b.y-a.y)*scale*3.6/dt
        guard speed.isFinite,speed >= 1,speed < 600 else { return nil }
        return Int(speed.rounded())
    }
    func imageScale(foot:CGPoint,aspect:Double)->Double? {
        guard aspect>0,let q = floor(foot),
              (-1...7.1).contains(q.x),(-1.5...14.9).contains(q.y),
              let x = floor(CGPoint(x:foot.x+0.001,y:foot.y)),
              let y = floor(CGPoint(x:foot.x,y:foot.y+0.001)) else { return nil }
        let dx = (x.x-q.x)/aspect,dy = y.x-q.x
        let ex = (x.y-q.y)/aspect,ey = y.y-q.y
        let scale = abs(dx*ey-dy*ex)*1000/hypot(ex,ey)
        return scale.isFinite && scale > 0 ? scale : nil
    }
}

extension MatchFilm {
    // Bridge one missed detection for display only. Never feed this into speed or hit attribution.
    func displayBall(at i:Int)->CGPoint? {
        guard frames.indices.contains(i) else { return nil }
        if let ball = frames[i].ball { return ball }
        guard i>0,i+1<frames.count,let a = frames[i-1].ball,let b = frames[i+1].ball else { return nil }
        let dt = frames[i+1].time-frames[i-1].time
        guard dt > 0,dt <= 0.09,hypot((b.x-a.x)*1.78,b.y-a.y)<0.28 else { return nil }
        let f = (frames[i].time-frames[i-1].time)/dt
        return CGPoint(x:a.x+(b.x-a.x)*f,y:a.y+(b.y-a.y)*f)
    }
    func shuttleSpeed(_ hit:RallyHit,aspect:Double)->Int? {
        guard let court,let p = hit.player,!frames.isEmpty else { return nil }
        let i = index(hit.time)
        let samples = frames[i...].prefix { $0.time-hit.time <= 0.115 }.filter { $0.ball != nil }.prefix(3)
        guard samples.count >= 3,let last = samples.last,let end = last.ball,
              last.time-hit.time >= 0.025 else { return nil }
        var previous = samples[0]
        for frame in samples.dropFirst() {
            guard let b = frame.ball,let a = previous.ball,frame.time-previous.time <= 0.07 else { return nil }
            let fraction = (frame.time-previous.time)/(last.time-hit.time)
            let dx = (b.x-a.x-(end.x-hit.point.x)*fraction)*aspect
            let dy = b.y-a.y-(end.y-hit.point.y)*fraction
            if hypot(dx,dy) > max(0.018,0.26*hypot((end.x-hit.point.x)*aspect,end.y-hit.point.y)) { return nil }
            previous = frame
        }
        return court.projectedSpeed(from:hit.point,to:end,dt:last.time-hit.time,foot:p.foot,aspect:aspect)
    }
}
