# 音乐（Flutter 版）

以 Apple Music 的界面风格为壳，登录网易云音乐账号，收听网易云音乐歌曲、同步歌单的跨平台 Flutter 应用。当前已构建并签名 **Android 安装包（APK）**，工程同时保留了 iOS / Web / Linux 平台目录，方便后续跨平台扩展。

> 面向个人学习与交流使用，音乐数据与账号登录来自网易云音乐官方网页接口，请支持正版音乐。

- 仓库地址：<https://github.com/Ana1ysis-1324/Apple-neteasemusic>
- 实现思路：[`docs/IMPLEMENTATION.md`](docs/IMPLEMENTATION.md)（架构、加密协议、登录演进、播放器、歌词实现、构建踩坑）
- 最新发布：[Releases](https://github.com/Ana1ysis-1324/Apple-neteasemusic/releases)（可直接下载 `apple_music_netease-v1.1.5.apk`）

## 一、已实现功能

- **主界面（v1.1.0 起，MeiloX 浅色复刻）**：整体切换为 MeiloX / iOS 浅色风格——纯白背景、纯黑文字、iOS 红 `#FF453A` 强调色、分组列表浅灰底；大标题导航栏（展开时大标题、滚动收起后淡出并显示居中紧凑标题）、顶栏右侧「音源 + 头像」合并胶囊；首页白底黑字问候语（按时间段自动切换 夜深了 / 早上好 / 中午好 / 下午好 / 晚上好）、225×300 圆角推荐卡片横滑（每日推荐自绘日历图标显示当日日期、心动模式）、「根据「歌名」为你推荐」三行一列横向分页歌曲流（右侧露出下一列 peek、48dp 封面、省略号更多按钮）、推荐歌单与排行榜横滑卡片。
- **液态玻璃（v1.1.2：真实折射 + 模糊 + 染色 + 边缘高光）**：
  - 底层改用开源库 [g1455](https://github.com/PlugFox/g1455)（纯 Dart + 片元着色器，无平台通道；按 Apple iOS 26 材质标定）：`GlassHost` 放在 `MaterialApp.builder`（Navigator 之上），统一捕获所有页面与弹层下方的画面；每块玻璃（`GlassSurface`）从这份共享捕获里取样，由着色器完成 **边缘折射（透镜位移）+ 模糊 + 半透明染色 + 边缘 rim 高光**——这才是 Apple Music / iOS 26 的 Liquid Glass，而不是单纯给背景加一层模糊。只有下方内容变化时才重新捕获，静止画面零捕获。
  - **顶部**：主界面各页（首页 / 发现 / 媒体库 / 设置）的大标题栏滚动收起时变成一整块液态玻璃（覆盖状态栏 + 标题栏），下方滚过的 225×300 推荐卡、封面、榜单卡片会被折射并透出色彩；玻璃随收起进度通过 `presence` 渐入，展开静止时不绘制也不采样；歌单详情页、歌曲列表页的固定顶栏（`GlassBarBackground`）同样是真正透出下方封面的玻璃条。
  - **底部**：悬浮的液态玻璃导航胶囊（高 60dp）、60×60 搜索圆钮、50dp 迷你播放器使用更清透的 `GlassStyles.clear / mini` 预设（白色染色仅 0.16 / 0.30 + 模糊 7），滚动到下方的封面颜色明显透出；选中 Tab 是玻璃胶囊内一块更亮的白色凸起透镜（白渐变 + 高光边 + 柔光，300ms 滑动）；应用底色改为极淡环境渐变 + 顶部淡蓝紫 / 左下淡粉 / 右下淡青 / 中下淡金的柔和光斑，让玻璃在空白处也能透出色彩层次。
  - **玻璃分层与降耗（v1.1.3）**：导航胶囊与迷你播放器的玻璃背景做成静态底层，选中透镜滑动、按钮按压、播放/暂停、加载圈等内容动画放在独立的 `RepaintBoundary` 上层——动画只重绘那一小块，不再重跑玻璃着色器；隐藏 Tab 与被不透明路由完全盖住的页面（`TickerMode` 关闭）其玻璃 `presence` 自动置 0，不再占用 g1455 的背景捕获图集。
- **播放页背景（v1.1.5）**：去掉铺满全屏的封面背景（之前无论是全屏高斯模糊还是 64px 小图放大都会糊成一团色块），改为从封面提取主色调生成干净锐利的深色渐变（顶部带色调 → 底部接近纯黑，切歌时 480ms 平滑过渡）；主色按 4bit/通道分桶、按「像素数 × 饱和度」加权并排除近黑/近白/灰像素，异步解码 24×24 小图后缓存复用，背景本身只是颜色渐变，没有图像缩放或模糊开销。
- **播放页转场流畅度（v1.1.4）**：播放页背景不再对全屏封面做 sigma=72 的高斯模糊（返回主界面时整页下滑，每帧都要在设备分辨率上重做一次全屏模糊，是转场卡顿的主因），改为请求 64px 小图后用高质量插值放大铺满，视觉一致、开销几乎为零；播放页的封面 / 歌词 / 队列主体与底部控制区、进度条分别加 `RepaintBoundary`，进度每 200ms 刷新与滑动动画互不牵连；歌词行模糊滤镜按距离预建并复用（不再每次重建都新建 `ImageFilter`）。
- **流畅度优化（v1.1.1 起，v1.1.3 加强）**：播放进度通知与状态通知拆分（`positionListenable`），并新增只在切歌时变化的 `currentListenable`——迷你播放器、歌曲列表、歌单页、搜索页只跟随「当前是哪一首」，播放/暂停、进度、歌词行切换不再重建它们；非活动 Tab 页缓存 widget 实例且关闭 Ticker，切 Tab 不再把已访问页面全部 rebuild，指示器滑动与玻璃分层（见上）；播放页只在外层监听低频状态、进度条单独监听位置与拖动（拖动不再整页 `setState`）；`NetImage` 按显示尺寸限制解码分辨率（`cacheWidth`）并缓存候选地址、去掉多余动画；模糊滤镜实例静态缓存；首页大标题折叠不再触发整页 `setState`。
- **登录**：仅保留「网页登录」——在 App 内置浏览器中打开网易云官方登录页，使用手机号验证码 / 密码 / 扫码在官方页面完成登录，登录后自动读取 Cookie 并同步账号，登录态自动持久化。扫码接口、手机号接口等第三方直连方式容易被账号级风控（8821）拦截，因此不再提供。
- **首页**（MeiloX 浅色风格）：问候语 + 「每日推荐 / 心动模式」两张 225×300 推荐卡 + 「根据「歌名」为你推荐」横向分页歌曲流 + 推荐歌单 / 排行榜横滑卡片，支持下拉刷新。
- **发现（排行榜）**：原「排行榜」页并入「发现」Tab，2 / 3 / 4 列自适应歌单网格（卡片比例 0.74，右上角半透明播放量胶囊），进入即展示官方排行榜（云音乐飙升榜、新歌榜、热歌榜等）。
- **搜索**：浅色圆角搜索框（聚焦或输入时出现「取消」）+ 历史记录胶囊 + 歌曲 / 歌单分段切换；搜索历史本地保存，防止并发触发风控。
- **歌单 / 专辑**：模糊封面铺底 + 白色渐隐的头部（150dp 圆角封面、歌单名、创建者头像、播放量、简介）、红色「播放」与浅灰「随机播放」按钮、歌曲列表，支持播放与随机播放。
- **媒体库**：未登录时展示登录引导；已登录展示账号行、每日推荐 / 我的歌单两张快捷卡、我的歌单 2 / 3 / 4 列网格。
- **设置**：iOS 分组卡片（账号 / 音源 / 关于），分组浅灰底、白底圆角卡片，含备用解析音源开关与解析地址编辑、版本信息。
- **播放器**：底部悬浮液态玻璃迷你播放条（50dp 高、36dp 封面、自绘下一首图标）+ 全屏播放页（专辑封面取色感的动态模糊背景 + 暗角渐变）；播放页保持独立深色主题，按 MeiloX 源码的参数 **1:1 复刻**（iOS 26 Apple Music 风格），分为**封面 / 歌词 / 播放队列**三页：
  - 尺寸与位置全部取自 MeiloX：顶部拖拽条 58×4dp（安全区下 18dp）；歌词页头部封面 68×68dp（左右 28.5dp、安全区下 42dp）、歌名 16sp 粗体 / 歌手 15sp 常规白 40%、34dp 星标 / 更多热区与 12dp 间距；封面页封面最大 308dp（左右 26dp）、圆角 12dp、歌名 18sp / 歌手 17sp 白 40%、信息行距控制区 24dp。
  - 底部控制区（总高 254dp + 底部安全区）：进度条左右 26dp、常态 7dp 加粗至 12dp（按压 1.05 缩放 / 透明度 0.6↔0.8）、时间行 22dp（11sp 粗体等宽数字、白 45%）；音质胶囊 11sp、白 45%、白 8% 底圆角 5dp、8×2dp 内边距 + 10dp 波形图标；间隔 34dp；控制键 64dp 圆形触区按 4:10:10:10:4 分布（上一首 / 播放暂停 / 下一首，自绘 44dp 双三角与双竖条）；再隔 34dp + 16dp 后是 48dp 工具栏（左右 24dp、整行 50% 透明），选中页为 **36dp 实心白圆 + 图标抠空**（`BlendMode.clear`），未选中为白色描边图标。
- **歌词（含沉浸式模式）**：按 MeiloX 参数实现——主歌词 28sp 粗体行高 1.2、翻译 18sp 粗体（原文下方 2dp、40% 透明度）、左侧统一内缩 28dp、每行上下 8dp + 行间 1dp；当前行纯白清晰，其余行随距离逐级高斯模糊（每远一行 sigma≈1.1dp，最多 4 行）并降为 30% 白，非当前行缩放 0.98（左下角锚点）；顶部 60dp 渐隐；当前行行顶固定在歌词视口顶部 48dp 并平滑跟随；手指滑动进入 5 秒浏览态（全部变清晰、亮度 55%、暂停跟随）；点击歌词跳转。
  - **沉浸式歌词**：歌词页播放中 5 秒无操作、或向下滑动歌词、或点击下方空白区域，底部进度条 / 时间 / 播放控制 / 工具栏整体下滑淡出，只剩头部信息和全屏歌词（歌词底部渐隐同步下移消失）；点击下方空白区域、向上滑动或点击任意歌词行可重新唤出控制栏。
- **播放页**：点击大封面或底部歌词图标进入歌词页；播放中歌词页自动进入沉浸模式；点击头部缩略封面回到封面页；点击「…」或队列图标进入「继续播放」队列页；歌曲切换时背景、封面与信息同步刷新。
- **图标**：Apple Music 风格白底黑色双音符图标，支持 Android 8+ 自适应图标（白色背景 + 黑色音符前景）与 Android 13+ 主题图标（monochrome）。
- **备用音源解析**：官方接口拿不到播放地址时，用可配置的 Meting 兼容解析服务兜底（默认 `https://api.injahow.cn/meting/?server=netease&type=url&id={id}`），可在「设置」里开关或替换成自建地址。
- **存取与风控**：`SharedPreferences` 保存 Cookie、资料、搜索历史、设置；内存缓存歌单 / 歌词 / 榜单 / 首页；接口请求串行排队 + 风控退避重试，`eapi` 加密通道自动兜底。

## 二、安装使用（Android）

1. 下载 Release 中的 `apple_music_netease-v1.1.5.apk`（或自行构建的 `build/app/outputs/flutter-apk/app-release.apk`）发送到 Android 手机（Android 7.0+）。
2. 点击 APK 安装，如提示「未知来源应用」请允许本次安装。
3. 首次打开：
   - 进入「资料库」→「登录 / 注册」（或在首页每日推荐卡片处点击）→ 点击「打开官方登录页」；
   - 在打开的内置浏览器中完成网易云官方登录（手机号验证码 / 密码 / 扫码任选），若页面出现官方行为验证码按提示完成即可；
   - 登录成功后页面会自动关闭并回到 App，自动同步账号与每日推荐。
4. 登录后首页会加载每日推荐；未登录也可以直接搜索、浏览推荐歌单 / 排行榜并播放非 VIP 歌曲。
5. 若部分歌曲提示无法播放，可到「设置」确认「备用解析音源」已开启，或替换成自己的解析服务地址。

### 签名信息

- 包名：`com.applemusic.apple_music_netease`
- 版本：`1.1.5`（versionCode 16）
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
  theme.dart                 MeiloX 浅色主题（主界面）、Apple Music 深色主题（播放页 / 网页登录）与系统栏样式
  models.dart                数据模型、图片地址规范化（fixPic / sizedPic）
  api/
    crypto.dart              weapi（AES-CBC + RSA）与 eapi（AES-ECB）纯 Dart 加密
    netease_client.dart      网页登录态校验与持久化、搜索/歌单/榜单/歌词/播放地址、队列与风控退避
  player/
    lyric.dart               LRC 歌词解析（多时间标签、翻译）
    player_controller.dart   播放队列、循环/随机/进度、音质标签、喜欢、失败自动下一首
  pages/                     根 Shell（液态玻璃底栏）、首页、发现、媒体库、搜索、设置、
                             歌单、歌曲列表、登录弹层、网页登录、全屏播放器
  widgets/
    glass.dart               液态玻璃组件 LiquidGlass / GlassStyles（封装 g1455：折射 + 模糊 + 染色 + 边缘高光）
    meilox_ui.dart           MeiloX 主界面基础件（大标题折叠头部、合并胶囊、加载 / 空态）
    mini_player.dart         悬浮液态玻璃迷你播放条
    common.dart              NetImage、SongTile、PlaylistCard、AppButton、Toast 等
    lyrics_view.dart         AppleLyricsView 逐行模糊歌词
    player_icons.dart        播放页自绘图标
docs/
  IMPLEMENTATION.md          实现思路与源码导读（架构、协议加密、登录、播放器、歌词、液态玻璃、构建）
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

主界面（导航 / 首页 / 发现 / 媒体库 / 搜索 / 设置 / 歌单 / 歌曲列表等）与播放页的视觉方向参考了开源项目 [MeiloX](https://github.com/MeiloX/MeiloX)（Kotlin / Jetpack Compose，GPLv3）；底部液态玻璃材质参考了开源项目 [Glasmio](https://github.com/NEORUAA/Glasmio) 的参数文档（材质参数：模糊 sigma、饱和度、染色透明度、高光与内阴影层次）。v1.1.0 起主界面改为 MeiloX 浅色风格：大标题折叠导航栏、顶栏音源 + 头像合并胶囊、225×300 推荐卡、三行一列横向分页歌曲流、悬浮液态玻璃底栏与搜索圆钮；v1.1.1 参照 Apple Music 把顶部标题栏与底部导航 / 迷你播放器 / 搜索圆钮做成能透出背景的液态玻璃；v1.1.2 改用开源库 [g1455](https://github.com/PlugFox/g1455)（MIT）实现真正的液态玻璃——`GlassHost` 共享捕获 + `GlassSurface` 片元着色器（边缘折射 / 模糊 / 染色 / rim 高光）；v1.1.3 进一步优化底栏 / 迷你播放器点击切换的流畅度（页面缓存、玻璃与内容分层重绘、细分通知、隐藏玻璃剔除捕获）；v1.1.4 优化播放页返回主界面的转场流畅度（低分辨率背景替换全屏高斯模糊、播放页各区块独立重绘边界）；v1.1.5 把播放页背景换成封面主色深色渐变，不再出现糊掉的全屏封面。选型前也调研了 [whynotmake-it/flutter_liquid_glass](https://github.com/whynotmake-it/flutter_liquid_glass)、[renancaraujo/liquido](https://github.com/renancaraujo/liquido) 等项目的实现思路（前者基于 BackdropFilter + shader，后者为逐像素多重采样的实验实现）；g1455 无需平台通道、按内容变化才捕获、在 Android Vulkan / GLES 与 Skia 上均有支持，故最终采用。本项目界面布局与交互思路参考 MeiloX，未复制其源码、字体或美术资源；自绘图标使用 Flutter Canvas 重新绘制。

## 七、免责声明

本项目为个人学习 Flutter 与前端界面设计的练习作品，界面风格参考 Apple Music，音乐数据、账号体系与版权均归网易云音乐及相关权利人所有。请勿用于商业用途或大规模抓取，支持正版音乐。
