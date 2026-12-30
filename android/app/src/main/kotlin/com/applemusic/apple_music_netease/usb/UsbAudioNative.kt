package com.applemusic.apple_music_netease.usb

/**
 * 原生 USB 音频驱动（libusb 等时传输 + UAC1/UAC2 协议）的 JNI 入口。
 * 原生库：libusb_audio.so（依赖同目录 libusb1_0.so）。
 */
class UsbAudioNative private constructor() {
    companion object {
        init {
            System.loadLibrary("usb_audio")
        }

        /** 打开设备并协商输出格式；返回 JSON 字符串（ok / error 及格式信息）。 */
        @JvmStatic
        external fun nativeOpen(
            fd: Int,
            srcRate: Int,
            srcChannels: Int,
            srcBits: Int,
            srcSubslot: Int,
            bitPerfect: Boolean,
            volume: Float
        ): String

        /** 写入 float32 交错 PCM（源采样率/源声道数）；返回被接受的帧数。 */
        @JvmStatic
        external fun nativeWrite(data: FloatArray, offsetFloats: Int, frames: Int): Int

        @JvmStatic
        external fun nativeBufferedFrames(): Int

        @JvmStatic
        external fun nativeCapacityFrames(): Int

        @JvmStatic
        external fun nativePlay()

        @JvmStatic
        external fun nativePause()

        /** 清空缓冲与重采样器并把播放位置重置到 basePositionMs。 */
        @JvmStatic
        external fun nativeFlush(basePositionMs: Long)

        @JvmStatic
        external fun nativeSetVolume(volume: Float)

        /** 返回 JSON 状态：positionMs / bufferedFrames / transportFailed / deviceGone 等。 */
        @JvmStatic
        external fun nativeGetStats(): String

        @JvmStatic
        external fun nativeClose()
    }
}
