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
  factory Artist.fromJson(Map<String, dynamic> j) => Artist(
    id: (j['id'] as num?)?.toInt() ?? 0,
    name: (j['name'] ?? '').toString(),
  );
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
    final album = albumRaw is Map
        ? AlbumRef.fromJson(Map<String, dynamic>.from(albumRaw))
        : const AlbumRef(id: 0, name: '', picUrl: '');
    final aliasesRaw =
        s['alia'] ??
        s['alias'] ??
        (s['additionalTitle'] != null ? [s['additionalTitle']] : const []);
    final aliases = aliasesRaw is List
        ? aliasesRaw.whereType<Object>().map((e) => e.toString()).toList()
        : const <String>[];
    final artistsText = artists.isEmpty
        ? '未知歌手'
        : artists.map((a) => a.name).join(' / ');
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
    Map<String, dynamic>? c = creator is Map
        ? Map<String, dynamic>.from(creator)
        : null;
    final coverRaw = (p['coverImgUrl'] ?? p['picUrl'] ?? p['coverUrl'] ?? '')
        .toString();
    final tagsRaw = p['tags'];
    return Playlist(
      id: (p['id'] as num?)?.toInt() ?? 0,
      name: (p['name'] ?? '').toString(),
      cover: fixPic(coverRaw),
      playCount:
          ((p['playCount'] ?? p['playcount'] ?? p['playedNum'] ?? 0) as num?)
              ?.toInt() ??
          0,
      trackCount:
          ((p['trackCount'] ?? p['trackNumber'] ?? 0) as num?)?.toInt() ?? 0,
      description: (p['description'] ?? p['copywriter'] ?? '').toString(),
      creatorId: c != null ? (c['userId'] as num?)?.toInt() ?? 0 : 0,
      creatorName: c != null ? (c['nickname'] ?? '').toString() : '',
      creatorAvatar: c != null ? fixPic((c['avatarUrl'] ?? '').toString()) : '',
      updateTime: (p['updateTime'] as num?)?.toInt() ?? 0,
      updateFrequency: (p['updateFrequency'] ?? '').toString(),
      tags: tagsRaw is List
          ? tagsRaw.map((e) => e.toString()).toList()
          : const [],
      isChart: isChart,
      ownerId: c != null
          ? (c['userId'] as num?)?.toInt() ??
                (p['userId'] as num?)?.toInt() ??
                0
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
  }) => Playlist(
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

  const Profile({
    required this.userId,
    required this.nickname,
    required this.avatarUrl,
    this.vipType = 0,
  });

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

/// 用户详细资料（`/api/v1/user/detail/{uid}`），用于个人资料页。
class UserDetail {
  final int userId;
  final String nickname;
  final String avatarUrl;
  final String signature;
  final String backgroundUrl;
  final int gender;
  final int vipType;
  final int level;
  final int listenSongs;
  final int follows;
  final int followeds;
  final int eventCount;
  final int playlistCount;
  final int createDays;
  final int createTime;
  final int userPointBalance;

  const UserDetail({
    required this.userId,
    required this.nickname,
    required this.avatarUrl,
    this.signature = '',
    this.backgroundUrl = '',
    this.gender = 0,
    this.vipType = 0,
    this.level = 0,
    this.listenSongs = 0,
    this.follows = 0,
    this.followeds = 0,
    this.eventCount = 0,
    this.playlistCount = 0,
    this.createDays = 0,
    this.createTime = 0,
    this.userPointBalance = 0,
  });

  /// 账号等级文案。
  String get levelLabel => level > 0 ? 'Lv.$level' : '';

  /// 是否 VIP（vipType 为 0 表示非会员）。
  bool get isVip => vipType > 0;

  /// 注册天数：优先取接口的 `createDays`，否则按 `createTime` 推算。
  int get joinedDays {
    if (createDays > 0) return createDays;
    if (createTime > 0) {
      return DateTime.now().difference(DateTime.fromMillisecondsSinceEpoch(createTime)).inDays;
    }
    return 0;
  }

  factory UserDetail.fromJson(Map<String, dynamic> j) {
    final p = j['profile'] is Map
        ? Map<String, dynamic>.from(j['profile'] as Map)
        : <String, dynamic>{};
    final point = j['userPoint'] is Map
        ? Map<String, dynamic>.from(j['userPoint'] as Map)
        : <String, dynamic>{};
    return UserDetail(
      userId: (p['userId'] as num?)?.toInt() ?? 0,
      nickname: (p['nickname'] ?? '').toString(),
      avatarUrl: fixPic((p['avatarUrl'] ?? '').toString()),
      signature: (p['signature'] ?? '').toString().trim(),
      backgroundUrl: fixPic((p['backgroundUrl'] ?? '').toString()),
      gender: (p['gender'] as num?)?.toInt() ?? 0,
      vipType: (p['vipType'] as num?)?.toInt() ?? 0,
      level: (j['level'] as num?)?.toInt() ?? 0,
      listenSongs: (j['listenSongs'] as num?)?.toInt() ?? 0,
      follows: (p['follows'] as num?)?.toInt() ?? 0,
      followeds: (p['followeds'] as num?)?.toInt() ?? 0,
      eventCount: (p['eventCount'] as num?)?.toInt() ?? 0,
      playlistCount: (p['playlistCount'] as num?)?.toInt() ?? 0,
      createDays: (j['createDays'] as num?)?.toInt() ?? 0,
      createTime:
          (j['createTime'] as num?)?.toInt() ??
          (p['createTime'] as num?)?.toInt() ??
          0,
      userPointBalance: (point['balance'] as num?)?.toInt() ?? 0,
    );
  }
}

/// 听歌排行条目（`/api/v1/play/record` 的 `weekData` / `allData`）。
class UserRecordItem {
  final Song song;
  final int playCount;
  final int score;

  const UserRecordItem({
    required this.song,
    this.playCount = 0,
    this.score = 0,
  });

  factory UserRecordItem.fromJson(Map<String, dynamic> j) {
    final raw = j['song'];
    final song = raw is Map
        ? Song.fromJson(Map<String, dynamic>.from(raw))
        : Song.fromJson(j);
    return UserRecordItem(
      song: song,
      playCount: (j['playCount'] as num?)?.toInt() ?? 0,
      score: (j['score'] as num?)?.toInt() ?? 0,
    );
  }
}

class AlbumDetail {
  final int id;
  final String name;
  final String cover;
  final int publishTime;
  final String description;
  final String artistName;
  final int artistId;
  final List<Song> songs;
  const AlbumDetail({
    required this.id,
    required this.name,
    required this.cover,
    required this.publishTime,
    required this.description,
    required this.artistName,
    this.artistId = 0,
    required this.songs,
  });
}

/// 专辑（用于「新碟上架」等列表卡片）。
class Album {
  final int id;
  final String name;
  final String cover;
  final int artistId;
  final String artistName;
  final int publishTime;
  final int size;
  final String type;
  final String company;

  const Album({
    required this.id,
    required this.name,
    required this.cover,
    this.artistId = 0,
    this.artistName = '',
    this.publishTime = 0,
    this.size = 0,
    this.type = '',
    this.company = '',
  });

  factory Album.fromJson(Map<String, dynamic> j) {
    final artist = j['artist'];
    final artists = j['artists'];
    var artistId = 0;
    var artistName = '';
    if (artist is Map && (artist['id'] as num?)?.toInt() != 0) {
      artistId = (artist['id'] as num?)?.toInt() ?? 0;
      artistName = (artist['name'] ?? '').toString();
    } else if (artists is List) {
      final list = artists.whereType<Map>().toList();
      if (list.isNotEmpty) {
        final first = list.first;
        artistId = (first['id'] as num?)?.toInt() ?? 0;
        artistName = (first['name'] ?? '').toString();
      }
    }
    return Album(
      id: (j['id'] as num?)?.toInt() ?? 0,
      name: (j['name'] ?? '').toString(),
      cover: fixPic((j['picUrl'] ?? j['blurPicUrl'] ?? '').toString()),
      artistId: artistId,
      artistName: artistName,
      publishTime: (j['publishTime'] as num?)?.toInt() ?? 0,
      size: (j['size'] as num?)?.toInt() ?? 0,
      type: (j['type'] ?? '').toString(),
      company: (j['company'] ?? '').toString(),
    );
  }
}

/// 歌手摘要（用于「热门歌手」横滑与歌手页头部）。
class ArtistSummary {
  final int id;
  final String name;
  final String avatar;
  final List<String> alias;
  final int musicSize;
  final int albumSize;
  final String briefDesc;

  const ArtistSummary({
    required this.id,
    required this.name,
    this.avatar = '',
    this.alias = const [],
    this.musicSize = 0,
    this.albumSize = 0,
    this.briefDesc = '',
  });

  String get aliasText => alias.where((e) => e.isNotEmpty).join(' / ');

  factory ArtistSummary.fromJson(Map<String, dynamic> j) => ArtistSummary(
    id: (j['id'] as num?)?.toInt() ?? 0,
    name: (j['name'] ?? '').toString(),
    avatar: fixPic(
      (j['picUrl'] ?? j['img1v1Url'] ?? j['cover'] ?? '').toString(),
    ),
    alias: j['alias'] is List
        ? (j['alias'] as List).map((e) => e.toString()).toList()
        : const [],
    musicSize: (j['musicSize'] as num?)?.toInt() ?? 0,
    albumSize: (j['albumSize'] as num?)?.toInt() ?? 0,
    briefDesc: (j['briefDesc'] ?? '').toString(),
  );
}

/// 歌手详情：基础信息 + 热门歌曲（50 首）。
class ArtistDetail {
  final ArtistSummary artist;
  final List<Song> hotSongs;
  const ArtistDetail({required this.artist, required this.hotSongs});
}

/// 电台节目 / 播客（「推荐播客」卡片）。[song] 为主音频，可直接入队播放。
class DjProgram {
  final int id;
  final String name;
  final String cover;
  final String djName;
  final Song song;
  final int listenerCount;
  final int duration;

  const DjProgram({
    required this.id,
    required this.name,
    required this.cover,
    required this.djName,
    required this.song,
    this.listenerCount = 0,
    this.duration = 0,
  });

  factory DjProgram.fromJson(Map<String, dynamic> j) {
    final program = j['program'] is Map
        ? Map<String, dynamic>.from(j['program'] as Map)
        : <String, dynamic>{};
    final mainSong = program['mainSong'] is Map
        ? Map<String, dynamic>.from(program['mainSong'] as Map)
        : <String, dynamic>{};
    final topCover = fixPic(
      (j['picUrl'] ?? program['coverUrl'] ?? '').toString(),
    );
    var song = Song.fromJson(mainSong);
    if (song.cover.isEmpty && topCover.isNotEmpty) {
      song = song.withAlbum(
        AlbumRef(id: song.album.id, name: song.album.name, picUrl: topCover),
      );
    }
    final dj = program['dj'];
    final djName = dj is Map
        ? (dj['nickname'] ?? '').toString()
        : (song.artistsText == '未知歌手' ? '' : song.artistsText);
    final topId = (j['id'] as num?)?.toInt() ?? 0;
    final progId = (program['id'] as num?)?.toInt() ?? 0;
    return DjProgram(
      id: progId != 0 ? progId : topId,
      name: (j['name'] ?? program['name'] ?? song.name).toString(),
      cover: topCover.isNotEmpty ? topCover : song.cover,
      djName: djName,
      song: song,
      listenerCount:
          ((program['adjustedPlayCount'] ??
                      program['listenerCount'] ??
                      program['playCount'] ??
                      0)
                  as num?)
              ?.toInt() ??
          0,
      duration: (program['duration'] as num?)?.toInt() ?? song.duration,
    );
  }
}

/// 发现页推荐流数据：按分类聚合（「全部」为混合推荐，其余分类仅歌单）。
class DiscoverFeed {
  final List<Playlist> playlists;
  final List<Song> songs;
  final List<Album> albums;
  final List<ArtistSummary> artists;
  final List<DjProgram> programs;
  final List<Playlist> charts;
  const DiscoverFeed({
    this.playlists = const [],
    this.songs = const [],
    this.albums = const [],
    this.artists = const [],
    this.programs = const [],
    this.charts = const [],
  });

  bool get isEmpty =>
      playlists.isEmpty &&
      songs.isEmpty &&
      albums.isEmpty &&
      artists.isEmpty &&
      programs.isEmpty &&
      charts.isEmpty;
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
  const SongUrlInfo({
    this.url,
    this.level = '',
    this.br = 0,
    this.detailCode = 0,
    this.trial = false,
  });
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
  const TrackSource({
    required this.url,
    required this.source,
    this.trial = false,
    this.level = '',
  });
}

class HomeData {
  final List<Playlist> recommend;
  final List<Song> newSongs;
  final List<Playlist> toplist;
  final List<Song> daily;
  final List<Album> albums;
  final List<ArtistSummary> artists;
  final List<DjProgram> programs;
  final List<Playlist> dailyPlaylists;
  const HomeData({
    required this.recommend,
    required this.newSongs,
    required this.toplist,
    required this.daily,
    this.albums = const [],
    this.artists = const [],
    this.programs = const [],
    this.dailyPlaylists = const [],
  });
}

class ApiException implements Exception {
  final String message;
  const ApiException(this.message);
  @override
  String toString() => message;
}
