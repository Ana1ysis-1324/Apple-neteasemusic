// JNI 桥接：com.applemusic.apple_music_netease.usb.UsbAudioNative
// 使用 RegisterNatives 显式注册，避免包名中的下划线在 JNI 符号名中被转义。
#include <android/log.h>
#include <jni.h>

#include <algorithm>
#include <atomic>
#include <mutex>
#include <string>
#include <vector>

#include "uac_driver.h"

#define TAG "UsbAudioJni"
#define LOGI(...) __android_log_print(ANDROID_LOG_INFO, TAG, __VA_ARGS__)
#define LOGE(...) __android_log_print(ANDROID_LOG_ERROR, TAG, __VA_ARGS__)

namespace {

std::atomic<int> g_srcChannels{2};

jstring newString(JNIEnv* env, const std::string& s) { return env->NewStringUTF(s.c_str()); }

jstring nativeOpen(JNIEnv* env, jclass, jint fd, jint srcRate, jint srcChannels, jint srcBits,
                   jint srcSubslot, jboolean bitPerfect, jfloat volume) {
  g_srcChannels.store(std::max(1, (int)srcChannels));
  std::string res = usbAudioOpen((int)fd, (int)srcRate, (int)srcChannels, (int)srcBits,
                                 (int)srcSubslot, bitPerfect == JNI_TRUE, (float)volume);
  return newString(env, res);
}

jint nativeWrite(JNIEnv* env, jclass, jfloatArray data, jint offsetFloats, jint frames) {
  if (!data || frames <= 0) return 0;
  int ch = std::max(1, g_srcChannels.load());
  jsize len = env->GetArrayLength(data);
  if (offsetFloats < 0 || offsetFloats >= len) return 0;
  int availFrames = (int)((len - offsetFloats) / ch);
  int n = std::min((int)frames, availFrames);
  if (n <= 0) return 0;
  thread_local std::vector<float> buf;
  size_t need = (size_t)n * (size_t)ch;
  if (buf.size() < need) buf.resize(need);
  env->GetFloatArrayRegion(data, (jsize)offsetFloats, (jsize)need, buf.data());
  return (jint)usbAudioWrite(buf.data(), n);
}

jint nativeBufferedFrames(JNIEnv*, jclass) { return (jint)usbAudioBufferedFrames(); }

jint nativeCapacityFrames(JNIEnv*, jclass) { return (jint)usbAudioCapacityFrames(); }

void nativePlay(JNIEnv*, jclass) { usbAudioPlay(); }

void nativePause(JNIEnv*, jclass) { usbAudioPause(); }

void nativeFlush(JNIEnv*, jclass, jlong basePositionMs) { usbAudioFlush((int64_t)basePositionMs); }

void nativeSetVolume(JNIEnv*, jclass, jfloat v) { usbAudioSetVolume((float)v); }

jstring nativeGetStats(JNIEnv* env, jclass) {
  std::string res = usbAudioStats();
  return newString(env, res);
}

void nativeClose(JNIEnv*, jclass) { usbAudioClose(); }

const JNINativeMethod kMethods[] = {
    {"nativeOpen", "(IIIIIZF)Ljava/lang/String;", (void*)nativeOpen},
    {"nativeWrite", "([FII)I", (void*)nativeWrite},
    {"nativeBufferedFrames", "()I", (void*)nativeBufferedFrames},
    {"nativeCapacityFrames", "()I", (void*)nativeCapacityFrames},
    {"nativePlay", "()V", (void*)nativePlay},
    {"nativePause", "()V", (void*)nativePause},
    {"nativeFlush", "(J)V", (void*)nativeFlush},
    {"nativeSetVolume", "(F)V", (void*)nativeSetVolume},
    {"nativeGetStats", "()Ljava/lang/String;", (void*)nativeGetStats},
    {"nativeClose", "()V", (void*)nativeClose},
};

}  // namespace

extern "C" __attribute__((visibility("default"))) jint JNI_OnLoad(JavaVM* vm, void*) {
  JNIEnv* env = nullptr;
  if (vm->GetEnv(reinterpret_cast<void**>(&env), JNI_VERSION_1_6) != JNI_OK) return JNI_ERR;
  jclass cls = env->FindClass("com/applemusic/apple_music_netease/usb/UsbAudioNative");
  if (!cls) {
    LOGE("UsbAudioNative class not found");
    return JNI_ERR;
  }
  if (env->RegisterNatives(cls, kMethods, (jint)(sizeof(kMethods) / sizeof(kMethods[0]))) != 0) {
    LOGE("RegisterNatives failed");
    return JNI_ERR;
  }
  return JNI_VERSION_1_6;
}
