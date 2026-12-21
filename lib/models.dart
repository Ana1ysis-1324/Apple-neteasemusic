/// 数据模型：歌曲、歌单、用户等
library;

String fixPic(String? pic) {
  if (pic == null || pic.isEmpty) return '';
  var p = pic;
  if (p.startsWith('//')) return 'https:$p';
  if (p.startsWith('http://')) return 'https://${p.substring(7)}';
  if (!p.startsWith('http')) p = 'https://$p';
  return p;
}

/// 网易云图片支持按尺寸裁剪，减小流量
String sizedPic(String url, int size) {
  if (url.isEmpty) return '';
  if (url.contains('?')) return url;
  return '$url?param=${size}y$size';
}

class Artist {
  final int id;
  final String name;
  const Artist({required this.id, required this.name});
  factory Artist.fromJson(Map<String, dynamic> j) =>
      Artist(id: (j['id'] as num?)?.toInt() ?? 0, name: (j['name'] ?? '').toString());
}

class AlbumRef {
  final int id;
  final String name;
  final String picUrl;
  const AlbumRef({required this.id, required this.name, required this.picUrl});
  factory AlbumRef.fromJson(Map<String, dynamic> j) => AlbumRef(
        id: (j['id'] as num?)?.toInt() ?? 0,
        name: (j['name'] ?? '').toString(),
        picUrl: fixPic((j['picUrl'] ?? j['blurPicUrl'] ?? '').toString()),
      );
}

class Song {
  final int id;
  final String name;
  final String subtitle;
  final List<Artist> artists;
  final String artistsText;
  final AlbumRef album;
  final int duration; // ms
  final int fee;
  final int mv;

  const Song({
    required this.id,
    required this.name,
    required this.subtitle,
    required this.artists,
    required this.artistsText,
    required this.album,
    required this.duration,
    required this.fee,
    required this.mv,
  });

  String get cover => album.picUrl;

  String coverAt(int size) => sizedPic(album.picUrl, size);

  Song withAlbum(AlbumRef a) => Song(
        id: id,
        name: name,
        subtitle: subtitle,
        artists: artists,
        artistsText: artistsText,
        album: a,
        duration: duration,
        fee: fee,
        mv: mv,
      );

  factory Song.fromJson(Map<String, dynamic> s) {
    final artistsRaw = (s['ar'] ?? s['artists'] ?? const []) as List;
    final artists = artistsRaw
        .whereType<Map>()
        .map((a) => Artist.fromJson(Map<String, dynamic>.from(a)))
        .toList();
    final albumRaw = s['al'] ?? s['album'] ?? s['albumData'] ?? const {};
    final album = albumRaw is Map ? AlbumRef.fromJson(Map<String, dynamic>.from(albumRaw)) : const AlbumRef(id: 0, name: '', picUrl: '');
    final aliasesRaw = s['alia'] ?? s['alias'] ?? (s['additionalTitle'] != null ? [s['additionalTitle']] : const []);
    final aliases = aliasesRaw is List ? aliasesRaw.whereType<Object>().map((e) => e.toString()).toList() : const <String>[];
    final artistsText = artists.isEmpty ? '未知歌手' : artists.map((a) => a.name).join(' / ');
    return Song(
      id: (s['id'] as num?)?.toInt() ?? 0,
      name: (s['name'] ?? '').toString(),
      subtitle: aliases.isNotEmpty ? aliases.first : '',
      artists: artists,
      artistsText: artistsText,
      album: album,
      duration: ((s['dt'] ?? s['duration'] ?? 0) as num?)?.toInt() ?? 0,
      fee: ((s['fee'] ?? 0) as num?)?.toInt() ?? 0,
      mv: ((s['mv'] ?? 0) as num?)?.toInt() ?? 0,
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'subtitle': subtitle,
        'artists': artists.map((a) => {'id': a.id, 'name': a.name}).toList(),
        'artistsText': artistsText,
        'album': {'id': album.id, 'name': album.name, 'picUrl': album.picUrl},
        'duration': duration,
        'fee': fee,
        'mv': mv,
      };
}

class Playlist {
  final int id;
  final String name;
  final String cover;
  final int playCount;
  final int trackCount;
  final String description;
  final int creatorId;
  final String creatorName;
  final String creatorAvatar;
  final int updateTime;
  final String updateFrequency;
  final List<String> tags;
  final bool isChart;

  /// 歌单归属的用户 ID（`creator.userId`，缺失时取 `userId`）。
  final int ownerId;

  /// 是否是我收藏（收藏）的歌单；`/api/user/playlist` 返回的 `subscribed`。
  final bool subscribed;

  /// 网易云特殊歌单类型：5 = 我喜欢的音乐，0 = 普通歌单。
  final int specialType;

  const Playlist({
    required this.id,
    required this.name,
    required this.cover,
    this.playCount = 0,
    this.trackCount = 0,
    this.description = '',
    this.creatorId = 0,
    this.creatorName = '',
    this.creatorAvatar = '',
    this.updateTime = 0,
    this.updateFrequency = '',
    this.tags = const [],
    this.isChart = false,
    this.ownerId = 0,
    this.subscribed = false,
    this.specialType = 0,
  });

  /// 「我喜欢的音乐」是网易云内置的默认歌单，不算用户自己新建/收藏的歌单。
  bool get isLikedPlaylist => specialType == 5;

  String coverAt(int size) => sizedPic(cover, size);

  factory Playlist.fromJson(Map<String, dynamic> p, {bool isChart = false}) {
    final creator = p['creator'];
    Map<String, dynamic>? c = creator is Map ? Map<String, dynamic>.from(creator) : null;
    final coverRaw = (p['coverImgUrl'] ?? p['picUrl'] ?? p['coverUrl'] ?? '').toString();
    final tagsRaw = p['tags'];
    return Playlist(
      id: (p['id'] as num?)?.toInt() ?? 0,
      name: (p['name'] ?? '').toString(),
      cover: fixPic(coverRaw),
      playCount: ((p['playCount'] ?? p['playcount'] ?? p['playedNum'] ?? 0) as num?)?.toInt() ?? 0,
      trackCount: ((p['trackCount'] ?? p['trackNumber'] ?? 0) as num?)?.toInt() ?? 0,
      description: (p['description'] ?? p['copywriter'] ?? '').toString(),
      creatorId: c != null ? (c['userId'] as num?)?.toInt() ?? 0 : 0,
      creatorName: c != null ? (c['nickname'] ?? '').toString() : '',
      creatorAvatar: c != null ? fixPic((c['avatarUrl'] ?? '').toString()) : '',
      updateTime: (p['updateTime'] as num?)?.toInt() ?? 0,
      updateFrequency: (p['updateFrequency'] ?? '').toString(),
      tags: tagsRaw is List ? tagsRaw.map((e) => e.toString()).toList() : const [],
      isChart: isChart,
      ownerId: c != null
          ? (c['userId'] as num?)?.toInt() ?? (p['userId'] as num?)?.toInt() ?? 0
          : (p['userId'] as num?)?.toInt() ?? 0,
      subscribed: p['subscribed'] == true,
      specialType: (p['specialType'] as num?)?.toInt() ?? 0,
    );
  }

  Playlist copyWith({
    int? trackCount,
    String? updateFrequency,
    String? creatorName,
    int? creatorId,
    String? creatorAvatar,
    List<String>? tags,
    int? ownerId,
    bool? subscribed,
    int? specialType,
  }) =>
      Playlist(
        id: id,
        name: name,
        cover: cover,
        playCount: playCount,
        trackCount: trackCount ?? this.trackCount,
        description: description,
        creatorId: creatorId ?? this.creatorId,
        creatorName: creatorName ?? this.creatorName,
        creatorAvatar: creatorAvatar ?? this.creatorAvatar,
        updateTime: updateTime,
        updateFrequency: updateFrequency ?? this.updateFrequency,
        tags: tags ?? this.tags,
        isChart: isChart,
        ownerId: ownerId ?? this.ownerId,
        subscribed: subscribed ?? this.subscribed,
        specialType: specialType ?? this.specialType,
      );
}

class Profile {
  final int userId;
  final String nickname;
  final String avatarUrl;
  final int vipType;

  const Profile({required this.userId, required this.nickname, required this.avatarUrl, this.vipType = 0});

  Map<String, dynamic> toJson() => {
        'userId': userId,
        'nickname': nickname,
        'avatarUrl': avatarUrl,
        'vipType': vipType,
      };

  factory Profile.fromJson(Map<String, dynamic> j) => Profile(
        userId: (j['userId'] as num?)?.toInt() ?? 0,
        nickname: (j['nickname'] ?? '').toString(),
        avatarUrl: fixPic((j['avatarUrl'] ?? '').toString()),
        vipType: (j['vipType'] as num?)?.toInt() ?? 0,
      );
}

class PlaylistDetail {
  final Playlist playlist;
  final List<Song> tracks;
  const PlaylistDetail({required this.playlist, required this.tracks});
}

class AlbumDetail {
  final int id;
  final String name;
  final String cover;
  final int publishTime;
  final String description;
  final String artistName;
  final List<Song> songs;
  const AlbumDetail({
    required this.id,
    required this.name,
    required this.cover,
    required this.publishTime,
    required this.description,
    required this.artistName,
    required this.songs,
  });
}

class LyricData {
  final String lrc;
  final String tlyric;
  const LyricData({required this.lrc, required this.tlyric});
}

class SongUrlInfo {
  final String? url;
  final String level;
  final int br;
  final int detailCode;
  final bool trial;
  const SongUrlInfo({this.url, this.level = '', this.br = 0, this.detailCode = 0, this.trial = false});
}

class SearchSongsResult {
  final int count;
  final List<Song> songs;
  const SearchSongsResult({required this.count, required this.songs});
}

class SearchPlaylistsResult {
  final int count;
  final List<Playlist> playlists;
  const SearchPlaylistsResult({required this.count, required this.playlists});
}

class TrackSource {
  final String url;
  final String source; // netease | fallback
  final bool trial;
  final String level;
  const TrackSource({required this.url, required this.source, this.trial = false, this.level = ''});
}

class HomeData {
  final List<Playlist> recommend;
  final List<Song> newSongs;
  final List<Playlist> toplist;
  final List<Song> daily;
  const HomeData({required this.recommend, required this.newSongs, required this.toplist, required this.daily});
}

class ApiException implements Exception {
  final String message;
  const ApiException(this.message);
  @override
  String toString() => message;
}
