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
        var frames = [RallyFrame](),batch = [(Double,[RacketPlayer])]()
        var tracker = PeopleTracker()
        let detector = VNDetectHumanBodyPoseRequest()
        var last = [UInt8]()
        func emit() throws {
            let balls = try decode(batch.count)
            for (i,f) in batch.enumerated() {
                frames.append(RallyFrame(time:f.0,ball:balls[i],players:f.1))
            }
            progress(min(1,(batch.last?.0 ?? 0)/duration))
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
                if let map = court {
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
                last = rgba(rotated)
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
                pack(last,slot:batch.count+1)
                batch.append((time,tracker.assign(people,at:time)))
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
