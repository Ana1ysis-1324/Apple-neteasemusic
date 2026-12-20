# 音乐（Flutter 版）

以 Apple Music 的界面风格为壳，登录网易云音乐账号，收听网易云音乐歌曲、同步歌单的跨平台 Flutter 应用。当前已构建并签名 **Android 安装包（APK）**，工程同时保留了 iOS / Web / Linux 平台目录，方便后续跨平台扩展。

> 面向个人学习与交流使用，音乐数据与账号登录来自网易云音乐官方网页接口，请支持正版音乐。

- 仓库地址：<https://github.com/Ana1ysis-1324/Apple-neteasemusic>
- 实现思路：[`docs/IMPLEMENTATION.md`](docs/IMPLEMENTATION.md)（架构、加密协议、登录演进、播放器、歌词实现、构建踩坑）
- 最新发布：[Releases](https://github.com/Ana1ysis-1324/Apple-neteasemusic/releases)（可直接下载 `apple_music_netease-v1.0.8.apk`）

## 一、已实现功能

- **登录**：仅保留「网页登录」——在 App 内置浏览器中打开网易云官方登录页，使用手机号验证码 / 密码 / 扫码在官方页面完成登录，登录后自动读取 Cookie 并同步账号，登录态自动持久化。扫码接口、手机号接口等第三方直连方式容易被账号级风控（8821）拦截，因此不再提供。
- **首页**：「现在就听」标题栏、每日推荐渐变卡片（登录后解锁）、推荐歌单网格、新歌速递，支持下拉刷新。
- **搜索**：单曲 / 歌单两个标签页，搜索历史本地保存，防止并发触发风控。
- **排行榜**：官方榜单列表（云音乐飙升榜、新歌榜、热歌榜等），可进入榜单详情播放。
- **歌单 / 专辑**：封面、创建者、标签、简介、歌曲列表，支持播放与随机播放。
- **资料库**：账号资料、我的歌单、每日推荐歌曲。
- **播放器**：底部迷你播放条（实时进度）、全屏播放页（专辑封面取色感的动态模糊背景 + 暗角渐变）；播放页参考 MeiloX / Apple Music 的 iOS 26 风格，分为**封面 / 歌词 / 播放队列**三页，页间通过底部工具栏切换；细长圆角进度条（拖动时加粗）、左侧已播 / 右侧剩余时间、居中音质胶囊（标准 / 较高 / 高品质 / 无损 / Hi-Res 等，随实际播放音质变化）、自绘双三角上一首 / 下一首与双竖条暂停按钮、底部歌词气泡 / 随机 / 队列图标（当前页带圆形高亮底）。
- **歌词**：Apple Music / MeiloX 风格全屏滚动歌词——顶部缩略封面 + 歌名 / 歌手 + 星标与更多按钮；左对齐大号粗体、行距紧凑；当前行纯白清晰，上下行随距离**变暗并逐级高斯模糊**（越远越模糊），顶部与底部渐隐；自动平滑滚动到约 20% 高度的当前行；支持翻译歌词（小一号显示在原文下方）；手指滑动进入 5 秒「浏览」状态（所有歌词恢复清晰变亮、暂停自动跟随），松手 5 秒后自动回到当前行；点击任意歌词行跳转到对应时间。
- **播放页**：封面页为大圆角封面 + 柔和投影，下方歌名（18 粗体）/ 歌手（17 常规）左对齐，右侧星标与更多按钮；点击封面或底部歌词气泡进入歌词页，点击队列图标进入「继续播放」队列页；歌曲切换时背景、封面与信息同步刷新。
- **图标**：Apple Music 风格白底黑色双音符图标，支持 Android 8+ 自适应图标（白色背景 + 黑色音符前景）与 Android 13+ 主题图标（monochrome）。
- **备用音源解析**：官方接口拿不到播放地址时，用可配置的 Meting 兼容解析服务兜底（默认 `https://api.injahow.cn/meting/?server=netease&type=url&id={id}`），可在「设置」里开关或替换成自建地址。
- **存取与风控**：`SharedPreferences` 保存 Cookie、资料、搜索历史、设置；内存缓存歌单 / 歌词 / 榜单 / 首页；接口请求串行排队 + 风控退避重试，`eapi` 加密通道自动兜底。

## 二、安装使用（Android）

1. 下载 Release 中的 `apple_music_netease-v1.0.8.apk`（或自行构建的 `build/app/outputs/flutter-apk/app-release.apk`）发送到 Android 手机（Android 7.0+）。
2. 点击 APK 安装，如提示「未知来源应用」请允许本次安装。
3. 首次打开：
   - 进入「资料库」→「登录 / 注册」（或在首页每日推荐卡片处点击）→ 点击「打开官方登录页」；
   - 在打开的内置浏览器中完成网易云官方登录（手机号验证码 / 密码 / 扫码任选），若页面出现官方行为验证码按提示完成即可；
   - 登录成功后页面会自动关闭并回到 App，自动同步账号与每日推荐。
4. 登录后首页会加载每日推荐；未登录也可以直接搜索、浏览推荐歌单 / 排行榜并播放非 VIP 歌曲。
5. 若部分歌曲提示无法播放，可到「设置」确认「备用解析音源」已开启，或替换成自己的解析服务地址。

### 签名信息

- 包名：`com.applemusic.apple_music_netease`
- 版本：`1.0.8`（versionCode 9）
- 最低系统：Android 7.0（API 24），目标 API 36
- 签名：Release APK 由项目自签名证书签名。**出于安全考虑，仓库不包含 `android/keystore/release.jks` 与 `android/key.properties`**；克隆源码后若未配置 `key.properties`，构建会自动退回 debug 签名，可直接安装测试。如需自行发布，请生成自己的 keystore 并参考下方格式创建 `android/key.properties`：

  ```properties
  storePassword=你的密钥库口令
  keyPassword=你的密钥口令
  keyAlias=你的别名
  storeFile=../keystore/release.jks
  ```

## 三、从源码构建

环境要求：Flutter 3.50+（Dart 3.14+）、Android SDK（Platform 35/36、Build Tools、NDK、CMake）、JDK 17+。

```bash
flutter pub get
flutter build apk --release
# 产物：build/app/outputs/flutter-apk/app-release.apk
```

- Android 签名配置位于 `android/app/build.gradle.kts`，读取 `android/key.properties`。
- 后续扩展其他平台：
  ```bash
  flutter create --platforms=ios,web,macos,windows,linux .
  flutter build ios      # 需要 macOS + Xcode
  flutter build web
  flutter build windows  # / macos / linux 同理
  ```
  注意：播放器依赖的 `just_audio` 在 Android / iOS / macOS / Web 有官方实现；Linux / Windows 桌面端需要额外接入 `just_audio_media_kit` 等后端后才有声音（界面与网络逻辑可直接运行）。

## 四、工程结构

```text
lib/
  main.dart                  应用入口，初始化预置项、客户端、播放器
  app_scope.dart             向下注入 NetEaseClient 与 PlayerController
  theme.dart                 深色主题、Apple Music 风格配色与工具函数
  models.dart                数据模型、图片地址规范化（fixPic / sizedPic）
  api/
    crypto.dart              weapi（AES-CBC + RSA）与 eapi（AES-ECB）纯 Dart 加密
    netease_client.dart      网页登录态校验与持久化、搜索/歌单/榜单/歌词/播放地址、队列与风控退避
  player/
    lyric.dart               LRC 歌词解析（多时间标签、翻译）
    player_controller.dart   播放队列、循环/随机/进度、音质标签、喜欢、失败自动下一首
  pages/                     首页、排行榜、搜索、资料库、歌单、歌曲列表、设置、登录弹层、全屏播放器
  widgets/                   公共组件（NetImage、SongTile、PlaylistCard、迷你播放条、
                             AppleLyricsView 模糊歌词、player_icons 自绘图标等）
docs/
  IMPLEMENTATION.md          实现思路与源码导读（架构、协议加密、登录、播放器、歌词、构建）
android/                     Android 工程（清单权限、启动黑屏主题、图标、release 签名配置）
ios/ web/ linux/             其他平台骨架
```

## 五、已知说明与限制

- 网易云官方接口存在频率限制（返回 `-462` / `-405`），客户端已做串行排队与退避并优先走 `eapi` 加密通道；若短时间内高频搜索或切换歌单仍可能偶发失败，稍等重试即可。
- 网易云对第三方直连的扫码 / 短信 / 密码登录接口有账号级风控（返回 `8821 请切换其他登录方式或升级新版本再试`），这不是参数或加密方式问题，无法靠改协议绕过；因此 App 只保留「网页登录」，在官方页面完成登录后读取 Cookie 同步账号。
- 「网页登录」依赖 Android 系统 WebView（Android System WebView / Chrome），一般手机自带；若页面白屏，请先在应用商店更新系统 WebView。Linux / Windows 桌面端尚未接入 WebView 后端，网页登录仅在 Android / iOS 可用。
- 封面图在部分网络下可能被 CDN 拒绝，`NetImage` 会按「原图 → `p4.music.126.net` 备用节点 → 图片代理」自动降级，最终失败才显示占位图。
- VIP / 版权受限歌曲的播放取决于账号权益，客户端不做任何绕过；无法获取地址时由备用解析音源兜底。
- 播放能力（音频输出、后台切换、锁屏控制）请在 Android 真机验证；本仓库的自动化检查主要覆盖加密通道、接口调用与界面渲染。

## 六、界面参考与致谢

播放页的视觉方向参考了开源项目 [MeiloX](https://github.com/MeiloX/MeiloX)（Kotlin / Jetpack Compose，GPLv3）与 Apple Music iOS 26 的设计：三页式播放器、封面模糊背景、逐级模糊歌词、进度条与音质胶囊、双三角切歌与双竖条暂停图标等。本项目仅参考其界面布局与交互思路，全部代码为独立编写的 Flutter / Dart 实现，未复制其源码、字体或美术资源；自绘图标使用 Flutter Canvas 重新绘制。

## 七、免责声明

本项目为个人学习 Flutter 与前端界面设计的练习作品，界面风格参考 Apple Music，音乐数据、账号体系与版权均归网易云音乐及相关权利人所有。请勿用于商业用途或大规模抓取，支持正版音乐。
