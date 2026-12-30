#ifndef RUNNER_WIN_EXCLUSIVE_AUDIO_H_
#define RUNNER_WIN_EXCLUSIVE_AUDIO_H_

#include <flutter/binary_messenger.h>

// Windows USB / 桌面独占输出（WASAPI Exclusive）。
//
// 注册平台通道 `com.applemusic.apple_music_netease/win_exclusive_control`：
//  - 用 Media Foundation Source Reader 解码网络 / 本机音频为 PCM；
//  - 用 WASAPI Exclusive（独占模式）直接写入所选输出设备（USB DAC / 小尾巴、
//    内置声卡、HDMI 等），绕过 Windows 混音器；
//  - 设备不支持源采样率时回退到最接近的受支持采样率并用 Kaiser sinc 重采样；
//  - 由 Dart 侧定时轮询 poll 获取状态 / 进度（避免跨线程推送事件）。
void RegisterWinExclusiveChannel(flutter::BinaryMessenger* messenger);

#endif  // RUNNER_WIN_EXCLUSIVE_AUDIO_H_
