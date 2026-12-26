import AVFoundation
import Vision
import CoreML
import Accelerate
import CoreImage

struct RacketPlayer:Codable {
    var id:Int
    var tone:Double?
    let foot,hip:CGPoint
    let hand:CGPoint?
    let shoulder:CGPoint
    let height:Double
    let left:CGPoint?
    var side:String { "球员 \(id)" }
    init?(_ person:VNHumanBodyPoseObservation,rect:CGRect = CGRect(x:0,y:0,width:1,height:1)) {
        guard let pts = try? person.recognizedPoints(.all) else { return nil }
        func point(_ key:VNHumanBodyPoseObservation.JointName)->CGPoint? {
            guard let p = pts[key], p.confidence >= 0.29 else { return nil }
            return CGPoint(x:rect.minX+p.location.x*rect.width,y:rect.minY+(1-p.location.y)*rect.height)
        }
        guard let root = point(.root), let neck = point(.neck),root.y-neck.y>0.038 else { return nil }
        id = 0
        hip = root
        shoulder = neck
        height = root.y-neck.y
        hand = point(.rightWrist)
        left = point(.leftWrist)
        let feet = [point(.leftAnkle),point(.rightAnkle)].compactMap{$0}
        if feet.isEmpty { foot = CGPoint(x:root.x,y:root.y+height*1.45) }
        else { foot = CGPoint(x:feet.map(\.x).reduce(0,+)/Double(feet.count),y:feet.map(\.y).max()!) }
    }
}

struct RallyFrame:Codable {
    let time:Double
    let ball:CGPoint?
    let players:[RacketPlayer]
}

struct ShuttleScan {
    let model:MLModel
    private let context = CIContext(options:[.cacheIntermediates:false])
    private let color = CGColorSpaceCreateDeviceRGB()
    private let size = CGSize(width:512,height:288)
    private let n = 512*288
    private let tensor:MLMultiArray
    init(modelURL:URL) throws {
        let config = MLModelConfiguration()
        config.computeUnits = .all
        model = try MLModel(contentsOf:modelURL,configuration:config)
        tensor = try MLMultiArray(shape:[1,27,288,512],dataType:.float32)
    }
    private func rgba(_ image:CIImage)->[UInt8] {
        let rect = image.extent
        let resized = image.transformed(by:CGAffineTransform(translationX:-rect.minX,y:-rect.minY))
            .transformed(by:CGAffineTransform(scaleX:size.width/rect.width,y:size.height/rect.height))
        var pixels = [UInt8](repeating:0,count:n*4)
        context.render(resized,toBitmap:&pixels,rowBytes:512*4,bounds:CGRect(origin:.zero,size:size),format:.RGBA8,colorSpace:color)
        return pixels
    }
    private func pack(_ pixels:[UInt8],slot:Int) {
        let dst = tensor.dataPointer.assumingMemoryBound(to:Float.self).advanced(by:slot*3*n)
        pixels.withUnsafeBufferPointer { bytes in
            for c in 0..<3 {
                vDSP_vfltu8(bytes.baseAddress!+c,4,dst+c*n,1,vDSP_Length(n))
            }
        }
        var factor:Float = 1/255
        vDSP_vsmul(dst,1,&factor,dst,1,vDSP_Length(3*n))
    }
    private func decode(_ count:Int) throws -> [CGPoint?] {
        let input = try MLDictionaryFeatureProvider(dictionary:["frames":tensor])
        let output = try model.prediction(from:input)
        guard let result = output.featureValue(for:"heatmaps")?.multiArrayValue,result.dataType == .float32 else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let ptr = result.dataPointer.assumingMemoryBound(to:Float.self)
        return (0..<count).map { slot -> CGPoint? in
            let map = ptr+slot*result.strides[1].intValue
            var peak:Float = 0
            var index:vDSP_Length = 0
            vDSP_maxvi(map,1,&peak,&index,vDSP_Length(n))
            guard peak >= 0.5 else { return nil }
            let x = Int(index)%512,y = Int(index)/512
            var sx = 0.0,sy = 0.0,mass = 0.0
            for j in max(0,y-6)...min(287,y+6) {
                for i in max(0,x-6)...min(511,x+6) {
                    let w = Double(map[j*512+i])
                    if w >= 0.5 { sx += Double(i)*w; sy += Double(j)*w; mass += w }
                }
            }
            guard mass > 0 else { return nil }
            return CGPoint(x:(sx/mass+0.5)/512,y:(sy/mass+0.5)/288)
        }
    }
    private func prepare(_ asset:AVAsset,duration:Double) async throws -> CourtMap? {
        let gen = AVAssetImageGenerator(asset:asset)
        gen.appliesPreferredTrackTransform = true
        gen.maximumSize = size
        var samples = [[UInt8]]()
        for i in 0..<9 {
            try Task.checkCancellation()
            let time = CMTime(seconds:min(duration,60)*(Double(i)+0.5)/9,preferredTimescale:600)
            if let frame = try? await gen.image(at:time) { samples.append(rgba(CIImage(cgImage:frame.image))) }
        }
        guard !samples.isEmpty else { throw CocoaError(.fileReadCorruptFile) }
        var bg = samples[0]
        var values = [UInt8](repeating:0,count:samples.count)
        for i in bg.indices {
            for j in samples.indices { values[j] = samples[j][i] }
            values.sort()
            bg[i] = values[values.count/2]
        }
        pack(bg,slot:0)
        return CourtMap.detect(bg)
    }
    func read(url:URL,progress:@escaping @Sendable (Double)->Void) async throws -> MatchFilm {
        let asset = AVURLAsset(url:url)
        let duration = try await asset.load(.duration).seconds
        guard let video = try await asset.loadTracks(withMediaType:.video).first else { throw CocoaError(.fileReadCorruptFile) }
        let transform = try await video.load(.preferredTransform)
        let court = try await prepare(asset,duration:duration)
        let reader = try AVAssetReader(asset:asset)
        let out = AVAssetReaderTrackOutput(track:video,outputSettings:[kCVPixelBufferPixelFormatTypeKey as String:kCVPixelFormatType_420YpCbCr8BiPlanarFullRange])
        out.alwaysCopiesSampleData = false
        guard reader.canAdd(out) else { throw CocoaError(.fileReadCorruptFile) }
        reader.add(out)
        guard reader.startReading() else { throw reader.error ?? CocoaError(.fileReadCorruptFile) }
        var frames = [RallyFrame](),batch = [(Double,CIImage,[UInt8])]()
        var tracker = PeopleTracker()
        let detector = VNDetectHumanBodyPoseRequest()
        var last = [UInt8]()
        func pose(_ rotated:CIImage,_ last:[UInt8])->[RacketPlayer] {
            let scale = min(1,800/max(rotated.extent.width,rotated.extent.height))
            let view = rotated.transformed(by:CGAffineTransform(translationX:-rotated.extent.minX,y:-rotated.extent.minY))
                .transformed(by:CGAffineTransform(scaleX:scale,y:scale))
            var people = [RacketPlayer]()
            if let image = context.createCGImage(view,from:view.extent) {
                let request = VNImageRequestHandler(cgImage:image,options:[:])
                if (try? request.perform([detector])) != nil {
                    people = (detector.results ?? []).compactMap { RacketPlayer($0) }
                }
            }
            if let map = court,people.filter({ person in
                guard let pos = map.floor(person.foot) else { return false }
                return (0...6.1).contains(pos.x) && (0...6.7).contains(pos.y)
            }).count < 2 {
                let top = map.corners[0].y
                let far = CGRect(x:max(0,map.corners[0].x-0.12),y:max(0,top-0.30),
                                 width:min(1,map.corners[1].x-map.corners[0].x+0.24),height:0.52)
                    .intersection(CGRect(x:0,y:0,width:1,height:1))
                let crop = CGRect(x:far.minX*view.extent.width,y:(1-far.maxY)*view.extent.height,
                                  width:far.width*view.extent.width,height:far.height*view.extent.height)
                if let image = context.createCGImage(view,from:crop),
                   (try? VNImageRequestHandler(cgImage:image,options:[:]).perform([detector])) != nil {
                    for candidate in (detector.results ?? []).compactMap({ RacketPlayer($0,rect:far) }) {
                        guard let q = map.floor(candidate.foot),(-1...7.1).contains(q.x),(-2...7).contains(q.y),
                              !people.contains(where:{ hypot($0.hip.x-candidate.hip.x,$0.hip.y-candidate.hip.y)<0.055 })
                        else { continue }
                        people.append(candidate)
                    }
                }
            }
            for i in people.indices {
                let p = people[i]
                let x = Int((p.shoulder.x+p.hip.x)*256), y = Int((p.shoulder.y+p.hip.y)*144)
                guard x>=3,x<509,y>=4,y<284 else { continue }
                var luma = 0
                for row in (y-3)...(y+3) {
                    for column in (x-2)...(x+2) {
                        let j = (row*512+column)*4
                        luma += Int(last[j])+Int(last[j+1])+Int(last[j+2])
                    }
                }
                people[i].tone = Double(luma)/(35*3*255)
            }
            return people
        }
        var lastProgress = -1
        func emit() throws {
            let balls = try decode(batch.count)
            for (i,f) in batch.enumerated() {
                try Task.checkCancellation()
                // Keep every possible contact and both adjacent frames. During
                // gaps in shuttle tracking sample the players less frequently.
                let near = balls[max(0,i-1)...min(i+1,balls.count-1)].contains { $0 != nil }
                let detect = near || i == 0 || i == batch.count-1 || i%3 == 0
                let people = detect ? autoreleasepool { tracker.assign(pose(f.1,f.2),at:f.0) } : []
                frames.append(RallyFrame(time:f.0,ball:balls[i],players:people))
            }
            let amount = min(1,(batch.last?.0 ?? 0)/duration)
            if Int(amount*100) != lastProgress {
                lastProgress = Int(amount*100)
                progress(amount)
            }
            batch.removeAll(keepingCapacity:true)
        }
        while let sample = out.copyNextSampleBuffer() {
            try Task.checkCancellation()
            try autoreleasepool {
                guard let pixel = CMSampleBufferGetImageBuffer(sample) else { return }
                let time = CMSampleBufferGetPresentationTimeStamp(sample).seconds
                let raw = CIImage(cvPixelBuffer:pixel)
                // Track transforms are expressed with a top-left origin.
                let rotated = raw.transformed(by:CGAffineTransform(a:transform.a,b:-transform.b,c:-transform.c,d:transform.d,tx:0,ty:0))
                last = rgba(rotated)
                pack(last,slot:batch.count+1)
                batch.append((time,rotated,last))
                if batch.count == 8 { try emit() }
            }
        }
        guard reader.status == .completed else { throw reader.error ?? CocoaError(.fileReadCorruptFile) }
        if !batch.isEmpty {
            for i in batch.count..<8 { pack(last,slot:i+1) }
            try emit()
        }
        return MatchFilm(frames:frames,court:court)
    }
}

private struct PeopleTracker {
    private var recent = [Int:(Double,RacketPlayer)]()
    private var next = 1
    mutating func assign(_ players:[RacketPlayer],at t:Double)->[RacketPlayer] {
        recent = recent.filter { t-$0.value.0 < 0.45 }
        var output = players
        var pairs = [(Int,Int,Double)]()
        for (i,p) in output.enumerated() {
            for (id,(last,q)) in recent {
                let dist = hypot((p.hip.x-q.hip.x)*1.6,p.hip.y-q.hip.y)
                let ratio = abs(log(p.height/q.height))
                if dist < p.height*0.8+(t-last)*0.7 && ratio < 0.65 {
                    pairs.append((i,id,dist+ratio*0.1))
                }
            }
        }
        var used = Set<Int>()
        for (i,id,_) in pairs.sorted(by:{ $0.2<$1.2 }) where output[i].id == 0 && !used.contains(id) {
            output[i].id = id
            used.insert(id)
        }
        for i in output.indices {
            if output[i].id == 0 { output[i].id = next; next += 1 }
            recent[output[i].id] = (t,output[i])
        }
        return output
    }
}

enum RallyCut {
    static func render(source:URL,range:ClosedRange<Double>,to url:URL) async throws {
        let asset = AVURLAsset(url:source)
        guard let session = AVAssetExportSession(asset:asset,presetName:AVAssetExportPresetHighestQuality),
              range.upperBound>range.lowerBound else { throw CocoaError(.fileWriteUnknown) }
        session.timeRange = CMTimeRange(start:CMTime(seconds:range.lowerBound,preferredTimescale:60000),
                                        end:CMTime(seconds:range.upperBound,preferredTimescale:60000))
        session.outputFileType = .mov
        session.outputURL = url
        await session.export()
        guard session.status == .completed else { throw session.error ?? CocoaError(.fileWriteUnknown) }
    }
}

// Estimate projected racket-head displacement independently of shuttle speed.
// Only decode grayscale working images around potential contacts.
enum HeadScan {
    struct Shot {
        let time:Double
        let pixels:[UInt8]
    }
    static func estimate(_ frames:[Shot],index:Int,hit:RallyHit,film:MatchFilm,width:Int,height:Int)->Int? {
        guard frames.count == 5,index>=2,index+2<film.frames.count,width>0,height>0,
              frames.allSatisfy({ $0.pixels.count == width*height }),let player = hit.player,let court = film.court else { return nil }
        let aspect = Double(width)/Double(height)
        guard let scale = court.imageScale(foot:player.foot,aspect:aspect) else { return nil }
        let radius = 0.57*Double(height)/scale
        guard radius >= 12 else { return nil }
        func px(_ p:CGPoint)->SIMD2<Double> { SIMD2(p.x*Double(width),p.y*Double(height)) }
        let contact = px(hit.point)
        guard let at = film.frames[index].players.first(where:{$0.id == player.id}) else { return nil }
        let hands = [at.hand,at.left]
        guard let hand = hands.indices.filter({hands[$0] != nil}).min(by:{
            simd_distance(px(hands[$0]!),contact)<simd_distance(px(hands[$1]!),contact)
        }),let grip = hands[hand] else { return nil }
        let reach = simd_distance(px(grip),contact)/radius
        guard (0.44...1.5).contains(reach) else { return nil }
        func locate(_ k:Int)->SIMD2<Double>? {
            let f = film.frames[index+k-2]
            guard let p = f.players.first(where:{$0.id == player.id}),
                  let wrist = hand == 0 ? p.hand : p.left else { return nil }
            let base = px(wrist),arm = base-px(p.shoulder)
            guard simd_length(arm)>radius*0.38 else { return nil }
            let before = frames[k-1].pixels,now = frames[k].pixels,after = frames[k+1].pixels
            var best = 0.0,center:SIMD2<Double>?
            var candidates = [(Double,SIMD2<Double>)]()
            // Look for a moving shaft and rim along a common direction from
            // the wrist. Static court lines and isolated shuttle pixels don't count.
            for n in 0..<72 {
                let theta = Double(n)*Double.pi/36
                let dir = SIMD2(cos(theta),sin(theta))
                if simd_dot(dir,arm) < -0.42*simd_length(arm) { continue }
                let normal = SIMD2(-dir.y,dir.x)
                for fraction in [0.65,0.85,1.05,1.25] {
                    let length = radius*fraction
                    let head = base+dir*length
                    if k == 2 && simd_distance(head,contact)>radius*0.47 { continue }
                    if let ball = f.ball,k != 2,simd_distance(head,px(ball)) < radius*0.2 { continue }
                    func motion(_ along:Double,_ across:Double)->Double {
                        let q = base + dir*(along*length) + normal*(across*radius)
                        let x = Int(q.x.rounded()),y = Int(q.y.rounded())
                        guard x>=0,y>=0,x<width,y<height else { return 0 }
                        if let ball = f.ball,simd_distance(px(ball),q) < radius*0.13 { return 0 }
                        let j = y*width+x
                        let a = Int(now[j])-Int(before[j]),b = Int(now[j])-Int(after[j])
                        return a*b>0 ? Double(min(60,abs(a),abs(b))) : 0
                    }
                    var shaft = 0.0,rim = 0.0,support = 0
                    for step in 0..<7 {
                        let u = 0.34+Double(step)*0.064
                        let line = max(motion(u,-0.04),motion(u,0),motion(u,0.04))
                        shaft += line
                        if line>6 { support += 1 }
                    }
                    guard support>=3 else { continue }
                    var rimSupport = 0
                    for step in 0..<12 {
                        let angle = Double(step)*Double.pi/6
                        let edge = motion(1+0.22*cos(angle),0.17*sin(angle))
                        rim += edge
                        if edge>6 { rimSupport += 1 }
                    }
                    guard rimSupport>=3 else { continue }
                    let score = (shaft/7+rim/12)/(1+abs(1-fraction)*0.5)
                    candidates.append((score,head))
                    if score>best { best = score; center = head }
                }
            }
            guard best>13,let center,!candidates.contains(where:{$0.0>best*0.90 && simd_distance($0.1,center)>radius*0.65}) else { return nil }
            return center
        }
        let observed = locate(2)
        // Contact constrains the head location if motion blur obscures the rim.
        // Require moving pixels around the impact, excluding the shuttle itself.
        if observed == nil {
            var support = 0
            for n in 0..<36 {
                let theta = Double(n)*Double.pi/18
                let x = Int(contact.x+cos(theta)*0.23*radius)
                let y = Int(contact.y+sin(theta)*0.23*radius)
                guard x>=0,y>=0,x<width,y<height else { continue }
                let j = y*width+x
                let v = Int(frames[2].pixels[j])
                let a = v-Int(frames[1].pixels[j]),b = v-Int(frames[3].pixels[j])
                if a*b>0 && min(abs(a),abs(b))>=7 { support += 1 }
            }
            guard support >= 5,reach>0.58,reach<1.32 else { return nil }
        }
        let middle = observed ?? contact
        let prior = locate(1),next = locate(3)
        if let prior,let next,simd_dot(middle-prior,next-middle)<0 { return nil }
        guard prior != nil || next != nil else { return nil }
        let a = prior ?? middle,b = next ?? middle
        let dt = frames[next == nil ? 2:3].time-frames[prior == nil ? 2:1].time
        guard dt>0,dt<=0.10 else { return nil }
        let speed = simd_distance(a,b)*scale/Double(height)*3.6/dt
        return (3...250).contains(speed) ? Int(speed.rounded()) : nil
    }
    static func scan(_ url:URL,film:MatchFilm,hits:[RallyHit],update:([String:Int])->Void) async throws -> [String:Int] {
        var targets = [Int:RallyHit]()
        for h in hits where h.player != nil {
            let i = film.index(h.time)
            if i>=2 && i+2<film.frames.count { targets[i] = h }
        }
        guard let first = targets.keys.min(),let last = targets.keys.max() else { return [:] }
        let asset = AVURLAsset(url:url)
        guard let video = try await asset.loadTracks(withMediaType:.video).first else { throw CocoaError(.fileReadCorruptFile) }
        let transform = try await video.load(.preferredTransform)
        let size = try await video.load(.naturalSize).applying(transform)
        let ratio = min(1,1280/max(abs(size.width),abs(size.height)))
        let w = Int((abs(size.width)*ratio).rounded()),h = Int((abs(size.height)*ratio).rounded())
        guard w>0,h>0 else { throw CocoaError(.fileReadCorruptFile) }
        let context = CIContext(options:[.cacheIntermediates:false])
        let reader = try AVAssetReader(asset:asset)
        let start = max(0,film.frames[first-2].time-0.1)
        let end = film.frames[last+2].time+0.1
        reader.timeRange = CMTimeRange(start:CMTime(seconds:start,preferredTimescale:60000),end:CMTime(seconds:end,preferredTimescale:60000))
        let output = AVAssetReaderTrackOutput(track:video,outputSettings:[kCVPixelBufferPixelFormatTypeKey as String:kCVPixelFormatType_420YpCbCr8BiPlanarFullRange])
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { throw CocoaError(.fileReadCorruptFile) }
        reader.add(output)
        guard reader.startReading() else { throw CocoaError(.fileReadCorruptFile) }
        let needed = Set(targets.keys.flatMap { Array(($0-2)...($0+2)) })
        var buffer = [Int:Shot](),result = [String:Int]()
        while let sample = output.copyNextSampleBuffer() {
            try Task.checkCancellation()
            autoreleasepool {
                let t = CMSampleBufferGetPresentationTimeStamp(sample).seconds
                let i = film.index(t+0.0001)
                guard needed.contains(i),abs(film.frames[i].time-t)<0.001,let pixel = CMSampleBufferGetImageBuffer(sample) else { return }
                let image = CIImage(cvPixelBuffer:pixel).transformed(by:CGAffineTransform(a:transform.a,b:-transform.b,c:-transform.c,d:transform.d,tx:0,ty:0))
                let view = image.transformed(by:CGAffineTransform(translationX:-image.extent.minX,y:-image.extent.minY)).transformed(by:CGAffineTransform(scaleX:Double(w)/image.extent.width,y:Double(h)/image.extent.height))
                var bytes = [UInt8](repeating:0,count:w*h)
                context.render(view,toBitmap:&bytes,rowBytes:w,bounds:CGRect(x:0,y:0,width:w,height:h),format:.L8,colorSpace:CGColorSpaceCreateDeviceGray())
                buffer = buffer.filter { $0.key >= i-4 }
                buffer[i] = Shot(time:t,pixels:bytes)
                guard let hit = targets[i-2] else { return }
                let frames = (i-4...i).compactMap { buffer[$0] }
                if let value = estimate(frames,index:i-2,hit:hit,film:film,width:w,height:h) {
                    result[String(hit.time)] = value
                    update(result)
                }
            }
        }
        guard reader.status == .completed else { throw reader.error ?? CocoaError(.fileReadCorruptFile) }
        return result
    }
}
