#include "app_volume.h"

#include <windows.h>

#include <audiopolicy.h>
#include <endpointvolume.h>
#include <mmdeviceapi.h>

#include <flutter/method_channel.h>
#include <flutter/standard_method_codec.h>

#include <memory>
#include <string>

namespace {

// 平台线程上首次调用时初始化 COM（MTA）。该线程若已被 Flutter / 系统以其他
// 套间初始化过，沿用现有套间即可：所有调用都在同一线程内完成，不跨套间传递。
bool EnsureComInitialized() {
  static const HRESULT init = CoInitializeEx(nullptr, COINIT_MULTITHREADED);
  return SUCCEEDED(init) || init == S_FALSE || init == RPC_E_CHANGED_MODE;
}

template <typename T>
void SafeRelease(T** p) {
  if (*p != nullptr) {
    (*p)->Release();
    *p = nullptr;
  }
}

// 查找本进程在默认播放设备上的音频会话，返回其 ISimpleAudioVolume。
// 系统只在进程真正发声时才为该进程创建音频会话；没有会话时返回失败，
// 由 Dart 侧等待会话出现后补写音量。同进程存在多个会话时优先取正在发声的。
HRESULT FindProcessSimpleAudioVolume(ISimpleAudioVolume** out_volume) {
  *out_volume = nullptr;

  IMMDeviceEnumerator* enumerator = nullptr;
  HRESULT hr = CoCreateInstance(
      __uuidof(MMDeviceEnumerator), nullptr, CLSCTX_ALL,
      __uuidof(IMMDeviceEnumerator),
      reinterpret_cast<void**>(&enumerator));
  if (FAILED(hr) || enumerator == nullptr) {
    SafeRelease(&enumerator);
    return FAILED(hr) ? hr : E_FAIL;
  }

  IMMDevice* device = nullptr;
  hr = enumerator->GetDefaultAudioEndpoint(eRender, eMultimedia, &device);
  SafeRelease(&enumerator);
  if (FAILED(hr) || device == nullptr) {
    SafeRelease(&device);
    return FAILED(hr) ? hr : E_FAIL;
  }

  IAudioSessionManager2* manager = nullptr;
  hr = device->Activate(__uuidof(IAudioSessionManager2), CLSCTX_ALL, nullptr,
                        reinterpret_cast<void**>(&manager));
  SafeRelease(&device);
  if (FAILED(hr) || manager == nullptr) {
    SafeRelease(&manager);
    return FAILED(hr) ? hr : E_FAIL;
  }

  IAudioSessionEnumerator* sessions = nullptr;
  hr = manager->GetSessionEnumerator(&sessions);
  SafeRelease(&manager);
  if (FAILED(hr) || sessions == nullptr) {
    SafeRelease(&sessions);
    return FAILED(hr) ? hr : E_FAIL;
  }

  int count = 0;
  hr = sessions->GetCount(&count);
  const DWORD self = GetCurrentProcessId();
  ISimpleAudioVolume* found = nullptr;

  for (int i = 0; SUCCEEDED(hr) && i < count; ++i) {
    IAudioSessionControl* control = nullptr;
    if (FAILED(sessions->GetSession(i, &control)) || control == nullptr) {
      SafeRelease(&control);
      continue;
    }
    IAudioSessionControl2* control2 = nullptr;
    HRESULT qi = control->QueryInterface(
        __uuidof(IAudioSessionControl2), reinterpret_cast<void**>(&control2));
    SafeRelease(&control);
    if (FAILED(qi) || control2 == nullptr) {
      SafeRelease(&control2);
      continue;
    }

    DWORD pid = 0;
    if (SUCCEEDED(control2->GetProcessId(&pid)) && pid == self) {
      AudioSessionState state = AudioSessionStateInactive;
      control2->GetState(&state);
      ISimpleAudioVolume* volume = nullptr;
      HRESULT vqi = control2->QueryInterface(
          __uuidof(ISimpleAudioVolume), reinterpret_cast<void**>(&volume));
      if (SUCCEEDED(vqi) && volume != nullptr) {
        // 活跃会话优先；没有活跃会话时保留最后一个找到的会话。
        const bool replace =
            found == nullptr || state == AudioSessionStateActive;
        if (replace) {
          SafeRelease(&found);
          found = volume;
          volume = nullptr;
        }
        SafeRelease(&volume);
        if (found != nullptr && state == AudioSessionStateActive) {
          SafeRelease(&control2);
          break;
        }
      } else {
        SafeRelease(&volume);
      }
    }
    SafeRelease(&control2);
  }

  SafeRelease(&sessions);
  *out_volume = found;
  if (found == nullptr) {
    return HRESULT_FROM_WIN32(ERROR_NOT_FOUND);
  }
  return S_OK;
}

bool GetProcessVolume(float* out_value) {
  if (!EnsureComInitialized()) {
    return false;
  }
  ISimpleAudioVolume* volume = nullptr;
  if (FAILED(FindProcessSimpleAudioVolume(&volume)) || volume == nullptr) {
    SafeRelease(&volume);
    return false;
  }
  float value = 0.0f;
  const HRESULT hr = volume->GetMasterVolume(&value);
  SafeRelease(&volume);
  if (FAILED(hr)) {
    return false;
  }
  *out_value = value;
  return true;
}

bool SetProcessVolume(float value) {
  if (!EnsureComInitialized()) {
    return false;
  }
  ISimpleAudioVolume* volume = nullptr;
  if (FAILED(FindProcessSimpleAudioVolume(&volume)) || volume == nullptr) {
    SafeRelease(&volume);
    return false;
  }
  const HRESULT hr = volume->SetMasterVolume(value, nullptr);
  SafeRelease(&volume);
  return SUCCEEDED(hr);
}

}  // namespace

void RegisterAppVolumeChannel(flutter::BinaryMessenger* messenger) {
  static std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>>
      channel;
  channel = std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
      messenger, "com.applemusic.apple_music_netease/app_volume",
      &flutter::StandardMethodCodec::GetInstance());
  channel->SetMethodCallHandler(
      [](const flutter::MethodCall<flutter::EncodableValue>& call,
         std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>
             result) {
        const std::string& method = call.method_name();
        if (method == "getVolume") {
          float value = 0.0f;
          if (GetProcessVolume(&value)) {
            result->Success(
                flutter::EncodableValue(static_cast<double>(value)));
          } else {
            // 还没有音频会话：返回空值，Dart 侧稍后重试。
            result->Success(flutter::EncodableValue());
          }
          return;
        }
        if (method == "setVolume") {
          const auto* arg = std::get_if<double>(call.arguments());
          if (arg == nullptr || !(*arg >= 0.0) || !(*arg <= 1.0)) {
            result->Error("bad_args", "expected volume as double in [0, 1]");
            return;
          }
          const bool ok = SetProcessVolume(static_cast<float>(*arg));
          result->Success(flutter::EncodableValue(ok));
          return;
        }
        result->NotImplemented();
      });
}
