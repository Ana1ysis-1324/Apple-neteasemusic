// USB Audio Class 1/2 独占输出驱动（用户态，基于 libusb 等时传输）。
// 仅支持 Type I PCM 播放；面向 Android USB Host（通过 UsbDeviceConnection 的 fd 包装）。
#pragma once

#include <cstdint>
#include <string>

// 打开 USB 音频设备并协商输出格式。
// fd: UsbDeviceConnection.getFileDescriptor()
// srcRate/srcChannels/srcBits/srcSubslot: 解码后 PCM 的源格式（decoder 输出）
// bitPerfect: 是否要求比特完美（同采样率、位深 >= 源、声道一致，且不施加软件音量与重采样）
// volume: 初始线性增益（0..1），比特完美模式下只有 0 表示静音
// 返回 JSON：
//   {"ok":true,"rate":48000,"channels":2,"bits":24,"subslot":4,"protocol":2,
//    "resampled":false,"bitPerfect":true,"feedback":true,"clockControl":"set_cur_verified",
//    "srcRate":44100,"srcChannels":2,"maxPacketBytes":...,"description":"..."}
//   或 {"ok":false,"error":"..."}
std::string usbAudioOpen(int fd, int srcRate, int srcChannels, int srcBits,
                         int srcSubslot, bool bitPerfect, float volume);

// 写入解码后的 float32 交错 PCM（源采样率、源声道数）。返回被接受的帧数（可能小于 frames）。
int usbAudioWrite(const float* data, int frames);

int usbAudioBufferedFrames();
int usbAudioCapacityFrames();

void usbAudioPlay();
void usbAudioPause();

// 清空缓冲与重采样器，并把播放位置重置到 basePositionMs（用于打开与跳转）。
void usbAudioFlush(int64_t basePositionMs);

void usbAudioSetVolume(float volume);

// JSON：{"positionMs":..,"bufferedFrames":..,"capacityFrames":..,"underruns":..,
//        "transportFailed":false,"deviceGone":false,"running":true,"paused":false,
//        "outRate":48000,"feedbackValid":true}
std::string usbAudioStats();

// 停止流、取消传输并释放设备句柄。
void usbAudioClose();
