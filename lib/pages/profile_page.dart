import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../api/netease_client.dart';
import '../app_scope.dart';
import '../audio/listen_store.dart';
import '../models.dart';
import '../player/player_controller.dart';
import '../theme.dart';
import '../widgets/common.dart';
import '../widgets/meilox_ui.dart';
import '../widgets/mini_player.dart';
import 'login_sheet.dart';

/// 个人资料页：个人信息、关注 / 粉丝、账号等级、听歌时长（网易云总收听时长）、
/// 听歌排行（网易云）与历史听歌记录（本应用内记录）。
class ProfilePage extends StatefulWidget {
  const ProfilePage({super.key});

  @override
  State<ProfilePage> createState() => _ProfilePageState();
}

class _ProfilePageState extends State<ProfilePage> {
  final ScrollController _scroll = ScrollController();

  NetEaseClient? _api;
  int _uid = -1;

  UserDetail? _detail;
  bool _detailLoading = false;
  String? _detailError;

  /// 网易云总收听时长（秒）；null 表示未获取到数据。
  int? _listenSeconds;
  bool _listenLoading = false;
  String? _listenError;
  int _listenReq = 0;

  /// 听歌排行类型：1 = 最近一周，0 = 所有时间。
  int _recordType = 1;
  List<UserRecordItem> _records = const [];
  bool _recordLoading = false;
  String? _recordError;
  int _recordReq = 0;

  @override
  void dispose() {
    _scroll.dispose();
    _api?.removeListener(_onApiChanged);
    super.dispose();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final api = AppScope.of(context).api;
    if (!identical(api, _api)) {
      _api?.removeListener(_onApiChanged);
      _api = api..addListener(_onApiChanged);
      _uid = -1;
      _sync();
    }
  }

  void _onApiChanged() {
    if (mounted) _sync();
  }

  void _sync() {
    final api = _api;
    if (api == null || !mounted) return;
    final uid = api.isLoggedIn ? (api.profile?.userId ?? 0) : 0;
    if (uid == _uid) {
      setState(() {});
      return;
    }
    _uid = uid;
    if (uid == 0) {
      setState(() {
        _detail = null;
        _detailError = null;
        _detailLoading = false;
        _listenSeconds = null;
        _listenError = null;
        _listenLoading = false;
        _records = const [];
        _recordError = null;
        _recordLoading = false;
      });
      return;
    }
    _detail = null;
    _detailError = null;
    _listenSeconds = null;
    _listenError = null;
    _records = const [];
    _recordError = null;
    unawaited(_loadAll());
  }

  Future<void> _loadAll({bool force = false}) async {
    final api = _api;
    final uid = _uid;
    if (api == null || uid <= 0) return;
    if (force) api.invalidateUserCaches(uid);
    await Future.wait([
      _loadDetail(uid),
      _loadListenTotal(uid),
      _loadRecords(uid),
    ]);
  }

  /// 读取网易云「总收听时长」（`/api/content/activity/listen/data/total`）。
  Future<void> _loadListenTotal(int uid) async {
    final api = _api;
    if (api == null) return;
    final req = ++_listenReq;
    setState(() {
      _listenLoading = true;
      _listenError = null;
    });
    try {
      final sec = await api.listenTotalSeconds();
      if (!mounted || req != _listenReq || _uid != uid) return;
      setState(() {
        _listenSeconds = sec;
        _listenLoading = false;
      });
    } catch (e) {
      if (!mounted || req != _listenReq || _uid != uid) return;
      setState(() {
        _listenSeconds = null;
        _listenLoading = false;
        _listenError = e is ApiException ? e.message : '获取听歌时长失败';
      });
    }
  }

  Future<void> _loadDetail(int uid) async {
    final api = _api;
    if (api == null) return;
    setState(() {
      _detailLoading = true;
      _detailError = null;
    });
    try {
      final d = await api.userDetail(uid);
      if (!mounted || _uid != uid) return;
      setState(() {
        _detail = d;
        _detailLoading = false;
      });
    } catch (e) {
      if (!mounted || _uid != uid) return;
      setState(() {
        _detailLoading = false;
        _detailError = e is ApiException ? e.message : '获取个人资料失败';
      });
    }
  }

  Future<void> _loadRecords(int uid) async {
    final api = _api;
    if (api == null) return;
    final type = _recordType;
    final req = ++_recordReq;
    setState(() {
      _recordLoading = true;
      _recordError = null;
    });
    try {
      final list = await api.userRecord(uid, type: type);
      if (!mounted || req != _recordReq || _uid != uid) return;
      setState(() {
        _records = list;
        _recordLoading = false;
      });
    } catch (e) {
      if (!mounted || req != _recordReq || _uid != uid) return;
      setState(() {
        _recordLoading = false;
        _recordError = e is ApiException ? e.message : '获取听歌排行失败';
      });
    }
  }

  void _setRecordType(int type) {
    if (type == _recordType) return;
    setState(() {
      _recordType = type;
      _records = const [];
    });
    final uid = _uid;
    if (uid > 0) unawaited(_loadRecords(uid));
  }

  Future<void> _refresh() async {
    final uid = _uid;
    if (uid <= 0) return;
    await _loadAll(force: true);
  }

  Future<void> _openLogin() async {
    final ok = await showLoginSheet(context);
    if (ok == true && mounted) showToast(context, '登录成功');
  }

  void _copyId(int uid) {
    Clipboard.setData(ClipboardData(text: '$uid'));
    showToast(context, '已复制用户 ID：$uid');
  }

  @override
  Widget build(BuildContext context) {
    watchAppTheme(context);
    final scope = AppScope.of(context);
    final api = scope.api;
    final listen = scope.listenStore;
    return Scaffold(
      backgroundColor: mGrouped,
      extendBody: true,
      bottomNavigationBar: const MiniPlayer(safeBottom: true),
      // 监听本地历史记录：播放歌曲时写入的记录实时刷新。
      body: ListenableBuilder(
        listenable: listen,
        builder: (context, _) => RefreshIndicator(
          color: mAccent,
          backgroundColor: mBg,
          onRefresh: _refresh,
          child: CustomScrollView(
            controller: _scroll,
            physics: const AlwaysScrollableScrollPhysics(
              parent: BouncingScrollPhysics(),
            ),
            slivers: [
              MeiloXSliverHeader(
                title: '个人资料',
                controller: _scroll,
                showBack: true,
                background: mGrouped,
                expandedHeight: 110,
              ),
              ..._slivers(api, listen, scope.player),
              SliverToBoxAdapter(
                child: SizedBox(height: 110 + MeiloX.bottomInset(context)),
              ),
            ],
          ),
        ),
      ),
    );
  }

  List<Widget> _slivers(
    NetEaseClient api,
    ListenStore listen,
    PlayerController player,
  ) {
    if (!api.isLoggedIn || api.profile == null) {
      return [
        SliverFillRemaining(
          hasScrollBody: false,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(24, 20, 24, 90),
            child: Center(
              child: MeiloXEmpty(
                icon: Icons.person_rounded,
                title: '登录后查看个人资料',
                desc: '登录网易云音乐账号后，可以查看关注粉丝、听歌排行等信息',
                action: AppButton(
                  label: '登录 / 注册',
                  icon: Icons.language_rounded,
                  onTap: _openLogin,
                ),
              ),
            ),
          ),
        ),
      ];
    }
    final d = _detail;
    final Widget body;
    if (d == null) {
      if (_detailLoading) {
        body = const Padding(
          padding: EdgeInsets.symmetric(vertical: 60),
          child: MeiloXLoading(label: '正在加载个人资料…'),
        );
      } else {
        body = Padding(
          padding: const EdgeInsets.symmetric(vertical: 36),
          child: MeiloXEmpty(
            icon: Icons.person_off_rounded,
            title: '个人资料加载失败',
            desc: _detailError,
            action: AppButton(
              label: '重试',
              icon: Icons.refresh_rounded,
              onTap: () => _loadAll(force: true),
            ),
          ),
        );
      }
      return [_box(body)];
    }
    return [
      _box(_sectionLabel('个人信息')),
      _box(_heroCard(d)),
      _box(_infoCard(d)),
      _box(_sectionLabel('听歌时长')),
      _box(_listenDurationCard()),
      _box(_sectionLabel('听歌排行')),
      _box(_rankCard(player)),
      _box(_sectionLabel('历史听歌记录')),
      _box(_historyCard(listen, player)),
    ];
  }

  /// 把每个区块包在居中、限宽 760 的容器里（与设置页一致的阅读宽度）。
  Widget _box(Widget child) => SliverToBoxAdapter(
    child: Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 760),
        child: child,
      ),
    ),
  );

  Widget _sectionLabel(String s) => Padding(
    padding: const EdgeInsets.fromLTRB(20, 20, 20, 8),
    child: Text(
      s,
      style: TextStyle(
        fontSize: 13,
        fontWeight: FontWeight.w600,
        color: mText2,
        letterSpacing: 0.3,
      ),
    ),
  );

  Widget _card({required Widget child}) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 16),
    child: DecoratedBox(
      decoration: BoxDecoration(
        color: mCard,
        borderRadius: BorderRadius.circular(16),
      ),
      child: child,
    ),
  );

  /* ============================ 个人信息 ============================ */

  Widget _heroCard(UserDetail d) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: Container(
        padding: const EdgeInsets.fromLTRB(18, 18, 18, 14),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(20),
          gradient: const LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [Color(0xFFFC4A3B), Color(0xFFD92D22)],
          ),
          boxShadow: [
            BoxShadow(
              color: const Color(0xFFD92D22).withValues(alpha: 0.22),
              blurRadius: 18,
              offset: const Offset(0, 8),
              spreadRadius: -6,
            ),
          ],
        ),
        child: Column(
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                Container(
                  padding: const EdgeInsets.all(2),
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: Colors.white.withValues(alpha: 0.35),
                  ),
                  child: ClipOval(
                    child: NetImage(
                      url: d.avatarUrl,
                      width: 62,
                      height: 62,
                      requestSize: 240,
                      placeholderIconSize: 26,
                    ),
                  ),
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Flexible(
                            child: Text(
                              d.nickname.isEmpty ? '网易云用户' : d.nickname,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontSize: 20,
                                fontWeight: FontWeight.w700,
                                color: Colors.white,
                                height: 1.2,
                              ),
                            ),
                          ),
                          if (d.level > 0) ...[
                            const SizedBox(width: 8),
                            _heroBadge('Lv.${d.level}'),
                          ],
                          if (d.isVip) ...[
                            const SizedBox(width: 6),
                            _heroBadge('VIP'),
                          ],
                        ],
                      ),
                      const SizedBox(height: 5),
                      Text(
                        d.signature.isEmpty ? '这个人很懒，什么都没留下' : d.signature,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 12.5,
                          color: Colors.white.withValues(alpha: 0.9),
                          height: 1.4,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 14),
            Container(
              height: 0.6,
              color: Colors.white.withValues(alpha: 0.25),
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                _heroStat('关注', '${d.follows}'),
                _heroStat('粉丝', '${d.followeds}'),
                _heroStat('歌单', '${d.playlistCount}'),
                _heroStat('动态', '${d.eventCount}'),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _heroBadge(String text) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
    decoration: BoxDecoration(
      color: Colors.white.withValues(alpha: 0.24),
      borderRadius: BorderRadius.circular(999),
    ),
    child: Text(
      text,
      style: const TextStyle(
        fontSize: 10.5,
        fontWeight: FontWeight.w700,
        color: Colors.white,
        height: 1.2,
      ),
    ),
  );

  Widget _heroStat(String label, String value) => Expanded(
    child: Column(
      children: [
        Text(
          value,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(
            fontSize: 17,
            fontWeight: FontWeight.w700,
            color: Colors.white,
            height: 1.2,
            fontFeatures: [FontFeature.tabularFigures()],
          ),
        ),
        const SizedBox(height: 2),
        Text(
          label,
          style: TextStyle(
            fontSize: 11.5,
            color: Colors.white.withValues(alpha: 0.82),
            height: 1.2,
          ),
        ),
      ],
    ),
  );

  Widget _infoCard(UserDetail d) {
    final joined = d.joinedDays;
    return _card(
      child: Column(
        children: [
          _InfoTile(
            icon: Icons.badge_outlined,
            label: '网易云音乐 ID',
            value: '${d.userId}',
            trailingIcon: Icons.copy_rounded,
            onTap: () => _copyId(d.userId),
          ),
          const _InsetDivider(),
          _InfoTile(
            icon: Icons.headphones_rounded,
            label: '网易云累计听歌',
            value: d.listenSongs > 0 ? '${fmtCount(d.listenSongs)} 首' : '未公开',
          ),
          const _InsetDivider(),
          _InfoTile(
            icon: Icons.cake_outlined,
            label: '加入网易云',
            value: joined > 0 ? '$joined 天' : '—',
          ),
          const _InsetDivider(),
          _InfoTile(
            icon: Icons.workspace_premium_outlined,
            label: '会员状态',
            value: d.isVip ? '黑胶会员' : '普通用户',
          ),
        ],
      ),
    );
  }

  /* ============================ 听歌时长 ============================ */

  /// 听歌时长来自网易云「总收听时长」接口（`/api/content/activity/listen/data/total`）。
  Widget _listenDurationCard() {
    final seconds = _listenSeconds;
    final Widget content;
    if (_listenLoading && seconds == null) {
      content = Padding(
        padding: const EdgeInsets.symmetric(vertical: 14),
        child: Row(
          children: [
            SizedBox(
              width: 18,
              height: 18,
              child: CircularProgressIndicator(strokeWidth: 2, color: mAccent),
            ),
            const SizedBox(width: 10),
            Text(
              '正在获取听歌时长…',
              style: TextStyle(fontSize: 13, color: mText2),
            ),
          ],
        ),
      );
    } else if (_listenError != null && seconds == null) {
      content = Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '暂时无法获取听歌时长',
                  style: TextStyle(
                    fontSize: 14.5,
                    fontWeight: FontWeight.w600,
                    color: mText,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  _listenError!,
                  style: TextStyle(fontSize: 12, color: mText2, height: 1.4),
                ),
              ],
            ),
          ),
          TextButton(
            onPressed: () {
              final uid = _uid;
              if (uid > 0) unawaited(_loadListenTotal(uid));
            },
            child: Text(
              '重试',
              style: TextStyle(color: mAccent, fontWeight: FontWeight.w600),
            ),
          ),
        ],
      );
    } else if (seconds == null) {
      content = Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '暂未获取到听歌时长',
            style: TextStyle(
              fontSize: 14.5,
              fontWeight: FontWeight.w600,
              color: mText,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            '网易云未返回该账号的总收听时长（可能需要黑胶会员或未公开该数据）',
            style: TextStyle(fontSize: 12, color: mText2, height: 1.4),
          ),
        ],
      );
    } else {
      content = Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('累计听歌时长', style: TextStyle(fontSize: 12.5, color: mText2)),
          const SizedBox(height: 5),
          Text(
            _formatDurationLong(seconds),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 25,
              fontWeight: FontWeight.w800,
              letterSpacing: -0.5,
              color: mText,
              height: 1.15,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
          const SizedBox(height: 5),
          Text(
            '数据来自网易云音乐账号统计，可能不含其他客户端的部分播放',
            style: TextStyle(fontSize: 11.5, color: mText3),
          ),
        ],
      );
    }
    return _card(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 16),
        child: content,
      ),
    );
  }

  /* ============================ 听歌排行 ============================ */

  Widget _rankCard(PlayerController player) {
    final songs = _records.map((e) => e.song).toList(growable: false);
    final top = _records.take(10).toList(growable: false);
    return _card(
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
            child: Row(
              children: [
                _TogglePill(
                  label: '最近一周',
                  selected: _recordType == 1,
                  onTap: () => _setRecordType(1),
                ),
                const SizedBox(width: 8),
                _TogglePill(
                  label: '所有时间',
                  selected: _recordType == 0,
                  onTap: () => _setRecordType(0),
                ),
                const Spacer(),
                if (_records.isNotEmpty)
                  Text(
                    '${_records.length} 首',
                    style: TextStyle(fontSize: 12, color: mText3),
                  ),
              ],
            ),
          ),
          if (_recordLoading && top.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 26),
              child: SizedBox(
                width: 22,
                height: 22,
                child: CircularProgressIndicator(strokeWidth: 2, color: mAccent),
              ),
            )
          else if (_recordError != null && top.isEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 18),
              child: Column(
                children: [
                  Text(
                    _recordError!,
                    textAlign: TextAlign.center,
                    style: TextStyle(fontSize: 12.5, color: mText2, height: 1.4),
                  ),
                  const SizedBox(height: 6),
                  TextButton(
                    onPressed: () {
                      final uid = _uid;
                      if (uid > 0) unawaited(_loadRecords(uid));
                    },
                    child: Text(
                      '重新加载',
                      style: TextStyle(
                        color: mAccent,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ],
              ),
            )
          else if (top.isEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 20),
              child: Text(
                '暂无听歌排行数据\n可在网易云音乐「隐私设置」中开启公开听歌排行',
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 12.5, color: mText2, height: 1.5),
              ),
            )
          else
            Column(
              children: [
                for (var i = 0; i < top.length; i++)
                  _RankTile(
                    rank: i + 1,
                    item: top[i],
                    player: player,
                    onTap: () => player.playQueue(songs, start: i),
                  ),
              ],
            ),
          const SizedBox(height: 4),
        ],
      ),
    );
  }

  /* ============================ 历史听歌记录 ============================ */

  Widget _historyCard(ListenStore listen, PlayerController player) {
    final history = listen.history;
    final preview = history.take(6).toList(growable: false);
    final songs = history.map((r) => r.toSong()).toList(growable: false);
    return _card(
      child: Column(
        children: [
          if (history.isEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 20),
              child: Text(
                '还没有听歌记录，播放一首歌后就会显示在这里',
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 12.5, color: mText2, height: 1.5),
              ),
            )
          else ...[
            for (var i = 0; i < preview.length; i++)
              _HistoryTile(
                record: preview[i],
                player: player,
                onTap: () => player.playQueue(songs, start: i),
              ),
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 2, 14, 6),
              child: Row(
                children: [
                  Text(
                    '共 ${listen.historyCount} 条记录',
                    style: TextStyle(fontSize: 12, color: mText3),
                  ),
                  const Spacer(),
                  TextButton(
                    onPressed: () => Navigator.of(context).push(
                      MaterialPageRoute(
                        builder: (_) => const ListenHistoryPage(),
                      ),
                    ),
                    style: TextButton.styleFrom(
                      foregroundColor: mAccent,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 4,
                      ),
                      minimumSize: Size.zero,
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    ),
                    child: const Text(
                      '查看全部',
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/* ============================ 复用子组件 ============================ */

class _InsetDivider extends StatelessWidget {
  const _InsetDivider();

  @override
  Widget build(BuildContext context) {
    watchAppTheme(context);
    return Padding(
      padding: const EdgeInsets.only(left: 52),
      child: Container(height: 0.5, color: mSeparator),
    );
  }
}

class _InfoTile extends StatelessWidget {
  const _InfoTile({
    required this.icon,
    required this.label,
    required this.value,
    this.onTap,
    this.trailingIcon,
  });

  final IconData icon;
  final String label;
  final String value;
  final VoidCallback? onTap;
  final IconData? trailingIcon;

  @override
  Widget build(BuildContext context) {
    watchAppTheme(context);
    final row = Padding(
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
      child: Row(
        children: [
          Icon(icon, size: 20, color: mText2),
          const SizedBox(width: 14),
          Expanded(
            child: Text(
              label,
              style: TextStyle(fontSize: 14.5, color: mText),
            ),
          ),
          Flexible(
            child: Text(
              value,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              textAlign: TextAlign.right,
              style: TextStyle(
                fontSize: 14,
                color: mText2,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          ),
          if (trailingIcon != null) ...[
            const SizedBox(width: 4),
            Icon(trailingIcon, size: 15, color: mText3),
          ],
        ],
      ),
    );
    if (onTap == null) return row;
    return InkWell(onTap: onTap, child: row);
  }
}

class _TogglePill extends StatelessWidget {
  const _TogglePill({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    watchAppTheme(context);
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 160),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        decoration: BoxDecoration(
          color: selected ? mAccent : mFill,
          borderRadius: BorderRadius.circular(999),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 12.5,
            fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
            color: selected ? Colors.white : mText2,
          ),
        ),
      ),
    );
  }
}

class _RankTile extends StatelessWidget {
  const _RankTile({
    required this.rank,
    required this.item,
    required this.player,
    required this.onTap,
  });

  final int rank;
  final UserRecordItem item;
  final PlayerController player;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    watchAppTheme(context);
    final song = item.song;
    return ValueListenableBuilder<Song?>(
      valueListenable: player.currentListenable,
      builder: (context, cur, _) {
        final isCurrent = cur?.id == song.id;
        return InkWell(
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(14, 7, 16, 7),
            child: Row(
              children: [
                SizedBox(
                  width: 24,
                  child: Text(
                    '$rank',
                    style: TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w700,
                      color: rank <= 3 ? mAccent : mText3,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                ),
                const SizedBox(width: 4),
                NetImage(
                  url: song.cover,
                  width: 42,
                  height: 42,
                  radius: 6,
                  requestSize: 120,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        song.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 14.5,
                          fontWeight: FontWeight.w500,
                          color: isCurrent ? mAccent : mText,
                          height: 1.25,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        song.artistsText,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 12.5,
                          color: mText2,
                          height: 1.25,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                Text(
                  '${item.playCount} 次',
                  style: TextStyle(
                    fontSize: 12,
                    color: mText3,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

class _HistoryTile extends StatelessWidget {
  const _HistoryTile({
    required this.record,
    required this.player,
    required this.onTap,
  });

  final ListenRecord record;
  final PlayerController player;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    watchAppTheme(context);
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 6, 16, 6),
        child: Row(
          children: [
            record.cover.isNotEmpty
                ? NetImage(
                    url: record.cover,
                    width: 40,
                    height: 40,
                    radius: 6,
                    requestSize: 100,
                  )
                : Container(
                    width: 40,
                    height: 40,
                    decoration: BoxDecoration(
                      color: mFill,
                      borderRadius: BorderRadius.circular(6),
                    ),
                    alignment: Alignment.center,
                    child: Icon(
                      Icons.music_note_rounded,
                      size: 20,
                      color: mText2,
                    ),
                  ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    record.name.isEmpty ? '未知歌曲' : record.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w500,
                      color: mText,
                      height: 1.25,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    record.artists.isEmpty ? '未知歌手' : record.artists,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 12,
                      color: mText2,
                      height: 1.25,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            Text(
              fmtRelativeTime(record.playedAt),
              style: TextStyle(fontSize: 11.5, color: mText3),
            ),
          ],
        ),
      ),
    );
  }
}

/* ============================ 时间 / 时长格式化 ============================ */

/// 「2 小时 15 分钟」「15 分钟」「45 秒」。
String _formatDurationLong(int seconds) {
  if (seconds <= 0) return '0 分钟';
  final h = seconds ~/ 3600;
  final m = (seconds % 3600) ~/ 60;
  if (h > 0) {
    return m > 0 ? '$h 小时 $m 分钟' : '$h 小时';
  }
  if (m > 0) return '$m 分钟';
  return '$seconds 秒';
}

/// 历史记录的相对时间：刚刚 / N 分钟前 / 今天 HH:mm / 昨天 HH:mm / 日期。
String fmtRelativeTime(DateTime t) {
  final now = DateTime.now();
  final today = DateTime(now.year, now.month, now.day);
  final day = DateTime(t.year, t.month, t.day);
  String two(int v) => v.toString().padLeft(2, '0');
  final hm = '${two(t.hour)}:${two(t.minute)}';
  final diff = now.difference(t);
  if (diff.inSeconds < 60 && diff.inSeconds >= 0) return '刚刚';
  if (day == today) {
    return diff.inMinutes < 60 ? '${diff.inMinutes} 分钟前' : '今天 $hm';
  }
  final yest = today.subtract(const Duration(days: 1));
  if (day == yest) return '昨天 $hm';
  if (t.year == now.year) return '${t.month}月${t.day}日 $hm';
  return '${t.year}年${t.month}月${t.day}日';
}

/* ============================ 全部历史听歌记录 ============================ */

/// 全部历史听歌记录页（按天分组）。
class ListenHistoryPage extends StatelessWidget {
  const ListenHistoryPage({super.key});

  Future<void> _confirmClear(BuildContext context, ListenStore listen) async {
    final sure = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('清空听歌记录'),
        content: const Text('将清空本机记录的历史听歌记录列表，此操作不可恢复。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: Text(
              '取消',
              style: TextStyle(color: mText2, fontWeight: FontWeight.w500),
            ),
          ),
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: Text(
              '清空',
              style: TextStyle(color: mAccent, fontWeight: FontWeight.w600),
            ),
          ),
        ],
      ),
    );
    if (sure != true) return;
    await listen.clearHistory();
    if (context.mounted) showToast(context, '已清空听歌记录');
  }

  @override
  Widget build(BuildContext context) {
    watchAppTheme(context);
    final scope = AppScope.of(context);
    final listen = scope.listenStore;
    final player = scope.player;
    return Scaffold(
      backgroundColor: mGrouped,
      extendBody: true,
      bottomNavigationBar: const MiniPlayer(safeBottom: true),
      body: ListenableBuilder(
        listenable: listen,
        builder: (context, _) {
          final history = listen.history;
          final songs = history.map((r) => r.toSong()).toList(growable: false);
          return CustomScrollView(
            physics: const AlwaysScrollableScrollPhysics(
              parent: BouncingScrollPhysics(),
            ),
            slivers: [
              MeiloXSliverHeader(
                title: '历史听歌记录',
                showBack: true,
                background: mGrouped,
                expandedHeight: 110,
                actions: [
                  if (history.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(right: 6),
                      child: TextButton(
                        onPressed: () => _confirmClear(context, listen),
                        style: TextButton.styleFrom(
                          foregroundColor: mAccent,
                          padding: const EdgeInsets.symmetric(horizontal: 8),
                          minimumSize: Size.zero,
                          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        ),
                        child: const Text(
                          '清空',
                          style: TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ),
                ],
              ),
              if (history.isEmpty)
                const SliverFillRemaining(
                  hasScrollBody: false,
                  child: MeiloXEmpty(
                    icon: Icons.history_rounded,
                    title: '暂无听歌记录',
                    desc: '播放歌曲后会自动记录在这里',
                  ),
                )
              else
                SliverList.builder(
                  itemCount: history.length,
                  itemBuilder: (_, i) {
                    final r = history[i];
                    final prev = i == 0 ? null : history[i - 1];
                    final newDay =
                        prev == null ||
                        ListenStore.dayKey(prev.playedAt) !=
                            ListenStore.dayKey(r.playedAt);
                    final tile = _HistoryTile(
                      record: r,
                      player: player,
                      onTap: () => player.playQueue(songs, start: i),
                    );
                    if (!newDay) {
                      return Center(
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 760),
                          child: tile,
                        ),
                      );
                    }
                    return Center(
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 760),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Padding(
                              padding: const EdgeInsets.fromLTRB(20, 16, 20, 4),
                              child: Text(
                                fmtDayHeader(r.playedAt),
                                style: TextStyle(
                                  fontSize: 12.5,
                                  fontWeight: FontWeight.w600,
                                  color: mText2,
                                  letterSpacing: 0.2,
                                ),
                              ),
                            ),
                            tile,
                          ],
                        ),
                      ),
                    );
                  },
                ),
              SliverToBoxAdapter(
                child: SizedBox(height: 110 + MeiloX.bottomInset(context)),
              ),
            ],
          );
        },
      ),
    );
  }
}

/// 历史记录按天分组的标题：「今天」「昨天」「12月31日 星期四」。
String fmtDayHeader(DateTime t) {
  final now = DateTime.now();
  final today = DateTime(now.year, now.month, now.day);
  final day = DateTime(t.year, t.month, t.day);
  if (day == today) return '今天';
  if (day == today.subtract(const Duration(days: 1))) return '昨天';
  const weekdays = ['一', '二', '三', '四', '五', '六', '日'];
  final wd = weekdays[(t.weekday - 1).clamp(0, 6)];
  if (t.year == now.year) return '${t.month}月${t.day}日 星期$wd';
  return '${t.year}年${t.month}月${t.day}日 星期$wd';
}
