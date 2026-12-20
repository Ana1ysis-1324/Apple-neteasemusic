# 实现思路（Implementation Notes）

本文记录「音乐」这个 Flutter 应用从零到可安装 APK 的完整实现思路：为什么这样分层、网易云接口与加密是怎么打通的、四种登录方式为什么最终只保留一种、主界面如何按 MeiloX 浅色风格复刻、底部液态玻璃与播放器 / 模糊歌词怎么实现，以及构建、签名和验证流程。适合作为阅读源码时的导览。

> 说明：项目仅用于个人学习 Flutter 与界面设计，音乐数据、账号与版权归网易云音乐及相关权利人所有。客户端不绕过 VIP / 版权限制，也不做任何破解。

---

## 1. 目标与约束

| 目标 | 说明 |
| --- | --- |
| 界面 | v1.1.0 起主界面为 MeiloX / iOS 浅色风格：纯白背景、纯黑文字、iOS 红 `#FF453A` 强调色、大标题折叠导航栏、悬浮液态玻璃底栏；全屏播放页与网页登录页保留 Apple Music 深色风格（纯黑背景、`#FA2D48` 强调色、毛玻璃） |
| 能力 | 登录网易云账号、听网易云的歌、拉取歌单 / 专辑 / 榜单 / 每日推荐、搜索、歌词同步 |
| 跨平台 | 用 Flutter 编写，当前交付 Android APK，同时保留 iOS / Web / Linux 平台目录 |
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

之所以网页登录有效：**认证动作完全发生在官方页面内**，账号级风控看到的是正常的官方网页登录流程，无法区分宿主是浏览器还是 App 的 WebView。既然只有这一条路径稳定可用，v1.0.7 就删除了扫码、手机号、Cookie 粘贴三套 UI 与对应的客户端方法（`qrKey` / `qrCheck` / `sendLoginCaptcha` / `loginWithCellphone`）及 `qr_flutter` 依赖，登录弹层简化为一个「打开官方登录页」按钮加操作说明，减少误导和维护成本。

---

## 4. 数据模型与图片处理

- `models.dart` 中用不可变类描述 `Song`、`Playlist`、`Profile`、`LyricData`、`TrackSource` 等，每个类提供 `fromJson` 工厂，字段缺失时给出安全默认值。这样接口字段变化时改动集中在一处。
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
- **播放队列**：`playQueue(List<Song>, start)` 保存队列与当前下标；`next` / `previous` 依据随机 / 循环模式推进。`_advance(delta, auto:)` 中区分手动切歌与自动播完：单曲循环时自动播完会重播当前曲，手动下一首则正常切歌。
- **歌单页直接播放**：歌曲列表项 `SongTile` 点击即调用 `playQueue`，修复了早期只能在首页播放、歌单内点不开详情的问题。
- **音源解析**：`_loadCurrent()` 先调用 `api.resolveTrack(song.id)`：
  1. 调 `songUrl` 获取网易云返回的播放地址；
  2. 若拿不到（版权 / VIP / 接口失败）且设置中开启了「备用解析音源」，则调 `resolveFallback`（默认 `https://api.injahow.cn/meting/?server=netease&type=url&id={id}`，可在设置页替换成自建 Meting 服务）；
  3. 两者都失败触发 `_onPlaybackFailure`，提示原因并自动跳到下一首，不会卡死。
- **进度与歌词**：监听 `positionStream` 更新 `position`；歌词由 `lyric.dart` 解析 LRC——支持一行多个时间标签 `[00:12.34][01:02.00]`、同时解析同一时间的翻译行，合并为 `LyricLine(time, text, translation)`。`_onPosition` 通过二分 / 线性扫描定位当前行 `lyricIndex`，只在变化时 `notifyListeners()`，避免每 200ms 重建整页。
- **喜欢歌曲**：`toggleLike` 调 `likeSong`，成功后同步本地 `likedIds`；未登录时提示先登录。

---

## 6. 界面：MeiloX 浅色主界面 + 顶部/底部液态玻璃（v1.1.0 起）

v1.1.0 的主界面按 MeiloX 的浅色风格整体重做，底部导航用 Flutter 原生绘制能力仿制 Glasmio 的液态玻璃材质；v1.1.1 起顶部标题栏与底部导航 / 搜索圆钮 / 迷你播放器都改为能透出背景的液态玻璃（参考 Apple Music），并做了一轮流畅度优化。全屏播放页与网页登录页仍保留 6.4 节起描述的 Apple Music 深色风格。`theme.dart` 中同时保留两套主题：

- `buildLightTheme()`：主界面用。白底 `#FFFFFF`、分组底 `#F2F2F7`、文字 `#000000` / 次级 `#8E8E93` / 三级 `#C7C7CC`、分隔线 `#E5E5EA`、强调红 `#FF453A`、蓝 `#007AFF`；AppBar 白底黑字、无水波纹、红色开关与文本选区、白底圆角 22 弹窗、浅灰悬浮圆角 Toast。
- `buildAppTheme()`：播放页 / 网页登录页用。纯黑背景、`#FA2D48` 强调红、毛玻璃配色（沿用 v1.0.x）。
- 系统栏：主界面 `SystemUiMode.edgeToEdge` + 透明状态栏 + 深色图标 + 透明系统导航栏（`applySystemUi`）；`openNowPlaying` / `openWebLogin` 在 push 前切浅色图标与深色主题，`.whenComplete(applySystemUi)` 返回时恢复。这样浅色主界面与深色播放页能共存且互不污染。

### 6.1 主界面布局（MeiloX 复刻）

参考 MeiloX 源码的尺寸常量与截图，独立用 Dart 实现，关键值（dp）：

- **根 Shell（`root_shell.dart`）**：底层为极淡的环境渐变（顶部淡灰紫 `#F1F0F6` → 白 → 底部淡暖灰 `#F6F4EF`，各 Tab 页 `Scaffold` 透明以透出底色），其上 `IndexedStack` 四个页面（首页 / 发现 / 媒体库 / 设置，各包 `TickerMode` + `RepaintBoundary`），再叠上悬浮的迷你播放器、液态玻璃导航胶囊与搜索圆钮（三者置于同 `BackdropGroup` 内）。底栏：左右 `20dp`，导航胶囊高 `60dp` 圆角 `30dp`，距底部 `8dp`；导航胶囊右侧留出 `8dp` 间隙 + `60×60dp` 搜索圆钮（圆角 `30dp`）；迷你播放器与导航顶边间距 `8dp`。`MeiloX.bottomInset(context)` 统一计算「安全区 + 底栏 + 迷你播放器 + 间距」供各页列表底部留白与 Toast 避让。切 Tab / 搜索带 `HapticFeedback`。
- **大标题折叠头部（`MeiloXSliverHeader`，`widgets/meilox_ui.dart`）**：`SliverAppBar(pinned, toolbarHeight 56, expandedHeight 126, centerTitle)`；展开时在下方显示 `34sp w800` 大标题（字距 `-0.8`）；`flexibleSpace` 用 `LayoutBuilder` 按当前高度算连续收起进度 `t = (maxH − h) / (maxH − minH)`，大标题随 `t` 连续淡出、顶部 `MeiloXTopGlass` 随 `t` 渐入并显示 `17sp w700` 居中紧凑标题。折叠 bool 由头部内部监听传入的 `ScrollController` 维护（只重建头部，不触发整页 `setState`）；`t ≤ 0.015` 时不创建 `BackdropFilter`，展开静止时零模糊开销。
- **顶栏合并胶囊（`MeiloXProfilePill`）**：白底高 `42dp` 圆角 `21dp`、细边框 + 轻投影；左侧 `queue_music_rounded` 25dp（音源），右侧 32dp 圆形头像（`NetImage`，无头像时灰底人形图标），点击分别提示当前音源 / 进入设置。
- **首页（`home_page.dart`）**：大标题「首页」+ 合并胶囊；问候语 `20sp w700`（<6 夜深了 / <12 早上好 / <14 中午好 / <18 下午好 / 其余 晚上好）；横向推荐卡区高 `300dp`、左右 padding `16dp`、卡间距 `12dp`，每张 `225×300dp` 圆角 `14dp` 黑底封面 + 四段黑色渐隐，左下角图标 + 小标签 + 标题——「每日推荐」（自绘日历图标 `_DayCalendarGlyph`，日历上显示当日日期数字，登录后可用）与「心动模式」（`monitor_heart` + 红心歌曲相似推荐）；「根据「歌名」为你推荐」下一行 `160dp` 高的横向分页歌曲流 `_ThreeColumnSongList`：每页宽 `min(304, 屏宽 − 32 − 36)`，右侧留 `36dp` 露出下一页 peek，每页 3 行 `_HomeSongRow`（封面 `48×48dp` 圆角 `3.5dp` 带细边框，标题 `14.5sp w400` 行高 `19/14.5`，歌手 `12.2sp` 次级色，右侧 `more_horiz` 22dp 打开操作弹层；行高 48/56dp，分隔线 `0.5dp` 从封面右侧 `60dp` 起）；「推荐歌单」「排行榜」标题 `20sp w700` + `230dp` 高横滑 `PlaylistCard`（宽 `146dp`）。
- **发现（`charts_page.dart`）**：原排行榜页改为「发现」Tab，大标题 + 合并胶囊，加载 `toplist()` 后用 `SliverGrid` 2 / 3 / 4 列（宽 > 900 / > 600 / 其余）展示榜单卡片，卡片比例 `0.74`。
- **媒体库（`library_page.dart`）**：未登录显示灰底圆形图标 + 标题 + 描述 + 红色「登录 / 注册」按钮；已登录顶部账号行（58dp 圆头像、昵称 `21sp w700`、副标题「网易云音乐账号」），下方两张 `_QuickTile`——「每日推荐」红色渐变白字 + 日历图标、「我的歌单」浅灰渐变黑字 + 歌单数量，点击用 `Scrollable.ensureVisible(alignment: 0.12)` 平滑滚到「我的歌单」网格。
- **设置（`settings_page.dart`）**：`mGrouped` 分组灰底 + 白底圆角 16 卡片，分「账号 / 音源 / 关于」三组：账号行（头像 + 昵称 + 退出登录 / 去登录）、备用解析音源开关 + 地址输入框 + 保存按钮、关于三行（版本 `1.1.1 (12)` / 界面风格 `MeiloX` / 音乐来源 `网易云音乐`）。作为 Tab 时不显示返回键，作为二级页（从首页头像进入）时带返回键。
- **搜索（`search_page.dart`）**：顶部返回箭头 + `mFill` 圆角 `13dp` 搜索框（聚焦或有内容时出现「取消」）；空历史显示 `MeiloXEmpty`，有历史时胶囊标签 + 「清除」；结果区为「歌曲 N / 歌单」分段控件（灰色容器内白色胶囊滑块），歌曲用 `SongTile`、歌单用 2 列网格。
- **歌曲列表（`songs_page.dart`）与歌单详情（`playlist_page.dart`）**：浅色背景；歌单详情头部 `Positioned.fill` 模糊封面（`ImageFilter.blur(55)` + 放大 1.25）+ 白色渐变遮罩，上叠 150dp 圆角 14 封面、歌单名 `22sp w800`、创建者、播放量、简介，以及红色「播放」与浅灰「随机播放」按钮；两者用 `extendBody: true` 在底部 `bottomNavigationBar` 挂 `MiniPlayer(safeBottom: true)`，列表底部留 `94dp + 安全区`。歌曲列表页 `extendBodyBehindAppBar: true` + 透明 `AppBar` 内放 `GlassBarBackground`（玻璃栏高 56 + 状态栏，内容顶部多留 `安全区 + 56dp`）；歌单详情页的 pinned `SliverAppBar` 同样用 `GlassBarBackground`，滚动时列表封面从玻璃栏下透出模糊色彩。

### 6.2 液态玻璃（`widgets/glass.dart`）

Glasmio 在 Android 上使用原生渲染管线（模糊 + 折射透镜 + Fresnel 高光 + 内阴影 + 细描边）。Flutter 侧没有直接对应的原语，所以用「模糊 + 饱和度矩阵 + 渐变染色 + 自绘高光/描边 + 投影」组合近似，全部由纯 Dart 实现，不依赖平台通道：

```dart
ClipRRect(
  borderRadius: ...,
  child: BackdropFilter.grouped( // 在 BackdropGroup 内时共享背景采样
    filter: LiquidGlass.filterOf(blurSigma, saturation), // 缓存复用
    child: DecoratedBox(gradient 染色) + CustomPaint(_GlassSheenPainter) + child,
  ),
)
```

- `LiquidGlass` 参数：`borderRadius`（默认全圆角 999）、`blurSigma`（默认 22）、`saturation`（默认 1.6）、`tint`、`tintOpacity`（默认 0.34）、`shadow`、`borderStrength`、`blur`（false 时不做背景模糊）、`grouped`、`padding`、`width/height`。
- `LiquidGlass.filterOf(sigma, saturation)`：标准亮度权重（0.2126 / 0.7152 / 0.0722）构造 5×4 饱和度矩阵，与 `ImageFilter.blur(tileMode: mirror)` 组合成 `ImageFilter.compose`；结果按 `(sigma, saturation)` 缓存在静态 Map 中，重复 build 不新建滤镜对象。
- 色彩与光影三层：
  1. **染色**：`LinearGradient` 顶部 `tint × (tintOpacity + 0.08)` → 底部 `tint × (tintOpacity − 0.08)`。v1.1.1 起把透明度调低（底部三块玻璃 0.30 / 迷你播放器 0.44），让后方内容透出来；
  2. **`_GlassSheenPainter`**：顶部白色高光渐变带（0.32，较 v1.1.0 的 0.46 减弱）、底部黑色内阴影渐变、右上 / 左上镜面斜向反光、外缘细暗线、内缘白色渐变描边（Fresnel 高光）；
  3. **投影**：外容器两层 `BoxShadow`（`black α0.10, blur 22, offset (0,8), spread -4`；`black α0.05, blur 4, offset (0,1)`）。
- **统一材质参数（`MeiloX.glassBlur = 22`、`glassSaturation = 1.65`、`glassTint = 0.30`、`miniGlassTint = 0.44`）**：导航胶囊、搜索圆钮、迷你播放器的滤镜参数完全相同，并在 `RootShell` 的 `BackdropGroup` 下使用 `BackdropFilter.grouped`，引擎可把多块互不重叠的玻璃合并为一次背景采样与模糊。`LiquidGlass` 会先检查 `BackdropGroup.of(context)` 是否存在，不存在（如二级页面单独挂 `MiniPlayer`）时退回普通 `BackdropFilter`。
- 应用位置：
  - **导航胶囊**：`height 60, radius 30, blurSigma 22, saturation 1.65, tintOpacity 0.30`；四个 27dp 图标 + 10.5sp 标签，未选中黑色，选中红色 `#FF453A`，按压缩放 0.92。
  - **选中透镜指示器 `_GlassIndicator`**：`52dp` 高、`radius 26`、`blur: false`（下方导航胶囊已是模糊材质，不再叠加 `BackdropFilter`）、白色染色 0.26、`shadow false`、`borderStrength 0.9`，形成「胶囊里凸起的一块更亮玻璃」；`AnimatedPositioned` 340ms easeOutCubic 在 `slot = 导航胶囊宽 / 4` 间滑动。
  - **搜索圆钮**：`60×60, radius 30` 同导航胶囊材质，中心 `search_rounded` 32dp。
  - **迷你播放器 `MiniPlayerCapsule`**：`height 50, radius 25` 同滤镜、`tintOpacity 0.44`（比导航略白以保证歌曲信息可读），36dp 圆角 5 封面 + 两行文字 + 34dp 播放 / 暂停与自绘下一首 `_SkipNextGlyph`（29×22 双三角 + 竖条，对应 `forward.end.fill`），整条点击 `openNowPlaying`，外层 `RepaintBoundary` 隔离。
- **顶部液态玻璃 `MeiloXTopGlass`（`widgets/meilox_ui.dart`）**：位于 `MeiloXSliverHeader.flexibleSpace` 中，覆盖状态栏 + 标题栏。收起进度 `t` 由 `LayoutBuilder` 的高度差连续计算：`BackdropFilter(filterOf(22, 1.65))` + 白色渐变染色（顶 `0.26 + 0.40t` → 底 `0.14 + 0.34t`）+ 底部发丝高光/暗线；展开时（`t ≤ 0.015`）整层不渲染。滚动时下方推荐卡 / 封面从玻璃下经过，透出模糊色彩，呈现 Apple Music 顶栏的效果。
- **二级页玻璃栏 `GlassBarBackground`**：同样的 `filterOf(22, 1.65)` + 白色 0.52~0.56 渐变 + 底部 0.5dp 细线，放在歌曲列表页 `AppBar.flexibleSpace` 与歌单详情 `SliverAppBar.flexibleSpace`，配合 `extendBodyBehindAppBar` / 内容滚动经过 pinned 栏，让列表封面透出。
- **底部内容透出**：各 Tab 页 `Scaffold` 背景改为透明（透出根 Shell 的环境渐变），内容区全屏延伸到底部导航胶囊 / 迷你播放器 / 搜索圆钮后方；搜索页开启 `extendBody: true`，列表 / 网格底部留 `安全区 + 90dp`，使内容滚动时能从迷你播放器玻璃后经过并透出颜色。
- **性能取舍**：不做逐帧折射与形变采样（Glasmio 的透镜折射依赖原生 shader），改用静态渐变高光模拟；`BackdropFilter` 只作用于 3 块底部玻璃（合并为一次采样）与滚动时的顶部玻璃；顶部玻璃仅在收起进度 > 0 时才创建；指示器不做背景模糊。

### 6.3 流畅度优化（v1.1.1）

针对「播放时主界面 / 列表发卡」这一主要瓶颈逐项处理：

1. **拆分播放位置通知（最关键）**：`PlayerController` 原来在 `_onPosition` 里每约 200ms 调用一次 `notifyListeners()`，而迷你播放器、歌曲列表页、歌单页、搜索结果、播放页都用 `ListenableBuilder(listenable: player)` 监听整个控制器——播放时这些界面每秒重建 5 次（迷你播放器里的 `LiquidGlass` / `BackdropFilter` 也被反复重建）。现在新增 `final ValueNotifier<Duration> positionListenable`：`_onPosition` 只更新 `positionListenable` 与 `position`，仅在歌词行下标变化（低频）时才 `notifyListeners()`；只有全屏播放页用 `Listenable.merge([player, player.positionListenable])` 同时监听两者保持进度条 / 时间 / 歌词跟随。`_onPlayerState` 也改为只在 `playing` 或 `buffering` 真正变化时通知。
2. **玻璃滤镜缓存与分组模糊**：`LiquidGlass.filterOf(sigma, saturation)` 静态缓存 `ImageFilter`；底部三块玻璃共用相同滤镜参数并用 `BackdropGroup` + `BackdropFilter.grouped` 合并为一次背景采样；选中指示器取消 `BackdropFilter`。
3. **顶部折叠不再整页重建**：`MeiloXSliverHeader` 改为 `StatefulWidget`，内部监听 `ScrollController` 维护折叠 bool，大标题淡出与玻璃渐入由 `LayoutBuilder` 的连续进度驱动。
4. **图片解码与重建优化（`NetImage`）**：按 `显示宽度 × devicePixelRatio`（不超过 `requestSize`）设置 `cacheWidth`，避免 48dp 小封面解码 400~500px 原图；按 `url|requestSize` 缓存候选地址列表；去掉 `frameBuilder` 中每张图一个的 `AnimatedOpacity` 动画控制器。
5. **非活动 Tab 降耗**：`IndexedStack` 每个页面包 `TickerMode(enabled: i == _tab)`（停止隐藏页的加载圈等动画）与 `RepaintBoundary`（切换 Tab 不重绘其它页面）；迷你播放器外层同样包 `RepaintBoundary`。
6. **其它**：`NetImage` 的 `ClipRRect`、列表项默认 `addRepaintBoundaries: true` 的 `SliverList.builder` 保持；播放页的模糊背景仍单独 `RepaintBoundary` 隔离。

### 6.4 全屏播放页（`now_playing_page.dart`）

v1.0.9 起播放页的尺寸与位置直接按 MeiloX 源码常量（`AppleMusicDimensions`、`AppleMusicProgressSlider`、`PlayerControls`、`PlayerActionToolbar`、`Title` 与截图实测）**1:1 复刻**，单位为 dp：

- **三页结构**：`_PlayerPage { cover, lyrics, queue }`，底部工具栏切换；再次点击当前工具图标或点击头部缩略封面回到封面页。
- **顶部拖拽条**：`58×4dp` 白色 30% 胶囊，位于安全区下方 `18dp`；点击或向下拖动收起页面。
- **歌词 / 队列页头部**：距安全区 `42dp`、左右各 `28.5dp`、高 `68dp`；`68×68dp` 圆角 `10dp` 封面 + `12dp` 间距；歌名 `16sp` 粗体行高 `20sp`、歌手 `15sp` 常规行高 `19sp` 白 40%；右侧星标（`24dp`）与更多（`22dp`）各 `34×34dp` 热区、间距 `12dp`，图标白 80%。
- **封面页**：顶部留白 `安全区 + 38dp`（拖拽条 18+4+16）；封面区域 `Expanded` 内贴底居中，边长 `min(宽 − 52, 可用高)`，圆角 `12dp`、柔和投影；下方 `16dp` 后接高 `42dp` 的专辑信息行（左右 `28dp`，歌名 `18sp` 粗体行高 `21sp`、歌手 `17sp` 常规行高 `21sp` 白 40%，右侧同款星标 / 更多），再留 `24dp` 后进入底部控制区。
- **底部控制区**（固定总高 `254dp + 底部安全区`，见 `_Footer` / `_Dims.footerBase`）：
  1. **进度条**（`_ProgressRail`）：左右 `26dp`；触控高 `20dp`、画布高 `14dp`；轨道常态 `7dp`、按压 / 拖动 `12dp`，按压时整体 `1.05` 缩放、透明度 `0.6→0.8`；未播放段白色 50%、已播放纯白，圆角胶囊且已播放段右端平直；点按定位、横向拖动预览，松手才 `seek`。
  2. **时间与音质行**：高 `22dp`、左右 `1dp`；时间 `11sp` w700 等宽数字（`tabularFigures`），已播 / `-剩余` 两端对齐，整行白 45%（按压 62%、缩放 1.05）；中间绝对居中**音质胶囊**：白 8%（`0x14FFFFFF`）底、圆角 `5dp`、内边距 `8×2dp`、`10dp` 波形图标 + `4dp` 间距 + `11sp` w500 文字（白 45%）。
  3. **间隔** `34dp`。
  4. **播放控制**：高 `64dp`，`Spacer(flex:4)` + 三个 `Expanded(flex:10)` 槽位（中心位于 23.7% / 50% / 76.3%，与 MeiloX 的 0.4:1:1:1:0.4 权重一致）；每个 `64dp` 圆形触区，按压时白色 10% 圆底（40ms 淡入 / 300ms 淡出）；自绘图标 `44dp`（`player_icons.dart`：双竖条暂停总宽约 `30dp`、双三角切歌整体约 `42×22dp`、圆角三角播放）；播放 / 暂停用 `AnimatedSwitcher` 缩放淡入，缓冲时替换为 `26dp` 进度圈。
  5. **间隔** `34dp` + 工具栏内部上留白 `16dp`。
  6. **工具栏**：左右 `24dp`，三个 `48×48dp` 触区 `spaceEvenly`；整行 `Opacity(0.5)`；歌词（`24dp`）、随机（`24dp` 图标）、队列（`22dp`）；**选中页 = `36dp` 实心白圆 + 图标 `BlendMode.clear` 抠空**（`AppleGlyphBadge`，露出后方模糊背景，对应 MeiloX 的 `BlendMode.DstOut`），未选中为白色图标。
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

`login_sheet.dart` 是一个圆角底部弹层，只保留网页登录：标题、说明、一个「打开官方登录页」主按钮和「操作步骤」提示卡片。点击按钮后跳转独立的 `WebLoginPage`（内置 WebView），登录成功后自动关闭并返回 `true`，调用方据此弹出「登录成功」提示。

---

## 7. 图标与启动页

- 应用图标使用用户提供的 432×432 白底黑色双音符图，按 Android 自适应图标规范拆层：
  - `ic_launcher_background.xml`：纯白背景；
  - `ic_launcher_foreground.png`：按「108dp 画布中心 72dp 可视区」缩放后的音符前景（各密度 `fg_size = 108 × legacy / 48`）；
  - `ic_launcher_monochrome.png`：单色层，供 Android 13+ 主题图标使用；
  - 传统圆角图标：从原图中心裁切 288×288，加 22.5% 圆角遮罩，输出 48 / 72 / 96 / 144 / 192 五套 `mipmap-*dpi/ic_launcher.png`；
  - `mipmap-anydpi-v26/ic_launcher.xml` 引用上面三层。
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
| 播放时主界面列表发卡（每 200ms 重建） | `PlayerController._onPosition` 每 200ms `notifyListeners()`，迷你播放器 / 歌曲列表等用 `ListenableBuilder(listenable: player)` 全部跟着重建，玻璃滤镜也被重建 | 新增 `positionListenable` 高频通道，只在歌词行切换时全量通知；播放页单独合并监听两个通知源；`LiquidGlass` 缓存 `ImageFilter` |
| 多块 `BackdropFilter` 开销大 | 底部导航 / 搜索钮 / 迷你播放器各自采样背景 | 统一滤镜参数并用 `BackdropGroup` + `BackdropFilter.grouped` 合并；选中指示器不再 `BackdropFilter`；顶部玻璃展开时不创建 |
| 测试渲染中文标题显示方块 | `SliverAppBar.title` 使用主题默认 `titleTextStyle`，测试环境未加载对应字体 | 测试主题里给 `appBarTheme.titleTextStyle` 指定已加载的字体（真机系统字体不受影响） |
| 测试渲染网络图片全部 400 / HTTPS 握手失败 | `flutter_test` 默认拦截 HTTP；`fixPic` 会把 `http://` 升级成 `https://` | 测试内起本地 HTTPS 图片服务 + 自定义 `HttpOverrides` 信任自签证书；`test/` 预览脚本与临时文件不随仓库提交 |

---

## 9. 测试与验证方式

- `flutter analyze`：静态检查，目前仅剩 info 级提示；
- **Golden 渲染测试**：用 400×890 逻辑分辨率（3x 输出 1200×2670）把关键页面渲染为 PNG 逐张检查：首页（顶部 / 滚动后 / 滚到底）、发现、媒体库、设置、歌曲列表、歌单详情，重点确认顶部玻璃随滚动透出下方封面 / 卡片的模糊色彩、底部导航胶囊 / 搜索圆钮 / 迷你播放器透出内容、标题无重叠。中文字体从系统 Noto Sans CJK 提取 `.ttc` 注入 `FontLoader`；测试内起本地 HTTPS 图片服务提供彩色封面（`HttpOverrides` 信任自签证书），截图脚本不随仓库提交；
- **APK 校验**：`apksigner verify --print-certs` 确认签名链完整，`aapt2 dump badging` 确认包名、版本号 `1.1.1` / `versionCode 12`、最低 API 24、目标 API 36，以及自适应图标三层均已打包；
- **沙箱无法覆盖的部分**：Android 真机安装与播放、WebView 网页登录端到端、短信验证码收码、VIP 歌曲播放——这些依赖真实设备与账号，需要用户自行验证。

---

## 10. 已知限制与后续方向

- 网易云非公开接口随时可能调整或加强风控，协议层集中在 `api/` 内，方便单独适配；
- VIP / 版权受限歌曲取决于账号权益，客户端不做绕过；备用 Meting 解析默认使用公共实例，稳定性不可控，建议自建；
- 桌面端（Windows / Linux）目前只有界面骨架：`just_audio` 需要接入 `just_audio_media_kit` 等后端，WebView 网页登录需要平台替代实现；
- 可继续完善的方向：后台播放与通知栏 / 锁屏控制（`audio_service`）、歌词逐字滚动（需要 YRC 格式与解码）、离线缓存、iOS 构建与签名、播放队列拖动排序；液态玻璃目前用 `BackdropFilter` + 渐变高光近似（顶部玻璃随滚动每帧模糊是必要开销），后续可接入 Impeller 自定义着色器实现真正的折射 / 透镜形变，并考虑给播放页进度刷新也做更细粒度的局部重建。
