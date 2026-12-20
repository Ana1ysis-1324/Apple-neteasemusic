package com.applemusic.apple_music_netease

import com.ryanheise.audioservice.AudioServiceFragmentActivity

// 继承 AudioServiceFragmentActivity：既满足 FlutterFragmentActivity 的要求，
// 也让 audio_service 能在应用退到后台 / 锁屏时继续持有同一个 FlutterEngine，
// 从而让通知栏与系统媒体控件（控制中心）持续控制播放。
class MainActivity : AudioServiceFragmentActivity()
