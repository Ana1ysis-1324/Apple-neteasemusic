# 实现思路（Implementation Notes）

本文记录「音乐」这个 Flutter 应用从零到可安装 APK 的完整实现思路：为什么这样分层、网易云接口与加密是怎么打通的、四种登录方式为什么最终只保留一种、主界面如何按 MeiloX 浅色风格复刻、基于 g1455 的液态玻璃（GlassHost + 片元着色器折射）与播放器 / 模糊歌词怎么实现，以及构建、签名和验证流程。适合作为阅读源码时的导览。

> 说明：项目仅用于个人学习 Flutter 与界面设计，音乐数据、账号与版权归网易云音乐及相关权利人所有。客户端不绕过 VIP / 版权限制，也不做任何破解。

---

## 1. 目标与约束

| 目标 | 说明 |
| --- | --- |
| 界面 | v1.1.0 起主界面为 MeiloX / iOS 浅色风格：纯白背景、纯黑文字、iOS 红 `#FF453A` 强调色、大标题折叠导航栏、悬浮液态玻璃底栏；全屏播放页与网页登录页保留 Apple Music 深色风格（纯黑背景、`#FA2D48` 强调色、毛玻璃） |
| 能力 | 登录网易云账号、听网易云的歌、拉取歌单 / 专辑 / 榜单 / 每日推荐、搜索、歌词同步 |
| 跨平台 | 用 Flutter 编写，当前交付 Android APK 与 Windows 桌面版（exe 压缩包），工程包含 Windows 桌面工程并保留 iOS / Web / Linux 平台目录；v1.3.0 起适配平板横屏与 Windows 宽屏布局 |
| 可维护 | 网络层、加密、状态、UI 分层清晰，新增页面不需要改协议代码 |

关键约束：网易云没有公开的开放接口给第三方播放器使用。因此所有能力都建立在**网页端 / 客户端使用的非公开接口**之上，实现时必须处理三件事：

1. **参数加密**：`weapi` / `eapi` 两套加密协议；
2. **风控**：明文接口返回 `-462` / `-405`（请求被判定为异常），登录接口可能返回账号级 `8821`；
3. **资源防盗链**：封面图 CDN 对没有浏览器 UA、或短时间高频的请求会返回 403，音频地址有有效期且部分歌曲需要 VIP。

下面各节分别说明应对方式。

---

## 2. 总体架构

```
┌───────────────────────────────────────────────────────────────┐
│                          UI 层（pages / widgets）              │
│  根 Shell（液态玻璃底栏）· 首页 · 发现 · 搜索 · 媒体库 · 设置   │
│  歌单 · 歌曲列表 · 全屏播放页 now_playing_page · 歌词视图       │
│  迷你播放条 MiniPlayer · LiquidGlass · 通用组件 NetImage 等     │
└───────────────▲──────────────────────────────▲────────────────┘
                │ Watch / 调用方法               │ 读取状态
┌───────────────┴──────────────┐  ┌────────────┴────────────────┐
│  NetEaseClient (ChangeNotifier)│  │ PlayerController (ChangeNotifier)
│  登录态 / 资料 / 歌单 / 搜索    │  │ 队列 / 播放 / 进度 / 歌词 / 喜欢
│  缓存 / 请求队列 / 风控重试     │  │ 失败自动下一首 / 备用音源
└───────────────▲──────────────┘  └────────────▲────────────────┘
                │ HTTP                          │ just_audio
┌───────────────┴──────────────┐  ┌────────────┴────────────────┐
│  crypto.dart（纯 Dart 加密）    │  │  Android ExoPlayer 等原生后端
│  weapi / eapi / md5 / encodeId │  └─────────────────────────────┘
└───────────────▲──────────────┘
                │
        网易云音乐 HTTP 接口
```

- **状态管理**：不引入第三方状态库，直接用 Flutter 自带的 `ChangeNotifier`。`AppScope`（`lib/app_scope.dart`）是一个 `InheritedNotifier` 式的容器，在 `main.dart` 里创建唯一的 `NetEaseClient` 和 `PlayerController`，向下注入；页面通过 `AppScope.of(context)` 拿到实例，再用 `AnimatedBuilder` / `ListenableBuilder` 局部刷新。对于这个体量的应用，比 Riverpod / Bloc 更直观，也少一层概念。
- **分层原则**：
  - `api/` 只关心「怎么把请求安全地发出去、把 JSON 变成模型」，不依赖任何 Widget；
  - `player/` 只关心播放队列与音频状态，不关心界面；
  - `pages/`、`widgets/` 不直接拼 URL 或做加解密，只调用客户端方法；
  - `models.dart` 定义纯数据模型与图片地址规范化函数，供各层共用。

---

## 3. 网易云协议接入

### 3.1 三条请求通道

`lib/api/netease_client.dart` 里同时保留了三种发送方式，按可靠性从低到高：

| 通道 | 做法 | 用途 / 现状 |
| --- | --- | --- |
| 明文 `/api/*` | 直接 GET / POST 表单或 JSON | 最早期方案，最容易被风控返回 `-462`；现在只用于尝试，失败自动回退 |
| `weapi` | 参数 AES-CBC 两次 + RSA 加密成 `params` / `encSecKey` | 网页版使用的通道。部分接口会返回 HTTP 200 但 body 为空，因此作为 eapi 的回退 |
| `eapi` | 参数 AES-128-ECB 加密成十六进制 `params`，放在 POST body | **主力通道**。App 客户端使用的协议，目前最稳定 |

`smartGet` / `smartPost` 的封装思想是：传入「哪个字段非空才算成功」的判定函数 `isValid`，先走首选通道，失败或结果不合法就换下一条通道，全部失败才抛出 `ApiException`。这样上层调用者不用关心底层用的是哪种加密。

### 3.2 加密细节（`lib/api/crypto.dart`）

为了真正跨平台（不依赖 Java / 原生库），加解密全部用 Dart 实现，依赖 `crypto`（MD5）和 `pointycastle`（AES、RSA、PKCS7）：

- **weapi**
  1. 把请求对象 JSON 序列化；
  2. 生成 16 位随机 base62 字符串作为 `secret`；
  3. 用固定预设密钥 `0CoJUm6Qyw8W8jud` 做一次 AES-CBC/PKCS7，结果 Base64；再用 `secret` 做第二次 AES-CBC，得到 `params`；
  4. 将 `secret` 反转后用网易云固定的 1024 位 RSA 公钥（PKCS#1 v1.5）加密，十六进制输出为 `encSecKey`。
- **eapi**
  1. 计算 `digest = MD5("nobody" + apiPath + "use" + json + "md5forencrypt")`；
  2. 拼接待加密串：`"$apiPath-36cd479b6b5-$json-36cd479b6b5-$digest"`；
  3. 用固定密钥 `e82ckenh8dichen8` 做 AES-128-ECB/PKCS7，结果转大写十六进制作为 `params`；
  4. 请求头带上 `X-Real-IP`、UA、Referer、`Cookie` 等，更像真实客户端。
- **其他**
  - `cloudMusicEncodeId`：用固定密钥循环异或再 Base64，用于匿名设备注册接口的设备 ID；
  - `md5Hex`：MD5 工具函数（eapi 摘要等场景复用）。

所有加密常量集中在 `crypto.dart` 顶部，协议实现与业务代码完全隔离。

### 3.3 请求队列、重试与风控

- **串行队列**：`_queued()` 用 `Future` 链把请求排成单行道，相邻请求间隔至少约 220ms。页面同时加载首页多个模块时也不会并发轰炸接口。
- **退避重试**：`_withRetry()` 识别到风控响应（`code` 为 `-462`、`-405`、`-460` 等）时等待约 900ms 后重试，并优先切到 `eapi`。
- **登录态**：`_cookie` 保存 `MUSIC_U` 等字段，统一由 `_cookieHeader()` 拼成请求头；`_absorbCookies()` 会从响应 `Set-Cookie` 中吸收更新的 Cookie。
- **缓存**：`_memo(key, ttl, fn)` 对歌单详情、歌词、榜单、首页数据做带过期时间的内存缓存；`clearCaches()` 在登录 / 登出后清空，避免串号。
- **持久化**：Cookie、用户资料、搜索历史、设置项通过 `shared_preferences` 保存，启动时 `_restore()` 恢复，实现「打开即已登录」。

### 3.4 登录方式：从四种尝试到只保留网页登录

登录部分经历过几轮迭代，最终 **v1.0.7 起只保留「网页登录」一种方式**：

1. **早期尝试：扫码登录**
   生成二维码 key → 每 2 秒轮询状态（800 过期、801 待扫、802 待确认、803 成功）。但网易云对第三方直连的扫码接口限制越来越严，经常扫码后一直无法确认，体验不稳定。
2. **补充：手机号登录**
   随后加入手机号 + 验证码 / 密码两种模式（验证码接口 eapi 优先、weapi 回退，密码先 MD5）。实测中大量账号会直接返回 `8821 请切换其他登录方式或升级新版本再试`——这是**账号级风控**，与参数、加密方式无关，靠改协议无法绕过。
3. **兜底：Cookie 粘贴**
   让用户从浏览器复制整串 Cookie 粘贴进来，可用但操作门槛高，普通用户很难拿到正确的 `MUSIC_U`。
4. **最终方案：内置 WebView 网页登录（唯一保留）**
   用 `flutter_inappwebview` 在 App 内打开官方登录页 `music.163.com/login`，让用户在官方页面里完成短信 / 密码 / 扫码以及可能出现的官方行为验证码。原生侧每 1.5 秒通过 `CookieManager.getCookies()` 检查是否出现 `MUSIC_U`，拿到后把整串 Cookie 交给 `loginWithCookie()`（内部校验方法，用户无需感知）：先备份当前登录态，写入新 Cookie，调用 `refreshProfile` 校验，校验失败则回滚并提示重试，成功后清缓存、持久化并通知界面刷新。

（v1.3.0 起为 Windows 桌面端重新加入手机号 + 验证码登录作为网页登录的备选：仅桌面端登录弹层可见，按 6.6 节调用 weapi 的 `/api/sms/captcha/sent` 与 `/api/login/cellphone`，登录成功后校验 `MUSIC_U` 与用户资料再保存；手机端仍只保留网页登录。）

之所以网页登录有效：**认证动作完全发生在官方页面内**，账号级风控看到的是正常的官方网页登录流程，无法区分宿主是浏览器还是 App 的 WebView。既然只有这一条路径稳定可用，v1.0.7 就删除了扫码、手机号、Cookie 粘贴三套 UI 与对应的客户端方法（`qrKey` / `qrCheck` / `sendLoginCaptcha` / `loginWithCellphone`）及 `qr_flutter` 依赖，登录弹层简化为一个「打开官方登录页」按钮加操作说明，减少误导和维护成本。

---

## 4. 数据模型与图片处理

- `models.dart` 中用不可变类描述 `Song`、`Playlist`、`Profile`、`LyricData`、`TrackSource` 等，每个类提供 `fromJson` 工厂，字段缺失时给出安全默认值。这样接口字段变化时改动集中在一处。`Playlist` 额外记录 `ownerId`（创建者 userId）、`subscribed`（是否收藏）与 `specialType`（5 = 我喜欢的音乐），供媒体库把歌单分成「创建的歌单」与「收藏的歌单」。v1.4.0 新增 `Album`（新碟 / 歌手专辑卡片）、`ArtistSummary` / `ArtistDetail`（热门歌手与歌手页）、`DjProgram`（推荐播客，内含可播放的 `mainSong`）、`DiscoverFeed`（发现页推荐流聚合），并扩展 `HomeData`（`albums` / `artists` / `programs` / `dailyPlaylists`）与 `AlbumDetail.artistId`。
- 图片地址统一经过 `fixPic`（补全 `http://` → `https://`、补尺寸参数）与 `sizedPic(url, size)`（追加 `?param=WxH`，减少流量）。
- **`NetImage`**（`lib/widgets/common.dart`）：Flutter 原生 `Image.network` 不会带浏览器 UA，网易 CDN 会拒绝；同时 CDN 节点偶发限流。因此 `NetImage` 内置一条降级链：
  1. 原图地址（`flutter` 侧通过自定义 `http` 请求头带浏览器 UA 加载）；
  2. 换 `p4.music.126.net` 备用节点；
  3. 走 `wsrv.nl` / `images.weserv.nl` 图片代理；
  4. 全部失败显示占位图（音符图标 + 深灰底）。
  每个地址失败后自动切下一个，用户几乎感知不到。

---

## 5. 播放器设计

`lib/player/player_controller.dart`：

- **音频引擎**：`just_audio`。Android 上底层是 ExoPlayer，天然支持流媒体、拖动、后台播放所需的音频焦点；iOS / macOS / Web 也有官方实现，符合「以后跨平台」的目标。
- **播放队列**：`playQueue(List<Song>, start)` 保存队列与当前下标；`next` / `previous` 依据随机 / 循环模式推进。`_advance(delta, auto:)` 中区分手动切歌与自动播完：单曲循环时自动播完会重播当前曲，手动下一首则正常切歌。播放模式由 `PlaybackMode { loop, one, shuffle, order }` 表示（由 `shuffle` + `repeatMode` 推导），`cyclePlaybackMode()` 依次循环：列表循环（`repeatMode=all`）→ 单曲循环（`one`）→ 随机播放（`shuffle=true`）→ 顺序播放（`repeatMode=off`，播完最后一首停止），切换后 `notifyListeners` 通知图标更新（v1.2.4 曾带 toast 提示，v1.3.0 按反馈移除了点击后的气泡提示）。
- **歌单页直接播放**：歌曲列表项 `SongTile` 点击即调用 `playQueue`，修复了早期只能在首页播放、歌单内点不开详情的问题。
- **音源解析**：`_loadCurrent()` 先调用 `api.resolveTrack(song.id)`：
  1. 调 `songUrl` 获取网易云返回的播放地址；
  2. 若拿不到（版权 / VIP / 接口失败）且设置中开启了「备用解析音源」，则调 `resolveFallback`（默认 `https://api.injahow.cn/meting/?server=netease&type=url&id={id}`，可在设置页替换成自建 Meting 服务）；
  3. 两者都失败触发 `_onPlaybackFailure`，提示原因并自动跳到下一首，不会卡死。
- **进度与歌词**：监听 `positionStream` 更新 `position`；歌词由 `lyric.dart` 解析 LRC——支持一行多个时间标签 `[00:12.34][01:02.00]`、同时解析同一时间的翻译行，合并为 `LyricLine(time, text, translation)`。`_onPosition` 通过二分 / 线性扫描定位当前行 `lyricIndex`，只在变化时 `notifyListeners()`，避免每 200ms 重建整页。
- **喜欢歌曲**：`toggleLike` 调 `likeSong`，成功后同步本地 `liked` 集合；未登录时提示先登录。v1.2.3 修复 v1.2.2 及之前点击星标报「请求参数错误」：原先用明文 `/api/song/like` 且参数为 `id` / `like`（字符串），服务端不认；网页端正确接口为 weapi 的 `/api/radio/like`，参数 `alg=itembased`、`trackId`、`like`（布尔）、`time=3`，失败再回退 eapi 的 `/api/song/like`（`trackId`、`userid`、`like`）。

---

### 5.1 系统媒体控制（v1.1.6，`lib/player/media_session.dart`）

系统状态栏「控制中心 / 媒体面板」、锁屏、通知栏和耳机/蓝牙按键都通过 Android 的 MediaSession 控制播放。应用使用开源库 `audio_service` 0.18.19 接入：

- **桥接方式**：`PlayerMediaHandler extends BaseAudioHandler` 持有应用内的 `PlayerController`，不另起播放器——系统指令直接转发：`play → controller.play()`、`pause → controller.pause()`、`skipToNext → controller.next()`、`skipToPrevious → controller.previous()`、`seek / fastForward / rewind → controller.seek()`、`stop → 暂停并置 idle`。`PlayerController` 为此新增了幂等的 `play()` / `pause()` 与 `bufferedPosition` getter（`toggle()` 的恢复播放改为复用 `play()`）。
- **状态同步**：监听 `PlayerController.currentListenable` 推送 `MediaItem`（标题、歌手、专辑、时长、封面），监听 `PlayerController` 的低频通知推送 `PlaybackState`（播放/暂停、loading/buffering/ready 三态、当前位置、已缓冲位置、上一首/播放暂停/下一首三个控件，`androidCompactActionIndices` 让通知栏紧凑模式显示这三个按钮，`systemActions` 声明可拖动进度与快进快退）。`stop()` 置 `_stopped` 停止上报，应用内再次播放时自动恢复。
- **封面**：网易云 CDN 拒绝无 UA 请求，`audio_service` 自带下载不带 UA，因此在 Handler 里自己用 `http.get` + `User-Agent` 取 360px 封面存入临时目录，再以 `file://` 作为 `artUri` 交给系统（先同步文字信息、封面就绪后再更新一次，避免锁屏等待）。
- **Android 配置**：`MainActivity` 改为继承 `AudioServiceFragmentActivity`（保留 FlutterFragmentActivity 能力供 inappwebview 使用，同时让服务与页面共享同一个 FlutterEngine）；`AndroidManifest.xml` 增加 `WAKE_LOCK`、`FOREGROUND_SERVICE`、`FOREGROUND_SERVICE_MEDIA_PLAYBACK` 权限，注册 `com.ryanheise.audioservice.AudioService`（`foregroundServiceType="mediaPlayback"`，带 `MediaBrowserService` intent-filter）与 `MediaButtonReceiver`（`MEDIA_BUTTON`）；通知小图标使用自绘向量 `res/drawable/ic_stat_music.xml`（白色音符）。`AudioServiceConfig`：通道 id `com.applemusic.apple_music_netease.playback`、名称「音乐播放」、`androidStopForegroundOnPause: false`（Android 12+ 后台暂停后从锁屏/控制中心恢复播放不会触发前台服务重启限制）、快进/快退 15 秒。
- **初始化**：`main()` 里创建 `PlayerController` 后 `await AudioService.init(builder: () => PlayerMediaHandler(player), config: ...)`，失败只打日志，不影响应用内播放。

### 5.2 播放设置与均衡器（v1.1.9 新增；v1.2.0 重做智能过渡 / 修复淡入淡出；v1.2.2 新增均衡器）

对应网易云音乐「设置 → 播放设置」，设置项持久化在 `NetEaseClient`（`smart_transition`、`fade_in_out`、`mix_other_apps`、`quality_wifi`、`quality_cellular`、`eq_enabled`、`eq_preset`、`eq_gains`）：

- **音乐淡入淡出（默认开；v1.2.1 加强）**：v1.1.9 的淡入靠定时器在 `play()` 之后立即开始，但网易云音源通常要缓冲几百毫秒才真正出声，等出声时音量已经升到 1，所以听不到淡入。v1.2.0 改为**跟随真实播放状态**：加载新歌 / 恢复播放时先把音量置 0，在 `playerStateStream` 出现 `playing && processingState == ProcessingState.ready`（真正开始出声）时才启动淡入。v1.2.1 针对「仍然不生效」再次检查并加强：
  1. **触发双保险**：除 `playerStateStream` 的 ready 事件外，新增 `_armFadeIn` 每 30ms 轮询 `player.playing && processingState == ready`，任一命中即启动淡入（`_startPendingFadeIn` 幂等），防止个别机型状态事件丢失 / 时序异常导致淡入永不启动；15 秒仍未 ready 则放弃淡入并恢复音量。
  2. **感知 dB 曲线**：旧实现用振幅线性 S 曲线，前半段响度上升过快、听感不明显；改为按 -40dB→0dB 分贝线性再换算回振幅（`_perceptual`），听感上音量均匀渐变，淡入淡出生效明显且自然。定时步进 16ms。
  3. **加长时长**：新歌淡入 1200ms、恢复播放淡入 700ms、暂停淡出 420ms；另新增**切歌淡出** 240ms——手动下一首 / 列表点歌导致 `_loadCurrent` 在播放器仍出声时重新加载，先快速淡出再停止，不再硬切。
  4. 关闭「音乐淡入淡出」时 `_onApiChanged` 立即取消进行中的淡入 / 淡出并恢复音量。
  个别机型 / 平台 `setVolume` 在加载音源前不生效的问题（just_audio #439）也已规避：音量总是等 `setAudioSource` 完成后再设置。
- **智能过渡（默认关，双播放器交叉淡化）**：v1.1.9 只是在最后 3 秒把当前曲音量降到 0、等自然播完再重新加载下一首，两首不重叠且中间有加载空隙，听感是断一下再开始。v1.2.0 参照开源实现 [Crazelu/fading_playlist](https://github.com/Crazelu/fading_playlist)（两个 `AudioPlayer` 交替）改为真正的**重叠交叉淡化**：当前歌曲进入结尾 5 秒窗口且存在下一首（单曲循环除外）时，先解析并预加载下一首到懒创建的备用 `AudioPlayer`（初始音量 0）；加载完成后按最新剩余时间（最长 4 秒）启动等功率曲线（当前 `cos` 1→0，下一首 `sin` 0→1，交叉中段总响度不塌陷），两首同时播放；淡化结束（或当前曲目提前播完）时把备用播放器提升为主播放器、旧播放器断开订阅并停止留作下次备用，同时更新 `index`、`currentListenable`、歌词与进度。交叉淡化期间用户切歌 / 拖动进度 / 暂停 / 关闭开关会取消淡化并恢复主播放器音量；解析失败或来不及加载时自动退回原有自然切歌流程。
- **允许与其他应用同时播放（默认关）**：`AudioPlayer(handleInterruptions: false)` 关闭 just_audio 自带的「被打断就暂停」，由 `PlayerController` 订阅 `audio_session` 的 `interruptionEventStream` / `becomingNoisyEventStream` 自行处理：关闭时被电话 / 其他媒体打断自动暂停并在打断结束后续播、被压低音量（duck）时降低音量再恢复、耳机拔出始终暂停；开启时忽略打断事件不暂停，并把音频焦点申请类型由 `AndroidAudioFocusGainType.gain` 改为 `gainTransientMayDuck`（不抢独占，其他应用可同时发声），切换设置时若正在播放会立刻按新类型重新申请焦点。`audio_session` 由传递依赖提升为直接依赖（^0.2.4）。
- **均衡器（v1.2.2 新增，默认关）**：基于 just_audio 的 `AndroidEqualizer`（安卓系统 `android.media.audiofx.Equalizer` 音效）实现，主播放器与懒创建的备用播放器各自在构造时带 `AudioPipeline(androidAudioEffects: [AndroidEqualizer()])`（just_audio 一个 `AudioEffect` 实例不能跨播放器共用），交叉淡化主备交换时同步交换 `_equalizer` / `_spareEqualizer`，保证两首重叠期间 EQ 一致。
  - **预设**：`kEqPresets` 内置 11 个预设（平坦 / 流行 / 摇滚 / 爵士 / 古典 / 电子 / 人声 / 原声 / 低音增强 / 高音增强 / 夜间），每个预设是 5 个参考频段（`kEqBandFreqs` = 60 / 230 / 910 / 3600 / 14000 Hz）的增益（dB）；`eq_preset = custom` 表示用户手动拖动过滑块。`eq_gains` 存 5 段实际增益（默认全 0），选预设且未单独传增益时自动套用预设值。
  - **映射到设备频段**：安卓系统均衡器的频段数量与中心频率由设备决定（常见 5 段，中心频率即 60 / 230 / 910 / 3600 / 14000 Hz），`AndroidEqualizer.parameters` 在播放器首次激活（加载音源）后才完成。`PlayerController._applyEqTo` 异步等待 `parameters`，用 `_gainsForBands` 按对数频率把 5 段参考增益线性插值到设备各频段中心频率，再按设备 `minDecibels` / `maxDecibels` 截断后逐段 `setGain`，最后用 `eq.setEnabled(api.eqEnabled)` 控制旁路。每次设置变化 `_onApiChanged → _scheduleEqSync` 递增 `_eqToken` 重新应用，旧任务发现 token 过期直接放弃，因此拖动滑块可实时听到变化；均衡器关闭时系统效果旁路（不改变原声）。
  - **降级保护**：个别机型 / 老系统对系统均衡器支持不完整，带 AudioPipeline 的播放器 `setAudioSource` 可能直接失败。`_loadCurrent` 捕获到异常且尚未降级过时，调用 `_switchToPlainPlayer()` 换成不带 `AudioPipeline` 的普通 `AudioPlayer` 并重试加载一次（`_eqFallbackTried`），保证歌曲至少能正常播放，均衡器设置保留但不再生效。
  - **界面（`lib/pages/equalizer_page.dart`）**：`mGrouped` 灰底 + 白圆角卡片，`MeiloXSliverHeader` 带返回键；三张卡片——开关（`Switch`）、预设（`Wrap` 胶囊，选中红底白字 160ms 过渡，点预设时若均衡器关着会顺手打开）、频段调节（5 列 `_BandColumn`：顶部 dB 数值胶囊、`SizedBox(height:176,width:48)` 内 `RotatedBox(quarterTurns: 3)` 旋转的 `Slider`（-12 ~ +12 dB、24 等分 1 dB 步进、红色轨道 + 白色圆滑块）、底部频率标签；未启用时 45% 透明并禁用拖动；卡片底部显示「当前预设 / 当前：自定义」与「重置」按钮）。设置页播放组新增「均衡器」一行（右侧显示 已关闭 / 预设名 / 自定义），点击 push 该页。
- **WiFi / 流量默认音质（默认 `exhigh` / `standard`）**：`MainActivity` 新增 `com.applemusic.apple_music_netease/network` 方法通道，用 `ConnectivityManager` + `NetworkCapabilities` 返回当前网络类型（wifi / cellular / other）；`NetEaseClient.resolveTrack` 按网络类型选择 `wifiQuality` / `cellularQuality`（未登录固定 `standard`），从选定档位（`standard / higher / exhigh / lossless / hires`）开始逐档向下尝试 `songUrl`，某档无版权或权益不足时自动降级，仍失败才走备用解析；修改设置会清空播放地址缓存，下一首生效。设置页「播放」分组包含三个开关与两行音质选择（底部弹层展示 标准 / 较高 / 高品质 / 无损 / Hi-Res 及说明与选中勾）。

### 5.3 USB 独占输出（v1.7.3 新增，Android，实验性）

目标：外接 USB 解码耳放 / 小尾巴时绕过 Android 系统混音器（AudioFlinger 的采样率转换与软件混音），把解码后的 PCM 以 UAC1 / UAC2 等时传输直接送给 DAC。Android 官方没有通用的 USB 音频独占 API（Android 14 的 `MIXER_BEHAVIOR_BIT_PERFECT` 依赖 OEM HAL，AAudio 独占只作用于内置 DAC），因此采用用户态驱动方案。调研了 `cwuom/NeriPlayer`（GPL-3.0，libusb 驱动文档与算法）、`johnneerdael/usbdac`（GPL-3.0，需 GitHub Packages 凭据）与 `moss-apps/Flick`（MIT，Rust rusb）：最终在工程内基于 **libusb 1.0.27**（LGPL-2.1，源码在 `android/app/src/main/cpp/third_party/libusb/`，以独立 `libusb1_0.so` 动态库分发，满足 LGPL 可替换要求）自研 UAC1/UAC2 Type I PCM 驱动，不引入 GPL 依赖。

**分层结构**

| 层 | 文件 | 职责 |
|---|---|---|
| Dart 服务 | `lib/player/usb_audio.dart` | 全局单例 `usbAudio`：持久化开关（`usb_exclusive_enabled` / `usb_bit_perfect` / `usb_device_id`）、设备列表与授权、会话状态、位置通知、错误 / 完成事件流 |
| Dart 接入 | `lib/player/player_controller.dart`、`lib/pages/settings_page.dart`、`lib/main.dart` | 播放前优先尝试 USB 引擎（失败自动回退 just_audio）；`play/pause/seek/next/prev/单曲循环/自动下一首` 双后端分支；设置页「USB 独占输出」分组、设备选择弹层与比特完美安全确认 |
| MethodChannel | `com.applemusic.apple_music_netease/usb_control` | `isSupported / listDevices / requestPermission / open / play / pause / seek / stop` |
| EventChannel | `com.applemusic.apple_music_netease/usb_events` | `devices / state / position / completed / error` 事件 |
| Kotlin 管理层 | `android/app/src/main/kotlin/.../usb/UsbExclusiveManager.kt` | `UsbManager` 枚举音频类设备（接口类 `0x01`）、动态广播申请权限、热插拔广播、`MediaExtractor` + `MediaCodec` 同步解码、解码线程 / 缓冲背压 / 完成判定 / 音量跟随 |
| JNI | `android/app/src/main/cpp/usb_audio_jni.cpp`、`UsbAudioNative.kt` | 通过 `RegisterNatives` 显式注册（避开包名下划线的 JNI 符号转义） |
| 原生驱动 | `android/app/src/main/cpp/uac_driver.{h,cpp}` | libusb 包装 fd、描述符解析、时钟图、采样率协商、等时传输窗口、反馈时钟、环形缓冲、Kaiser 窗 sinc 重采样、PCM 打包 |

**打开流程**（`UsbExclusiveManager.openInternal` → `uac_driver.cpp` `doOpen`）

1. 停止旧会话（设置 `stop` 标志 → 取消传输 → 等事件线程回收在途传输，最多 3s；超时则保留会话与事件线程不释放，避免内核访问已释放缓冲）。
2. `UsbManager.openDevice` 取 `UsbDeviceConnection.fileDescriptor`，libusb 先 `LIBUSB_OPTION_NO_DEVICE_DISCOVERY` 再 `libusb_init` + `libusb_wrap_sys_device`（libusb 不关闭外部 fd，由 Kotlin 在 `nativeClose` 之后关闭连接）。
3. 遍历活动配置描述符：音频控制接口（`0x01/0x01`）解析 UAC2 输入/输出终端、Clock Source（`0x24/0x0A`）、Clock Selector（`0x24/0x0B`）、Clock Multiplier（`0x24/0x0C`）；音频流接口（`0x01/0x02`，`bInterfaceProtocol=0x20` 判定为 UAC2）逐备用设置解析 AS_GENERAL / FORMAT_TYPE（仅 PCM Type I，有效位 ≤ 子槽×8）、OUT 等时数据端点与显式反馈端点（IN + 等时 + 用途 `0x10`；UAC1 兼容 `bSynchAddress` 写法，多个反馈端点视为不可用）。
4. 总线速度：`libusb_get_device_speed`，未知时按 `bcdUSB ≥ 3.0` 或存在高带宽等时端点推断高速，否则按全速；间隔数 `N = N0 >> (clamp(bInterval,1,16)-1)`（高速 8000，全速 1000）。
5. 采样率支持判定：UAC1 按 FORMAT_TYPE 离散列表 / 连续区间，端点通用描述符 `0x25/0x01` 属性 bit0 表示可 SET_CUR；UAC2 沿终端时钟 ID 走时钟图（选择器用 GET_CUR `wValue=0x0B00` 读当前引脚，失败取引脚 1；倍频器按 1:1 近似），时钟源属性低 2 位为 `11` 可读写、`01` 只读（只读须 GET_CUR 等于目标）。端点容量要求 `ceil(rate/N) × 声道×子槽 ≤ 按帧对齐的 wMaxPacketSize`（含高带宽事务倍数）；异步端点必须有显式反馈。
6. 尝试顺序：先「比特完美」尝试（源采样率、声道一致、位深 ≥ 源、带反馈或非异步），再普通模式按采样率列表（源采样率优先，其次同族最近速率，再其他）与候选得分（UAC2 基础 11000 / UAC1 10000，位深布局匹配、声道、同步方式加分）依次尝试。
7. 协商：UAC1 先切备用设置再 SET_CUR（`bmRequestType=0x22, bRequest=0x01, wValue=0x0100, wIndex=端点号`，3 字节 LE）；UAC2 先置 0 号备用设置、对时钟源 SET_CUR（`0x21, 0x01, 0x0100, wIndex=控制接口 | 时钟ID<<8`，4 字节 LE）并回读（`GET_CUR 0x81`，5/10/20ms 重试最多 4 次），再切目标备用设置。回读失败时保留「未验证」状态继续（部分设备无可靠回读），回读不一致则拒绝该候选。成功后若 `outRate ≠ srcRate` 标记重采样。
8. 初始化环形缓冲（源采样率 3 秒，上限 64 MiB）、重采样器（如需要）、传输窗口：有反馈 `p=clamp(N*8/1000,8,128)`、`c=16`；无反馈 `p=clamp(32*max(1,N/1000),32,128)`（高速再限制为不超过 8ms/传输）、`c=clamp(ceil(目标在途包数/p),8,16)`（全速无反馈 32 包 × 10 个传输 = 320ms，高速 64 包 × 16 个传输 = 128ms）。每个传输预分配 `p × 单包最大字节` 缓冲，等时包按顺序连续填入。

**解码与数据流**（`UsbExclusiveManager.decodeLoop`）

- `MediaExtractor` 支持 http(s)（附带网易云 `Referer` / `User-Agent` 请求头）与本地文件（缓存 / 下载的 `file://` 或路径）；`MediaCodec` 配置时优先请求 `KEY_PCM_ENCODING = ENCODING_PCM_FLOAT`，失败依次退回 16 位设置 → 默认输出。实际输出编码以 `outputFormat` / `INFO_OUTPUT_FORMAT_CHANGED` 为准，兼容 float32 / 16 位 / 8 位 / 24 位打包 / 32 位整型。
- 解码线程把输出缓冲转换为 float32 交错 PCM，经 JNI `nativeWrite` 写入原生环形缓冲（`GetFloatArrayRegion` → `usbAudioWrite`）；缓冲超过 75% 时休眠 10ms 等待，实现背压。
- 预缓冲达到 0.5 秒（或遇到 EOS）后调用 `nativePlay` 提交传输并启动事件线程；暂停时不取消传输，而是继续发送静音包（位置不推进），恢复只需清除暂停标志，避免取消 / 重新提交引起的爆音与句柄隔离问题。
- 跳转（`seek`）：解码线程执行 `extractor.seekTo(ms, SEEK_TO_PREVIOUS_SYNC)` + `codec.flush()`（失败则 `reset/configure/start`），并调用 `nativeFlush(ms)` 清空环形缓冲、重置重采样器与调度相位、把位置基准设为 `ms`。
- 完成判定：解码到 EOS 后环形缓冲排空并再等待 650ms（让在途 USB 传输中的 128~320ms 数据播完）才上报 `completed`，避免提前切歌裁掉结尾。
- 音量：每 100ms 读取系统媒体音量（`STREAM_MUSIC`），普通模式以 `(cur/max)²` 作为软件增益写入原生；比特完美模式下系统媒体音量为 0 时静音、否则单位增益。切歌 / 中断时若设备拔出或传输失败（错误评分连续达到 8、提交失败、`LIBUSB_TRANSFER_NO_DEVICE`），通过事件流通知 Dart，`PlayerController._fallbackFromUsb` 从当前进度无缝回退 just_audio 并提示用户。

**原生实时路径**（`uac_driver.cpp`）

- **包调度**：无反馈使用整数余数 `r += fs; n = r/N; r %= N`，任意时刻与理想值误差 < 1 帧；显式反馈使用 Q32 相位累加 `phi += R; n = phi>>32; phi &= 0xFFFFFFFF`，更新速率不丢帧。
- **反馈换算**：`R = round(v · N_src · 2^32 / (2^q · N))`（全速 `q=14, N_src=1000`，高速 `q=16, N_src=8000`；3 / 4 字节载荷均接受，高速 4 字节最高 4 位须为 0，全零 / 全一无效）。为兼容 32 位 ARM 不使用 `__int128`：约去公因子后用 64 位长除法计算整数与小数部分并四舍五入。多数厂商不按规范报告，先按标称值 `R0` 用 2 的幂次对齐（`[0.75R0, 1.5R0]` 区间，s ∈ [-8,8]）修正数量级，后续样本复用同一 s。
- **速率估计**：5 样本窗口取上中位数，估计值 `R` 向中位数移动 `max(1, |m-R|>>2)`；反馈超过 300ms 未更新则清空窗口并退回标称速率，重新收到样本后需连续 3 个有效样本才再次启用；超过 300ms 的停滞自动恢复，不进入失败状态（简化了参考实现的完整状态机）。
- **完成回调**：每个数据回调结算错误评分（全成功 -1，坏包 +坏包数+1，上限 8），随后在管道锁内为每个包取帧数、从环形缓冲取数并做格式转换、重新提交；取消 / 停止后不再重提。反馈端点使用 4 个各 8 包的 IN 等时传输，回调中逐包解析并重新提交。
- **PCM 转换**：float32 → 16 位（×32768，截幅）/ 24 位（×8388608，3 字节子槽写 3 字节 LE，4 字节子槽符号扩展写入 4 字节 LE）/ 32 位（×2^31）；非比特完美模式乘以软件增益，比特完美模式保持样本不变（仅音量为 0 时整块清零）。
- **重采样**：`fc = 0.48·min(1, f_out/f_in)`，单侧抽头 `L = clamp(ceil(32/(2fc)), 32, 320)`，Kaiser 窗（β=9）sinc 核，129 个相位行 + 相邻行差，运行时按相位线性插值；历史缓冲起始补 `L-1` 帧零，读取位置用 `int64 posNum`（单位 1/f_out 输入帧）推进，按 2048 帧批量裁剪历史；声道映射（单声道复制 / 立体声取平均 / 补零）在读环形缓冲时完成。
- **环形缓冲**：源采样率浮点交错，容量 `min(64MiB, max(3 秒, ...))`；写入（解码线程）与读出（事件线程）用独立互斥锁，重采样 / 调度状态由 `pipelineMutex` 保护，`nativeFlush` 按同一加锁顺序清空。
- **关闭**：`stopStream` 在提交锁内置停止标志 → 取消全部数据与反馈传输 → 事件线程等到在途计数归零退出（最多 3s）；超时则会话标记 `orphaned` 并由分离的事件线程以 `shared_ptr` 持有，句柄 / 缓冲不释放，防止内核回调访问已释放内存。

**边界与已知限制**

- 仅支持 Type I PCM 等时 OUT 端点；不处理 DSD / DoP、压缩音频流、隐式反馈端点（异步且无显式反馈的候选会被拒绝并回退系统输出）、Feature Unit 硬件音量（比特完美模式下的音量需用 DAC 自身按键调节）。
- 不支持运行时热切换声道 / 格式，切歌通过关闭并重新打开会话实现（两次打开间隔 ≥ 120ms）。
- 总线速度在旧内核无法获取时仅按 `bcdUSB` 与高带宽端点推断，极少数全速异步 DAC 可能被误判而回退系统输出。
- 未在真实小尾巴上做实机协议验证（开发环境无 USB 音频设备），协议细节依据 USB Audio 规范、Linux `sound/usb` 与 NeriPlayer 文档实现；失败路径全部回退系统播放，不会导致无声。


### 5.4 Windows 独占输出（v1.7.3 新增，WASAPI Exclusive，实验性）

目标：在 Windows 上绕过系统混音器（Audio Engine）与音频引擎的会话音量 / 重采样，把解码后的 PCM 以 **WASAPI 独占模式**直接写入所选输出端点（USB DAC / 小尾巴、声卡、HDMI）。与 Android 不同，Windows 原生提供独占接口，无需自研 USB 协议驱动。

**分层结构**

| 层 | 文件 | 职责 |
|---|---|---|
| Dart 服务 | `lib/player/usb_audio.dart` | 三端统一 `UsbAudioService`：Windows 走 `win_exclusive_control` 通道，`open` 轮询等待状态，会话期间每 100ms `poll` 获取状态 / 进度 / 格式信息，合成 `completed` / `error` 事件 |
| Dart 接入 | `lib/player/player_controller.dart`、`lib/pages/settings_page.dart` | 与 Android 共用 `_usbActive` 双后端分支；Windows 非比特完美模式用「应用单独音量」`_appVolume` 经 `setVolume` 作为软件增益（独占时系统音量合成器不再作用于该流）；`_usbErrText` 增加 Windows 错误码；设置页按平台切换标题 / 说明 / 设备选择弹层（USB 设备优先并标记 `USB`、`系统默认`） |
| 平台通道 | `com.applemusic.apple_music_netease/win_exclusive_control` | `isSupported / listDevices / requestPermission（恒允许）/ open / poll / play / pause / seek / stop / setVolume`，全部在 Flutter 平台线程同步处理 |
| 原生引擎 | `windows/runner/win_exclusive_audio.{h,cpp}` | 设备枚举、Media Foundation 解码、WASAPI 独占格式协商、渲染线程 / 解码线程、Kaiser 重采样回退、状态轮询 |
| Flutter 注册 | `windows/runner/flutter_window.cpp`、`windows/runner/CMakeLists.txt` | `RegisterWinExclusiveChannel`；链接 `propsys / shlwapi / mfplat / mfreadwrite / mfuuid` |

**打开流程**（`open` → `StartOpen` → 后台线程 `RunOpen`）

1. `StartOpen` 立即创建新 `Session`（含 `render_event` / `wake_event` / `render_done_event`），替换全局 `g_session` 后启动分离的 `RunOpen` 线程并马上返回；Dart 在 `UsbAudioService._openWindows` 中每 50ms 调 `poll` 等待 `state` 离开 `opening`（最长 15s，超时提示 `open_timeout` 并 `stop`）。
2. 新会话等待旧会话 `render_done_event`（最多 1.5s），保证旧 WASAPI 流释放设备后再初始化同名端点。
3. 设备枚举：`IMMDeviceEnumerator::EnumAudioEndpoints(eRender, DEVICE_STATE_ACTIVE)`，读取 `PKEY_Device_FriendlyName` 与 `PKEY_Device_EnumeratorName`（等于 `USB` 记为 `isUsb`），`GetDefaultAudioEndpoint` 标记 `isDefault`；排序 USB 优先、默认设备优先。
4. 解码器（`OpenSourceReader`）：`MFCreateSourceReaderFromURL`（http/https/file URL）或 `SHCreateStreamOnFileEx` + `MFCreateMFByteStreamOnStream` + `MFCreateSourceReaderFromByteStream`（本地缓存 / 下载文件）。`SetStreamSelection(ALL, FALSE)` 后选中第一个音频流，读取源采样率 / 声道 / 位深（来自 `GetNativeMediaType`）与时长（`MF_PD_DURATION`）。请求输出 PCM 类型：先 float32（`MFAudioFormat_Float`，保留 24 位精度），失败退回 16 位 PCM；`GetCurrentMediaType` 校验实际输出子类型。声道仅接受 1 / 2。
5. 格式协商（`OpenWasapi`）：`IAudioClient::IsFormatSupported(AUDCLNT_SHAREMODE_EXCLUSIVE, WAVEFORMATEXTENSIBLE)`。采样率顺序：源采样率 → 同族（44.1k / 48k 族）按与源的对数距离升序 → 另一族；声道：源声道（单声道在普通 pass 额外尝试立体声）；位深变体：16-in-16、24-in-32、24-in-24(3 字节)、32-in-32。`bitPerfect=true` 且（float 解码或源位深 ≤ 16）时先走严格 pass（采样率、声道与源相同，有效位 ≥ 源位深），否则走普通 pass（不重采样优先）：严格 pass 命中 `bitPerfect=true, resampled=false`；普通 pass 命中 `resampled = outRate != srcRate`。全部失败返回 `no_compatible_output_format`。
6. 初始化：`GetDevicePeriod`，缓冲取约 40ms 的周期整数倍；`Initialize(EXCLUSIVE, AUDCLNT_STREAMFLAGS_EVENTCALLBACK, ...)`；若驱动返回 `AUDCLNT_E_INVALID_STREAM_FLAG`（0x88890016，本机测试的 NVIDIA 端点即如此）等失败，则改以不带标志的 `Initialize` 重试并退回**定时轮询**渲染（`use_events=false`，轮询间隔 `clamp(缓冲毫秒/8, 2, 10) ms`）。`SetEventHandle`（仅事件模式）、`GetBufferSize`、`GetService(IAudioRenderClient)`。
7. 初始化环形缓冲（解码采样率 × 3s，上限 64MiB）与重采样器（`decRate != outRate` 时，算法与 Android 引擎相同：Kaiser β=9、129 相位 + 线性插值、历史初始补 L-1 零）；按 `autoplay` 设置初始暂停态，启动分离的 `DecodeThread` 与 `RenderThread`，打开线程释放自己持有的引用并 `CoUninitialize`。

**解码线程**（`DecodeThread`）

- `ReadSample` 循环：先处理 `seek_target_ms`（`SetCurrentPosition(GUID_NULL, VT_I8 ms*10000)`）；背压：环形缓冲空闲不足 250ms 时等待 15ms 再试；20ms 等待 `decode_done` 后 EOS 不退出线程，便于拖动后继续解码。
- 样本转换：`ConvertToContiguousBuffer` → float32 直接拷贝 / int16 归一化到 float（÷32768）；写入环形缓冲时分块处理，空间不足等待 10ms；每次写入前后检查 `generation` 与 `seek_target_ms`，拖动期间从 `ReadSample` 返回的旧位置样本直接丢弃。
- `MF_SOURCE_READERF_ENDOFSTREAM`：样本处理完后置 `decode_done`（若同时有 seek 请求则暂不置位）。失败返回 `decode_failed`。

**渲染线程**（`RenderThread`）

- 预缓冲：等待环形缓冲 ≥ max(1024, 100ms) 或 `decode_done` / 出错；`autoplay=false` 时进入暂停分支并把状态置为 `paused`（Dart `open` 据此立即返回，不会发出声音）。
- 主循环：暂停时 `IAudioClient::Stop()` 并等 `wake_event`；完成态等待 `play / seek / stop`；启动时 `Start()` 并把 `opening` 推进到 `playing`。事件模式等 `render_event | wake_event`（30ms 超时）；轮询模式等 `wake_event` 最多 `poll_ms`。每次 `GetCurrentPadding` 计算可写帧数 `frames = bufferFrames - padding`，在管线锁内取数：
  - 不重采样：`FloatRing::readMappedLocked` 直接做声道映射（单声道↔立体声）；
  - 重采样：按 `ceil((frames+4)·inRate/outRate)+4` 取源帧推入重采样器，`produce(frames)` 不足部分补零，再做声道映射；
  - `played_frames += got`（只累计真实音频帧，欠载补零不推进），`position = base + played*1000/outRate`。
- PCM 打包（`ConvertToDevicePcm`）：按设备格式与增益转换。16 位：`llround(x*32768)` 截幅到 [-32768, 32767]；24-in-24：`llround(x*8388608)` 写 3 字节 LE；24-in-32：24 位值左移 8 位写入 int32（高 24 位有效）；32 位：`llround(x*2147483648)`；使用 2 的幂次缩放 + 截幅，保证单位增益下 16/24 位整数样本经 float 往返无损（比特完美成立的前提）。比特完美模式增益强制 1.0，否则取 `gain`（应用单独音量）。
- `GetBuffer` → 转换 → `ReleaseBuffer`；`GetCurrentPadding / GetBuffer / ReleaseBuffer` 失败（设备拔出 / 被抢占）置 `device_removed`。
- 完成判定：`decode_done && got == 0` 连续 350ms → `Stop()` 并置 `completed`（重采样器尾部 1~数毫秒的残留历史会在这段时间内被 `produce` 排空，不会吞掉结尾）。
- 退出时释放 `IAudioRenderClient / IAudioClient`，`SetEvent(render_done_event)`。

**控制命令**

- `play`：清除暂停；`paused → playing`，完成态直接置 `playing`（Dart 在单曲循环 / 播完重播时会先 `seek(0)`）；唤醒渲染线程。
- `pause`：置暂停并把 `playing / opening → paused`。
- `seek(ms)`：在管线锁内清空环形缓冲、重置重采样器与位置基准、`generation++`、`decode_done=false`，完成态退回 `paused`，写 `seek_target_ms` 并唤醒两个线程；解码线程随后 `SetCurrentPosition`。
- `stop`：清空全局会话引用、置 `stop`、唤醒两个线程；线程各自释放资源，Dart 置 `stopped` 并停止 100ms 轮询定时器。
- `poll`：返回 JSON：`state / positionMs / durationMs / error / rate / bits / channels / srcRate / srcChannels / srcBits / resampled / bitPerfect / exclusive / rateSettable`；Dart `_applyWinPoll` 只在状态或格式信息变化时 `notifyListeners`，位置变化仅更新 `positionListenable`。

**实测（本机 Windows，真实输出端点）**

- 用独立测试程序（直接 `#include "win_exclusive_audio.cpp"`，生成 3 秒 440Hz WAV）对 NVIDIA HDMI 端点验证：48kHz / 16bit 严格 pass → `bitPerfect=true`，约 3.87s 自动进入 `completed` 且 `positionMs` 停在 3000；播放中 `pause → play` 位置（1136 → 1186 → 1539…）连续；`seek(2000)` 后约 2.7s 完成。
- 44.1kHz 源输出到仅支持 48kHz 的同一端点：自动回退为 `rate=48000, resampled=true, bitPerfect=false`，进度与完成判定正常（重采样路径）。
- USB 游戏耳机（ZhuAudio ZG3）驱动对所有 PCM 格式的 `IsFormatSupported(EXCLUSIVE)` 均返回 `0x88890008`（`AUDCLNT_E_UNSUPPORTED_FORMAT`），引擎返回 `no_compatible_output_format` 由 Dart 自动回退系统输出——说明「回退路径」也在真实设备上验证过。

### 5.5 iOS USB 外接输出优化（v1.7.3 新增，实验性）

**为什么不是真正的独占**：iOS 不向第三方 App 开放 USB Audio Class 接口的原始访问权限（USB DAC 由系统音频服务统一接管，App 只能通过 `AVAudioSession` / AVPlayer / AudioUnit 使用系统路由）。因此 iOS 端不做裸 USB 驱动，改为在系统允许范围内减少劣化环节：

1. **路由识别**：`ios/Runner/AppDelegate.swift` 中的 `UsbAudioIos`（与 AppDelegate 同文件，无需改 Xcode 工程文件）监听 `AVAudioSession.routeChangeNotification`，从 `currentRoute.outputs` 过滤 `portType == .usbAudio`，通过 `ios_usb_events` EventChannel 推送 `devices` 列表（含 UID / 端口名）；`isSupported` 恒为 true。
2. **采样率匹配**：Dart 侧 `lib/player/audio_probe.dart` 在每首歌开始前用 HTTP Range（或本地文件）读取头部 ≤ 64KB（M4A 失败再取末尾 128KB），解析源采样率 / 位深 / 声道：
   - FLAC：`fLaC` + STREAMINFO（第 18–21 字节的 20 位采样率、3 位声道、5 位位深）；
   - OGG Vorbis：`\x01vorbis` 标识头（rate 4 字节 LE）；Opus：`OpusHead`（固定 48kHz）；
   - M4A/MP4：`mp4a` 采样条目（+20 声道、+22 位深、+28 采样率 16.16 高 16 位）；
   - MP3：跳过 ID3v2 后扫描帧同步（MPEG1/2/2.5 采样率表）。
   探测超时 2s，失败返回 null（仅应用会话选项，保持默认采样率）。`PlayerController._loadCurrent` 在 iOS 且 `usbAudio.ready` 时先 `await optimizeIosForUrl(...)` 再加载 just_audio，避免加载后再切采样率导致重新缓冲。
3. **会话配置**（`configure` 方法）：`setCategory(.playback, mode: .default, options: [])`（关闭混音）、`setPreferredIOBufferDuration(0.01)`、`setPreferredSampleRate(源采样率)`、`setActive(true)`，返回 `{ok, sessionRate, bitDepth, usb, deviceName, ioBufferDuration}`；Dart 记录 `sessionInfo`，状态栏显示 `已连接：设备 · 曲目 96kHz · 输出 96kHz · 采样率已匹配`（`matched = 源采样率 == 会话采样率`）。`restore` 把两项首选值复位为 0，不打断正在播放的音频。
4. **接入方式**：iOS 不走原生独占引擎（`usesNativeEngine=false`），播放仍由 just_audio（AVPlayer）完成；`_usbSignature` 在 iOS 上包含「开启状态 / USB 设备 / 比特完美开关」，插拔 DAC 或切换开关时自动从当前位置重载当前曲目并重新应用会话配置；`setActive` 与 audio_session 的类别配置均由本模块在播放前覆盖为「非混音 + 首选采样率」。

**局限**：不是严格意义的独占与比特完美（系统 mixer 仍在路径中，只能减少重采样机会）；效果取决于 iOS 版本与 DAC 是否支持运行时采样率切换；iOS 端仅通过 GitHub Actions（macOS runner）编译校验，未在真实 iPhone + 小尾巴上实测。

## 6. 界面：MeiloX 浅色主界面 + 顶部/底部液态玻璃（v1.1.0 起）

v1.1.0 的主界面按 MeiloX 的浅色风格整体重做；v1.1.1 起顶部标题栏与底部导航 / 搜索圆钮 / 迷你播放器都改为能透出背景的液态玻璃，并做了一轮流畅度优化；v1.1.2 把材质底层换成开源库 [g1455](https://github.com/PlugFox/g1455) 的 `GlassHost` + `GlassSurface` 片元着色器，实现真正的折射 / 模糊 / 染色 / 边缘高光（之前用 `BackdropFilter` 只能模糊，看起来像白色胶囊）；v1.1.3 专门优化底栏 / 迷你播放器点击切换的流畅度（页面实例缓存、玻璃与内容分层重绘、细粒度通知、隐藏玻璃剔除捕获，见 6.3 节）；v1.1.4 优化播放页返回主界面的转场（低分辨率放大替代全屏高斯模糊、播放页各区块独立重绘边界，见 6.3 节第 12 条）；v1.1.5 按反馈去掉全屏封面背景，改为封面主色深色渐变（见 6.3 节第 13 条）；v1.1.6 接入 `audio_service` 系统媒体控制（见第 5 节）；v1.1.7 优化二级页全面屏侧滑 / 预测返回动画（见 6.3 节第 14 条）；v1.1.8 增加全局路由转场跟踪并在全部转场期间停用玻璃捕获（见 6.3 节第 15 条）；v1.1.9 按反馈恢复 1.1.7 的预测返回样式，改用转场快照加速并保留玻璃降级（见 6.3 节第 16 条）。全屏播放页与网页登录页仍保留 6.4 节起描述的 Apple Music 深色风格。`theme.dart` 中同时保留两套主题：

- `buildLightTheme()`：主界面用。白底 `#FFFFFF`、分组底 `#F2F2F7`、文字 `#000000` / 次级 `#8E8E93` / 三级 `#C7C7CC`、分隔线 `#E5E5EA`、强调红 `#FF453A`、蓝 `#007AFF`；AppBar 白底黑字、无水波纹、红色开关与文本选区、白底圆角 22 弹窗、浅灰悬浮圆角 Toast。
- `buildAppTheme()`：播放页 / 网页登录页用。纯黑背景、`#FA2D48` 强调红、毛玻璃配色（沿用 v1.0.x）。
- 系统栏：主界面 `SystemUiMode.edgeToEdge` + 透明状态栏 + 深色图标 + 透明系统导航栏（`applySystemUi`）；`openNowPlaying` / `openWebLogin` 在 push 前切浅色图标与深色主题，`.whenComplete(applySystemUi)` 返回时恢复。这样浅色主界面与深色播放页能共存且互不污染。

### 6.1 主界面布局（MeiloX 复刻）

参考 MeiloX 源码的尺寸常量与截图，独立用 Dart 实现，关键值（dp）：

- **根 Shell（`root_shell.dart`）**：底层为极淡的环境渐变 + 四团柔和彩色光斑（顶部淡蓝紫 `#B9C6FF`、左下淡粉 `#FFBEDB`、右下淡青 `#B5EEFF`、中下淡金 `#FFD9A8`，各 Tab 页 `Scaffold` 透明以透出底色），其上 `IndexedStack` 四个页面（首页 / 发现 / 媒体库 / 设置，各包 `TickerMode` + `RepaintBoundary`），再叠上悬浮的迷你播放器、液态玻璃导航胶囊与搜索圆钮。底栏：左右 `20dp`，导航胶囊高 `60dp` 圆角 `30dp`，距底部 `8dp`；导航胶囊右侧留出 `8dp` 间隙 + `60×60dp` 搜索圆钮（圆角 `30dp`）；迷你播放器与导航顶边间距 `8dp`。`MeiloX.bottomInset(context)` 统一计算「安全区 + 底栏 + 迷你播放器 + 间距」供各页列表底部留白与 Toast 避让。切 Tab / 搜索带 `HapticFeedback`。
  - **滚动收起（v1.3.2，参考 MeiloX `MeiloXNavigationScrollState` 与 `GlasmioNavigationBarWithTrailingItem`）**：`RootShell` 手机分支用 `NotificationListener<ScrollNotification>` 只监听 `depth == 0` 的纵向滚动（忽略首页横向分页 / 列表嵌套滚动）：展开时向下滚动累计 `64dp`（且 `pixels > 4`、`maxScrollExtent > 0`）即收起；收起后向上滚动累计 `48dp`、`pixels` 回到顶部或顶部下拉过冲即展开；切 Tab 时自动展开。`_phoneChrome` 用 shared `AnimationController`（340ms `easeOutCubic`）同时驱动：导航胶囊宽度 `(屏宽 - 108dp) → 60dp`（圆角始终为高一半，形变为圆形），胶囊内四 Tab 行与选中指示器在前 1/3 进度淡出，当前 Tab 图标在后 70% 进度淡入并放大到 `28dp`；迷你播放器 `left/right 20dp → 88dp`（贴在左侧圆钮与右侧搜索圆钮之间）、`bottom` 从导航上方 `8dp` 下移到与圆钮同底、高度 `50dp → 60dp`，`MiniPlayerCapsule(inline: p)` 随进度把下一首按钮宽度收窄并淡出，只保留封面、歌名歌手与播放 / 暂停（对应 MeiloX 内联迷你播放器）。搜索圆钮保持固定位置且不随动画重建（放在 `AnimatedBuilder` 外）。收起后点击圆形按钮展开导航（不切 Tab）；底部页面留白仍沿用展开值，不会因收起引起列表跳动。
  - **迷你播放器图标（v1.3.2）**：`MeiloPlayPauseButton` / `MeiloSkipButton` 用 `Canvas` 自绘 MeiloX 同款实心圆角图形：播放三角（圆角三角形，宽高比约 0.82、光学右移 0.75dp）、暂停双圆角竖条、下一首两枚三角（静止中心距为 `size × 19.32/44`，上一首水平镜像）。播放/暂停切换为 60ms 缩到 0.3 + 220ms `easeOutQuad` 回弹，并交叉淡化新旧图标（对齐 `AppleMusicPlayPauseMotion`）；下一首点击触发 520ms 三阶段滚动动画（右三角滑出淡出、左三角滑到右侧、新三角从左侧进入，`AppleMusicSkipIcon`）；加载缓冲时显示 22dp 旋转圈。
- **大标题折叠头部（`MeiloXSliverHeader`，`widgets/meilox_ui.dart`）**：`SliverAppBar(pinned, toolbarHeight 56, expandedHeight 126, centerTitle)`；展开时在下方显示 `34sp w800` 大标题（字距 `-0.8`）；`flexibleSpace` 用 `LayoutBuilder` 按当前高度算连续收起进度 `t = (maxH − h) / (maxH − minH)`，大标题随 `t` 连续淡出、顶部 `MeiloXTopGlass` 随 `t` 渐入并显示 `17sp w700` 居中紧凑标题。折叠 bool 由头部内部监听传入的 `ScrollController` 维护（只重建头部，不触发整页 `setState`）；`t ≤ 0.015` 时不创建 `BackdropFilter`，展开静止时零模糊开销。
- **顶栏合并胶囊（`MeiloXProfilePill`）**：白底高 `42dp` 圆角 `21dp`、细边框 + 轻投影；左侧 `queue_music_rounded` 25dp（音源），右侧 32dp 圆形头像（`NetImage`，无头像时灰底人形图标），点击分别提示当前音源 / 进入设置。
- **首页（`home_page.dart`）**：大标题「首页」+ 合并胶囊；问候语 `20sp w700`（<6 夜深了 / <12 早上好 / <14 中午好 / <18 下午好 / 其余 晚上好），v1.4.0 起下方加日期与副标题（`12月22日 周一 · 为你准备了新的推荐`）；横向推荐卡区高 `300dp`、左右 padding `16dp`、卡间距 `12dp`，每张 `225×300dp` 圆角 `14dp` 黑底封面 + 四段黑色渐隐，左下角图标 + 小标签 + 标题——「每日推荐」（自绘日历图标 `_DayCalendarGlyph`，日历上显示当日日期数字，登录后可用）与「心动模式」（`monitor_heart` + 红心歌曲相似推荐）；「根据「歌名」为你推荐」（登录后取每日推荐，未登录回退新歌并改标题「新歌速递」）下一行 `160dp` 高的横向分页歌曲流 `_ThreeColumnSongList`：每页宽 `min(304, 屏宽 − 32 − 36)`，右侧留 `36dp` 露出下一页 peek，每页 3 行 `_HomeSongRow`（封面 `48×48dp` 圆角 `3.5dp` 带细边框，标题 `14.5sp w400` 行高 `19/14.5`，歌手 `12.2sp` 次级色，右侧 `more_horiz` 22dp 打开操作弹层；行高 48/56dp，分隔线 `0.5dp` 从封面右侧 `60dp` 起）；v1.4.0 起其后依次为：新歌速递（登录后显示的 `RecommendSongCard` 横滑歌曲卡，136dp 方图 + 角标播放 + 歌名 / 歌手）、推荐歌单（`PlaylistCard` 横滑）、每日歌单（登录后 `recommendDailyPlaylists`）、新碟上架（`RecommendAlbumCard` 146dp）、热门歌手（`RecommendArtistCircle` 76dp 圆头像）、推荐播客（`RecommendProgramCard` 150dp，点击播放节目主音频）、排行榜（`PlaylistCard` 横滑）。分区标题统一用 `RecommendSectionTitle`（20sp w700 + 可选副标题 / 更多），推荐卡片组件集中在 `widgets/recommend_cards.dart`。下拉刷新会调用 `clearDiscoveryCache()` 清掉推荐相关缓存后重新聚合。
- **发现（`charts_page.dart`，v1.4.0 改为推荐流）**：大标题「发现」+ 合并胶囊（宽屏隐藏）；顶部横向分类胶囊（`_CategoryChip`，选中红底白字、未选中浅灰底）：全部 / 华语 / 流行 / 摇滚 / 民谣 / 电子 / 说唱 / 爵士 / 古典 / 轻音乐 / 影视原声。数据由 `loadDiscover(category)` 聚合（`全部` 并行请求推荐歌单 / 推荐新音乐 / 新碟 / 热门歌手 / 推荐播客 / 榜单，非全部走 `categoryPlaylists`，明文接口 `-462` 时由 `smartGet` 自动回退 eapi 的 `/api/playlist/list`）；分类结果做内存缓存（`Map<String, DiscoverFeed>`），切换分类有缓存即秒开，下拉刷新调用 `clearDiscoveryCache()` 并保留旧内容直到新数据返回。布局仿 MeiloX `SourceFeedScreen(FeedKind.DISCOVER)`：手机端首张歌单为 `_DiscoverHeroCard`（1.12 比例圆角 22 封面、底部黑色渐变、左上 `music_note`、底部标签 / 歌单名 / 播放量），其余为 `_DiscoverPlaylistCard` 网格（圆角 16 封面 + 描边 + 右上角半透明播放量胶囊 + 下方两行标题）；宽屏不放大卡，直接 4 / 5 列网格（列数按宽 560 / 760 / 1000 分档，`mainAxisExtent = itemW + 62`）；随后是 新歌速递、新碟上架、热门歌手、推荐播客、排行榜（最多 4 个，`RecommendSectionTitle.onMore` 打开 `_AllChartsSheet` 底部弹层，2 / 3 / 4 列网格展示 `toplist()` 全部榜单）。
- **媒体库（`library_page.dart`）**：未登录显示灰底圆形图标 + 标题 + 描述 + 红色「登录 / 注册」按钮；已登录顶部账号行（58dp 圆头像、昵称 `21sp w700`、副标题「网易云音乐账号」），下方两张 `_QuickTile`——「每日推荐」红色渐变白字 + 日历图标、「我的歌单」浅灰渐变黑字 + 副标题「创建 X · 收藏 Y」，点击用 `Scrollable.ensureVisible(alignment: 0.12)` 平滑滚到歌单切换栏。歌单区用 `_isCollected`（`subscribed == true` 或 `ownerId != 当前用户`）分成「创建的歌单」与「收藏的歌单」两组；v1.2.0 起不再把两组合并成长列表上下排布，而是在快捷卡下方放置 `_PlaylistSegmentBar` 分段切换控件（浅灰胶囊 + 选中项白色圆角凸起 + 180ms 过渡，标签带各自数量），点击切换下方 2 / 3 / 4 列网格，不用滚到底部找收藏的歌单；当前组为空时显示浅灰圆角提示卡（如「还没有收藏的歌单」）。
- **设置（`settings_page.dart`）**：`mGrouped` 分组灰底 + 白底圆角 16 卡片，分「账号 / 外观 / 播放 / 缓存与下载 / 音源 / 关于」六组（v1.6.0 新增「外观」组）：账号行（头像 + 昵称 + 退出登录 / 去登录）；播放组（v1.1.9）含「智能过渡」「音乐淡入淡出」「允许与其他应用同时播放」三个开关，以及「WiFi 下默认音质」「使用流量时默认音质」两行（点击弹出底部音质选择面板，见 5.2 节）；缓存与下载组（v1.5.0）见 6.9 节；音源组为备用解析音源开关 + 地址输入框 + 保存按钮；v1.2.2 起在播放组末尾增加「均衡器」一行（右侧显示 已关闭 / 预设名 / 自定义），点击进入 `equalizer_page.dart`（见 5.2 节）；外观组为「主题外观」一行（显示 跟随系统（当前浅色/深色）/ 浅色 / 深色，点击弹出三项选择面板，默认跟随系统，见 6.10 节）；关于三行（版本 `1.7.0 (32)` / 界面风格 `MeiloX` / 音乐来源 `网易云音乐`）。作为 Tab 时不显示返回键，作为二级页（从首页头像进入）时带返回键。
- **搜索（`search_page.dart`）**：顶部返回箭头 + `mFill` 圆角 `13dp` 搜索框（聚焦或有内容时出现「取消」）；空历史显示 `MeiloXEmpty`，有历史时胶囊标签 + 「清除」；结果区为「歌曲 N / 歌单」分段控件（灰色容器内白色胶囊滑块），歌曲用 `SongTile`、歌单用 2 列网格。
- **歌曲列表（`songs_page.dart`）与歌单详情（`playlist_page.dart`）**：浅色背景；歌单详情头部用 `_HeaderBackdrop` 封面主色浅色渐变（v1.1.7 起不再对封面做高斯模糊），上叠 150dp 圆角 14 封面、歌单名 `22sp w800`、创建者、播放量、简介，以及红色「播放」与浅灰「随机播放」按钮；两者用 `extendBody: true` 在底部 `bottomNavigationBar` 挂 `MiniPlayer(safeBottom: true)`，列表底部留 `94dp + 安全区`。歌曲列表页 `extendBodyBehindAppBar: true` + 透明 `AppBar` 内放 `GlassBarBackground`（玻璃栏高 56 + 状态栏，内容顶部多留 `安全区 + 56dp`）；歌单详情页的 pinned `SliverAppBar` 同样用 `GlassBarBackground`，滚动时列表封面从玻璃栏下透出模糊色彩。
- **专辑页（`album_page.dart`）与歌手页（`artist_page.dart`，v1.4.0 新增）**：结构沿用歌单详情页（中间限宽 980、透明 pinned `SliverAppBar` + `GlassBarBackground`、`extendBody` + 底部 `MiniPlayer`、`ValueListenableBuilder(player.currentListenable)` 只跟随切歌）。专辑页头部：172dp 圆角 16 封面（带投影）、22sp w800 专辑名、可点击进入歌手页的红色歌手名、`专辑 · 发行日期 · N 首歌曲`、可点击展开 / 收起的三行简介、红色「播放」与浅灰「随机播放」按钮；曲目用 `SongTile(number, showCover: false)` 显示序号 / 歌名 / 歌手。歌手页并行加载 `artistDetail`（`/api/v1/artist/{id}` 的 `artist` + 50 首 `hotSongs`）与 `artistAlbums`（`/api/artist/albums/{id}`，受限时 eapi 兜底）；头部为圆形头像（手机 118dp / 宽屏 132dp）、24sp w800 名称、别名、单曲 / 专辑数、可展开简介、「播放热门 / 随机播放」；其后为「专辑」横滑 `RecommendAlbumCard`（点击进专辑页）与「热门歌曲」50 首 `SongTile(number, showAlbum: true)`。

### 6.2 液态玻璃（`widgets/glass.dart`，基于 g1455）

**为什么换库**：v1.1.0 / v1.1.1 用 `ClipRRect + BackdropFilter` 做高斯模糊，再叠渐变染色与自绘高光。`BackdropFilter` 只能「模糊 + 染色」，没有折射（透镜位移）与边缘 Fresnel 高光，在浅色页面上看起来还是一块偏白的胶囊，透不出 Apple Music 那种「后面画面被弯曲、边缘亮起」的玻璃感。GitHub 上做 Flutter 液态玻璃的开源项目有：

| 项目 | 思路 | 取舍 |
| --- | --- | --- |
| [PlugFox/g1455](https://github.com/PlugFox/g1455)（MIT，0.5.0，★~50，Flutter ≥3.47） | `GlassHost` 统一捕获玻璃下方内容成一个 atlas（仅内容变化时重拍），`GlassSurface` 着色器按圆角 SDF 做边缘折射位移 + 模糊 + 染色 + rim 高光；支持 Impeller / Skia / Android GLES | **最终采用**：纯 Dart + 片元着色器、无平台通道；按成本设计（静止零捕获、共享一次捕获）；Android / iOS 行为一致 |
| [whynotmake-it/flutter_liquid_glass](https://github.com/whynotmake-it/flutter_liquid_glass)（★~470） | 每块玻璃走 `ImageFilter.shader` / 自定义 layer 采样 backdrop 做折射 | 效果也很好，但组件较重、依赖 Impeller；多块玻璃各自采样背景 |
| [renancaraujo/liquido](https://github.com/renancaraujo/liquido)（MPL-2.0，★~200） | 在 `RenderBox` 里用 `Picture.toImageSync` 抓背景，着色器里 13×13 手写高斯 + 边缘折射 | README 明确标注实验性质、非性能优化（169 次采样/像素），不适合我们「不要负优化」的要求 |

**集成方式**：

```dart
// main.dart —— GlassHost 位于 MaterialApp.builder（Navigator 之上），
// 保证所有页面与弹层都在捕获范围内；启动时预编译着色器。
builder: (context, child) => GlassHost(
  finish: GlassStyles.clear,
  child: AppScope(api: api, player: player, child: ...),
),

// 任意玻璃：LiquidGlass 内部就是 g1455 的 GlassSurface
LiquidGlass(
  borderRadius: BorderRadius.circular(30),
  finish: GlassStyles.clear, // frosted.copyWith(tint 0.16, blur 7)
  child: ...,
)
```

- **`GlassStyles`（`widgets/glass.dart`）**：三档 `GlassFinish`，均以 `GlassFinish.frosted` 为基础压低白色染色——
  - `clear`：`tint = rgba(255,255,255,0.16)`、`blurSigmaLogical = 7`，用于底部导航胶囊 / 搜索圆钮，最清透，封面颜色能明显透出；
  - `mini`：`tint = 0.30`、`blur = 7`，用于迷你播放器，略亮保证歌名可读；
  - `bar`：`tint = 0.30`、`blur = 11`，用于顶部标题栏与二级页固定栏。
- **`LiquidGlass`**：对 `GlassSurface` 的轻量封装——`borderRadius`（默认全圆角 999）、`finish`、`presence`（0~1，玻璃渐入用）、`shadow`（外层 `DecoratedBox` 加一层很淡的投影 `black α0.10 / blur 22 / offset (0,8) / spread -4`）、`padding`、`width/height`（`SizedBox` 以在宽松约束下撑出尺寸，如导航胶囊高 60）。
- **各位置**：
  - **导航胶囊**：`height 60, radius 30, finish clear`，四个 27dp 图标 + 10.5sp 标签，未选中黑色，选中红色 `#FF453A`，按压缩放 0.92。v1.1.3 起导航胶囊拆成两层——底层是只含 `SizedBox.expand()` 的静态玻璃 `LiquidGlass`，上层（选中透镜 + 四个按钮）包在独立 `RepaintBoundary` 里，透镜滑动与按压动画只重绘上层，不重跑玻璃着色器。选中透镜 `_GlassIndicator`（52dp 高、radius 26）**不再使用第二块 g1455 玻璃**（g1455 的捕获默认把玻璃区域从 backdrop 中挖掉，嵌套玻璃会得到空洞），改为叠在胶囊内的白色半透明渐变（0.42→0.18）+ 1px 白 0.65 描边 + 上方白色柔光与下方轻投影，形成凸起透镜感；`AnimatedPositioned` 300ms easeOutCubic 滑动。
  - **搜索圆钮**：`60×60, radius 30, finish clear`，中心 `search_rounded` 32dp。
  - **迷你播放器 `MiniPlayerCapsule`**：展开时 `height 50, radius 25, finish mini`，36dp 圆角 5 封面 + 两行文字 + MeiloX 同款 `MeiloPlayPauseButton`（24dp 盒、自绘圆角三角 / 双竖条）与 `MeiloSkipButton`（26dp 盒、双三角），整条点击 `openNowPlaying`；v1.3.2 起支持 `inline`（0→1）与自定义 `height`，主页滚动收起后作为高 60dp 的并排内联胶囊使用（隐藏下一首与进度条）。v1.1.3 起玻璃背景与内容分层：底层静态 `LiquidGlass(child: SizedBox.expand())`，上层内容包在独立 `RepaintBoundary` 内并监听播放器状态——播放/暂停图标切换、加载圈动画只重绘内容层；显示/隐藏与封面标题只跟随 `player.currentListenable`（仅切歌时变化）。
  - **顶部液态玻璃 `MeiloXTopGlass`（`widgets/meilox_ui.dart`）**：位于 `MeiloXSliverHeader.flexibleSpace`，`GlassSurface(borderRadius: zero, finish: bar, presence: t, child: SizedBox.expand())`；收起进度 `t` 由 `LayoutBuilder` 连续计算——`presence` 从 0 渐到 1（展开静止时不绘制、不捕获），底部另叠一条 0.5dp 暗线（不透明度 `0.7t`）分隔内容。`TickerMode` 关闭（隐藏 Tab / 被不透明路由盖住）时 `t` 强制为 0，不参与捕获。
  - **二级页玻璃栏 `GlassBarBackground`**：`GlassSurface(borderRadius: zero, finish: bar.copyWith(tint: white 0.28~0.30))`，放在歌曲列表 `AppBar.flexibleSpace` 与歌单详情 `SliverAppBar.flexibleSpace`，内容从玻璃下方经过时被折射 / 模糊。v1.1.3 起 `GlassFinish` 按透明度缓存复用（避免重建生成新 finish 触发表面重绘），`TickerMode` 关闭时 `presence = 0`。
  - **底部内容透出**：各 Tab 页 `Scaffold` 背景透明，内容区延伸到底部三块玻璃后方；搜索页 `extendBody: true`；同时 `_AppBackdrop` 的彩色光斑保证玻璃在空白区域也有可透出的色彩。
- **性能**：g1455 只在玻璃下方内容发生变化时才重新捕获（静止画面保持上一帧 proxy）；Android Impeller Vulkan / GLES 与 Skia（API 29 以下 / Vivante）都支持，自带 `glass_blur.frag` 做精确高斯；`GlassHost.precache(group: false, ripple: false)` 在启动时只加载需要的两个着色器（`glass_surface.frag` 与 `glass_blur.frag`）。

### 6.3 流畅度优化（v1.1.1 起，v1.1.3 加强底栏切换，v1.1.4/1.1.5 加强播放页，v1.1.7/1.1.8/1.1.9 加强侧滑返回与路由转场）

针对「播放时主界面 / 列表发卡」这一主要瓶颈逐项处理：

1. **拆分播放位置通知（最关键）**：`PlayerController` 原来在 `_onPosition` 里每约 200ms 调用一次 `notifyListeners()`，而迷你播放器、歌曲列表页、歌单页、搜索结果、播放页都用 `ListenableBuilder(listenable: player)` 监听整个控制器——播放时这些界面每秒重建 5 次（迷你播放器里的 `LiquidGlass` / `BackdropFilter` 也被反复重建）。现在新增 `final ValueNotifier<Duration> positionListenable`：`_onPosition` 只更新 `positionListenable` 与 `position`，仅在歌词行下标变化（低频）时才 `notifyListeners()`；v1.1.2 起只有全屏播放页的进度条部分监听它（见下面第 7 条）。`_onPlayerState` 也改为只在 `playing` 或 `buffering` 真正变化时通知。
2. **玻璃滤镜缓存与分组模糊**：v1.1.1 时 `LiquidGlass.filterOf(sigma, saturation)` 静态缓存 `ImageFilter`，底部三块玻璃用 `BackdropGroup` + `BackdropFilter.grouped` 合并采样（v1.1.2 起整块换成 g1455 的共享捕获，静止零捕获，见 6.2 节）。
3. **顶部折叠不再整页重建**：`MeiloXSliverHeader` 改为 `StatefulWidget`，内部监听 `ScrollController` 维护折叠 bool，大标题淡出与玻璃渐入由 `LayoutBuilder` 的连续进度驱动。
4. **图片解码与重建优化（`NetImage`）**：按 `显示宽度 × devicePixelRatio`（不超过 `requestSize`）设置 `cacheWidth`，避免 48dp 小封面解码 400~500px 原图；按 `url|requestSize` 缓存候选地址列表；去掉 `frameBuilder` 中每张图一个的 `AnimatedOpacity` 动画控制器。
5. **非活动 Tab 降耗**：`IndexedStack` 每个页面包 `TickerMode(enabled: i == _tab)`（停止隐藏页的加载圈等动画）与 `RepaintBoundary`（切换 Tab 不重绘其它页面）；迷你播放器外层同样包 `RepaintBoundary`。
6. **其它**：`NetImage` 的 `ClipRRect`、列表项默认 `addRepaintBoundaries: true` 的 `SliverList.builder` 保持；播放页的模糊背景仍单独 `RepaintBoundary` 隔离。
7. **（v1.1.3）切换 Tab 不再重建全部页面**：`RootShell` 原来每次 `setState` 都通过 `_page(i)` 新建 `HomePage(onOpenTab: _select)` / `ChartsPage` / `LibraryPage` / `SettingsPage` 实例，导致点一下底栏就把已访问过的 4 个页面整棵 widget 树全部 rebuild 一遍。现在每个 Tab 的页面 widget 在首次访问时创建并缓存到 `_pages[i]`（`_select` 里 `??=`，`_page` 里只取缓存），切换时 `IndexedStack` 拿到的都是同一个 widget 实例，Flutter 的 `updateChild` 直接短路跳过子树 rebuild，只更新 `TickerMode` / `RepaintBoundary` 包装。
8. **（v1.1.3）底栏 / 迷你播放器「玻璃静态化 + 内容独立重绘」**：g1455 的 `RenderGlassSurface` 是一个整体 repaint boundary，只要它的 child（图标、文字、指示器）重绘，整块玻璃的片元着色器就会重新录制一遍。现在导航胶囊与迷你播放器都把 `LiquidGlass` 作为只含 `SizedBox.expand()` 的静态底层，交互内容作为 `Stack` 上层兄弟节点并各自包 `RepaintBoundary`：指示器 300ms 滑动、Tab 图标按压缩放、播放/暂停图标切换、加载圈旋转都只重绘上层那一小块，不再触碰玻璃绘制；把内容移出玻璃子树也不影响外观（`GlassSurface` 本来就不裁剪 child）。
9. **（v1.1.3）更细的通知粒度 `currentListenable`**：`PlayerController` 新增 `ValueNotifier<Song?> currentListenable`，只在 `playQueue` / `_advance` 改变当前歌曲时更新。`MiniPlayerCapsule`、`MiniPlayer`、`SongsPage`、`PlaylistPage`、`SearchPage` 原来都 `ListenableBuilder(listenable: player)`，任何一次通知（播放/暂停、缓冲、歌词加载、歌词行切换、切换音质）都会把整个列表/迷你播放器重建一次；现在只监听 `currentListenable`，列表仅在切歌时刷新高亮，迷你播放器只跟随当前歌曲显示/隐藏与封面标题（内层按钮区域再单独监听 `player`，且被 `RepaintBoundary` 隔离）。
10. **（v1.1.3）隐藏玻璃剔除捕获图集**：`IndexedStack` 里非当前 Tab 的 `MeiloXTopGlass` 与被不透明路由完全盖住的底栏 / 迷你播放器 / 搜索圆钮虽然不再绘制，但 `RenderGlassSurface.readGeometry()` 只看 `attached && hasSize`，仍会被 `GlassHost` 计入捕获区域（滚动过的隐藏页还会保留 `presence > 0`，多页叠加时图集要打包多份同位置的大槽位）。现在 `LiquidGlass`、`MeiloXTopGlass`、`GlassBarBackground` 都读取 `TickerMode.of(context)`（`RootShell` 对非当前 Tab 关闭 TickerMode，`Overlay` 也会在切换动画结束后对不透明路由下方的页面关闭 TickerMode），关闭时把 `presence` 置 0——g1455 会把 `presence == 0` 的表面从 `captured` 列表移除，隐藏玻璃不再参与背景捕获。
11. **（v1.1.3）播放页高频重建收敛**：`NowPlayingPage` 原来外层 `Listenable.merge([player, positionListenable])` 让每 200ms 的位置更新把整页（封面、模糊背景、歌词、底部控制区）重建一遍，拖动进度条时 `setState` 同样整页重建。现在外层只监听低频的 `player`；底部进度条内部用 `ValueListenableBuilder` 分别监听 `player.positionListenable` 与新增的 `_dragMs`（`ValueNotifier<double?>`，拖动时只更新进度条与时间，不再 `setState` 整页）；`_AmbientBackground` 的 `ImageFilter.blur(72)` 与歌单页头部的 `ImageFilter.blur(55)` 改为静态缓存实例，重建时不会因为新的 filter 对象让整块背景重新模糊。
12. **（v1.1.4）播放页返回转场不再每帧做全屏高斯模糊**：`NowPlayingPage` 由 `openNowPlaying` 以 `PageRouteBuilder` 推入，返回时整页（`SlideTransition`，280ms）随动画下滑，而 `_AmbientBackground` 原来是对铺满全屏的封面做 `ImageFiltered(ImageFilter.blur(sigmaX: 72, sigmaY: 72))` + `ColorFiltered`（饱和度矩阵）。这个 sigma 是逻辑像素，在 1080p + 高 DPR 设备上等效半径接近 200px，而且页面在动画中位移、内容每帧重绘时无法命中缓存，等于每帧都在设备分辨率上重新做一次全屏高斯模糊，叠加歌词区的 `ShaderMask` 和每行歌词的模糊，返回动画必然掉帧；同时 g1455 的 `GlassHost` 在底栏玻璃重新露出时也会重新捕获（捕获会重放整棵子树），进一步放大开销。现在改为：`NetImage(requestSize: 64)` 请求 64px 小封面，`FilterQuality.high`（双三次）直接放大铺满全屏——渐变柔化效果与原来几乎一致，但没有高斯模糊 pass，单帧成本可以忽略；原来放在最外层的 `ColorFiltered` 饱和度矩阵一并去掉（对模糊色块影响肉眼不可见）。另外给播放页内部拆了重绘边界：封面 / 歌词（`ShaderMask` + 歌词列表）/ 队列三种主体各自包 `RepaintBoundary`，底部控制区整体包一层 `RepaintBoundary`，进度条 `_ProgressRail` 再单独包一层——这样每 200ms 的 `positionListenable` 更新只重绘进度条那一小块，`AnimatedSlide` / `AnimatedOpacity` 以及路由滑动都只合成已缓存的图层，不会把歌词（含 `ShaderMask`、各行模糊）整块拖下水；`AppleLyricsView` 的各距离模糊 `ImageFilter` 也改为 `static final List<ImageFilter>` 预建复用。
13. **（v1.1.5）播放页背景改为封面主色深色渐变**：v1.1.4 的 64px 小图上采样虽然流畅，但画面糊成一团色块，观感差（用户反馈「不要做这种全屏封面，会很糊」）。现在 `_AmbientBackground` 不再铺任何背景图：新增 `widgets/cover_palette.dart` 的 `CoverPalette`，用 `http.get` 请求 64px 封面、`ui.instantiateImageCodec(targetWidth: 24, targetHeight: 24)` 解码，按 4bit/通道分桶统计，以「像素数 ×（0.2 + 饱和度）」打分选出主色，并排除明度 <0.06 / >0.94 与饱和度 <0.12 的像素（无彩色像素时退回整体平均色）；结果按封面 URL 静态缓存、并发请求去重，失败返回 null 走中性深灰渐变兜底。背景把主色转为 HSL，饱和度限制在 0.26~0.62、明度压到 0.24 / 0.125 / 0.045，构成「顶部带专辑色调 → 底部接近纯黑」的三段垂直渐变，`AnimatedContainer` 480ms 平滑过渡；整个背景只是颜色渐变，没有图像绘制、缩放或模糊，锐利且零逐帧成本（自动处理空封面与网络失败）。主色提取失败或尚未返回时先用 `#2A2A2E → #1A1A1D → #09090B` 的中性深色渐变，不闪烁。
14. **（v1.1.7）二级页全面屏侧滑 / 预测返回不再掉帧**：Android 15+（targetSdk 35+）默认启用预测返回，侧滑时系统逐帧驱动路由动画，`PredictiveBackPageTransitionsBuilder` 会把整页每帧缩放位移。原来这期间有两类重开销：① 歌单页头部 `ImageFiltered(ImageFilter.blur(55))` 对封面做半径 55 逻辑像素的高斯模糊，页面随手势逐帧变换时模糊层每帧都要按新变换重新栅格化；② 页面上的 g1455 玻璃（歌单页顶栏 + 迷你播放器 + 根壳底栏 / 搜索圆钮 / 迷你播放器 / 首页顶部栏）在返回手势重新露出时全部恢复 `presence`，每帧都要重新捕获背景并执行片元着色器。对应改法：
   - 歌单头部背景改为 `_HeaderBackdrop`：复用 `CoverPalette` 取封面主色，转成 HSL 浅色调（饱和度 0.24~0.58、顶部明度 0.85 → 中部 0.945 → 底部纯白）做三段垂直渐变，`AnimatedContainer` 420ms 过渡；没有任何模糊 pass，观感是干净的专辑色调渐变（与 v1.1.5 播放页思路一致），并用 `RepaintBoundary` 包住整个头部。
   - 新增 `GlassGestureWatcher`（监听 `NavigatorState.userGestureInProgressNotifier`）与 `GlassFallback`（按材质染色强度生成白色半透明填充 + 0.6dp 白描边，尺寸行为与 `GlassSurface` 一致）：`LiquidGlass`、`MeiloXTopGlass`、`GlassBarBackground` 在手势期间用 `GlassFallback` 替代 `GlassSurface`（不注册捕获、不跑着色器、不吃图集），手势结束立即恢复真实玻璃；`userGestureInProgressNotifier` 在 Android 预测返回的 `handleStartBackGesture` 与 iOS 侧滑返回时都会置 true，直到手势动画结束才置回。
   - `AndroidManifest.xml` 的 `<application>` 增加 `android:enableOnBackInvokedCallback="true"`，让系统把预测返回的手势进度交给 Flutter（`PredictiveBackPageTransitionsBuilder` 接管，缩放/位移跟手且会触发 `userGestureInProgress`），而不是只由系统做窗口级动画。
15. **（v1.1.8）路由转场只做平移 + 全部转场期间停用玻璃捕获**：v1.1.7 去掉歌单头部模糊与手势期间的玻璃后仍然不够流畅，瓶颈在转场本身：Flutter 默认的 `PredictiveBackPageTransitionsBuilder` 在跟手拖动和提交阶段把整页包进 `Transform.scale` + `Opacity` + `ClipRRect(圆角 32)`，全屏透明度层与圆角裁剪在 Impeller 下每帧都要走离屏渲染 / clip pass，文字图片密集的页面必掉帧；Android 14 以下回退的 `FadeForwardsPageTransitionsBuilder` 同样是整页淡入淡出；而且 v1.1.7 只在「手势进行中」降级玻璃，手指松开后的提交收尾动画以及普通 push / pop（按钮返回、打开设置 / 搜索等）期间玻璃仍在每帧捕获背景。对应改法：
   - 新增 `widgets/page_transitions.dart`：`SmoothPageTransitionsBuilder` 注册为 `PageTransitionsTheme` 的转场构建器（所有平台）。它自带轻量预测返回检测（作为 `WidgetsBindingObserver` 实现 `handleStartBackGesture` / `handleUpdateBackGestureProgress` / `handleCommitBackGesture` / `handleCancelBackGesture`，把进度交给 `PageRoute.handleStartBackGesture` 等路由原有方法，跟手拖动、取消回弹、松手提交的交互与系统一致），绘制上只做 `Transform.translate`：整页随手指或动画水平右滑（iOS 风格），不做整页缩放、圆角裁剪和透明度；松手提交时记住当前已滑出的比例，收尾动画从该比例平滑补到 1（`Curves.easeOutCubic`），不会跳回起点；转场时长 280ms。
   - 新增 `RouteActivityObserver`（`NavigatorObserver`）维护全局 `kActiveRouteTransitions`：跟踪 Navigator 内每条 `TransitionRoute` 的动画状态，处于 `forward` / `reverse`（普通 push、pop、手势拖动、取消、提交收尾）时计数加一，动画落定归零；`main.dart` 将其注册到 `MaterialApp.navigatorObservers`。`GlassGestureWatcher` 改为同时监听「返回手势进行中」与该计数，`LiquidGlass`、`MeiloXTopGlass`、`GlassBarBackground` 在任意路由转场期间都切换到 `GlassFallback`（不注册 g1455 捕获、不跑着色器），转场结束立刻恢复真实液态玻璃。`openNowPlaying` 的自定义 `PageRouteBuilder`（播放页上下滑）也因该计数同样在转场期间停用玻璃捕获。
16. **（v1.1.9）恢复 1.1.7 的预测返回样式 + 转场快照加速**：v1.1.8 把转场整体改成整页水平位移后虽然流畅度提升了，却改变了用户习惯的 1.1.7 预测返回观感（页面缩放 + 圆角 + 淡出并露出下层页面）。v1.1.9 按反馈恢复 v1.1.7 的框架默认 `PredictiveBackPageTransitionsBuilder` 样式（普通 push / pop 仍走 `FadeForwardsPageTransitionsBuilder`），并在此基础上做不改变外观的优化：
   - 新增 `SnapshotPredictiveBackTransitionsBuilder`（`widgets/page_transitions.dart`）取代 v1.1.8 的 `SmoothPageTransitionsBuilder`，注册到 `PageTransitionsTheme`（Android / Fuchsia / Linux / Windows）。它把路由页面包进 `SnapshotWidget` 后再交给默认 `PredictiveBackPageTransitionsBuilder`：当 `Navigator.userGestureInProgressNotifier` 为 true（预测返回拖动、取消回弹、松手提交）或路由处于 `reverse`（按钮 / 系统返回的 pop）时开启 `allowSnapshotting`，整页内容用 `toImageSync` 截成一张位图，外层的 `Transform.scale` / `Transform.translate` / `ClipRRect` / `Opacity` 逐帧作用在快照图上，不再按新的缩放矩阵和圆角裁剪反复栅格化整页图片与文字（Flutter 自带的 Zoom 转场同样用快照做缩放加速）；正向 push 不开启快照，避免打开页面时加载中的内容被冻结；含平台视图的页面（网页登录页）通过 `SnapshotMode.permissive` 自动退回实时绘制。
   - 保留 v1.1.8 的 `RouteActivityObserver`：转场期间玻璃依旧统一降级为 `GlassFallback`（快照里截到的也是降级后的玻璃），转场结束再恢复真实液态玻璃；手势结束 / 弹出完成后关闭并清空快照，下次转场重新截取最新画面。

### 6.4 全屏播放页（`now_playing_page.dart`）

v1.0.9 起播放页的尺寸与位置直接按 MeiloX 源码常量（`AppleMusicDimensions`、`AppleMusicProgressSlider`、`PlayerControls`、`PlayerActionToolbar`、`Title` 与截图实测）**1:1 复刻**，单位为 dp：

- **三页结构**：`_PlayerPage { cover, lyrics, queue }`，底部工具栏切换；再次点击当前工具图标或点击头部缩略封面回到封面页。
- **顶部拖拽条**：`58×4dp` 白色 30% 胶囊，位于安全区下方 `18dp`；点击或向下拖动收起页面。
- **歌词 / 队列页头部**：距安全区 `42dp`、左右各 `28.5dp`、高 `68dp`；`68×68dp` 圆角 `10dp` 封面 + `12dp` 间距；歌名 `16sp` 粗体行高 `20sp`、歌手 `15sp` 常规行高 `19sp` 白 40%；右侧星标（`24dp`）与更多（`22dp`）各 `34×34dp` 热区、间距 `12dp`，图标白 80%。v1.5.0 起「更多」由原来切换队列改为打开「更多操作」弹层（见 6.9 节）。
- **封面页**：顶部留白 `安全区 + 38dp`（拖拽条 18+4+16）；封面区域 `Expanded` 内贴底居中，边长 `min(宽 − 52, 可用高)`，圆角 `12dp`、柔和投影；下方 `16dp` 后接高 `42dp` 的专辑信息行（左右 `28dp`，歌名 `18sp` 粗体行高 `21sp`、歌手 `17sp` 常规行高 `21sp` 白 40%，右侧同款星标 / 更多），再留 `24dp` 后进入底部控制区。
- **底部控制区**（固定总高 `254dp + 底部安全区`，见 `_Footer` / `_Dims.footerBase`）：
  1. **进度条**（`_ProgressRail`）：左右 `26dp`；触控高 `20dp`、画布高 `14dp`；轨道常态 `7dp`、按压 / 拖动 `12dp`，按压时整体 `1.05` 缩放、透明度 `0.6→0.8`；未播放段白色 50%、已播放纯白，圆角胶囊且已播放段右端平直；点按定位、横向拖动预览，松手才 `seek`。
  2. **时间与音质行**：高 `22dp`、左右 `1dp`；时间 `11sp` w700 等宽数字（`tabularFigures`），已播 / `-剩余` 两端对齐，整行白 45%（按压 62%、缩放 1.05）；中间绝对居中**音质胶囊**：白 8%（`0x14FFFFFF`）底、圆角 `5dp`、内边距 `8×2dp`、`10dp` 波形图标 + `4dp` 间距 + `11sp` w500 文字（白 45%）。
  3. **间隔** `34dp`。
  4. **播放控制**：高 `64dp`，`Spacer(flex:4)` + 三个 `Expanded(flex:10)` 槽位（中心位于 23.7% / 50% / 76.3%，与 MeiloX 的 0.4:1:1:1:0.4 权重一致）；每个 `64dp` 圆形触区，按压时白色 10% 圆底（40ms 淡入 / 300ms 淡出）；自绘图标 `44dp`（`player_icons.dart`：双竖条暂停总宽约 `30dp`、双三角切歌整体约 `42×22dp`、圆角三角播放）；播放 / 暂停用 `AnimatedSwitcher` 缩放淡入，缓冲时替换为 `26dp` 进度圈。
  5. **间隔** `34dp` + 工具栏内部上留白 `16dp`。
  6. **工具栏**：左右 `24dp`，三个 `48×48dp` 触区 `spaceEvenly`；歌词（`24dp`）、播放模式（`24dp`）、队列（`22dp`）；**选中页 = `36dp` 实心白圆 + 图标 `BlendMode.clear` 抠空**（`AppleGlyphBadge`，露出后方模糊背景，对应 MeiloX 的 `BlendMode.DstOut`），未选中为白色 55% 图标。v1.2.4 修复播放模式按钮「点按无反应」：旧版只静默翻转 `shuffle` 且图标始终是随机图标、整行 50% 透明，没有任何视觉反馈；现改为 `_PlayModeButton`，图标随 `PlaybackMode` 切换（`repeat_rounded` / `repeat_one_rounded` / `shuffle_rounded` / `playlist_play_rounded`），按压缩放 0.82、180ms 图标缩放淡入切换，顺序播放态图标略暗、其余模式高亮（v1.2.4 曾弹出「已切换为「xx」」toast，v1.3.0 按反馈去掉）。
  7. 底部安全区 + `16dp`。
- **沉浸式歌词（v1.0.9 新增）**：仅歌词页生效，状态 `_controlsVisible` 与 MeiloX 的 `stateContainer.controlsVisible` 一致：
  - 播放中控制栏可见时，5 秒无操作自动收起（`_restartAutoHide`，对应 `PlayerLyricsControlsAutoHide`）；暂停时重新显示；
  - 手指向下翻歌词（`scrollDelta > 10`）收起、向上翻（`< -10`）唤出；切换页面或点击歌词行时唤出；
  - 点击下方区域（屏幕底部起 `控制区高度 + 60dp` 以内，对应 `tapAreaTop`）切换显隐；该区域内的歌词行不再触发跳转，而是由 `AppleLyricsView` 的 `toggleZoneTop / onToggleZoneTap` 优先接管（等价于 MeiloX 在 `PointerEventPass.Initial` 抢先处理抬手）；
  - 控制区 `AnimatedSlide(Offset(0,1)) + AnimatedOpacity` 下滑淡出，但保持挂载以便 320ms 回弹；头部与拖拽条始终保留（与参考截图一致）；
  - 歌词遮罩同步变化：控制栏可见时底部在控制区上方 15% 视口处开始渐隐；沉浸模式下该渐隐区间整体移出屏幕，歌词一直延伸到底部（对应 `appleMusicLyricsControlsFadeRange` 的 `shift 0→0.6` 位移）。
- **播放队列页**：「继续播放 / 来自 播放队列 · 剩余 N 首」+ 列表，顶部让开头部 `lyricTop`、底部让开控制区；当前曲目加粗，点击切歌。
- **背景**：封面放大 1.45 倍 + `ImageFilter.blur(72)` + 低饱和矩阵 + 纵向暗角渐变，`RepaintBoundary` 隔离。
- **性能取舍**：静态模糊背景、离散逐行模糊、不复刻 MeiloX 的网格着色器 / 逐帧渲染；进度刷新只重建底栏组件，歌词行各自 `RepaintBoundary`。

### 6.5 歌词视图（`lib/widgets/lyrics_view.dart`）

按 MeiloX `LyricScreen` / `PlayerLyricsView` 的默认值与实测数值实现：

- **视口**：歌词区域从 `头部顶 + 68 − 2dp` 开始一直铺到屏幕底部（控制栏叠加在其上），水平内缩共 `28dp`；顶部渐隐 `60dp`（`topFadeHeight = 60.dp`）。
- **排版**：主歌词 `28sp`、`w700`、行高 `1.2em`、左对齐；翻译 `18sp`、`w700`、行高 `1.2em`、颜色为当前行白色 ×0.4、距原文 `2dp`；每行内边距上下各 `8dp`、水平 `16dp`（加外层 12dp = 28dp），行间再留 `1dp`；测量与渲染共用同一 `TextPainter` 规则。
- **当前行定位**：当前行行顶固定在视口顶部 `48dp`（`lyricOffset = 48dp`，与参考截图逐像素核对：头部顶 76dp、歌词顶 142dp、当前行文字顶约 203dp）；自动滚动 `620ms easeInOutCubic`；`activeIndex < 0` 按 0 处理。
- **清晰 / 模糊层次**：当前行纯白；其余行统一白色 30%（浏览态 55%），按与当前行距离逐级高斯模糊：`distance × 1.1dp` 逻辑 sigma（对应 MeiloX 3px 在 ~2.75x 屏幕上的观感），最多 4 行封顶；非当前行缩放 `0.98`，锚点左下角（`TransformOrigin(0, 1)`）；翻译随行一起模糊。
- **手动浏览**：`NotificationListener` 捕获带 `dragDetails` 的 `ScrollStart / ScrollUpdate` 进入浏览态：模糊清零、亮度提升、暂停跟随；松手 5 秒后恢复并滚回当前行；同时向页面回报滚动方向以显隐控制栏。
- **点击**：歌词行触发 `HapticFeedback.selectionClick()`、跳转、滚到该行并唤出控制栏；落在底部切换区内的点击改由 `onToggleZoneTap` 处理。
- **性能**：逐行 `RepaintBoundary`；仅距离 >0 且非浏览时包 `ImageFiltered`；行高与偏移按宽度 / 字体 / 文本缓存。

### 6.6 登录弹层

`login_sheet.dart` 是一个圆角底部弹层（最大宽 520dp）。手机端（Android / iOS）只保留网页登录：标题、说明、一个「打开官方登录页」主按钮和「操作步骤」提示卡片，点击跳转独立的 `WebLoginPage`（内置 WebView），登录成功后自动关闭并返回 `true`。v1.3.0 起桌面端（Windows / Linux / macOS）在弹层中补齐登录能力：Windows 上同时显示「方式一：官方网页登录」（`webLoginSupported` 已包含 Windows，使用 `flutter_inappwebview_windows` 的 WebView2 实现）与「方式二：手机号验证码登录」（手机号 + 验证码输入框、60 秒倒计时重发、`NetEaseClient.sendLoginCaptcha` 调 weapi `/api/sms/captcha/sent`，`loginWithCellphone` 调 weapi `/api/login/cellphone` 并在成功后 `refreshProfile` 校验登录态）；Linux / macOS 无 WebView 后端时只显示手机号验证码登录。

### 6.7 平板横屏与 Windows 宽屏适配（v1.3.0）

- **判定**（`widgets/adaptive.dart`）：`usesTabletWide(context)`——宽度 < 840dp 或宽不大于高（竖屏 / 窄横屏）返回 false，手机竖屏仍用手机样式；Web 恒为 false；桌面（windows / linux / macOS）恒为 true；Android / iOS 参考 MeiloX `DeviceInfo.kt` 的「短边 ≥ 600dp 为平板」判定，横屏且高 ≥ 600dp 时启用平板布局（平板竖屏仍为手机样式）。
- **根布局**（`root_shell.dart::_buildWide`）：`mGrouped` 分组灰底上 `Row`：左侧 236dp `_Sidebar`（品牌标题、搜索入口、首页 / 发现 / 媒体库 / 设置四项 + 账号卡片），右侧 `Expanded` 内留 4/10/14/12dp 边距的白色圆角 24dp（带阴影）内容卡片，内部 `ClipRRect + Stack` 放 `IndexedStack` 四页与底部居中、宽 760dp 的 `LandscapeMiniPlayerCapsule`（64dp 高液态玻璃胶囊：封面、歌名歌手、上一首 / 播放暂停 / 下一首与 2.5dp 进度条，点击打开全屏播放页）。`MeiloX.bottomInset` 在宽屏同步返回底部留白（安全区 + 16 + 64 + 16），列表滚到底不被胶囊遮住；推送式二级页（歌单 / 歌曲列表 / 搜索 / 设置 / 均衡器等）的底部 `MiniPlayer` 同样限宽 760dp 居中。
- **播放页左右分栏**（`now_playing_page.dart::_tabletShell`）：左 margin 取宽度的 1/16（32–64dp），左列固定约 43% 宽（320–470dp）：封面（随可用高度自适应）、歌名歌手与星标、进度条（沿用 `_ProgressRail` 与拖动逻辑）、`_PlayModeButton` + 上一首 / 播放暂停 / 下一首，右下留 48dp 与右侧按钮对齐；右侧 `Expanded` 为半透明玻璃卡片（白 6.5% 底、圆角 26、白边 9%），`AnimatedSwitcher` 在歌词（顶部 / 底部渐隐 + `AppleLyricsView`）与播放队列（`_queueContent` 复用）之间切换，右下角两个 48dp `_TabletDockButton`（歌词 / 队列，选中态 `AppleGlyphBadge` 白色圆形抠空）切换；顶部保留拖拽条。
- **v1.3.1 修复**：`MiniPlayer` 改为宽屏/手机通用的 `Align(alignment: center, heightFactor: 1)` 包裹 760dp 限宽的 `MiniPlayerCapsule`；此前用 `Center` 时，作为 `Scaffold.bottomNavigationBar`（`extendBody` 下高度上限为整屏）会被撑成全屏高度，导致手机二级页（歌单、每日推荐、歌曲列表、搜索）的播放条出现在屏幕正中间。播放页左右分栏右栏底部的按钮是 `Positioned` 定位，不受影响。
- **各页宽屏重排**：首页推荐卡放大为 282×344、歌单卡 172×146、榜单 256×230，歌曲流 `LayoutBuilder` 计算列宽与 peek（宽屏 440 上限 / peek 56）；发现与媒体库网格随宽度显示更多列；设置、均衡器内容限宽 760dp 居中；歌曲列表 / 歌单 / 搜索限宽 980dp；宽屏下头部隐藏头像胶囊（账号入口已在左侧栏）。
- **Windows 桌面端**：`windows/` 为 `flutter create --platforms=windows` 生成的 Win32 runner，`main.cpp` 默认窗口 1280×800（平板横屏 16:10）、`win32_window.cpp` 处理 `WM_GETMINMAXINFO` 限制最小 1024×640，标题「音乐」，`Runner.rc` 产品名 Music，图标由 Android 图标生成 `app_icon.ico`。音频：`just_audio` 在 Windows 无原生实现，`main()` 在 Windows 调用 `JustAudioMediaKit.ensureInitialized(windows: true, linux: false)`（依赖 `just_audio_media_kit` + `media_kit_libs_windows_audio`，libmpv 后端），每个 `AudioPlayer` 对应独立 `MediaKitPlayer`，双播放器交叉淡化与淡入淡出照常工作；`PlayerController.eqSupported` 仅在 Android 为 true，非 Android 平台创建不带 `AudioPipeline` 的普通播放器（Windows 均衡器页显示不可用提示）。`audio_service` / `audio_session` 在 Windows 触发 `MissingPluginException` 时由已有 try/catch 忽略，不影响播放。登录：`webLoginSupported` 增加 Windows（`flutter_inappwebview` 自带 `flutter_inappwebview_windows` WebView2 实现），并按 6.6 节提供手机号验证码备选。Windows 构建通过 `.github/workflows/build-windows.yml` 在 `windows-latest` 上执行 `flutter build windows --release` 并打包 `Release/` 目录为 zip。

### 6.8 首页丰富与发现推荐流的数据来源（v1.4.0）

- **新增客户端方法**（`lib/api/netease_client.dart`，均带 `_memo` 内存缓存）：
  - `newAlbums`：明文 `/api/discovery/newAlbum?area=ALL`，缓存 10 分钟；
  - `topArtists`：明文 `/api/artist/list?type=1&area=-1&initial=-1`（按热度返回），缓存 30 分钟；
  - `artistDetail`：`/api/v1/artist/{id}`（`artist` + `hotSongs` 50 首），缓存 30 分钟；
  - `artistAlbums`：`/api/artist/albums/{id}`（明文易触发 `-462`，`smartGet` 自动回退 eapi），缓存 30 分钟；
  - `recommendNewSongs`：`/api/personalized/newsong`（`result[i].song`，封面缺失时回退顶层 `picUrl`），缓存 5 分钟；
  - `recommendPrograms`：`/api/personalized/djprogram`（解析 `program.mainSong` 为 `Song`，电台节目主音频可直接用歌曲 URL 接口拿到 320k 地址），缓存 5 分钟；
  - `recommendDailyPlaylists`：仅登录时调用 `weapiRequest('/api/v1/discovery/recommend/resource')`，失败静默返回空列表，缓存 10 分钟；
  - `categoryPlaylists`：`smartGet('/api/playlist/list', {cat, limit, offset, total, order:'hot'})`（明文被风控时 eapi 可正常返回），缓存 5 分钟。
- **聚合与并行**：`loadHome()` 与 `loadDiscover('全部')` 先把各请求通过 `guard()` 挂到内部串行队列（`_queued` 仍保证请求间隔 220ms 防风控），再并行等待；单项失败只记入错误列表，不影响其余模块。只有推荐歌单 / 新歌 / 榜单全空时才抛错。
- **缓存失效**：`clearDiscoveryCache()` 按 key 前缀清理 `rec:` / `new:` / `toplist` / `album:` / `artists:` / `artist:` / `programs:` / `cat:` / `dailypl`，供首页与发现页下拉刷新使用（不清 `_urlCache`，避免正在播放的地址失效）。
- **调试**：模型解析用真实接口 JSON 单独跑过（`Album` / `ArtistSummary` / `DjProgram` / `Song` / `Playlist`），确认字段映射正确；`/api/playlist/list` 的 eapi 兜底与节目主歌曲 URL 解析也用脚本验证通过。

### 6.9 歌曲缓存、离线下载与「更多操作」弹层（v1.5.0）

- **`lib/audio/audio_store.dart`（`AudioStore extends ChangeNotifier`）**：在 `main()` 中创建并 `await init()`，注入 `AppScope` 与 `PlayerController`。
  - 目录：`getApplicationSupportDirectory()/audio_cache`（自动缓存）与 `.../downloads`（用户主动下载），各自维护 `index.json`（原子写入：`.tmp` 再 rename），中文元数据包含歌曲 id / 歌名 / 歌手 / 封面 / 专辑 / 时长 / 文件名 / 音质 / 大小 / 创建时间 / 最近播放时间 / 播放次数。文件名只用相对名（`<songId>.<ext>`，扩展名从 `Content-Type` 与 URL 推断）；下载先写 `.part`，完成后 rename，启动时清理残留 `.part`。
  - **播放联动**：`PlayerController._loadCurrent()`（以及交叉淡化的 `_prepareCrossfade()`）先问 `store.localSource(id)`，命中则直接 `AudioSource.uri(file://...)` 播放且不带 Referer / UA，离线也能播；未命中再 `api.resolveTrack`。加载成功后 `_recordPlay()`：本地文件 → `store.recordPlay()` 累加 `playCount` 并刷新 `lastPlayedAt`；在线音源 → `store.cacheAfterPlay()` 在后台把音频流写入缓存（首次播放 `playCount = 1`）。同一首歌 3 秒内的重复加载（均衡器降级重试等）不重复计数。
  - **缓存上限清理 `_trimCache()`**：默认 50 首，设置页提供「不缓存（`0`）/ 50 首 / 200 首 / 无限制（`-1`）/ 自定义（`1–99999`）」选项（`SharedPreferences` 键 `audio_cache_max`，`maxCacheUnlimited = -1` 表示无限制、`cacheDisabled` 表示 0 首），修改后立即按新上限清理：无限制时跳过数量裁剪，0 首时清空全部缓存，`cacheAfterPlay()` 在 0 首时直接返回不写入新缓存（已下载歌曲的播放记录不受影响）。排序键为 `(playCount <= 1 ? 0 : 1, lastPlayedAt)`：**先删只听过一次的歌曲，再删听过多次的歌曲，同类按最近播放时间从早到晚**，删除直到数量不超过上限；找不到文件的条目在清理时顺带移除记录。手动下载的歌曲不计入上限，也不会被自动删除。
  - **下载**：`downloadSong(song, quality:)` 通过 `api.resolveTrack(id, level: quality)`（新增可选 `level` 参数，指定音质时绕过默认音质缓存并按档降级）解析地址，边下边写并上报进度（`downloadProgress(id)`），完成后删掉同歌曲的缓存副本避免重复占用；下载 / 完成 / 失败通过 `AudioStore.onToast` 全局提示。
- **设置页「缓存与下载」组**：`缓存歌曲数量上限`（`_CacheLimitSheet` 底部弹层：不缓存 / 50 首 / 200 首 / 无限制 / 自定义，自定义弹出 `_CacheLimitInputDialog` 输入 1–99999 的整数并校验；当前值为自定义时在「自定义」行下方显示「当前为 N 首，点击可修改」并勾选）、`清除歌曲缓存`（显示「N 首 · 大小」并可确认清除）、`清除已下载歌曲`（同上），下方附说明文字。设置页的 `ListenableBuilder` 同时监听 `api` 与 `store`，缓存数量 / 大小实时刷新。页面「关于 → 版本」读取 `lib/app_info.dart` 的 `kAppVersionLabel`（`1.7.3 (35)`），与 `pubspec.yaml` 的 `version: 1.7.3+35` 保持一致。
- **「更多操作」弹层（`lib/widgets/now_playing_actions.dart`）**：由播放页封面右上角「…」、歌词 / 队列页头部「…」与宽屏左栏歌曲信息行的「…」唤出。外观参考 MeiloX：浅灰 `mGrouped` 背景 + 顶部 28dp 圆角 + 拖拽条 + 左右两个 44dp 白色圆钮（左：播放队列，右：喜欢 / 取消喜欢）+ 居中标题「更多操作」+ 白色 20dp 圆角卡片列表（行高 56dp，左侧 `mAccent` 线性图标、16.5sp 文案、右侧箭头，分隔线从图标右侧缩进）。
  - 行项目：`添加到歌单`（`_PlaylistPickerSheet` 列出我创建的非「我喜欢的音乐」歌单，调用新增的 `NetEaseClient.addSongToPlaylist` → weapi `/weapi/playlist/manipulate/tracks`，参数 `op=add` / `pid` / `trackIds` / `immediate`，成功后清掉歌单详情与用户歌单缓存）、`查看播放队列`（关闭弹层后手机切到队列页 / 宽屏右栏切到队列）、`下载`（未下载时关闭弹层并弹出共用的 `showQualityPickerSheet` 选择音质，开始下载后通过 `store.onToast` 提示；下载中在右侧显示百分比，已下载显示「已下载」，点击可确认删除下载）、`分享`（复制「歌名 - 歌手 + music.163.com/song?id=」到剪贴板）、`歌曲信息`（歌名 / 歌手 / 专辑 / 时长 / ID / 本地状态 / 占用空间 / 音质 / 播放次数）、`删除`（仅有本地文件时显示，确认后删除该歌曲的下载与缓存）。
  - 下载音质选择与设置页默认音质选择共用 `lib/widgets/quality_sheet.dart` 的 `showQualityPickerSheet`（标准 / 较高 / 高品质 / 无损 / Hi-Res，带说明与当前项勾选）。

---

### 6.10 主题外观与夜间模式（v1.6.0）

- **配色表切换**：`theme.dart` 中把原来硬编码的浅色 `mBg / mGrouped / mCard / mText / mText2 / mText3 / mSeparator / mFill / mFill2 / mAccent / mBlue` 常量改成顶层 getter，读取 `_lightPalette`（白底 / 黑字 / `#F2F2F7` 分组底）或 `_darkPalette`（纯黑底 / `#1C1C1E` 卡片 / 白字 / `#38383A` 分割线 / 深灰玻璃染色）。页面与组件的代码无需区分模式，直接读同一组 getter。
- **ThemeController（`AppThemeController`，单例 `appTheme`）**：保存 `ThemeMode`（`system` / `light` / `dark`）到 `SharedPreferences`（键 `app_theme_mode`），默认 `system`；`main()` 在 `runApp` 前 `await appTheme.init(prefs)`。`AmApp` 改为 `StatefulWidget` + `WidgetsBindingObserver`：监听 `appTheme` 重建 `MaterialApp`（`theme: buildLightTheme()`、`darkTheme: buildDarkMeiloXTheme()`、`themeMode: appTheme.mode`、`themeAnimationDuration: Duration.zero`），`didChangePlatformBrightness` 时在「跟随系统」模式下实时切换；切换时同时调用 `applySystemUi()` 更新状态栏 / 导航栏图标明暗。
- **触发重建**：`RootShell` 会缓存 Tab 页 widget 实例，`MaterialApp` 重建时缓存的页面不会自动 rebuild，因此各页面与包含硬编码配色的子组件的 `build` 开头统一调用 `watchAppTheme(context)`（内部 `Theme.of(context)`）。这样主题变化会通过 InheritedWidget 通知到每个读取配色的元素，不依赖父级是否重建。所有原本 `const` 且引用 `m*` 配色的构造（`const TextStyle(color: mText2)` 等）已改为非常量。
- **深色细节**：`glass.dart` 的 `GlassStyles.clear / mini / bar` 改为按当前明暗返回不同 `GlassFinish`（深色为半透明深灰染色 + 更明显的投影），`GlassFallback`、`MeiloXTopGlass`、`GlassBarBackground` 的白色染色与高光边同步换成深色；`root_shell.dart` 的 `_AppBackdrop` 在深色下使用深灰黑渐变 + 低透明度彩色光斑，侧栏搜索 / 账号卡与选中透镜按明暗取半透明底色；`_Sidebar`、`_SidebarSearch`、`_SidebarAccount` 不再写死白色；歌单详情头部渐变在深色下改为封面主色深色渐变；图片描边统一用 `mHairline`，占位底色用 `mPlaceholder`。
- **播放页弹窗配色修复**：`NowPlayingPage` 包裹在 `Theme(data: buildAppTheme())`（固定深色）中，从播放页弹出的 `showDialog` / `showModalBottomSheet` 会继承这个深色主题，导致浅色界面下「歌曲信息」对话框变成深色。v1.6.0 起 `showNowPlayingActions` 的弹层、删除确认 / 歌曲信息对话框、添加到歌单面板以及 `showQualityPickerSheet` 都用 `Theme(data: buildMeiloXTheme(), ...)` 包住，跟随当前应用外观（浅色白底黑字 / 深色黑底白字），与播放器本身始终保持深色互不影响。

### 6.11 Windows 应用音量调节条（v1.7.1）

- **原生通道**：新增 `windows/runner/app_volume.cpp/.h`，在 `flutter_window.cpp` 中注册 MethodChannel `com.applemusic.apple_music_netease/app_volume`，只暴露 `getVolume` 与 `setVolume` 两个方法（`runner/CMakeLists.txt` 增加 `ole32.lib`）。原生侧用 Core Audio（`IMMDeviceEnumerator` → 默认渲染设备 → `IAudioSessionManager2` → `IAudioSessionEnumerator`）遍历所有音频会话，按 `GetProcessId` 匹配当前进程 pid 找到本应用的 `ISimpleAudioVolume`，读写其主音量；`getVolume` 在找不到会话时返回空值，`setVolume` 返回是否写入成功。
- **会话延迟创建**：应用启动后在没有播放音频前，系统不会为本进程创建音频会话，此时读取为空、写入失败。`PlayerController` 用 `_pendingAppVolume` 记住用户刚设定的目标音量，等会话出现后自动补写（`_pushAppVolume` 连续拖动时只写最新值）。
- **Dart 桥接**：`lib/player/app_volume.dart` 的 `AppVolumeBridge` 封装通道（`isSupported` 仅 Windows 为真）；`PlayerController` 暴露 `appVolumeSupported`、`appVolume` 与 `volumeListenable`（界面监听它），`setAppVolume(double)` 立即更新界面并写入系统；仅 Windows 在构造时启动 600ms 定时轮询 `_pollAppVolume`，若系统侧音量与本地相差超过 0.005 则同步回界面，从而实现应用内与 Windows 音量合成器的双向同步。
- **UI**：宽屏播放页控制区下方新增 `_AppVolumeRow`（喇叭图标随音量变化 + `Slider` 滑块 + 百分比，仅 Windows 显示，Android 等平台不显示）；设置 → 播放 分组新增 Windows 专属「应用音量」行 `_SettingVolumeRow`（标题 + 百分比 + 说明「与 Windows 音量合成器中的本应用音量保持同步」+ 滑块）。`SndVol.exe`（音量合成器）里拖动本应用滑条，应用内滑条约 0.6 秒内跟随；应用内拖动，系统合成器即时变化。

### 6.12 已下载 / 本地音乐与个人资料页（v1.7.4）

- **媒体库分段扩展**：`library_page.dart` 的 `_PlaylistSegmentBar` 从两段扩展为「创建的歌单 / 收藏的歌单 / 已下载」三段，新增 `downloadedCount`（`store.downloadCount + store.localCount`）；已下载段直接渲染 `buildOfflineMusicSliver(...)`（`pages/downloaded_music.dart`），不再受歌单加载状态影响。未登录视图在登录按钮下方增加「已下载音乐」卡片，可进入独立页 `OfflineMusicPage`（同样支持添加本地音乐与长按管理）。
- **本地音乐存储**：`AudioStore` 新增 `local_music/` 目录与 `local_index.json` 索引；导入的本地音乐使用负数歌曲 ID（`_localIdBase = -1000`，`_nextLocalId()` 递减），`AudioEntry.local = true`、`quality = 'local'`。`addLocalMusic` 先把流写入 `<id>.<ext>.part` 再原子重命名，随后 `readLocalAudioMeta` 解析标签（ID3v2.2/2.3/2.4 的 TIT2/TPE1/TALB/TLEN、FLAC STREAMINFO + VORBIS_COMMENT、WAV fmt/data、MP4 moov/mvhd），缺省用 `splitLocalFileName` 按「歌手 - 歌名」拆分，歌手为空时记为「本地音乐」。`init()` 额外执行 `_cleanupLocalOrphans()` 删除未被索引引用的音频文件；`_cleanupPartFiles` 覆盖 `local_music/`。
- **长按管理**：长按 `_OfflineTile` 打开 `_OfflineActionSheet`（移出已下载列表 / 删除本地文件）。`removeFromOfflineList`：本地导入仅删除应用内副本并移出列表；离线下载在 `cacheDisabled == false` 时改名为缓存条目（`_cache`）并 `_trimCache`，否则删除；`deleteOfflineEntry` 删除对应目录中的文件并同步三个索引。所有路径都 `notifyListeners()` 让列表即时刷新。播放页「更多操作」对本地歌曲做了隔离：隐藏「下载」行、拦截添加到歌单与下载、分享仅复制歌曲信息、信息弹层标注「本地导入（离线可播）」与「歌曲 ID：本地音乐」。
- **本地播放**：`AudioStore.localSource` 依次查 `_locals → _downloads → _cache`，返回 `source: 'local'` 的 `file://` 地址，`PlayerController` 因此跳过 `resolveTrack`、不附带网易云请求头；`findLocal`/`recordPlay` 均优先本地导入条目。`PlayerController` 对 `song.id <= 0` 不请求歌词、不收藏红心（提示「本地音乐暂不支持收藏到「喜欢的音乐」」）。
- **本地历史听歌记录 `ListenStore`（`lib/audio/listen_store.dart`）**：`ChangeNotifier`，`SharedPreferences` 键 `listen_stats_v1` 只保存 `{history: [...]}`（v1.7.4 的 `total` / `daily` 字段在 v1.7.5 移除，读取时忽略旧字段）；`recordListen(Song)` 在切歌时写入历史（同曲 30 秒内不重复，队首插入，最多 500 条）；4 秒防抖落盘，应用切到后台（`paused / inactive / detached`）与 `dispose` 时立即 `flush`。对外提供 `history / historyCount / dayKey(DateTime)` 与 `clearHistory()`。`AppScope` 注入 `listenStore`，`main()` 在 `runApp` 前 `init()`。
- **个人资料页（`pages/profile_page.dart`）**：入口为首页 `MeiloXProfilePill.onProfileTap`、媒体库账号行与设置页账号行（`settings_page.dart` 的 `_accountRow` 增加 `onTap`，点击头像 / 文字区域进入，右侧「退出登录 / 去登录」按钮独立响应）；未登录时先弹出登录弹层，登录成功后再进入。页面用 `ListenableBuilder(listenable: listen)` 监听统计变化，`RefreshIndicator` 下拉刷新时 `invalidateUserCaches(uid)` 清掉资料与排行缓存重新请求。`UserDetail` 来自明文 `GET /api/v1/user/detail/{uid}`（`_memo` 2 分钟）；`UserRecordItem` 列表来自 `weapi /weapi/v1/play/record`（`uid` + `type`：1 一周、0 所有时间），失败回退 `eapi /api/v1/play/record`，均失败抛 `ApiException` 由界面展示提示与重试。
- **页面模块**：红色渐变头卡（`_heroCard`：头像、昵称、Lv 徽章、VIP 徽章、签名、关注 / 粉丝 / 歌单 / 动态四项）、`_infoCard`（ID 点击复制、网易云累计听歌、加入天数、会员状态）、`_listenDurationCard`（累计听歌时长，数据来自网易云总收听时长接口，见 §6.13）、`_rankCard`（一周 / 所有时间切换 + 前 10 条排行，点击 `player.playQueue` 播放）、`_historyCard`（最近 6 条 + 「查看全部」进入 `ListenHistoryPage`，按天分组、相对时间显示、支持确认清空）。所有区块限宽 760dp 居中，与设置页一致。

### 6.13 听歌时长改用网易云接口、移除听歌足迹（v1.7.5）

- **调研**：社区维护版 NeteaseCloudMusicApi（MFC-Creations / api-enhanced）实现了听歌足迹系列接口，上游路径均为 `/api/content/activity/listen/data/*`，走 weapi 加密、需要登录 Cookie：`/total`（`data.totalDuration` 毫秒，总收听时长，文档注明可能需要 VIP）、`/report`（`type=week/month/year`，`listenTimeBlock.playDuration / playDurationText`、`listenTimeDistributionBlock.listenDays / durationDetails`，按周 / 月 / 年聚合）、`/year/report`、`/today/song`、`/song/play/rank`。没有按自然日查询的接口（`type` 不支持 `day`），`report` 的时长单位在社区中尚未确认，且年 / 月报告字段可能为 `null`。
- **改动**：`NetEaseClient.listenTotalSeconds()` 新增，`weapi /api/content/activity/listen/data/total`（内部映射为 `/weapi/content/activity/listen/data/total`）失败时回退 `eapi`，`data.totalDuration` 毫秒换算为秒；`code == 200` 但数据为空返回 `null`（界面显示「暂未获取到听歌时长……可能需要黑胶会员或未公开该数据」），其余错误抛 `ApiException`（界面显示错误与重试）；`_memo` 缓存 2 分钟，`invalidateUserCaches` 同时清除 `listentotal`。
- **移除**：听歌足迹热力图（`_footprintCard` / `_FootprintGrid`）与本地听歌秒数累计（`ListenStore.addSeconds`、`totalSeconds / daily / secondsOn / streakDays / topArtists / peakHour` 等、`PlayerController._onPosition` 中的 `addSeconds` 调用、`_formatDurationShort`）全部删除；`ListenStore` 只保留历史听歌记录（`recordListen / history / clearHistory`）。个人资料页模块顺序变为：个人信息 → 听歌时长（接口）→ 听歌排行（接口）→ 历史听歌记录（本地）。

## 7. 图标与启动页

- 应用图标使用用户提供的 432×432 白底黑色双音符图，按 Android 自适应图标规范拆层：
  - `ic_launcher_background.xml`：纯白背景；
  - `ic_launcher_foreground.png`：按「108dp 画布中心 72dp 可视区」缩放后的音符前景（各密度 `fg_size = 108 × legacy / 48`）；
  - `ic_launcher_monochrome.png`：单色层，供 Android 13+ 主题图标使用；
  - 传统圆角图标：从原图中心裁切 288×288，加 22.5% 圆角遮罩，输出 48 / 72 / 96 / 144 / 192 五套 `mipmap-*dpi/ic_launcher.png`；
  - `mipmap-anydpi-v26/ic_launcher.xml` 引用上面三层。
- iOS 端 `ios/Runner/Assets.xcassets/AppIcon.appiconset/` 的全部尺寸由同一份 `ic_launcher_foreground.png` 前景生成：先在白底合成，再按 Android 传统图标中音符高度占比（68.75%）居中缩放为 1024×1024 母版，之后逐级缩小输出；所有 PNG 为不透明 RGB、无圆角（圆角由 iOS 自动遮罩），与 Android 桌面图标视觉一致。
- 启动页与主题背景统一为黑色，避免冷启动时白屏闪烁。

---

## 8. 构建、签名与踩坑记录

构建命令（本机环境）：

```bash
export PATH=/opt/flutter/bin:$PATH
export ANDROID_HOME=/opt/android-sdk ANDROID_SDK_ROOT=/opt/android-sdk
export JAVA_HOME=/root/.sdkman/candidates/java/current
export GRADLE_USER_HOME=/opt/gradle-home
flutter pub get
flutter build apk --release
```

签名配置在 `android/app/build.gradle.kts`：读取 `android/key.properties` 中的 `storePassword` / `keyAlias` / `keyPassword` / `storeFile`，使用 `android/keystore/release.jks` 做 release 签名。**仓库不包含 keystore 与口令**；克隆后若没有 `key.properties`，构建会自动退回 debug 签名，可直接 `flutter build apk --release` 安装测试，正式发布请替换为自己的 keystore。

### 老设备（Android 7.0+）适配与「流畅模式」

- `android/app/build.gradle.kts` 显式设置 `minSdk = 24`（Android 7.0 / Nougat）；已发布 APK 经 `aapt2 dump badging` 校验为 `minSdkVersion:'24'`，原生库含 `arm64-v8a` / `armeabi-v7a` / `x86_64`，Android 7.0 设备可直接安装。
- 新增平台通道 `com.applemusic.apple_music_netease/device`（`MainActivity.kt` 的 `getDeviceProfile`）上报 `sdkInt` / `totalMemMb` / `lowRamDevice` / `cores` / 机型信息；Dart 侧 `lib/perf_mode.dart` 的 `PerformanceMode`（全局单例 `perfMode`）按偏好 `'auto' | 'on' | 'off'`（`SharedPreferences` 键 `perf_lite_mode`）决定是否启用流畅模式：自动模式在 Android 8.1 及以下（API ≤ 27）或内存小于 3GB / 系统低内存标记时开启；通过 `PerformanceScope`（`InheritedNotifier`）让依赖组件在模式切换时自动重建。
- 流畅模式（`perfMode.lite`）改动点：
  - `main.dart`：跳过 `GlassHost.precache`，不包裹 `GlassHost`；
  - `widgets/glass.dart`：`LiquidGlass` 改用静态半透明的 `GlassFallback` 表面，投影只保留小半径（blur 8）；
  - `widgets/meilox_ui.dart`：`MeiloXTopGlass` 与 `GlassBarBackground` 不创建 `GlassSurface`、不监听返回手势；
  - `widgets/common.dart`：`NetImage` 请求与解码边长缩小约 25%（`_requestSize`），`filterQuality` 降为 `low`；
  - `widgets/lyrics_view.dart`：关闭歌词非当前行的逐行 `ImageFiltered` 高斯模糊；歌词字号 / 内边距按宽度自适应（`_LyricMetrics`，每行约 11 个汉字，320dp 窄屏主字号约 25.7sp），并把系统字体缩放上限钳制在 1.2×，避免大字体模式下歌词折行过多；
  - `pages/now_playing_page.dart`：歌词页 / 宽屏歌词面板跳过 `ShaderMask` 渐隐遮罩（离屏层 + 着色器），流畅模式下改用纯渐变的底部遮罩覆盖控制栏区域，避免歌词透到进度条和按钮上；遮罩层常驻，控制栏显隐只切换其 `AnimatedOpacity`（240ms / 180ms，与底部控制栏同步），避免子树结构切换导致 `AppleLyricsView` State 重建、歌词闪跳；环境背景色切换动画时长置 0；
  - `pages/now_playing_page.dart` 小屏紧凑布局（`_PlayMetrics`）：逻辑宽度 < 360dp 或高度 < 640dp（如 320×480、320×533 的老播放器）时，顶栏 68→52、底栏固定高度 254→172（压缩间距、控制按钮 64→52、工具栏 48→40），歌词与控制栏不再互相挤压；常规大屏参数完全不变；
  - `pages/root_shell.dart`：首页背景只保留一层底色渐变，去掉 4 层全屏径向光斑叠加。
- `pages/settings_page.dart`：新增「设置 → 性能 → 流畅模式（老设备优化）」选择面板（自动 / 始终开启 / 始终关闭），并显示自动检测到的设备信息。
- 分包构建：`flutter build apk --release --split-per-abi` 产出 `app-armeabi-v7a-release.apk`（32 位，约 49 MB，versionCode 1034）、`app-arm64-v8a-release.apk`（约 51 MB，versionCode 2034）、`app-x86_64-release.apk`；Flutter 会给分包 versionCode 加 ABI 前缀（1=armeabi-v7a、2=arm64-v8a），因此可直接覆盖安装已发布的通用 1.7.2 包（versionCode 34）。老设备（Android 7.0 时代）优先分发 `armeabi-v7a` 32 位包，体积更小且 64 位 Android 7 设备同样兼容 32 位应用。`build/releases/` 下对应文件为 `apple_music_netease-v1.7.2-android7-lite-armeabi-v7a.apk` 与 `apple_music_netease-v1.7.2-android7-lite-arm64-v8a.apk`，签名与 v1.7.2 通用包一致（debug 证书 SHA-256 `f677f512…`）。

验证方式：

```bash
BT=/opt/android-sdk/build-tools/36.0.0
$BT/apksigner verify --print-certs build/app/outputs/flutter-apk/app-release.apk
$BT/aapt2 dump badging build/app/outputs/flutter-apk/app-release.apk
```

过程中实际踩到并解决的坑：

| 问题 | 原因 | 解决 |
| --- | --- | --- |
| `flutter_inappwebview 6.1.5` 构建失败，提示 `proguard-android.txt` 不存在 | 新版 Android Gradle Plugin 移除了旧 proguard 文件 | 升级到 `6.2.0-beta.3`（改用 `proguard-android-optimize.txt`） |
| 封面图全部 403 | 起初误以为只缺 UA，补 UA 后仍 403，排查确认是 CDN 临时限流 | 实现 UA + 备用节点 + 图片代理的 `NetImage` 降级链 |
| 扫码 / 手机号登录报 `8821` | 账号级风控，与参数、加密无关 | 改为内置 WebView 网页登录，并删除其余登录方式（v1.0.7） |
| 歌词 golden 测试中文显示方框 | 组件内硬编码 `TextStyle`，未继承测试环境的中文字体 | 使用 `DefaultTextStyle.of(context).style.merge(...)` |
| 歌词首句不高亮 | 播放位置在 0:00 时 `lyricIndex` 为 -1 | 渲染时把负索引钳制为 0 |
| 旧播放页过于简单、缺少模糊歌词 | 参考 MeiloX 界面 | v1.0.8 重写播放页三页结构、自绘图标与逐行模糊歌词（独立实现） |
| v1.0.9 控件尺寸/位置与参考不一致、缺少沉浸歌词 | 逐项对照 MeiloX 源码常量与截图 | v1.0.9 按源码 dp 值 1:1 重排全部控件，并实现 5 秒自动收起 / 点下方空白切换 / 滑动收放的沉浸式歌词 |
| v1.1.0 主界面仍为深色、底栏为普通 Material 底栏 | 需求改为按 MeiloX 主界面复刻 + 液态玻璃底栏 | 新增 `glass.dart`（模糊 + 饱和度矩阵 + 染色 + 高光描边）与 `meilox_ui.dart`（大标题折叠头部 / 合并胶囊），重写根 Shell 为悬浮液态玻璃导航 + 搜索圆钮 + 迷你播放器，全部主界面页面改为浅色 MeiloX 风格，播放页/网页登录独立保留深色主题并在进出时切换系统栏图标 |
| 首页推荐歌单卡高 206dp 时溢出 1px | 卡片内部固定间距大于列表高度 | 横向列表高度调为 230dp |
| 滚动后大标题与紧凑小标题重叠 | `FlexibleSpaceBar` 两层标题同时显示 | 大标题 / 小标题用 `AnimatedOpacity(collapsed)` 互斥显隐 |
| 迷你播放器压进导航胶囊 | 初始 `bottom` 少算一个间距 | 改为 `bottom = navTop + miniPlayerGap`（位于导航上方 8dp） |
| 主路由 Toast 被底栏与迷你播放器挡住 | SnackBar 默认贴近底部 | `showToast` 在主路由时把底部 margin 抬高到 `安全区 + 8 + 60 + 8 + 50 + 12` |
| Linux 桌面版无法构建 | `flutter_inappwebview` 依赖 WPE WebKit 开发库，apt 源缺失 | 改用 Flutter widget / golden 测试做界面验证；后续桌面端可替换 WebView 实现 |
| v1.1.0 底部玻璃看起来像纯白胶囊、透不出背景 | 页面 `Scaffold` 白底覆盖全屏，玻璃染色过白（0.56）且高光过强 | v1.1.1 各 Tab 页背景改透明、根 Shell 加淡环境渐变，玻璃染色降至 0.30 / 迷你 0.44、模糊 22 + 饱和 1.65，内容滚动时从玻璃后透出；顶部标题栏改 `MeiloXTopGlass` 随滚动连续渐入 |
| v1.1.1 仍然没有「透明液态玻璃」感 | `BackdropFilter` 只能模糊 + 染色，没有折射位移与边缘高光；页面底部多为白色留白，玻璃透出的还是白色 | v1.1.2 改用 g1455（`GlassHost` 共享捕获 + `GlassSurface` 片元着色器折射 / 模糊 / 染色 / rim 高光），染色压低到 0.16（迷你 0.30），背景加柔和彩色光斑；容器改用 `SizedBox` 撑尺寸（`GlassSurface` 是 `RenderProxyBox`，尺寸跟随 child）；v1.1.3 又将玻璃背景与交互内容分层重绘、隐藏页面玻璃剔除捕获（见 6.3 节）；v1.1.4 修复播放页返回主界面卡顿：全屏 sigma=72 模糊背景改为 64px 小图高质量放大，播放页各区块独立重绘边界（见 6.3 节第 12 条）；v1.1.5 反馈小图放大仍然糊，改为封面主色深色渐变、不再铺全屏封面（见 6.3 节第 13 条）；v1.1.7 侧滑返回卡顿：歌单头部 sigma=55 模糊改为封面主色浅色渐变，手势期间玻璃降级为静态底色（见 6.3 节第 14 条）；v1.1.8 反馈仍不够流畅：换掉框架默认整页缩放 / 淡化 / 圆角裁剪转场，改为只做水平位移的自定义转场，并在全部路由转场期间停用玻璃捕获（见 6.3 节第 15 条）；v1.1.9 反馈不喜欢水平位移、要求回到 1.1.7 样式：恢复默认预测返回样式，改用转场快照加速并保留玻璃降级（见 6.3 节第 16 条）；v1.2.0 反馈智能过渡 / 淡入淡出不起效果：淡入改为等真正出声（ready）后再启动，智能过渡改为双播放器重叠交叉淡化；媒体库增加创建 / 收藏歌单分段切换（见 5.2 节与第 6 节）；v1.2.1 反馈淡入淡出仍不生效：改为感知 dB 曲线、加长时长（新歌 1.2s / 续播 0.7s / 暂停 0.42s）、切歌前 0.24s 淡出，并给 ready 触发加 30ms 轮询兜底（见 5.2 节）；v1.2.2 新增均衡器：系统 Equalizer + 11 个预设 + 5 段滑块 + 自定义，实时生效并持久化（见 5.2 节）；v1.2.3 修复点击星标收藏报「请求参数错误」：改为 weapi `/api/radio/like` + eapi `/api/song/like` 回退（见第 4 节业务接口）；v1.2.4 修复播放页底部随机/顺序按钮点击无反应：改为四模式循环按钮（列表循环 / 单曲循环 / 随机播放 / 顺序播放），图标实时切换 + toast 提示 |
| 嵌套玻璃（选中透镜）在 g1455 下显示空洞 | g1455 会把玻璃区域从 backdrop 捕获中挖掉，玻璃上再放一块玻璃会看不到下层玻璃 | 选中透镜改为普通 `DecoratedBox` 白色渐变 + 高光边，不占用 g1455 玻璃槽位 |
| 离屏 `flutter test` 里 `RenderRepaintBoundary.toImage` 在 g1455 捕获后挂起 | g1455 的 host 在帧后调用 `Picture.toImageSync` 捕获背景，测试环境的 `toImage` 与之冲突 | 该问题只影响 widget 测试截图，真机 / 正式包不受影响；静态检查与 `flutter build apk --release` 通过 |
| 播放时主界面列表发卡（每 200ms 重建） | `PlayerController._onPosition` 每 200ms `notifyListeners()`，迷你播放器 / 歌曲列表等用 `ListenableBuilder(listenable: player)` 全部跟着重建，玻璃滤镜也被重建 | 新增 `positionListenable` 高频通道，只在歌词行切换时全量通知；播放页单独合并监听两个通知源；`LiquidGlass` 缓存 `ImageFilter` |
| 多块 `BackdropFilter` 开销大 | 底部导航 / 搜索钮 / 迷你播放器各自采样背景 | 统一滤镜参数并用 `BackdropGroup` + `BackdropFilter.grouped` 合并；选中指示器不再 `BackdropFilter`；顶部玻璃展开时不创建 |
| 测试渲染中文标题显示方块 | `SliverAppBar.title` 使用主题默认 `titleTextStyle`，测试环境未加载对应字体 | 测试主题里给 `appBarTheme.titleTextStyle` 指定已加载的字体（真机系统字体不受影响） |
| 测试渲染网络图片全部 400 / HTTPS 握手失败 | `flutter_test` 默认拦截 HTTP；`fixPic` 会把 `http://` 升级成 `https://` | 测试内起本地 HTTPS 图片服务 + 自定义 `HttpOverrides` 信任自签证书；`test/` 预览脚本与临时文件不随仓库提交 |

---

### 外接独占输出的原生构建（v1.7.3：Android / Windows / iOS）

- `android/app/build.gradle.kts` 设置 `ndkVersion = "28.2.13676358"` 与 `externalNativeBuild { cmake { path = file("src/main/cpp/CMakeLists.txt"); version = "3.22.1" } }`，需要 NDK 28.2 与 CMake 3.22.1（Android SDK 默认组合）。
- `CMakeLists.txt` 构建两个动态库：`usb1_0`（libusb 1.0.27 的 core / descriptor / hotplug / io / sync / strerror + `os/linux_usbfs.c`、`events_posix.c`、`threads_posix.c`、`linux_netlink.c`，使用 Android 版 `config.h`，`-fvisibility=hidden`；libusb 公共符号通过 `libusb.h` 的导出属性保持可见）与 `usb_audio`（`uac_driver.cpp` + `usb_audio_jni.cpp`，链接 `usb1_0` 与 `log`）。
- 构建命令：`flutter build apk --release --target-platform android-arm,android-arm64 --split-per-abi`（或 `--target-platform android-arm,android-arm64` 构建通用包）。分包产物 `app-armeabi-v7a-release.apk`（约 49.4 MB，versionCode 1035）与 `app-arm64-v8a-release.apk`（约 51.7 MB，versionCode 2035），通用包 `app-release.apk`（72.2 MB，versionCode 35）；三者的 `lib/<abi>/` 均包含 `libusb1_0.so` 与 `libusb_audio.so`，`aapt2 dump badging` 确认 versionName `1.7.3`、minSdk 24。
- 32 位 ARM 没有 `__int128`，反馈 Q32 换算改为 64 位长除法实现；`__attribute__((visibility("default")))` 仅导出 `JNI_OnLoad`，JNI 方法通过 `RegisterNatives` 绑定到 `com/applemusic/apple_music_netease/usb/UsbAudioNative`。
- Windows：`windows/runner/win_exclusive_audio.cpp` 加入 `runner` 可执行目标（`windows/runner/CMakeLists.txt`），由标准 MSVC 工具链编译（`/W4 /WX`，已加 `/source-charset:utf-8`），链接系统库 `propsys.lib shlwapi.lib mfplat.lib mfreadwrite.lib mfuuid.lib ole32.lib`；本机构建命令 `flutter build windows --release` 成功。
- iOS：`ios/Runner/AppDelegate.swift` 直接新增 `UsbAudioIos` 类（不新增工程文件），`import AVFoundation`；由 `.github/workflows/build-ios.yml` 在 `macos-26-intel` runner 上 `flutter build ios --release --no-codesign` 打包未签名 IPA。

## 9. 测试与验证方式

- `flutter analyze`：静态检查，目前仅剩 info 级提示；
- **Golden 渲染测试**：用 400×890 逻辑分辨率（3x 输出 1200×2670）把关键页面渲染为 PNG 逐张检查：首页（顶部 / 滚动后 / 滚到底）、发现、媒体库、设置、歌曲列表、歌单详情，重点确认顶部玻璃随滚动透出下方封面 / 卡片的模糊色彩、底部导航胶囊 / 搜索圆钮 / 迷你播放器透出内容、标题无重叠。中文字体从系统 Noto Sans CJK 提取 `.ttc` 注入 `FontLoader`；测试内起本地 HTTPS 图片服务提供彩色封面（`HttpOverrides` 信任自签证书），截图脚本不随仓库提交；
- **APK 校验**：`apksigner verify --print-certs` 确认签名链完整，`aapt2 dump badging` 确认包名、版本号 `1.7.5` / `versionCode 37`（分包 1037 / 2037）、最低 API 24、目标 API 36，以及自适应图标三层均已打包；v1.7.3 另确认 APK 内 `lib/arm64-v8a` 与 `lib/armeabi-v7a` 均包含 `libusb_audio.so` 与 `libusb1_0.so`，`llvm-nm` 确认 `JNI_OnLoad` 与 libusb 公共符号导出；v1.7.4 额外确认 `file_picker` 插件已随包注册（Android `FilePickerPlugin`、Windows `file_picker_plugin.dll` 在包内）；
- **Windows 独占引擎独立实测**：单独编译 `win_exclusive_audio.cpp` 的测试程序（生成 3 秒 440Hz WAV，经 NVIDIA HDMI 端点独占输出）：48kHz/16bit `bitPerfect=true` 播放、暂停/继续、`seek(2000)`、播完 `completed`（positionMs=3000）全部通过；44.1kHz 源自动回退 48kHz 重采样（`resampled=true`）；对拒绝独占的 USB 游戏耳机返回 `no_compatible_output_format` 走 Dart 回退。
- **iOS 验证**：GitHub Actions workflow `Build iOS (unsigned IPA)` 编译通过并产出 `apple_music_netease-v1.7.5-ios-unsigned.ipa`（未签名，需自行重签）。
- **沙箱无法覆盖的部分**：Android 真机安装与播放、Android 真机 USB 小尾巴协议、iPhone 真机 USB DAC 采样率切换、WebView 网页登录端到端、短信验证码收码、VIP 歌曲播放——这些依赖真实设备与账号，需要用户自行验证。

---

## 10. 已知限制与后续方向

- 网易云非公开接口随时可能调整或加强风控，协议层集中在 `api/` 内，方便单独适配；
- VIP / 版权受限歌曲取决于账号权益，客户端不做绕过；备用 Meting 解析默认使用公共实例，稳定性不可控，建议自建；
- v1.7.5：听歌时长改为调用网易云总收听时长接口 `/api/content/activity/listen/data/total`（需登录，部分账号或非黑胶会员可能返回空数据，页面会显示说明与重试）；听歌足迹因网易云没有按日统计接口已移除；历史听歌记录仍为本应用本地记录（`SharedPreferences`），不等同于网易云账号数据；
- v1.7.4：听歌排行依赖 `/weapi/v1/play/record`，账号关闭公开听歌排行时只显示提示；本地导入音乐使用负数 ID 与在线歌曲隔离，不支持红心、歌词、添加歌单与下载；本地导入的文件通过 `file_picker` 选择后复制到应用私有目录，长按「移出已下载列表」只删除应用内副本；
- v1.7.3：三端外接独占输出（实验性）——Android USB 独占完成了原生编译与打包，但缺少真实小尾巴 / DAC 的协议实测；Windows WASAPI 独占已在本机真实输出端点上实测（见 §9），但部分 USB 耳机 / 声卡驱动不开放独占模式，Media Foundation 不支持 OGG 等格式且不附加在线音源请求头，这些情况都会自动回退系统播放器；iOS 受系统限制无法真正独占，仅提供 USB 外接输出优化（采样率匹配 + 缩短缓冲 + 非混音），且未在真机 + 小尾巴上实测；独占期间智能过渡与均衡器不生效；
- 桌面端（v1.3.0）：Windows 已接入 `just_audio_media_kit`（libmpv）音频后端、WebView2 网页登录与手机号验证码备选登录，窗口与界面按平板横屏比例适配；系统媒体控制（`audio_service`）与系统均衡器（`AndroidEqualizer`）仅 Android 生效；Linux / macOS 仅完成 Dart 层适配，未构建验证；
- v1.4.0：首页「每日歌单」依赖登录后的 weapi `/api/v1/discovery/recommend/resource`，接口受限时会静默隐藏该分区；发现页分类歌单依赖 eapi `/api/playlist/list`，受限时该分类显示空态；推荐播客直接用节目 `mainSong` 的歌曲 id 解析播放地址，极少数节目若不可播放会走备用解析 / 失败提示；
- v1.6.0：播放页保持 Apple Music 固定深色界面，不跟随外观设置切换为浅色；主题切换只在设置页、主界面与二级页生效；
- v1.5.0：歌曲缓存在播放开始后以后台 HTTP 流再下一次（与在线播放并行，首次播放会多消耗一份流量），后续播放直接使用本地文件；受版权 / 会员限制的歌曲在下载时自动降级音质，仍可能因接口限制无法下载；本地文件保存在应用私有目录，卸载应用会一并清除；
- 可继续完善的方向：后台播放与通知栏 / 锁屏控制（`audio_service`）、歌词逐字滚动（需要 YRC 格式与解码）、iOS 构建与签名、播放队列拖动排序；液态玻璃已改用 g1455 的片元着色器实现真正的折射 / 模糊 / 染色 / rim 高光（v1.1.2），v1.1.3 已把播放页进度刷新拆成局部重建（进度条单独监听位置与拖动）；后续可考虑用 g1455 的 `GlassTabBar` 做出带拖拽 / 放大透镜的底栏。
