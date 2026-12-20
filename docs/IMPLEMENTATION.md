# 实现思路（Implementation Notes）

本文记录「音乐」这个 Flutter 应用从零到可安装 APK 的完整实现思路：为什么这样分层、网易云接口与加密是怎么打通的、四种登录方式为什么都存在、播放器与 Apple Music 风格歌词怎么实现，以及构建、签名和验证流程。适合作为阅读源码时的导览。

> 说明：项目仅用于个人学习 Flutter 与界面设计，音乐数据、账号与版权归网易云音乐及相关权利人所有。客户端不绕过 VIP / 版权限制，也不做任何破解。

---

## 1. 目标与约束

| 目标 | 说明 |
| --- | --- |
| 界面 | 以 Apple Music（iOS 深色模式）为视觉参考：纯黑背景、大标题、毛玻璃卡片、红色强调色 `#FA2D48` |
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
│  首页 · 排行榜 · 搜索 · 资料库 · 歌单 · 歌曲列表 · 设置         │
│  全屏播放页 now_playing_page · 歌词 AppleLyricsView            │
│  迷你播放条 MiniPlayer · 通用组件 NetImage / SongTile ...       │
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

## 6. Apple Music 风格界面

### 6.1 主题与整体布局

`theme.dart` 定义统一的颜色与文本风格：

- 背景纯黑 `#000000`，卡片 `#1C1C1E` / `#2C2C2E`，强调红 `#FA2D48`（Apple Music 的标志性红）；
- Material 3 深色主题，去掉默认水波纹的高亮感，按钮多为圆形半透明底；
- `RootShell` 负责四个底部 Tab（现在就听 / 排行榜 / 搜索 / 资料库）和浮在底部的 `MiniPlayer`；二级页面（歌单、歌曲列表等）通过 `Navigator.push` 进入，并各自在 `bottomNavigationBar` 放一份 `MiniPlayer(safeBottom: true)`，保证任何页面都能看到当前播放并点击展开。

### 6.2 迷你播放条

- 左侧 44×44 圆角封面 + 歌名 / 歌手两行文字，右侧播放 / 暂停 / 下一首；
- 卡片为深灰圆角矩形，底部一条 2px 的红色进度线（按 `position / duration` 比例）；
- 点击卡片展开全屏播放页；`safeBottom` 参数用于避让手势导航条。

### 6.3 全屏播放页（`now_playing_page.dart`）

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

### 6.4 歌词视图（`lib/widgets/lyrics_view.dart`）

按 MeiloX `LyricScreen` / `PlayerLyricsView` 的默认值与实测数值实现：

- **视口**：歌词区域从 `头部顶 + 68 − 2dp` 开始一直铺到屏幕底部（控制栏叠加在其上），水平内缩共 `28dp`；顶部渐隐 `60dp`（`topFadeHeight = 60.dp`）。
- **排版**：主歌词 `28sp`、`w700`、行高 `1.2em`、左对齐；翻译 `18sp`、`w700`、行高 `1.2em`、颜色为当前行白色 ×0.4、距原文 `2dp`；每行内边距上下各 `8dp`、水平 `16dp`（加外层 12dp = 28dp），行间再留 `1dp`；测量与渲染共用同一 `TextPainter` 规则。
- **当前行定位**：当前行行顶固定在视口顶部 `48dp`（`lyricOffset = 48dp`，与参考截图逐像素核对：头部顶 76dp、歌词顶 142dp、当前行文字顶约 203dp）；自动滚动 `620ms easeInOutCubic`；`activeIndex < 0` 按 0 处理。
- **清晰 / 模糊层次**：当前行纯白；其余行统一白色 30%（浏览态 55%），按与当前行距离逐级高斯模糊：`distance × 1.1dp` 逻辑 sigma（对应 MeiloX 3px 在 ~2.75x 屏幕上的观感），最多 4 行封顶；非当前行缩放 `0.98`，锚点左下角（`TransformOrigin(0, 1)`）；翻译随行一起模糊。
- **手动浏览**：`NotificationListener` 捕获带 `dragDetails` 的 `ScrollStart / ScrollUpdate` 进入浏览态：模糊清零、亮度提升、暂停跟随；松手 5 秒后恢复并滚回当前行；同时向页面回报滚动方向以显隐控制栏。
- **点击**：歌词行触发 `HapticFeedback.selectionClick()`、跳转、滚到该行并唤出控制栏；落在底部切换区内的点击改由 `onToggleZoneTap` 处理。
- **性能**：逐行 `RepaintBoundary`；仅距离 >0 且非浏览时包 `ImageFiltered`；行高与偏移按宽度 / 字体 / 文本缓存。

### 6.5 登录弹层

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
| v1.0.8 控件尺寸/位置与参考不一致、缺少沉浸歌词 | 逐项对照 MeiloX 源码常量与截图 | v1.0.9 按源码 dp 值 1:1 重排全部控件，并实现 5 秒自动收起 / 点下方空白切换 / 滑动收放的沉浸式歌词 |
| Linux 桌面版无法构建 | `flutter_inappwebview` 依赖 WPE WebKit 开发库，apt 源缺失 | 改用 Flutter widget / golden 测试做界面验证；后续桌面端可替换 WebView 实现 |

---

## 9. 测试与验证方式

- `flutter analyze`：静态检查，目前仅剩 info 级提示；
- **Golden 渲染测试**：用 412×880 逻辑分辨率把关键页面（首页、播放页封面态、播放页歌词态、歌单页等）渲染为 PNG 逐张检查，中文字体从系统 Noto Sans CJK 提取 `.ttc` 注入 `FontLoader`。歌词滚动、翻译、渐隐等视觉细节都通过它验证（测试文件不随仓库提交）；
- **APK 校验**：`apksigner verify --print-certs` 确认签名链完整，`aapt2 dump badging` 确认包名、版本号 `1.0.9` / `versionCode 10`、最低 API 24、目标 API 36，以及自适应图标三层均已打包；
- **沙箱无法覆盖的部分**：Android 真机安装与播放、WebView 网页登录端到端、短信验证码收码、VIP 歌曲播放——这些依赖真实设备与账号，需要用户自行验证。

---

## 10. 已知限制与后续方向

- 网易云非公开接口随时可能调整或加强风控，协议层集中在 `api/` 内，方便单独适配；
- VIP / 版权受限歌曲取决于账号权益，客户端不做绕过；备用 Meting 解析默认使用公共实例，稳定性不可控，建议自建；
- 桌面端（Windows / Linux）目前只有界面骨架：`just_audio` 需要接入 `just_audio_media_kit` 等后端，WebView 网页登录需要平台替代实现；
- 可继续完善的方向：后台播放与通知栏 / 锁屏控制（`audio_service`）、歌词逐字滚动（需要 YRC 格式与解码）、离线缓存、iOS 构建与签名、播放队列拖动排序。
