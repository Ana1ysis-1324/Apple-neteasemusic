import 'package:flutter/material.dart';

import '../app_scope.dart';
import '../theme.dart';
import '../widgets/common.dart';
import '../pages/now_playing_page.dart';

/// 底部迷你播放条
class MiniPlayer extends StatelessWidget {
  const MiniPlayer({super.key, this.safeBottom = false});

  /// 单独作为页面底栏使用时，为系统手势条留出底部安全距离
  final bool safeBottom;

  @override
  Widget build(BuildContext context) {
    final player = AppScope.of(context).player;
    return ListenableBuilder(
      listenable: player,
      builder: (context, _) {
        final song = player.current;
        if (song == null) return const SizedBox.shrink();
        final dur = player.duration.inMilliseconds;
        final prog = dur > 0
            ? (player.position.inMilliseconds / dur).clamp(0.0, 1.0)
            : 0.0;
        return Padding(
          padding: EdgeInsets.fromLTRB(
            8,
            6,
            8,
            2 + (safeBottom ? MediaQuery.paddingOf(context).bottom : 0),
          ),
          child: Material(
            color: const Color(0xFF26262A),
            borderRadius: BorderRadius.circular(12),
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              onTap: () => openNowPlaying(context),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(8, 7, 2, 7),
                    child: Row(
                      children: [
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
                                style: const TextStyle(
                                  fontSize: 14,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                              const SizedBox(height: 2),
                              Text(
                                song.artistsText,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  fontSize: 12.5,
                                  color: kSub,
                                ),
                              ),
                            ],
                          ),
                        ),
                        SizedBox(
                          width: 42,
                          height: 42,
                          child: IconButton(
                            padding: EdgeInsets.zero,
                            iconSize: 30,
                            color: Colors.white,
                            onPressed: player.loadingTrack
                                ? null
                                : player.toggle,
                            icon: player.loadingTrack
                                ? const Padding(
                                    padding: EdgeInsets.all(11),
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                      color: Colors.white70,
                                    ),
                                  )
                                : Icon(
                                    player.playing
                                        ? Icons.pause_rounded
                                        : Icons.play_arrow_rounded,
                                  ),
                          ),
                        ),
                        SizedBox(
                          width: 40,
                          height: 42,
                          child: IconButton(
                            padding: EdgeInsets.zero,
                            iconSize: 28,
                            color: Colors.white,
                            onPressed: player.next,
                            icon: const Icon(Icons.skip_next_rounded),
                          ),
                        ),
                      ],
                    ),
                  ),
                  LinearProgressIndicator(
                    value: prog.toDouble(),
                    minHeight: 2.2,
                    backgroundColor: const Color(0x1FFFFFFF),
                    valueColor: const AlwaysStoppedAnimation(kAccent),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}
