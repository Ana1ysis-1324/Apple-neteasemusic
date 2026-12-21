import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../app_scope.dart';
import '../models.dart';
import '../theme.dart';
import '../widgets/common.dart';
import '../widgets/meilox_ui.dart';
import '../widgets/mini_player.dart';
import 'playlist_page.dart';

/// MeiloX 风格浅色搜索页。
class SearchPage extends StatefulWidget {
  const SearchPage({super.key});

  @override
  State<SearchPage> createState() => _SearchPageState();
}

class _SearchPageState extends State<SearchPage> {
  final TextEditingController _controller = TextEditingController();
  final FocusNode _focus = FocusNode();

  String _q = '';
  int _tab = 0;

  List<Song> _songs = [];
  int _count = 0;
  bool _loadingSongs = false;
  String? _errorSongs;

  List<Playlist> _playlists = [];
  bool _loadingP = false;
  bool _pLoaded = false;
  String? _errorP;

  List<String> _history = [];
  int _seq = 0;

  @override
  void initState() {
    super.initState();
    _focus.addListener(_onFocusChanged);
    _loadHistory();
  }

  @override
  void dispose() {
    _focus.removeListener(_onFocusChanged);
    _focus.dispose();
    _controller.dispose();
    super.dispose();
  }

  void _onFocusChanged() {
    if (mounted) setState(() {});
  }

  /* ---------------- 搜索历史 ---------------- */

  Future<void> _loadHistory() async {
    final p = await SharedPreferences.getInstance();
    final h = p.getStringList('search_history') ?? const <String>[];
    if (mounted) setState(() => _history = List<String>.of(h));
  }

  Future<void> _saveHistory(String q) async {
    final p = await SharedPreferences.getInstance();
    final h = p.getStringList('search_history') ?? <String>[];
    h.remove(q);
    h.insert(0, q);
    final l = h.take(12).toList();
    await p.setStringList('search_history', l);
    if (mounted) setState(() => _history = l);
  }

  Future<void> _clearHistory() async {
    final p = await SharedPreferences.getInstance();
    await p.remove('search_history');
    if (mounted) setState(() => _history = []);
  }

  /* ---------------- 搜索逻辑 ---------------- */

  void _resetState() {
    _songs = [];
    _playlists = [];
    _count = 0;
    _pLoaded = false;
    _loadingSongs = false;
    _loadingP = false;
    _errorSongs = null;
    _errorP = null;
  }

  Future<void> _runSearch(String raw) async {
    final q = raw.trim();
    if (q.isEmpty) return;
    _focus.unfocus();
    _controller.text = q;
    _controller.selection = TextSelection.collapsed(offset: q.length);
    final api = AppScope.of(context).api;
    final seq = ++_seq;
    setState(() {
      _q = q;
      _tab = 0;
      _resetState();
      _loadingSongs = true;
    });
    _saveHistory(q);
    try {
      final r = await api.searchSongs(q, limit: 30);
      if (!mounted || seq != _seq) return;
      setState(() {
        _songs = r.songs;
        _count = r.count;
        _loadingSongs = false;
      });
    } catch (e) {
      if (!mounted || seq != _seq) return;
      setState(() {
        _loadingSongs = false;
        _errorSongs = e is ApiException ? e.message : '搜索失败，请稍后重试';
      });
    }
  }

  void _switchTab(int t) {
    if (_tab == t) return;
    setState(() => _tab = t);
    if (t == 1 && !_pLoaded && !_loadingP) _loadPlaylists();
  }

  Future<void> _loadPlaylists() async {
    final q = _q;
    if (q.isEmpty) return;
    final api = AppScope.of(context).api;
    final seq = _seq;
    setState(() {
      _loadingP = true;
      _errorP = null;
    });
    try {
      final r = await api.searchPlaylists(q, limit: 12);
      if (!mounted || seq != _seq) return;
      setState(() {
        _playlists = r.playlists;
        _pLoaded = true;
        _loadingP = false;
      });
    } catch (e) {
      if (!mounted || seq != _seq) return;
      setState(() {
        _loadingP = false;
        _errorP = e is ApiException ? e.message : '歌单搜索失败，请稍后重试';
      });
    }
  }

  void _clear() {
    _controller.clear();
    _seq++;
    setState(() {
      _q = '';
      _resetState();
    });
    _focus.requestFocus();
  }

  void _cancel() {
    _controller.clear();
    _seq++;
    _focus.unfocus();
    setState(() {
      _q = '';
      _resetState();
    });
  }

  /* ---------------- UI ---------------- */

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: mBg,
      extendBody: true,
      bottomNavigationBar: const MiniPlayer(safeBottom: true),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 980),
          child: SafeArea(
            bottom: false,
            child: Column(
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(4, 8, 10, 6),
                  child: Row(
                    children: [
                      IconButton(
                        onPressed: () => Navigator.of(context).maybePop(),
                        icon: const Icon(
                          Icons.arrow_back_ios_new_rounded,
                          size: 20,
                          color: mText,
                        ),
                        constraints: const BoxConstraints(
                          minWidth: 42,
                          minHeight: 42,
                        ),
                        padding: EdgeInsets.zero,
                      ),
                      Expanded(
                        child: Container(
                          height: 42,
                          decoration: BoxDecoration(
                            color: mFill,
                            borderRadius: BorderRadius.circular(13),
                          ),
                          child: Row(
                            children: [
                              const SizedBox(width: 10),
                              const Icon(
                                Icons.search_rounded,
                                size: 20,
                                color: mText2,
                              ),
                              const SizedBox(width: 6),
                              Expanded(
                                child: TextField(
                                  controller: _controller,
                                  focusNode: _focus,
                                  textInputAction: TextInputAction.search,
                                  onSubmitted: _runSearch,
                                  style: const TextStyle(
                                    fontSize: 15.5,
                                    color: mText,
                                  ),
                                  decoration: const InputDecoration(
                                    isCollapsed: true,
                                    border: InputBorder.none,
                                    hintText: '歌曲、歌手、歌单',
                                    hintStyle: TextStyle(
                                      color: mText2,
                                      fontSize: 15.5,
                                    ),
                                  ),
                                ),
                              ),
                              ValueListenableBuilder<TextEditingValue>(
                                valueListenable: _controller,
                                builder: (context, value, _) {
                                  if (value.text.isEmpty)
                                    return const SizedBox(width: 8);
                                  return GestureDetector(
                                    behavior: HitTestBehavior.opaque,
                                    onTap: _clear,
                                    child: const Padding(
                                      padding: EdgeInsets.symmetric(
                                        horizontal: 8,
                                      ),
                                      child: Icon(
                                        Icons.cancel_rounded,
                                        size: 18,
                                        color: mText2,
                                      ),
                                    ),
                                  );
                                },
                              ),
                            ],
                          ),
                        ),
                      ),
                      if (_focus.hasFocus || _q.isNotEmpty)
                        GestureDetector(
                          behavior: HitTestBehavior.opaque,
                          onTap: _cancel,
                          child: const Padding(
                            padding: EdgeInsets.only(
                              left: 8,
                              right: 4,
                              top: 8,
                              bottom: 8,
                            ),
                            child: Text(
                              '取消',
                              style: TextStyle(
                                color: mText,
                                fontSize: 15,
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
                Expanded(child: _body(context)),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _body(BuildContext context) {
    if (_q.isEmpty) return _historyView(context);
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 6, 16, 8),
          child: Row(children: [_segmented()]),
        ),
        Expanded(
          child: _tab == 0 ? _songsView(context) : _playlistsView(context),
        ),
      ],
    );
  }

  Widget _segmented() {
    return Container(
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(
        color: mFill,
        borderRadius: BorderRadius.circular(18),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          _pill('歌曲${_count > 0 ? '  $_count' : ''}', 0),
          _pill('歌单', 1),
        ],
      ),
    );
  }

  Widget _pill(String label, int tab) {
    final active = _tab == tab;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () => _switchTab(tab),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 200),
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 7),
        decoration: BoxDecoration(
          color: active ? mBg : Colors.transparent,
          borderRadius: BorderRadius.circular(15),
          boxShadow: active
              ? [
                  BoxShadow(
                    color: Colors.black.withValues(alpha: 0.08),
                    blurRadius: 6,
                    offset: const Offset(0, 1),
                  ),
                ]
              : null,
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 13.5,
            fontWeight: active ? FontWeight.w600 : FontWeight.w500,
            color: active ? mText : mText2,
          ),
        ),
      ),
    );
  }

  Widget _historyView(BuildContext context) {
    if (_history.isEmpty) {
      return const MeiloXEmpty(
        icon: Icons.search_rounded,
        title: '搜索音乐',
        desc: '输入歌曲、歌手或歌单名称',
      );
    }
    final tail = 24 + MediaQuery.paddingOf(context).bottom + 66;
    return ListView(
      padding: EdgeInsets.fromLTRB(16, 12, 16, tail),
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      children: [
        Row(
          children: [
            const Expanded(
              child: Text(
                '搜索历史',
                style: TextStyle(
                  fontSize: 18,
                  fontWeight: FontWeight.w700,
                  color: mText,
                ),
              ),
            ),
            GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: _clearHistory,
              child: const Padding(
                padding: EdgeInsets.symmetric(horizontal: 4, vertical: 6),
                child: Text(
                  '清除',
                  style: TextStyle(fontSize: 13.5, color: mText2),
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 10),
        Wrap(
          spacing: 8,
          runSpacing: 10,
          children: _history
              .map(
                (h) => GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: () => _runSearch(h),
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 8,
                    ),
                    decoration: BoxDecoration(
                      color: mFill,
                      borderRadius: BorderRadius.circular(18),
                    ),
                    child: Text(
                      h,
                      style: const TextStyle(fontSize: 13.5, color: mText),
                    ),
                  ),
                ),
              )
              .toList(),
        ),
      ],
    );
  }

  Widget _songsView(BuildContext context) {
    if (_loadingSongs) return const MeiloXLoading(label: '正在搜索…');
    if (_errorSongs != null) {
      return MeiloXEmpty(
        icon: Icons.cloud_off_rounded,
        title: '搜索暂时受限',
        desc: _errorSongs,
        action: AppButton(
          label: '重试',
          icon: Icons.refresh_rounded,
          onTap: () => _runSearch(_q),
        ),
      );
    }
    if (_songs.isEmpty) {
      return const MeiloXEmpty(
        icon: Icons.search_off_rounded,
        title: '没有找到相关歌曲',
        desc: '换个关键词再试试',
      );
    }
    final player = AppScope.of(context).player;
    return ValueListenableBuilder<Song?>(
      valueListenable: player.currentListenable,
      builder: (context, song, _) {
        final curId = song?.id;
        return ListView.builder(
          padding: EdgeInsets.only(
            bottom: 24 + MediaQuery.paddingOf(context).bottom + 66,
          ),
          keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
          itemCount: _songs.length,
          itemBuilder: (_, i) => SongTile(
            song: _songs[i],
            isCurrent: _songs[i].id == curId,
            onTap: () => player.playQueue(_songs, start: i),
          ),
        );
      },
    );
  }

  Widget _playlistsView(BuildContext context) {
    if (_loadingP) return const MeiloXLoading(label: '正在搜索歌单…');
    if (_errorP != null) {
      return MeiloXEmpty(
        icon: Icons.cloud_off_rounded,
        title: '歌单搜索暂时受限',
        desc: _errorP,
        action: AppButton(
          label: '重试',
          icon: Icons.refresh_rounded,
          onTap: () {
            setState(() => _pLoaded = false);
            _loadPlaylists();
          },
        ),
      );
    }
    if (_playlists.isEmpty) {
      return const MeiloXEmpty(
        icon: Icons.queue_music_rounded,
        title: '没有找到相关歌单',
        desc: '换个关键词再试试',
      );
    }
    final w = MediaQuery.sizeOf(context).width;
    final cols = w >= 900 ? 4 : (w >= 600 ? 3 : 2);
    return GridView.builder(
      padding: EdgeInsets.fromLTRB(
        16,
        4,
        16,
        24 + MediaQuery.paddingOf(context).bottom + 66,
      ),
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
        crossAxisCount: cols,
        crossAxisSpacing: 14,
        mainAxisSpacing: 18,
        childAspectRatio: 0.72,
      ),
      itemCount: _playlists.length,
      itemBuilder: (context, i) {
        final p = _playlists[i];
        return PlaylistCard(
          playlist: p,
          onTap: () => Navigator.of(context).push(
            MaterialPageRoute(
              builder: (_) => PlaylistPage(
                id: p.id,
                initialName: p.name,
                initialCover: p.cover,
              ),
            ),
          ),
        );
      },
    );
  }
}
