#ifndef RUNNER_APP_VOLUME_H_
#define RUNNER_APP_VOLUME_H_

#include <flutter/binary_messenger.h>

// 注册「应用音量」平台通道：读写当前进程在 Windows「音量合成器」中的
// 单独应用音量（Core Audio ISimpleAudioVolume），与系统设置双向同步。
void RegisterAppVolumeChannel(flutter::BinaryMessenger* messenger);

#endif  // RUNNER_APP_VOLUME_H_
