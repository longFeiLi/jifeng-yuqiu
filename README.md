# 疾风羽球 · Jifeng Yuqiu

[![Build](https://github.com/longFeiLi/jifeng-yuqiu/actions/workflows/build.yml/badge.svg)](https://github.com/longFeiLi/jifeng-yuqiu/actions/workflows/build.yml)

用 Apple Watch 记录一场羽毛球训练，在 iPhone 上回看每次挥拍附近的心率和活动能量。SwiftUI、Swift Charts、HealthKit、Core Motion 和 WatchConnectivity 实现，无需注册或自建服务器。

**开发预览版** · 需要自行签名安装。动作识别采用实验性规则，尚未用真实比赛标注数据验证。请勿把估算拍速或击球分类当作专业测量结果。

## 两端入口

- [iPhone 应用与报表](iPhone/README.md) · 手机端接收、查看及核对运动数据
- [Apple Watch 采集与安装测试](AppleWatch/README.md) · 手表端录制、识别及重传
- [Shared](Shared) · 两端共用的数据模型、统计面板、本地文件和传输逻辑

请从根目录的 Rally.xcodeproj 打开完整工程。项目源码采用 [MIT 许可](LICENSE)。随包附带的 Apache ECharts 6.1.0 保留[原许可](iPhone/Charts/LICENSE)和[声明](iPhone/Charts/NOTICE)。

## 怎样记录一场球

1. 把手表戴在持拍手上，确认系统中佩戴手腕及数码表冠方向正确。打开手表端开关，首次使用时授权健康和运动数据，等计时开始。
2. 训练时可查看时长、心率、活动能量、估计挥拍和杀球数。关闭开关后结束本场。每次开关对应一条按时间排列的记录，无需手动填场次。
3. 手表保存本地档案并尝试写入 Apple 健康。iPhone 接收文件后可离线查看报表。若手机不在身边，恢复连接后可在手表上重传，重复接收按场次 ID 覆盖。
4. 手机端可选填场地备注，并按场地或日期查找记录。场地是整场标签，不采集 GPS。换场需要分开记录时，关闭再重新开启。

## 今日数据

iPhone 首页显示已接收的当日运动，可切换到运动记录。Apple Watch 可在今日和本场之间切换，结束后可查看上一场。手表录制中的数据会计入手表今日面板，手机在运动结束并收到文件后更新。

两端均显示目标进度、时长、平均/最高/最低心率及十二项数据卡。每日以 60 分钟为目标，3 小时 9 分钟对应 315%。按本地自然日累计时长和活动千卡，跨午夜的场次分日统计，单场记录保持完整。最大连拍不会跨场累计。缺少采样时用「—」标记。

## 报表怎么读

从开场时间分段。例如 19:20 开始、22:29 结束，会得到 19:20–20:20、20:20–21:20、21:20–22:20 和最后 9 分钟。跨午夜不会自动断开。点击全场或某一小时，下面的指标和图表一起切换。

| 视图 | 可查看内容 |
| --- | --- |
| 全场与每小时 | 时长、心率均值和范围、活动千卡、挥拍和杀球、正反手、上手下手、最长连拍、平均和最高估算拍速 |
| 心率趋势 | 离线 ECharts 联动展示时段平均心率、挥拍、杀球和活动千卡 |
| 1 / 5 / 15 分钟 | 选择时段，查看平均心率、能量、动作分布，可只看杀球 |
| 逐拍明细 | 动作时刻、分类、估算拍速、最近心率及实际采样时间、从开场累计的活动千卡 |

- 心率是样本算术均值。每拍仅匹配前后 10 秒内最近的心率，缺少数据时显示「—」。时间相近不代表该动作引起了心率变化。
- 优先读取本次训练关联的健康样本，缺失时使用实时回调记录。跨时间段的能量按重叠时长分摊，累计值不能解释为单拍热量。显示值四舍五入。
- 从 1.0.1 起请求 100 Hz 手腕运动采样，实际频率由设备决定。挥拍判定需至少两帧满足加速度和角速度条件，跨度至少 15 毫秒。以通过门限的角速度峰值为中心，在前后各 40 毫秒的连续旋转中寻找最高实测角速度，不跨越超过 30 毫秒的采样间断。相邻峰值有 0.36 秒去重间隔，3 秒内连续挥拍计为连拍。甩手、空挥和走动都可能误判，连拍不能代表双方实际回合数。
- 根据佩戴方向、旋转方向及重力方向上的加速度估算正反手、上手下手和杀球。新记录另存门限内和邻域内的角速度峰值（rad/s）。最大拍速统计所有挥拍，杀球峰值和均速只统计识别为杀球的挥拍。旧记录沿用原拍速。腕部角速度乘以假设的 0.60 米有效半径换算为 km/h，未测量球速。握拍、手腕姿态、球拍长度和传感器量程都会影响结果。强烈向上加速的挥拍会标记为疑似高远球，可能与挑球混淆，手表无法直接观测羽毛球轨迹。

## 数据与隐私

两端的应用档案放在各自 Application Support/RallyLocal 目录，标记为排除备份。手机端场地备注独立保存，重传不会覆盖备注。手表在有数据回调时约每分钟暂存一次。意外退出后可尝试保留最近暂存点之前的数据，无法恢复未采样部分。卸载两端应用可能永久丢失本地档案。

只在手表端发起 [HealthKit 运动会话](https://developer.apple.com/documentation/healthkit/running-workout-sessions)，不导入过去的运动。正常结束时调用 finishWorkout 保存羽毛球训练。手机接收报表，不重复写入健康。动作明细和场地备注只在应用内使用。Apple 健康中的副本受用户的[系统健康同步设置](https://support.apple.com/en-mide/guide/iphone/iph11f1eb698/27/ios/27)管理。应用没有向开发者发送数据的服务。请勿将真实健康数据、设备日志、签名或证书提交到公开仓库。

## 开发与安装

最低目标为 iOS 17、watchOS 10。使用支持实际设备系统版本的完整 Xcode，安装 iOS 和 watchOS 平台组件。

1. 克隆仓库，打开 Rally.xcodeproj。在项目 Build Settings 中把 RALLY_ID 改成自己的唯一标识，保留手表标识的 .watchkitapp 后缀。
2. 在 RallyTarget 和 RallyWatchTarget 的 Signing & Capabilities 中选择同一开发团队，使用自动签名。确认手表目标启用 HealthKit 和 Background Modes → Workout processing。
3. 连接 iPhone 和已配对的 Apple Watch，按 Xcode 提示信任设备并开启开发者模式。[Apple 真机运行指南](https://developer.apple.com/documentation/xcode/running-your-app-on-simulated-or-physical-devices)
4. 先将 RallyTarget 运行到 iPhone 并打开应用，再将 RallyWatchTarget 运行到手表。首次使用先进行短测。

### 在 Mac 上看合成数据

在项目目录运行以下命令。点击生成 3 小时 9 分钟示例，或打开模拟开关，1 秒对应 1 分钟。示例退出后清空，不读写 Apple 健康。

```sh
mkdir -p build/JifengDemo.app/Contents/MacOS build/JifengDemo.app/Contents/Resources
cp -R iPhone/Charts iPhone/Rotation build/JifengDemo.app/Contents/Resources/
cp iPhone/Assets.xcassets/*.imageset/*.png build/JifengDemo.app/Contents/Resources/
swiftc Shared/Model.swift Shared/Dashboard.swift Shared/Archive.swift iPhone/Phone.swift iPhone/Rotation.swift -o build/JifengDemo.app/Contents/MacOS/JifengDemo
build/JifengDemo.app/Contents/MacOS/JifengDemo
```

### 测试与真机检查

```sh
swiftc Shared/Model.swift Shared/Archive.swift Tests/main.swift -o /tmp/JifengTests
/tmp/JifengTests
```

合成测试覆盖小时边界、能量分摊、心率匹配、动作峰值去重、三小时统计和编码解码。GitHub Actions 执行无签名构建。真机待验证项目包括熄屏采样、三小时续航、离线重传、健康记录唯一性，以及与人工计数对照的动作准确率。
