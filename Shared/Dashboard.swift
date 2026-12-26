import SwiftUI

enum RallyPalette {
    static let blue = Color(red:0.145,green:0.388,blue:0.922)
    static let lightBlue = Color(red:0.42,green:0.72,blue:1)
    static let navy = Color(red:0.059,green:0.09,blue:0.165)
    static let watchCard = Color(red:0.062,green:0.117,blue:0.212)
    static let red = Color(red:1,green:0.255,blue:0.424)
}

struct Dashboard: View {
    let stats: CourtStats
    var compact = false
    var showGoal = true
    private var muted: Color { compact ? .white.opacity(0.76) : Color(red:0.25,green:0.36,blue:0.44) }
    private var primary: Color { compact ? .white : RallyPalette.navy }
    private var surface: Color { compact ? RallyPalette.watchCard : .white }
    private var duration: String {
        let s = Int(stats.duration)
        return s < 60 ? "\(s) 秒" : "\(s/3600) 小时 \(s/60%60) 分"
    }
    private func number(_ value: Double?) -> String { value.map { String(Int($0.rounded())) } ?? "—" }
    private func count(_ value: Int) -> String { stats.swings == nil ? "—" : String(value) }
    private var progress: some View {
        let arc = Circle().trim(from:0,to:0.76)
        let style = StrokeStyle(lineWidth:compact ? 7 : 14,lineCap:.round)
        return ZStack {
            arc.stroke(muted.opacity(0.13),style:style)
            Circle().trim(from:0,to:0.76 * min(1,stats.duration/CourtStats.goal))
                .stroke(AngularGradient(colors:[RallyPalette.lightBlue,RallyPalette.blue,.indigo],center:.center,startAngle:.zero,endAngle:.degrees(274)),style:style)
                .opacity(stats.duration > 0 ? 1 : 0)
        }.rotationEffect(.degrees(133.2))
        .frame(width:compact ? 118 : 166,height:compact ? 118 : 166)
        .overlay {
            VStack(spacing:compact ? 2 : 6) {
                Image(systemName:stats.percent >= 100 ? "medal.fill" : "figure.badminton")
                    .font(compact ? .body : .title).foregroundStyle(RallyPalette.blue)
                Text("\(stats.percent)%").font(.system(size:compact ? 29 : 42,weight:.bold,design:.rounded))
                    .foregroundStyle(primary).monospacedDigit()
                Text(duration).font(compact ? .caption2 : .headline).foregroundStyle(muted)
            }.lineLimit(1).minimumScaleFactor(0.7).padding(.horizontal,compact ? 9 : 16)
        }
    }
    var body: some View {
        VStack(spacing:compact ? 6 : 13) {
            if showGoal {
                VStack(spacing:0) {
                    progress
                    Text("每日目标 60 分钟").font(.caption).foregroundStyle(muted).padding(.top,-12)
                }.padding(.vertical,16).frame(maxWidth:.infinity)
                    .background(surface,in:RoundedRectangle(cornerRadius:17))
            }
            HStack(spacing:0) {
                heart("平均心率",stats.mean)
                heart("最高心率",stats.peak)
                heart("最低心率",stats.low)
            }.padding(.vertical,compact ? 7 : 14).background(surface,in:RoundedRectangle(cornerRadius:compact ? 12 : 17))
            LazyVGrid(columns:Array(repeating:GridItem(.flexible(),spacing:compact ? 5 : 11),count:2),spacing:compact ? 5 : 11) {
                tile("杀球","figure.badminton",compact ? RallyPalette.lightBlue : RallyPalette.blue,count(stats.smash))
                tile("卡路里","flame.fill",.orange,number(stats.kcal),"千卡")
                tile("挥拍","tennis.racket",.blue,count(stats.swings ?? 0))
                tile("最大拍速","bolt.fill",.indigo,number(stats.fastest),"km/h")
                tile("杀球峰值","bolt.circle.fill",.pink,number(stats.fastestSmash),"km/h")
                tile("杀球均速","speedometer",.blue,number(stats.averageSmashSpeed),"km/h")
                tile("高远球","arrow.up.forward",.cyan,count(stats.clear))
                tile("最大连拍","infinity",.pink,count(stats.longest))
                tile("正手","arrow.turn.up.right",.blue,count(stats.forehand))
                tile("反手","arrow.turn.up.left",.orange,count((stats.swings ?? 0)-stats.forehand))
                tile("上手球","arrow.up",.blue,count(stats.high))
                tile("下手球","arrow.down",.green,count((stats.swings ?? 0)-stats.high))
            }
            if stats.partialMotion {
                Text(stats.swings == nil ? "暂无动作采样" : "部分场次缺少动作采样").foregroundStyle(.orange).font(.caption)
            }
            Text(compact ? "估算拍速 · 非球速" : "杀球峰值和均速均为估算拍速，不代表羽毛球飞行速度。心率单位为次/分。")
                .font(.caption).foregroundStyle(muted)
        }
    }
    private func heart(_ title: String, _ value: Double?) -> some View {
        VStack(spacing:4) {
            Text(title).font(.system(size:compact ? 10 : 13)).foregroundStyle(muted)
            Text(number(value)).font(.system(size:compact ? 17 : 24,weight:.bold,design:.rounded)).foregroundStyle(compact ? Color.pink : Color(red:0.81,green:0.17,blue:0.34))
        }.lineLimit(1).minimumScaleFactor(0.65).frame(maxWidth:.infinity).accessibilityElement(children:.combine)
    }
    private func tile(_ label: String, _ icon: String, _ color: Color, _ value: String, _ unit: String = "次") -> some View {
        VStack(alignment:.leading,spacing:compact ? 4 : 7) {
            HStack(spacing:compact ? 3 : 8) {
                Image(systemName:icon).font(.system(size:compact ? 10 : 15,weight:.semibold))
                    .foregroundStyle(color)
                    .frame(width:compact ? 14 : 32,height:compact ? 14 : 32)
                    .background(color.opacity(0.12),in:RoundedRectangle(cornerRadius:compact ? 5 : 10))
                Text(label).font(.system(size:compact ? 11 : 15,weight:.medium)).foregroundStyle(muted)
            }
            HStack(alignment:.firstTextBaseline,spacing:3) {
                Text(value).font(.system(size:compact ? 19 : 26,weight:.semibold,design:.rounded)).foregroundStyle(primary)
                Text(unit).font(.system(size:compact ? 10 : 14)).foregroundStyle(muted)
            }
        }.lineLimit(1).minimumScaleFactor(0.6).padding(compact ? 6 : 14)
            .frame(maxWidth:.infinity,alignment:.leading)
            .background(surface,in:RoundedRectangle(cornerRadius:compact ? 12 : 17))
            .accessibilityElement(children:.combine)
    }
}
