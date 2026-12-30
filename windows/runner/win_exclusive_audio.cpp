// Windows 独占输出（WASAPI Exclusive）实现。
//
// 结构：
//  - 平台通道 `.../win_exclusive_control` 接收 open / play / pause / seek / stop /
//    setVolume / poll / listDevices 等方法（全部在 Flutter 平台线程同步处理，不阻塞）；
//  - open 只创建会话并启动后台线程，真正的解码与设备初始化在 OpenThread 中完成；
//  - Media Foundation Source Reader 把网络 / 本地音源解码为 float32（或 16bit）PCM；
//  - WASAPI Exclusive + 事件回调渲染线程按设备周期取数，写入所选输出设备；
//  - 设备不支持源采样率时，用与 Android 引擎相同的 Kaiser 窗 sinc 多相重采样器回退；
//  - Dart 侧每 50~100ms 调 poll 获取状态、进度与错误，因此不需要跨线程推送事件。

#include "win_exclusive_audio.h"

#include <windows.h>

#include <audioclient.h>
#include <mmdeviceapi.h>
#include <mmreg.h>
#include <mfapi.h>
#include <mferror.h>
#include <mfidl.h>
#include <mfreadwrite.h>
#include <objbase.h>
#include <shlwapi.h>
#include <propvarutil.h>

#include <flutter/method_channel.h>
#include <flutter/standard_method_codec.h>

#include <algorithm>
#include <atomic>
#include <chrono>
#include <cmath>
#include <condition_variable>
#include <cstdint>
#include <cstdio>
#include <cstring>
#include <memory>
#include <mutex>
#include <string>
#include <thread>
#include <vector>

namespace {

const char kChannelName[] =
    "com.applemusic.apple_music_netease/win_exclusive_control";

// KSDATAFORMAT_SUBTYPE_PCM：{00000001-0000-0010-8000-00aa00389b71}
const GUID kSubtypePcm = {0x00000001,
                          0x0000,
                          0x0010,
                          {0x80, 0x00, 0x00, 0xaa, 0x00, 0x38, 0x9b, 0x71}};

// PKEY_Device_FriendlyName / PKEY_Device_EnumeratorName
const PROPERTYKEY kPkeyFriendlyName = {
    {0xa45c254e, 0xdf1c, 0x4efd,
     {0x80, 0x20, 0x67, 0xd1, 0x46, 0xa8, 0x50, 0xe0}},
    14};
const PROPERTYKEY kPkeyEnumeratorName = {
    {0xa45c254e, 0xdf1c, 0x4efd,
     {0x80, 0x20, 0x67, 0xd1, 0x46, 0xa8, 0x50, 0xe0}},
    24};

template <typename T>
void SafeRelease(T** p) {
  if (*p != nullptr) {
    (*p)->Release();
    *p = nullptr;
  }
}

int64_t NowMs() {
  using namespace std::chrono;
  return duration_cast<milliseconds>(steady_clock::now().time_since_epoch())
      .count();
}

bool EnsureCom() {
  static const HRESULT hr = CoInitializeEx(nullptr, COINIT_MULTITHREADED);
  return SUCCEEDED(hr) || hr == S_FALSE || hr == RPC_E_CHANGED_MODE;
}

bool EnsureMfStarted() {
  static std::once_flag flag;
  static HRESULT result = E_FAIL;
  std::call_once(flag, []() { result = MFStartup(MF_VERSION); });
  return SUCCEEDED(result);
}

std::wstring Utf8ToWide(const std::string& in) {
  if (in.empty()) return std::wstring();
  int n = MultiByteToWideChar(CP_UTF8, 0, in.data(), (int)in.size(), nullptr, 0);
  if (n <= 0) return std::wstring();
  std::wstring out((size_t)n, L'\0');
  MultiByteToWideChar(CP_UTF8, 0, in.data(), (int)in.size(), &out[0], n);
  return out;
}

std::string WideToUtf8(const std::wstring& in) {
  if (in.empty()) return std::string();
  int n = WideCharToMultiByte(CP_UTF8, 0, in.data(), (int)in.size(), nullptr, 0,
                              nullptr, nullptr);
  if (n <= 0) return std::string();
  std::string out((size_t)n, '\0');
  WideCharToMultiByte(CP_UTF8, 0, in.data(), (int)in.size(), &out[0], n,
                      nullptr, nullptr);
  return out;
}

std::string JsonEscape(const std::string& in) {
  std::string out;
  out.reserve(in.size() + 8);
  for (char c : in) {
    switch (c) {
      case '"':
        out += "\\\"";
        break;
      case '\\':
        out += "\\\\";
        break;
      case '\n':
        out += "\\n";
        break;
      case '\r':
        out += "\\r";
        break;
      case '\t':
        out += "\\t";
        break;
      default:
        if ((unsigned char)c < 0x20) {
          char buf[8];
          snprintf(buf, sizeof(buf), "\\u%04x", (unsigned char)c);
          out += buf;
        } else {
          out += c;
        }
    }
  }
  return out;
}

/* ============================ 环形缓冲（float 交错，源格式） ============================ */

class FloatRing {
 public:
  void init(int channels, size_t capacityFrames) {
    ch_ = std::max(1, channels);
    cap_ = std::max<size_t>(capacityFrames, 4096);
    buf_.assign(cap_ * (size_t)ch_, 0.0f);
    head_ = 0;
    count_ = 0;
  }

  void reset() {
    head_ = 0;
    count_ = 0;
  }

  int writeLocked(const float* src, int n) {
    int freeFrames = (int)(cap_ - count_);
    int take = std::min(n, freeFrames);
    size_t tail = (head_ + count_) % cap_;
    int first = (int)std::min<size_t>((size_t)take, cap_ - tail);
    if (take > 0) {
      std::memcpy(&buf_[tail * ch_], src, sizeof(float) * (size_t)first * ch_);
      if (take > first) {
        std::memcpy(&buf_[0], src + (size_t)first * ch_,
                    sizeof(float) * (size_t)(take - first) * ch_);
      }
      count_ += (size_t)take;
    }
    return take;
  }

  // 读取并做声道映射到 outCh 交错格式；返回读取的帧数。
  int readMappedLocked(float* out, int frames, int outCh) {
    int take = (int)std::min<size_t>((size_t)frames, count_);
    for (int i = 0; i < take; i++) {
      const float* s = &buf_[((head_ + (size_t)i) % cap_) * ch_];
      float* d = out + (size_t)i * outCh;
      if (ch_ == outCh) {
        for (int c = 0; c < outCh; c++) d[c] = s[c];
      } else if (ch_ == 1 && outCh == 2) {
        d[0] = s[0];
        d[1] = s[0];
      } else if (ch_ == 2 && outCh == 1) {
        d[0] = 0.5f * (s[0] + s[1]);
      } else {
        for (int c = 0; c < outCh; c++) d[c] = c < ch_ ? s[c] : 0.0f;
      }
    }
    head_ = (head_ + (size_t)take) % cap_;
    count_ -= (size_t)take;
    return take;
  }

  int availableLocked() const { return (int)count_; }
  size_t capacity() const { return cap_; }

 private:
  std::vector<float> buf_;
  size_t cap_ = 0;
  size_t head_ = 0;
  size_t count_ = 0;
  int ch_ = 2;
};

/* ============================ Kaiser 窗 sinc 重采样器 ============================ */

double BesselI0(double x) {
  double sum = 1.0, term = 1.0;
  double y = x * x / 4.0;
  for (int k = 1; k < 60; k++) {
    term *= y / ((double)k * (double)k);
    sum += term;
    if (term < 1e-12 * sum) break;
  }
  return sum;
}

class Resampler {
 public:
  void reset() {
    hist_.clear();
    histStart_ = 0;
    histFrames_ = 0;
    posNum_ = 0;
    for (int i = 0; i < L_ - 1 && i >= 0; i++) {
      hist_.insert(hist_.end(), (size_t)ch_, 0.0f);
    }
    histFrames_ = L_ > 1 ? L_ - 1 : 0;
    posNum_ = (int64_t)(L_ > 0 ? L_ - 1 : 0) * (int64_t)outRate_;
    initialized_ = L_ > 0;
  }

  bool init(int inRate, int outRate, int channels) {
    inRate_ = inRate;
    outRate_ = outRate;
    ch_ = std::max(1, channels);
    if (inRate <= 0 || outRate <= 0) return false;
    double fc = 0.48 * std::min(1.0, (double)outRate / (double)inRate);
    L_ = (int)std::ceil(32.0 / (2.0 * fc));
    L_ = std::max(32, std::min(320, L_));
    taps_ = 2 * L_;
    const double beta = 9.0;
    const double i0b = BesselI0(beta);
    coef_.assign((size_t)129 * (size_t)taps_, 0.0f);
    for (int p = 0; p <= 128; p++) {
      double frac = (double)p / 128.0;
      double sum = 0.0;
      std::vector<double> row((size_t)taps_, 0.0);
      for (int j = 0; j < taps_; j++) {
        double t = (double)(j - L_ + 1) - frac;
        double a = std::fabs(t) / (double)L_;
        if (a >= 1.0) {
          row[(size_t)j] = 0.0;
          continue;
        }
        double x = 2.0 * fc * t;
        double sinc =
            std::fabs(x) < 1e-9
                ? 1.0
                : std::sin(3.14159265358979323846 * x) /
                      (3.14159265358979323846 * x);
        double w =
            BesselI0(beta * std::sqrt(std::max(0.0, 1.0 - a * a))) / i0b;
        row[(size_t)j] = 2.0 * fc * sinc * w;
        sum += row[(size_t)j];
      }
      if (std::fabs(sum) > 1e-12) {
        for (int j = 0; j < taps_; j++) {
          coef_[(size_t)p * (size_t)taps_ + (size_t)j] =
              (float)(row[(size_t)j] / sum);
        }
      }
    }
    diff_.assign((size_t)128 * (size_t)taps_, 0.0f);
    for (int p = 0; p < 128; p++) {
      for (int j = 0; j < taps_; j++) {
        diff_[(size_t)p * (size_t)taps_ + (size_t)j] =
            coef_[(size_t)(p + 1) * (size_t)taps_ + (size_t)j] -
            coef_[(size_t)p * (size_t)taps_ + (size_t)j];
      }
    }
    hist_.clear();
    histStart_ = 0;
    histFrames_ = 0;
    posNum_ = 0;
    initialized_ = true;
    reset();
    return true;
  }

  void push(const float* frames, int count) {
    if (count <= 0) return;
    hist_.insert(hist_.end(), frames, frames + (size_t)count * (size_t)ch_);
    histFrames_ += count;
  }

  int produce(float* out, int maxOut) {
    if (!initialized_) return 0;
    int produced = 0;
    while (produced < maxOut) {
      int64_t base = posNum_ / (int64_t)outRate_;
      if (base + L_ >= histStart_ + histFrames_) break;
      int64_t rem = posNum_ % (int64_t)outRate_;
      int64_t num = rem * 128;
      int phase = (int)(num / outRate_);
      if (phase < 0) phase = 0;
      if (phase > 127) phase = 127;
      float blend = (float)((double)num / (double)outRate_ - (double)phase);
      const float* rowA = &coef_[(size_t)phase * (size_t)taps_];
      const float* rowD = &diff_[(size_t)phase * (size_t)taps_];
      int64_t startFrame = base - L_ + 1 - histStart_;
      if (startFrame < 0) break;
      const float* h = &hist_[(size_t)startFrame * (size_t)ch_];
      for (int c = 0; c < ch_; c++) {
        float acc = 0.0f;
        for (int j = 0; j < taps_; j++) {
          float coef =
              rowA[j] + rowD[j] * blend;
          acc += h[(size_t)j * (size_t)ch_ + (size_t)c] * coef;
        }
        out[(size_t)produced * (size_t)ch_ + (size_t)c] = acc;
      }
      produced++;
      posNum_ += (int64_t)inRate_;
    }
    int64_t needStart = (posNum_ / (int64_t)outRate_) - L_ + 1;
    int64_t drop = needStart - histStart_;
    if (drop > 2048 && drop <= histFrames_) {
      hist_.erase(hist_.begin(),
                  hist_.begin() + (size_t)drop * (size_t)ch_);
      histStart_ += drop;
      histFrames_ -= (int)drop;
    }
    return produced;
  }

 private:
  int inRate_ = 0, outRate_ = 0, ch_ = 2;
  int L_ = 0, taps_ = 0;
  bool initialized_ = false;
  std::vector<float> coef_;
  std::vector<float> diff_;
  std::vector<float> hist_;
  int64_t histStart_ = 0;
  int histFrames_ = 0;
  int64_t posNum_ = 0;
};

/* ============================ 会话状态 ============================ */

enum State {
  kIdle = 0,
  kOpening = 1,
  kPlaying = 2,
  kPaused = 3,
  kCompleted = 4,
  kError = 5,
};

const char* StateName(int state) {
  switch (state) {
    case kOpening:
      return "opening";
    case kPlaying:
      return "playing";
    case kPaused:
      return "paused";
    case kCompleted:
      return "completed";
    case kError:
      return "error";
    default:
      return "idle";
  }
}

struct OpenParams {
  std::string device_id;
  std::string url;
  int64_t start_ms = 0;
  bool bit_perfect = false;
  bool autoplay = true;
};

struct Session {
  std::atomic<bool> stop{false};
  std::atomic<bool> paused{false};
  std::atomic<bool> decode_done{false};
  std::atomic<int64_t> seek_target_ms{-1};
  std::atomic<int> state{kOpening};
  std::atomic<float> gain{1.0f};
  std::atomic<int64_t> position_ms{0};
  std::atomic<uint32_t> generation{0};

  std::mutex err_mu;
  std::string error;
  void SetError(const std::string& code) {
    {
      std::lock_guard<std::mutex> lk(err_mu);
      error = code;
    }
    int prev = state.exchange(kError);
    if (prev == kError) return;
  }

  // 打开阶段写入，之后只读
  int out_rate = 0;
  int out_valid_bits = 0;
  int out_container_bits = 0;
  int out_channels = 0;
  int src_rate = 0;
  int src_channels = 0;
  int src_bits = 0;
  int dec_rate = 0;
  int dec_channels = 0;
  bool dec_float = true;
  bool resampled = false;
  bool bit_perfect = false;
  int64_t duration_ms = 0;

  HANDLE render_event = nullptr;
  HANDLE wake_event = nullptr;
  HANDLE render_done_event = nullptr;

  // WASAPI（打开线程创建，渲染线程使用并释放）
  IAudioClient* client = nullptr;
  IAudioRenderClient* render = nullptr;
  UINT32 buffer_frames = 0;
  bool use_events = true;  // 部分驱动在独占模式下不支持事件回调，退回定时轮询
  DWORD poll_ms = 5;

  // Media Foundation（打开线程创建，解码线程使用并释放）
  IMFSourceReader* reader = nullptr;

  // 音频管线（pipe_mu 保护）
  std::mutex pipe_mu;
  std::condition_variable pipe_cv;
  FloatRing ring;
  Resampler resampler;
  bool use_resampler = false;
  int64_t base_position_ms = 0;
  int64_t played_frames = 0;
  std::vector<float> decode_scratch;  // 解码线程私有（无需锁）

  // 渲染线程私有
  std::vector<float> out_float;
  std::vector<float> res_out;
  std::vector<float> raw_scratch;

  ~Session() {
    if (render_event) CloseHandle(render_event);
    if (wake_event) CloseHandle(wake_event);
    if (render_done_event) CloseHandle(render_done_event);
  }

  std::string ErrorCopy() {
    std::lock_guard<std::mutex> lk(err_mu);
    return error;
  }
};

std::mutex g_session_mu;
std::shared_ptr<Session> g_session;

/* ============================ 设备枚举 ============================ */

struct DeviceInfo {
  std::string id;
  std::string name;
  bool is_usb = false;
  bool is_default = false;
};

HRESULT EnumerateDevices(std::vector<DeviceInfo>* out) {
  out->clear();
  IMMDeviceEnumerator* enumerator = nullptr;
  HRESULT hr = CoCreateInstance(__uuidof(MMDeviceEnumerator), nullptr,
                                CLSCTX_ALL, __uuidof(IMMDeviceEnumerator),
                                reinterpret_cast<void**>(&enumerator));
  if (FAILED(hr) || !enumerator) {
    SafeRelease(&enumerator);
    return FAILED(hr) ? hr : E_FAIL;
  }

  std::wstring default_id;
  IMMDevice* def = nullptr;
  if (SUCCEEDED(enumerator->GetDefaultAudioEndpoint(eRender, eMultimedia,
                                                    &def)) &&
      def) {
    LPWSTR wid = nullptr;
    if (SUCCEEDED(def->GetId(&wid)) && wid) {
      default_id = wid;
      CoTaskMemFree(wid);
    }
    SafeRelease(&def);
  }

  IMMDeviceCollection* collection = nullptr;
  hr = enumerator->EnumAudioEndpoints(eRender, DEVICE_STATE_ACTIVE,
                                      &collection);
  SafeRelease(&enumerator);
  if (FAILED(hr) || !collection) {
    SafeRelease(&collection);
    return FAILED(hr) ? hr : E_FAIL;
  }

  UINT count = 0;
  collection->GetCount(&count);
  for (UINT i = 0; i < count; i++) {
    IMMDevice* dev = nullptr;
    if (FAILED(collection->Item(i, &dev)) || !dev) {
      SafeRelease(&dev);
      continue;
    }
    LPWSTR wid = nullptr;
    if (FAILED(dev->GetId(&wid)) || !wid) {
      SafeRelease(&dev);
      continue;
    }
    DeviceInfo info;
    const std::wstring id_w(wid);
    CoTaskMemFree(wid);
    info.id = WideToUtf8(id_w);
    info.is_default = !default_id.empty() && id_w == default_id;

    IPropertyStore* store = nullptr;
    if (SUCCEEDED(dev->OpenPropertyStore(STGM_READ, &store)) && store) {
      PROPVARIANT pv;
      PropVariantInit(&pv);
      if (SUCCEEDED(store->GetValue(kPkeyFriendlyName, &pv)) &&
          pv.vt == VT_LPWSTR && pv.pwszVal) {
        info.name = WideToUtf8(pv.pwszVal);
      }
      PropVariantClear(&pv);
      PropVariantInit(&pv);
      std::wstring enumerator_name;
      if (SUCCEEDED(store->GetValue(kPkeyEnumeratorName, &pv)) &&
          pv.vt == VT_LPWSTR && pv.pwszVal) {
        enumerator_name = pv.pwszVal;
      }
      PropVariantClear(&pv);
      SafeRelease(&store);
      if (_wcsicmp(enumerator_name.c_str(), L"USB") == 0) {
        info.is_usb = true;
      }
    }
    if (info.name.empty()) info.name = "音频输出设备";
    out->push_back(info);
    SafeRelease(&dev);
  }
  SafeRelease(&collection);

  std::sort(out->begin(), out->end(),
            [](const DeviceInfo& a, const DeviceInfo& b) {
              if (a.is_usb != b.is_usb) return a.is_usb > b.is_usb;
              if (a.is_default != b.is_default) return a.is_default > b.is_default;
              return a.name < b.name;
            });
  return S_OK;
}

std::string ListDevicesJson() {
  std::string out = "{\"devices\":[";
  std::vector<DeviceInfo> devices;
  if (SUCCEEDED(EnumerateDevices(&devices))) {
    bool first = true;
    for (const auto& d : devices) {
      if (!first) out += ",";
      first = false;
      out += "{\"id\":\"" + JsonEscape(d.id) + "\",\"name\":\"" +
             JsonEscape(d.name) + "\",\"vendorId\":0,\"productId\":0," +
             "\"hasPermission\":true,\"isUsb\":" +
             (d.is_usb ? "true" : "false") + ",\"isDefault\":" +
             (d.is_default ? "true" : "false") + "}";
    }
  }
  out += "]}";
  return out;
}

/* ============================ 解码器创建 ============================ */

HRESULT CreateReaderForUrl(const std::string& url, IMFSourceReader** out) {
  const std::wstring wurl = Utf8ToWide(url);
  if (url.rfind("http://", 0) == 0 || url.rfind("https://", 0) == 0 ||
      url.rfind("file://", 0) == 0) {
    return MFCreateSourceReaderFromURL(wurl.c_str(), nullptr, out);
  }
  IStream* stream = nullptr;
  HRESULT hr = SHCreateStreamOnFileEx(
      wurl.c_str(), STGM_READ | STGM_SHARE_DENY_NONE, FILE_ATTRIBUTE_NORMAL,
      FALSE, nullptr, &stream);
  if (FAILED(hr) || !stream) {
    SafeRelease(&stream);
    return FAILED(hr) ? hr : E_FAIL;
  }
  IMFByteStream* byte_stream = nullptr;
  hr = MFCreateMFByteStreamOnStream(stream, &byte_stream);
  SafeRelease(&stream);
  if (FAILED(hr) || !byte_stream) {
    SafeRelease(&byte_stream);
    return FAILED(hr) ? hr : E_FAIL;
  }
  hr = MFCreateSourceReaderFromByteStream(byte_stream, nullptr, out);
  SafeRelease(&byte_stream);
  return hr;
}

HRESULT SetPcmOutputType(IMFSourceReader* reader, int rate, int ch,
                         bool float_out) {
  IMFMediaType* type = nullptr;
  HRESULT hr = MFCreateMediaType(&type);
  if (FAILED(hr) || !type) return FAILED(hr) ? hr : E_FAIL;
  const UINT32 bits = float_out ? 32 : 16;
  hr = type->SetGUID(MF_MT_MAJOR_TYPE, MFMediaType_Audio);
  if (SUCCEEDED(hr)) {
    hr = type->SetGUID(MF_MT_SUBTYPE,
                       float_out ? MFAudioFormat_Float : MFAudioFormat_PCM);
  }
  if (SUCCEEDED(hr)) {
    hr = type->SetUINT32(MF_MT_AUDIO_NUM_CHANNELS, (UINT32)ch);
  }
  if (SUCCEEDED(hr)) {
    hr = type->SetUINT32(MF_MT_AUDIO_SAMPLES_PER_SECOND, (UINT32)rate);
  }
  if (SUCCEEDED(hr)) hr = type->SetUINT32(MF_MT_AUDIO_BITS_PER_SAMPLE, bits);
  if (SUCCEEDED(hr)) {
    hr = type->SetUINT32(MF_MT_AUDIO_BLOCK_ALIGNMENT,
                         (UINT32)(ch * (int)(bits / 8)));
  }
  if (SUCCEEDED(hr)) {
    hr = type->SetUINT32(MF_MT_AUDIO_AVG_BYTES_PER_SECOND,
                         (UINT32)rate * (UINT32)ch * (bits / 8));
  }
  if (SUCCEEDED(hr)) {
    hr = type->SetUINT32(MF_MT_ALL_SAMPLES_INDEPENDENT, TRUE);
  }
  if (SUCCEEDED(hr)) {
    hr = reader->SetCurrentMediaType(
        (DWORD)MF_SOURCE_READER_FIRST_AUDIO_STREAM, nullptr, type);
  }
  SafeRelease(&type);
  return hr;
}

void SeekReader(IMFSourceReader* reader, int64_t ms) {
  PROPVARIANT pos;
  PropVariantInit(&pos);
  pos.vt = VT_I8;
  pos.hVal.QuadPart = ms * 10000;
  reader->SetCurrentPosition(GUID_NULL, pos);
  PropVariantClear(&pos);
}

/* ============================ WASAPI 格式协商 ============================ */

WAVEFORMATEXTENSIBLE MakeWfx(int rate, int ch, int container_bits,
                             int valid_bits) {
  WAVEFORMATEXTENSIBLE w;
  ZeroMemory(&w, sizeof(w));
  w.Format.wFormatTag = WAVE_FORMAT_EXTENSIBLE;
  w.Format.nChannels = (WORD)ch;
  w.Format.nSamplesPerSec = (DWORD)rate;
  w.Format.wBitsPerSample = (WORD)container_bits;
  w.Format.nBlockAlign = (WORD)(ch * container_bits / 8);
  w.Format.nAvgBytesPerSec = (DWORD)rate * w.Format.nBlockAlign;
  w.Format.cbSize =
      (WORD)(sizeof(WAVEFORMATEXTENSIBLE) - sizeof(WAVEFORMATEX));
  w.Samples.wValidBitsPerSample = (WORD)valid_bits;
  w.dwChannelMask = ch == 1 ? 0x4 : (ch == 2 ? 0x3 : 0);
  w.SubFormat = kSubtypePcm;
  return w;
}

struct BitVariant {
  int container;
  int valid;
};

std::vector<BitVariant> BitVariants(int src_bits) {
  if (src_bits <= 16) {
    return {{16, 16}, {32, 24}, {24, 24}, {32, 32}};
  }
  if (src_bits <= 24) {
    return {{32, 24}, {24, 24}, {32, 32}, {16, 16}};
  }
  return {{32, 32}, {32, 24}, {24, 24}, {16, 16}};
}

std::vector<int> RateOrder(int src_rate) {
  const int kRates[] = {44100, 88200, 176400, 352800,
                        48000, 96000, 192000, 384000};
  std::vector<int> rates;
  for (int r : kRates) rates.push_back(r);
  if (std::find(rates.begin(), rates.end(), src_rate) == rates.end()) {
    rates.push_back(src_rate);
  }
  auto family = [](int r) -> int {
    double d1 = std::fabs(std::log((double)r / 44100.0));
    double d2 = std::fabs(std::log((double)r / 48000.0));
    return d1 <= d2 ? 0 : 1;
  };
  const int src_family = family(src_rate);
  std::sort(rates.begin(), rates.end(), [&](int a, int b) {
    if (a == src_rate || b == src_rate) return a == src_rate;
    int fa = family(a) == src_family ? 0 : 1;
    int fb = family(b) == src_family ? 0 : 1;
    if (fa != fb) return fa < fb;
    double da = std::fabs(std::log((double)a / (double)src_rate));
    double db = std::fabs(std::log((double)b / (double)src_rate));
    if (std::fabs(da - db) > 1e-12) return da < db;
    return a < b;
  });
  return rates;
}

/* ============================ PCM 输出转换 ============================ */

inline double ClampDouble(double x, double lo, double hi) {
  if (x < lo) return lo;
  if (x > hi) return hi;
  return x;
}

void ConvertToDevicePcm(const float* src, UINT32 frames, int ch, int valid_bits,
                        int container_bits, float gain, BYTE* dst) {
  const size_t total = (size_t)frames * (size_t)ch;
  const double g = (double)gain;
  if (container_bits == 16) {
    int16_t* o = reinterpret_cast<int16_t*>(dst);
    for (size_t i = 0; i < total; i++) {
      double x = ClampDouble((double)src[i] * g, -1.0, 1.0);
      long long v = (long long)std::llround(x * 32768.0);
      if (v > 32767) v = 32767;
      if (v < -32768) v = -32768;
      o[i] = (int16_t)v;
    }
  } else if (container_bits == 24) {
    for (size_t i = 0; i < total; i++) {
      double x = ClampDouble((double)src[i] * g, -1.0, 1.0);
      long long v = (long long)std::llround(x * 8388608.0);
      if (v > 8388607) v = 8388607;
      if (v < -8388608) v = -8388608;
      const int32_t iv = (int32_t)v;
      dst[i * 3] = (BYTE)(iv & 0xFF);
      dst[i * 3 + 1] = (BYTE)((iv >> 8) & 0xFF);
      dst[i * 3 + 2] = (BYTE)((iv >> 16) & 0xFF);
    }
  } else if (container_bits == 32) {
    int32_t* o = reinterpret_cast<int32_t*>(dst);
    if (valid_bits <= 24) {
      for (size_t i = 0; i < total; i++) {
        double x = ClampDouble((double)src[i] * g, -1.0, 1.0);
        long long v = (long long)std::llround(x * 8388608.0);
        if (v > 8388607) v = 8388607;
        if (v < -8388608) v = -8388608;
        o[i] = (int32_t)((uint32_t)(int32_t)v << 8);
      }
    } else {
      for (size_t i = 0; i < total; i++) {
        double x = ClampDouble((double)src[i] * g, -1.0, 1.0);
        double scaled = x * 2147483648.0;
        long long v = (long long)std::llround(scaled);
        if (v > 2147483647LL) v = 2147483647LL;
        if (v < -2147483648LL) v = -2147483648LL;
        o[i] = (int32_t)v;
      }
    }
  }
}

/* ============================ 打开会话（后台线程） ============================ */

void FailOpen(const std::shared_ptr<Session>& s, const std::string& code) {
  s->SetError(code);
  if (s->render) {
    s->render->Release();
    s->render = nullptr;
  }
  if (s->client) {
    s->client->Release();
    s->client = nullptr;
  }
  if (s->reader) {
    s->reader->Release();
    s->reader = nullptr;
  }
  if (s->render_done_event) SetEvent(s->render_done_event);
}

// 尽量读取源音频参数；成功返回 true。
bool OpenSourceReader(const std::shared_ptr<Session>& s,
                      const OpenParams& params) {
  IMFSourceReader* reader = nullptr;
  HRESULT hr = CreateReaderForUrl(params.url, &reader);
  if (FAILED(hr) || !reader) {
    SafeRelease(&reader);
    return false;
  }
  s->reader = reader;

  hr = reader->SetStreamSelection((DWORD)MF_SOURCE_READER_ALL_STREAMS, FALSE);
  if (SUCCEEDED(hr)) {
    hr = reader->SetStreamSelection(
        (DWORD)MF_SOURCE_READER_FIRST_AUDIO_STREAM, TRUE);
  }
  if (FAILED(hr)) return false;

  IMFMediaType* native = nullptr;
  hr = reader->GetNativeMediaType(
      (DWORD)MF_SOURCE_READER_FIRST_AUDIO_STREAM, 0, &native);
  if (FAILED(hr) || !native) {
    SafeRelease(&native);
    return false;
  }
  UINT32 rate = MFGetAttributeUINT32(native, MF_MT_AUDIO_SAMPLES_PER_SECOND, 0);
  UINT32 channels = MFGetAttributeUINT32(native, MF_MT_AUDIO_NUM_CHANNELS, 0);
  UINT32 bits = MFGetAttributeUINT32(native, MF_MT_AUDIO_BITS_PER_SAMPLE, 0);
  SafeRelease(&native);

  if (rate < 8000 || rate > 768000 || channels < 1 || channels > 2) {
    return false;
  }
  if (bits == 0 || bits > 32) bits = 16;
  s->src_rate = (int)rate;
  s->src_channels = (int)channels;
  s->src_bits = (int)bits;

  // 优先请求 float32 PCM（保留解码精度），失败退回 16bit PCM。
  hr = SetPcmOutputType(reader, s->src_rate, s->src_channels, true);
  s->dec_float = SUCCEEDED(hr);
  if (FAILED(hr)) {
    hr = SetPcmOutputType(reader, s->src_rate, s->src_channels, false);
    if (FAILED(hr)) return false;
  }

  IMFMediaType* current = nullptr;
  if (SUCCEEDED(reader->GetCurrentMediaType(
          (DWORD)MF_SOURCE_READER_FIRST_AUDIO_STREAM, &current)) &&
      current) {
    GUID sub = GUID_NULL;
    current->GetGUID(MF_MT_SUBTYPE, &sub);
    if (IsEqualGUID(sub, MFAudioFormat_Float)) {
      s->dec_float = true;
    } else {
      UINT32 actual_bits =
          MFGetAttributeUINT32(current, MF_MT_AUDIO_BITS_PER_SAMPLE, 16);
      if (IsEqualGUID(sub, MFAudioFormat_PCM) && actual_bits == 16) {
        s->dec_float = false;
      } else {
        SafeRelease(&current);
        return false;
      }
    }
    SafeRelease(&current);
  }
  s->dec_rate = s->src_rate;
  s->dec_channels = s->src_channels;

  PROPVARIANT pv;
  PropVariantInit(&pv);
  int64_t duration_ms = 0;
  if (SUCCEEDED(reader->GetPresentationAttribute(
          (DWORD)MF_SOURCE_READER_MEDIASOURCE, MF_PD_DURATION, &pv))) {
    if (pv.vt == VT_UI8) {
      duration_ms = (int64_t)(pv.uhVal.QuadPart / 10000);
    } else if (pv.vt == VT_I8) {
      duration_ms = (int64_t)(pv.hVal.QuadPart / 10000);
    }
  }
  PropVariantClear(&pv);
  s->duration_ms = duration_ms > 0 ? duration_ms : 0;

  if (params.start_ms > 0) SeekReader(reader, params.start_ms);
  return true;
}

bool OpenWasapi(const std::shared_ptr<Session>& s, const OpenParams& params) {
  IMMDeviceEnumerator* enumerator = nullptr;
  HRESULT hr = CoCreateInstance(__uuidof(MMDeviceEnumerator), nullptr,
                                CLSCTX_ALL, __uuidof(IMMDeviceEnumerator),
                                reinterpret_cast<void**>(&enumerator));
  if (FAILED(hr) || !enumerator) {
    SafeRelease(&enumerator);
    return false;
  }
  IMMDevice* device = nullptr;
  if (params.device_id.empty()) {
    hr = enumerator->GetDefaultAudioEndpoint(eRender, eMultimedia, &device);
  } else {
    const std::wstring wid = Utf8ToWide(params.device_id);
    hr = enumerator->GetDevice(wid.c_str(), &device);
  }
  SafeRelease(&enumerator);
  if (FAILED(hr) || !device) {
    SafeRelease(&device);
    return false;
  }

  IAudioClient* client = nullptr;
  hr = device->Activate(__uuidof(IAudioClient), CLSCTX_ALL, nullptr,
                        reinterpret_cast<void**>(&client));
  SafeRelease(&device);
  if (FAILED(hr) || !client) {
    SafeRelease(&client);
    return false;
  }
  s->client = client;

  // 格式协商：严格比特完美 pass（源采样率、源声道、位深不低于源）→ 普通 pass。
  const std::vector<int> rate_order = RateOrder(s->src_rate);
  const std::vector<BitVariant> variants = BitVariants(s->src_bits);
  WAVEFORMATEXTENSIBLE chosen;
  ZeroMemory(&chosen, sizeof(chosen));
  bool have_format = false;
  bool chosen_bit_perfect = false;
  const int first_pass =
      (params.bit_perfect && (s->dec_float || s->src_bits <= 16)) ? 0 : 1;
  for (int pass = first_pass; pass < 2 && !have_format; pass++) {
    for (int rate : rate_order) {
      if (have_format) break;
      std::vector<int> chans;
      if (s->src_channels == 1) {
        if (pass == 0) {
          chans.push_back(1);
        } else {
          chans.push_back(1);
          chans.push_back(2);
        }
      } else {
        chans.push_back(s->src_channels);
      }
      for (int ch : chans) {
        if (have_format) break;
        for (const BitVariant& bv : variants) {
          if (pass == 0) {
            if (rate != s->src_rate || ch != s->src_channels ||
                bv.valid < s->src_bits) {
              continue;
            }
          }
          WAVEFORMATEXTENSIBLE wfx =
              MakeWfx(rate, ch, bv.container, bv.valid);
          WAVEFORMATEX* closest = nullptr;
          HRESULT fr = client->IsFormatSupported(AUDCLNT_SHAREMODE_EXCLUSIVE,
                                                 &wfx.Format, &closest);
          if (closest) CoTaskMemFree(closest);
          if (fr == S_OK) {
            chosen = wfx;
            chosen_bit_perfect = (pass == 0);
            have_format = true;
            break;
          }
        }
      }
    }
  }
  if (!have_format) return false;

  s->out_rate = (int)chosen.Format.nSamplesPerSec;
  s->out_channels = (int)chosen.Format.nChannels;
  s->out_valid_bits = (int)chosen.Samples.wValidBitsPerSample;
  s->out_container_bits = (int)chosen.Format.wBitsPerSample;
  s->bit_perfect = chosen_bit_perfect;
  s->resampled = s->out_rate != s->src_rate;

  REFERENCE_TIME default_period = 0, min_period = 0;
  client->GetDevicePeriod(&default_period, &min_period);
  if (default_period <= 0) default_period = 100000;  // 10ms
  REFERENCE_TIME periods = (400000 + default_period - 1) / default_period;
  if (periods < 2) periods = 2;
  REFERENCE_TIME buffer_duration = periods * default_period;

  // 优先事件回调；部分独占驱动不支持 AUDCLNT_STREAMFLAGS_EVENTCALLBACK
  //（返回 AUDCLNT_E_INVALID_STREAM_FLAG 等），此时退回定时轮询填充。
  REFERENCE_TIME actual_duration = buffer_duration;
  hr = client->Initialize(AUDCLNT_SHAREMODE_EXCLUSIVE,
                          AUDCLNT_STREAMFLAGS_EVENTCALLBACK, buffer_duration, 0,
                          &chosen.Format, nullptr);
  bool use_events = SUCCEEDED(hr);
  if (!use_events) {
    hr = client->Initialize(AUDCLNT_SHAREMODE_EXCLUSIVE, 0, buffer_duration, 0,
                            &chosen.Format, nullptr);
    if (FAILED(hr)) {
      REFERENCE_TIME attempts[3] = {default_period * 2, default_period * 4,
                                    default_period};
      for (REFERENCE_TIME d : attempts) {
        hr = client->Initialize(AUDCLNT_SHAREMODE_EXCLUSIVE, 0, d, 0,
                                &chosen.Format, nullptr);
        if (SUCCEEDED(hr)) {
          actual_duration = d;
          break;
        }
      }
    }
  }
  if (FAILED(hr)) return false;
  s->use_events = use_events;
  {
    double buf_ms = (double)actual_duration / 10000.0;
    long long pm = (long long)(buf_ms / 8.0);
    if (pm < 2) pm = 2;
    if (pm > 10) pm = 10;
    s->poll_ms = (DWORD)pm;
  }

  if (use_events) {
    hr = client->SetEventHandle(s->render_event);
    if (FAILED(hr)) return false;
  }
  hr = client->GetBufferSize(&s->buffer_frames);
  if (FAILED(hr) || s->buffer_frames == 0) return false;
  hr = client->GetService(__uuidof(IAudioRenderClient),
                          reinterpret_cast<void**>(&s->render));
  if (FAILED(hr) || !s->render) return false;
  return true;
}

/* ============================ 解码线程 ============================ */

void DecodeThread(std::shared_ptr<Session> s) {
  CoInitializeEx(nullptr, COINIT_MULTITHREADED);
  const int ch = s->dec_channels;
  const int bytes_per_frame = ch * (s->dec_float ? 4 : 2);

  while (!s->stop.load()) {
    // 处理 seek 请求（管线已在 DoSeek 里清空重置，这里只移动解码器位置）
    const int64_t seek_ms = s->seek_target_ms.exchange(-1);
    if (seek_ms >= 0) {
      if (s->reader) SeekReader(s->reader, seek_ms);
      {
        std::lock_guard<std::mutex> lk(s->pipe_mu);
        s->decode_done.store(false);
        s->pipe_cv.notify_all();
      }
      continue;
    }

    if (s->decode_done.load()) {
      std::unique_lock<std::mutex> lk(s->pipe_mu);
      s->pipe_cv.wait_for(lk, std::chrono::milliseconds(40));
      continue;
    }

    // 背压：环形缓冲空闲不足 250ms 时等待
    {
      std::unique_lock<std::mutex> lk(s->pipe_mu);
      const int free_frames =
          (int)s->ring.capacity() - s->ring.availableLocked();
      const int threshold = std::max(4096, s->dec_rate / 4);
      if (free_frames < threshold) {
        s->pipe_cv.wait_for(lk, std::chrono::milliseconds(15));
        continue;
      }
    }

    const uint32_t gen_before = s->generation.load();
    DWORD flags = 0;
    LONGLONG timestamp = 0;
    IMFSample* sample = nullptr;
    HRESULT hr = s->reader->ReadSample(
        (DWORD)MF_SOURCE_READER_FIRST_AUDIO_STREAM, 0, nullptr, &flags,
        &timestamp, &sample);
    if (s->stop.load()) {
      SafeRelease(&sample);
      break;
    }
    if (FAILED(hr)) {
      SafeRelease(&sample);
      s->SetError("decode_failed");
      break;
    }

    if (sample) {
      // 读样本期间发生了 seek：丢弃该样本
      if (s->seek_target_ms.load() < 0 &&
          s->generation.load() == gen_before) {
        IMFMediaBuffer* buffer = nullptr;
        if (SUCCEEDED(sample->ConvertToContiguousBuffer(&buffer)) && buffer) {
          BYTE* data = nullptr;
          DWORD max_len = 0, cur_len = 0;
          if (SUCCEEDED(buffer->Lock(&data, &max_len, &cur_len)) && data) {
            const int frames = (int)(cur_len / (DWORD)bytes_per_frame);
            if (frames > 0) {
              s->decode_scratch.resize((size_t)frames * (size_t)ch);
              if (s->dec_float) {
                std::memcpy(s->decode_scratch.data(), data,
                            (size_t)frames * (size_t)ch * sizeof(float));
              } else {
                const int16_t* src = reinterpret_cast<const int16_t*>(data);
                const size_t total = (size_t)frames * (size_t)ch;
                for (size_t i = 0; i < total; i++) {
                  s->decode_scratch[i] = (float)src[i] / 32768.0f;
                }
              }
              int offset = 0;
              while (offset < frames && !s->stop.load()) {
                if (s->seek_target_ms.load() >= 0 ||
                    s->generation.load() != gen_before) {
                  break;  // 被 seek 打断，剩余样本丢弃
                }
                int wrote = 0;
                {
                  std::unique_lock<std::mutex> lk(s->pipe_mu);
                  const int free_frames =
                      (int)s->ring.capacity() - s->ring.availableLocked();
                  if (free_frames > 0) {
                    wrote = s->ring.writeLocked(
                        s->decode_scratch.data() + (size_t)offset * (size_t)ch,
                        frames - offset);
                    s->pipe_cv.notify_all();
                  } else {
                    s->pipe_cv.wait_for(lk, std::chrono::milliseconds(10));
                  }
                }
                offset += wrote;
              }
            }
            buffer->Unlock();
          }
          SafeRelease(&buffer);
        }
      }
      SafeRelease(&sample);
    }

    if ((flags & (DWORD)MF_SOURCE_READERF_ENDOFSTREAM) != 0) {
      // 样本处理完后才标记结束
      if (s->seek_target_ms.load() < 0) {
        std::lock_guard<std::mutex> lk(s->pipe_mu);
        s->decode_done.store(true);
        s->pipe_cv.notify_all();
      }
    }
  }

  if (s->reader) {
    s->reader->Release();
    s->reader = nullptr;
  }
  CoUninitialize();
}

/* ============================ 渲染线程 ============================ */

void MapChannels(const float* src, int src_ch, float* dst, int dst_ch,
                 int frames) {
  if (src_ch == dst_ch) {
    std::memcpy(dst, src, sizeof(float) * (size_t)frames * (size_t)src_ch);
    return;
  }
  for (int i = 0; i < frames; i++) {
    const float* sp = src + (size_t)i * (size_t)src_ch;
    float* dp = dst + (size_t)i * (size_t)dst_ch;
    if (src_ch == 1 && dst_ch == 2) {
      dp[0] = sp[0];
      dp[1] = sp[0];
    } else if (src_ch == 2 && dst_ch == 1) {
      dp[0] = 0.5f * (sp[0] + sp[1]);
    } else {
      for (int c = 0; c < dst_ch; c++) dp[c] = c < src_ch ? sp[c] : 0.0f;
    }
  }
}

void RenderThread(std::shared_ptr<Session> s) {
  CoInitializeEx(nullptr, COINIT_MULTITHREADED);
  bool started = false;

  auto finish = [&]() {
    if (s->client) {
      s->client->Stop();
    }
    if (s->render) {
      s->render->Release();
      s->render = nullptr;
    }
    if (s->client) {
      s->client->Release();
      s->client = nullptr;
    }
    CoUninitialize();
    if (s->render_done_event) SetEvent(s->render_done_event);
  };

  if (s->stop.load()) {
    finish();
    return;
  }

  // 预缓冲：至少 100ms 或已解码结束 / 出错
  const int prefill = std::max(1024, s->dec_rate / 10);
  while (!s->stop.load()) {
    if (s->state.load() == kError) {
      finish();
      return;
    }
    int avail = 0;
    bool done = false;
    {
      std::lock_guard<std::mutex> lk(s->pipe_mu);
      avail = s->ring.availableLocked();
      done = s->decode_done.load();
    }
    if (avail >= prefill || done) break;
    WaitForSingleObject(s->wake_event, 10);
  }
  if (s->stop.load() || s->state.load() == kError) {
    finish();
    return;
  }

  int64_t silent_since = 0;
  while (!s->stop.load()) {
    const int st = s->state.load();
    if (st == kError) break;

    if (s->paused.load()) {
      if (started && s->client) {
        s->client->Stop();
        started = false;
      }
      const int cur = s->state.load();
      if (cur == kPlaying || cur == kOpening) s->state.store(kPaused);
      WaitForSingleObject(s->wake_event, 30);
      continue;
    }

    if (s->state.load() == kCompleted) {
      if (started && s->client) {
        s->client->Stop();
        started = false;
      }
      WaitForSingleObject(s->wake_event, 30);
      continue;
    }

    if (!started) {
      HRESULT shr = s->client->Start();
      if (FAILED(shr)) {
        s->SetError("device_start_failed");
        break;
      }
      started = true;
      if (s->state.load() == kOpening) s->state.store(kPlaying);
    }

    if (s->use_events) {
      HANDLE handles[2] = {s->render_event, s->wake_event};
      const DWORD wr = WaitForMultipleObjects(2, handles, FALSE, 30);
      if (s->stop.load()) break;
      if (wr == WAIT_TIMEOUT) continue;
      if (s->paused.load() || s->state.load() == kCompleted ||
          s->state.load() == kError) {
        continue;
      }
    } else {
      WaitForSingleObject(s->wake_event, s->poll_ms);
      if (s->stop.load()) break;
      if (s->paused.load() || s->state.load() == kCompleted ||
          s->state.load() == kError) {
        continue;
      }
    }

    UINT32 padding = 0;
    HRESULT hr = s->client->GetCurrentPadding(&padding);
    if (FAILED(hr)) {
      s->SetError("device_removed");
      break;
    }
    if (padding >= s->buffer_frames) continue;
    const UINT32 frames = s->buffer_frames - padding;

    int got = 0;
    {
      std::lock_guard<std::mutex> lk(s->pipe_mu);
      if (s->use_resampler) {
        const int need_in =
            (int)(((int64_t)(frames + 4) * (int64_t)s->dec_rate +
                   (int64_t)s->out_rate - 1) /
                  (int64_t)s->out_rate) +
            4;
        const int avail = s->ring.availableLocked();
        const int take = avail < need_in ? avail : need_in;
        if (take > 0) {
          s->raw_scratch.resize((size_t)take * (size_t)s->dec_channels);
          s->ring.readMappedLocked(s->raw_scratch.data(), take,
                                   s->dec_channels);
          s->resampler.push(s->raw_scratch.data(), take);
        }
        s->res_out.resize((size_t)frames * (size_t)s->dec_channels);
        got = s->resampler.produce(s->res_out.data(), (int)frames);
        if (got > 0) {
          MapChannels(s->res_out.data(), s->dec_channels, s->out_float.data(),
                      s->out_channels, got);
        }
        if (got < (int)frames) {
          std::memset(s->out_float.data() +
                          (size_t)got * (size_t)s->out_channels,
                      0,
                      sizeof(float) * (size_t)((int)frames - got) *
                          (size_t)s->out_channels);
        }
      } else {
        got = s->ring.readMappedLocked(s->out_float.data(), (int)frames,
                                       s->out_channels);
        if (got < (int)frames) {
          std::memset(s->out_float.data() +
                          (size_t)got * (size_t)s->out_channels,
                      0,
                      sizeof(float) * (size_t)((int)frames - got) *
                          (size_t)s->out_channels);
        }
      }
      s->played_frames += got;
      const int64_t pos =
          s->base_position_ms +
          (s->played_frames * 1000) / (int64_t)s->out_rate;
      s->position_ms.store(pos);
      s->pipe_cv.notify_all();
    }

    float gain = s->bit_perfect ? 1.0f : s->gain.load();
    if (gain < 0.0f) gain = 0.0f;
    if (gain > 1.0f) gain = 1.0f;
    BYTE* dst = nullptr;
    hr = s->render->GetBuffer(frames, &dst);
    if (FAILED(hr) || !dst) {
      s->SetError("device_removed");
      break;
    }
    ConvertToDevicePcm(s->out_float.data(), frames, s->out_channels,
                       s->out_valid_bits, s->out_container_bits, gain, dst);
    hr = s->render->ReleaseBuffer(frames, 0);
    if (FAILED(hr)) {
      s->SetError("device_removed");
      break;
    }

    // 完成判定：解码结束且连续 350ms 没有产出任何真实样本
    if (s->decode_done.load() && got == 0) {
      const int64_t now = NowMs();
      if (silent_since == 0) {
        silent_since = now;
      } else if (now - silent_since >= 350) {
        silent_since = 0;
        if (started && s->client) {
          s->client->Stop();
          started = false;
        }
        s->state.store(kCompleted);
      }
    } else {
      silent_since = 0;
    }
  }

  finish();
}

/* ============================ 打开流程入口 ============================ */

void RunOpen(const std::shared_ptr<Session>& s, OpenParams params,
             const std::shared_ptr<Session>& old) {
  CoInitializeEx(nullptr, COINIT_MULTITHREADED);

  if (old) {
    old->stop.store(true);
    if (old->wake_event) SetEvent(old->wake_event);
    {
      std::lock_guard<std::mutex> lk(old->pipe_mu);
      old->pipe_cv.notify_all();
    }
    if (old->render_done_event) {
      WaitForSingleObject(old->render_done_event, 1500);
    }
  }

  if (s->stop.load()) {
    FailOpen(s, "stopped");
    CoUninitialize();
    return;
  }

  if (!EnsureMfStarted()) {
    FailOpen(s, "decoder_unavailable");
    CoUninitialize();
    return;
  }
  if (!OpenSourceReader(s, params)) {
    FailOpen(s, "decoder_unavailable");
    CoUninitialize();
    return;
  }
  if (s->stop.load()) {
    FailOpen(s, "stopped");
    CoUninitialize();
    return;
  }
  if (!OpenWasapi(s, params)) {
    FailOpen(s, "no_compatible_output_format");
    CoUninitialize();
    return;
  }
  if (s->stop.load()) {
    FailOpen(s, "stopped");
    CoUninitialize();
    return;
  }

  // 环形缓冲（约 3 秒，上限 64MiB）
  size_t cap_frames = (size_t)s->dec_rate * 3u;
  const size_t max_frames =
      (64u * 1024u * 1024u) /
      (sizeof(float) * (size_t)std::max(1, s->dec_channels));
  if (cap_frames > max_frames) cap_frames = max_frames;
  if (cap_frames < 8192) cap_frames = 8192;
  s->ring.init(s->dec_channels, cap_frames);

  s->use_resampler = s->dec_rate != s->out_rate;
  if (s->use_resampler) {
    if (!s->resampler.init(s->dec_rate, s->out_rate, s->dec_channels)) {
      FailOpen(s, "no_compatible_output_format");
      CoUninitialize();
      return;
    }
  }
  s->out_float.assign((size_t)s->buffer_frames * (size_t)s->out_channels,
                      0.0f);
  s->base_position_ms = params.start_ms > 0 ? params.start_ms : 0;
  s->played_frames = 0;
  s->position_ms.store(s->base_position_ms);
  s->gain.store(1.0f);
  s->paused.store(!params.autoplay);
  s->state.store(kOpening);

  // 线程共享持有会话，退出时各自释放自己负责的 COM 对象
  std::thread(DecodeThread, s).detach();
  std::thread(RenderThread, s).detach();

  CoUninitialize();
}

/* ============================ 控制方法 ============================ */

std::shared_ptr<Session> CurrentSession() {
  std::lock_guard<std::mutex> lk(g_session_mu);
  return g_session;
}

std::string PollJson() {
  const auto s = CurrentSession();
  if (!s) return "{\"state\":\"idle\"}";
  const int st = s->state.load();
  const std::string err = s->ErrorCopy();
  char head[128];
  snprintf(head, sizeof(head), "{\"state\":\"%s\",", StateName(st));
  std::string out = head;
  char buf[512];
  snprintf(buf, sizeof(buf),
           "\"positionMs\":%lld,\"durationMs\":%lld,\"error\":\"%s\","
           "\"rate\":%d,\"bits\":%d,\"channels\":%d,\"srcRate\":%d,"
           "\"srcChannels\":%d,\"srcBits\":%d,\"resampled\":%s,"
           "\"bitPerfect\":%s,\"exclusive\":true,\"rateSettable\":true}",
           (long long)s->position_ms.load(), (long long)s->duration_ms,
           JsonEscape(err).c_str(), s->out_rate, s->out_valid_bits,
           s->out_channels, s->src_rate, s->src_channels, s->src_bits,
           s->resampled ? "true" : "false",
           s->bit_perfect ? "true" : "false");
  out += buf;
  return out;
}

void StartOpen(const OpenParams& params) {
  std::shared_ptr<Session> old;
  auto s = std::make_shared<Session>();
  s->state.store(kOpening);
  s->render_event = CreateEventW(nullptr, FALSE, FALSE, nullptr);
  s->wake_event = CreateEventW(nullptr, FALSE, FALSE, nullptr);
  s->render_done_event = CreateEventW(nullptr, TRUE, FALSE, nullptr);
  if (!s->render_event || !s->wake_event || !s->render_done_event) {
    s->SetError("open_failed");
    return;
  }
  {
    std::lock_guard<std::mutex> lk(g_session_mu);
    old = g_session;
    g_session = s;
  }
  std::thread(RunOpen, s, params, old).detach();
}

void DoPlay() {
  const auto s = CurrentSession();
  if (!s) return;
  s->paused.store(false);
  const int st = s->state.load();
  if (st == kPaused) {
    s->state.store(kPlaying);
  } else if (st == kCompleted) {
    // 从头重播由 Dart 先 seek(0)，再调用 play
    s->state.store(kPlaying);
  }
  if (s->wake_event) SetEvent(s->wake_event);
}

void DoPause() {
  const auto s = CurrentSession();
  if (!s) return;
  s->paused.store(true);
  if (s->state.load() == kPlaying) s->state.store(kPaused);
  if (s->wake_event) SetEvent(s->wake_event);
}

void DoSeek(int64_t ms) {
  const auto s = CurrentSession();
  if (!s) return;
  if (ms < 0) ms = 0;
  {
    std::lock_guard<std::mutex> lk(s->pipe_mu);
    s->ring.reset();
    if (s->use_resampler) s->resampler.reset();
    s->base_position_ms = ms;
    s->played_frames = 0;
    s->generation.fetch_add(1);
    s->position_ms.store(ms);
    s->decode_done.store(false);
    s->pipe_cv.notify_all();
  }
  if (s->state.load() == kCompleted) s->state.store(kPaused);
  s->seek_target_ms.store(ms);
  if (s->wake_event) SetEvent(s->wake_event);
}

void DoStop() {
  std::shared_ptr<Session> s;
  {
    std::lock_guard<std::mutex> lk(g_session_mu);
    s = g_session;
    g_session.reset();
  }
  if (!s) return;
  s->stop.store(true);
  s->paused.store(false);
  if (s->wake_event) SetEvent(s->wake_event);
  {
    std::lock_guard<std::mutex> lk(s->pipe_mu);
    s->pipe_cv.notify_all();
  }
  s->state.store(kIdle);
}

/* ============================ 参数解析 ============================ */

std::string GetStringArg(const flutter::EncodableMap* args, const char* key,
                         const std::string& def = std::string()) {
  if (!args) return def;
  const auto it = args->find(flutter::EncodableValue(key));
  if (it == args->end()) return def;
  if (const auto* v = std::get_if<std::string>(&it->second)) return *v;
  return def;
}

int64_t GetIntArg(const flutter::EncodableMap* args, const char* key,
                  int64_t def) {
  if (!args) return def;
  const auto it = args->find(flutter::EncodableValue(key));
  if (it == args->end()) return def;
  if (const auto* v = std::get_if<int32_t>(&it->second)) return *v;
  if (const auto* v = std::get_if<int64_t>(&it->second)) return *v;
  if (const auto* v = std::get_if<double>(&it->second)) return (int64_t)*v;
  return def;
}

bool GetBoolArg(const flutter::EncodableMap* args, const char* key,
                bool def) {
  if (!args) return def;
  const auto it = args->find(flutter::EncodableValue(key));
  if (it == args->end()) return def;
  if (const auto* v = std::get_if<bool>(&it->second)) return *v;
  return def;
}

bool IsSupported() {
  if (!EnsureMfStarted()) return false;
  IMMDeviceEnumerator* enumerator = nullptr;
  HRESULT hr = CoCreateInstance(__uuidof(MMDeviceEnumerator), nullptr,
                                CLSCTX_ALL, __uuidof(IMMDeviceEnumerator),
                                reinterpret_cast<void**>(&enumerator));
  SafeRelease(&enumerator);
  return SUCCEEDED(hr);
}

class WinExclusiveChannel {
 public:
  explicit WinExclusiveChannel(flutter::BinaryMessenger* messenger)
      : channel_(std::make_unique<
                 flutter::MethodChannel<flutter::EncodableValue>>(
            messenger, kChannelName,
            &flutter::StandardMethodCodec::GetInstance())) {
    channel_->SetMethodCallHandler(
        [](const flutter::MethodCall<flutter::EncodableValue>& call,
           std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>
               result) { HandleCall(call, std::move(result)); });
  }

 private:
  static void HandleCall(
      const flutter::MethodCall<flutter::EncodableValue>& call,
      std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result) {
    EnsureCom();
    const std::string& method = call.method_name();
    if (method == "isSupported") {
      result->Success(flutter::EncodableValue(IsSupported()));
      return;
    }
    if (method == "listDevices") {
      result->Success(flutter::EncodableValue(ListDevicesJson()));
      return;
    }
    if (method == "requestPermission") {
      flutter::EncodableMap resp;
      resp[flutter::EncodableValue("granted")] = flutter::EncodableValue(true);
      result->Success(flutter::EncodableValue(resp));
      return;
    }
    if (method == "poll") {
      result->Success(flutter::EncodableValue(PollJson()));
      return;
    }
    if (method == "play") {
      DoPlay();
      result->Success();
      return;
    }
    if (method == "pause") {
      DoPause();
      result->Success();
      return;
    }
    if (method == "stop") {
      DoStop();
      result->Success();
      return;
    }

    const auto* args = std::get_if<flutter::EncodableMap>(call.arguments());
    if (method == "open") {
      OpenParams p;
      p.device_id = GetStringArg(args, "deviceId");
      p.url = GetStringArg(args, "url");
      p.start_ms = GetIntArg(args, "startMs", 0);
      p.bit_perfect = GetBoolArg(args, "bitPerfect", false);
      p.autoplay = GetBoolArg(args, "autoplay", true);
      if (p.url.empty()) {
        result->Error("bad_args", "empty url");
        return;
      }
      StartOpen(p);
      result->Success(flutter::EncodableValue(true));
      return;
    }
    if (method == "seek") {
      DoSeek(GetIntArg(args, "positionMs", 0));
      result->Success();
      return;
    }
    if (method == "setVolume") {
      const auto s = CurrentSession();
      if (s) {
        double v = 1.0;
        if (args) {
          const auto it = args->find(flutter::EncodableValue("volume"));
          if (it != args->end()) {
            if (const auto* dv = std::get_if<double>(&it->second)) {
              v = *dv;
            } else if (const auto* iv = std::get_if<int32_t>(&it->second)) {
              v = (double)*iv;
            }
          }
        }
        if (v < 0.0) v = 0.0;
        if (v > 1.0) v = 1.0;
        s->gain.store((float)v);
      }
      result->Success();
      return;
    }

    result->NotImplemented();
  }

  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>> channel_;
};

}  // namespace

void RegisterWinExclusiveChannel(flutter::BinaryMessenger* messenger) {
  // 通道对象由进程生命周期持有，无需释放。
  new WinExclusiveChannel(messenger);
}
