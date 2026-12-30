// USB Audio Class 1/2 独占输出驱动实现。
// 参考：USB Audio Class 1.0 / 2.0 规范、Linux sound/usb（clock.c）、
// cwuom/NeriPlayer 的 USB 独占输出设计文档（包调度、反馈换算与速率估计）。
//
// 设计要点：
//  - libusb 1.0.27 通过 libusb_wrap_sys_device 包装 Android UsbDeviceConnection 的 fd；
//  - 仅支持 Type I PCM 的等时 OUT 数据端点，支持自适应/同步（无反馈）与带显式反馈的异步端点；
//  - UAC1：先切换备用设置再 SET_CUR 采样率；UAC2：先设置时钟源采样率再切换备用设置；
//  - 每个传输包含多个等时包，固定窗口（8~16 个传输）在途；
//  - 无反馈：整数余数包调度；显式反馈：读取反馈端点 → 中位数滤波 + 四分之一步长平滑 → Q32 相位累加；
//  - 解码线程写入 float32 PCM 环形缓冲；事件线程在完成回调中把样本转换成设备格式（16/24/32 位）；
//  - 源采样率与设备采样率不一致时使用 Kaiser 窗 sinc 多相重采样（128 相位 + 线性插值）。

#include "uac_driver.h"

#include <android/log.h>
#include <libusb.h>

#include <algorithm>
#include <atomic>
#include <chrono>
#include <cmath>
#include <cstdint>
#include <cstdio>
#include <cstring>
#include <map>
#include <memory>
#include <mutex>
#include <string>
#include <thread>
#include <unistd.h>
#include <vector>

#define TAG "UsbAudio"
#define LOGI(...) __android_log_print(ANDROID_LOG_INFO, TAG, __VA_ARGS__)
#define LOGW(...) __android_log_print(ANDROID_LOG_WARN, TAG, __VA_ARGS__)
#define LOGD(...) __android_log_print(ANDROID_LOG_DEBUG, TAG, __VA_ARGS__)
#define LOGE(...) __android_log_print(ANDROID_LOG_ERROR, TAG, __VA_ARGS__)

namespace {

int64_t nowMs() {
  using namespace std::chrono;
  return duration_cast<milliseconds>(steady_clock::now().time_since_epoch()).count();
}

std::string jsonEscape(const std::string& in) {
  std::string out;
  out.reserve(in.size() + 8);
  for (char c : in) {
    switch (c) {
      case '"': out += "\\\""; break;
      case '\\': out += "\\\\"; break;
      case '\n': out += "\\n"; break;
      case '\r': out += "\\r"; break;
      case '\t': out += "\\t"; break;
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

std::string failJson(const std::string& why) {
  return std::string("{\"ok\":false,\"error\":\"") + jsonEscape(why) + "\"}";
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

  // 写入 n 帧，返回实际写入帧数。
  int writeLocked(const float* src, int n) {
    int freeFrames = (int)(cap_ - count_);
    int take = std::min(n, freeFrames);
    size_t tail = (head_ + count_) % cap_;
    int first = (int)std::min<size_t>((size_t)take, cap_ - tail);
    if (take > 0) {
      memcpy(&buf_[tail * ch_], src, sizeof(float) * (size_t)first * ch_);
      if (take > first) {
        memcpy(&buf_[0], src + (size_t)first * ch_, sizeof(float) * (size_t)(take - first) * ch_);
      }
      count_ += (size_t)take;
    }
    return take;
  }

  // 读取并做声道映射到 outCh 交错格式；返回读取的帧数（不足部分保持 out 原样）。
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

double besselI0(double x) {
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
    for (int i = 0; i < L_ - 1 && i >= 0; i++) hist_.insert(hist_.end(), (size_t)ch_, 0.0f);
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
    const double i0b = besselI0(beta);
    coef_.assign((size_t)129 * taps_, 0.0f);
    for (int p = 0; p <= 128; p++) {
      double frac = (double)p / 128.0;
      double sum = 0.0;
      std::vector<double> row(taps_, 0.0);
      for (int j = 0; j < taps_; j++) {
        double t = (double)(j - L_ + 1) - frac;
        double a = std::fabs(t) / (double)L_;
        if (a >= 1.0) {
          row[j] = 0.0;
          continue;
        }
        double x = 2.0 * fc * t;
        double sinc = std::fabs(x) < 1e-9 ? 1.0 : std::sin(3.14159265358979323846 * x) / (3.14159265358979323846 * x);
        double w = besselI0(beta * std::sqrt(std::max(0.0, 1.0 - a * a))) / i0b;
        row[j] = 2.0 * fc * sinc * w;
        sum += row[j];
      }
      if (std::fabs(sum) > 1e-12) {
        for (int j = 0; j < taps_; j++) coef_[(size_t)p * taps_ + j] = (float)(row[j] / sum);
      }
    }
    diff_.assign((size_t)128 * taps_, 0.0f);
    for (int p = 0; p < 128; p++) {
      for (int j = 0; j < taps_; j++) {
        diff_[(size_t)p * taps_ + j] =
            coef_[(size_t)(p + 1) * taps_ + j] - coef_[(size_t)p * taps_ + j];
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
    hist_.insert(hist_.end(), frames, frames + (size_t)count * ch_);
    histFrames_ += count;
  }

  // 最多产生 maxOut 帧输出；返回实际产生的帧数。
  int produce(float* out, int maxOut) {
    if (!initialized_) return 0;
    int produced = 0;
    while (produced < maxOut) {
      int64_t base = posNum_ / (int64_t)outRate_;
      if (base + L_ >= histStart_ + histFrames_) break;
      int64_t rem = posNum_ % (int64_t)outRate_;
      // 128 相位 + 线性插值
      int64_t num = rem * 128;
      int phase = (int)(num / outRate_);
      if (phase < 0) phase = 0;
      if (phase > 127) phase = 127;
      float blend = (float)((double)num / (double)outRate_ - (double)phase);
      const float* rowA = &coef_[(size_t)phase * taps_];
      const float* rowD = &diff_[(size_t)phase * taps_];
      int64_t startFrame = base - L_ + 1 - histStart_;
      if (startFrame < 0) break;
      const float* h = &hist_[(size_t)startFrame * ch_];
      for (int c = 0; c < ch_; c++) {
        float acc = 0.0f;
        for (int j = 0; j < taps_; j++) {
          float coef = rowA[j] + rowD[j] * blend;
          acc += h[(size_t)j * ch_ + c] * coef;
        }
        out[(size_t)produced * ch_ + c] = acc;
      }
      produced++;
      posNum_ += (int64_t)inRate_;
    }
    // 丢弃不再需要的输入历史
    int64_t needStart = (posNum_ / (int64_t)outRate_) - L_ + 1;
    int64_t drop = needStart - histStart_;
    if (drop > 2048 && drop <= histFrames_) {
      hist_.erase(hist_.begin(), hist_.begin() + (size_t)drop * ch_);
      histStart_ += drop;
      histFrames_ -= (int)drop;
    }
    return produced;
  }

  int lookaheadFrames() const { return L_; }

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

/* ============================ 描述符与候选 ============================ */

struct ClockEntity {
  int id = 0;
  uint8_t type = 0;      // 0x0A source, 0x0B selector, 0x0C multiplier
  uint8_t attr = 0;
  uint8_t controls = 0;
  std::vector<int> sources;
};

struct ControlInfo {
  int iface = -1;
  int version = 0x0100;
  std::map<int, int> terminalClock;
  std::map<int, ClockEntity> clocks;
  bool hasTerminal = false;
};

struct Candidate {
  int protocol = 0;  // 1 = UAC1, 2 = UAC2
  int ctrlIface = -1;
  int asIface = -1;
  int alt = 0;
  int channels = 0;
  int bits = 0;
  int subslot = 0;
  int terminalId = 0;
  int clockId = 0;
  bool discrete = false;
  bool continuous = false;
  bool hasRateInfo = false;
  std::vector<int> rates;
  int minRate = 0, maxRate = 0;
  bool rateSettableDesc = false;
  int addrOut = 0;
  int syncType = 0;  // 0 async, 1 adaptive, 2 synchronous
  int maxPacket = 0;
  int interval = 1;
  bool hasFeedback = false;
  int addrFeedback = 0;
  int fbInterval = 1;
  int controlIndex = -1;
};

struct DescWalker {
  const uint8_t* p = nullptr;
  int len = 0;

  bool has() const { return len >= 2; }
  uint8_t dlen() const { return p[0]; }
  uint8_t dtype() const { return p[1]; }
  bool next() {
    if (len < 2) return false;
    uint8_t l = p[0];
    if (l < 2 || l > len) {
      len = 0;
      return false;
    }
    p += l;
    len -= l;
    return len >= 2;
  }
};

uint16_t rd16(const uint8_t* p) { return (uint16_t)(p[0] | (p[1] << 8)); }
uint32_t rd24(const uint8_t* p) { return (uint32_t)p[0] | ((uint32_t)p[1] << 8) | ((uint32_t)p[2] << 16); }
uint32_t rd32(const uint8_t* p) {
  return (uint32_t)p[0] | ((uint32_t)p[1] << 8) | ((uint32_t)p[2] << 16) | ((uint32_t)p[3] << 24);
}

// 从接口 extra 中收集 AC 控制信息
void parseControlInterface(const libusb_interface_descriptor& alt, ControlInfo* info) {
  info->iface = alt.bInterfaceNumber;
  DescWalker w{alt.extra, alt.extra_length};
  while (w.has()) {
    if (w.dtype() == 0x24 && w.dlen() >= 3) {
      const uint8_t* d = w.p;
      uint8_t len = d[0];
      uint8_t sub = d[2];
      if (sub == 0x01 && len >= 4) {
        info->version = rd16(d + 3);
      } else if (sub == 0x02 && len >= 8) {
        int id = d[3];
        info->hasTerminal = true;
        if (len >= 17) {
          info->terminalClock[id] = d[7];  // UAC2 bClockID
        } else {
          info->terminalClock[id] = 0;
        }
      } else if (sub == 0x03 && len >= 9) {
        int id = d[3];
        info->hasTerminal = true;
        if (len >= 12) {
          info->terminalClock[id] = d[8];
        } else {
          info->terminalClock[id] = 0;
        }
      } else if (sub == 0x0A && len >= 8) {
        ClockEntity e;
        e.id = d[3];
        e.type = sub;
        e.attr = d[4];
        e.controls = d[5];
        info->clocks[e.id] = e;
      } else if (sub == 0x0B && len >= 5) {
        ClockEntity e;
        e.id = d[3];
        e.type = sub;
        int pins = d[4];
        for (int i = 0; i < pins && 5 + i < len; i++) e.sources.push_back(d[5 + i]);
        if (!e.sources.empty()) info->clocks[e.id] = e;
      } else if (sub == 0x0C && len >= 5) {
        ClockEntity e;
        e.id = d[3];
        e.type = sub;
        e.sources.push_back(d[4]);
        info->clocks[e.id] = e;
      }
    }
    if (!w.next()) break;
  }
}

void parseStreamingAlt(const libusb_interface_descriptor& alt, int speedN0,
                       std::vector<Candidate>* out) {
  if (alt.bNumEndpoints == 0) return;
  int proto = (alt.bInterfaceProtocol == 0x20) ? 2 : 1;

  bool haveGeneral = false;
  bool haveFormat = false;
  int channels = 0, bits = 0, subslot = 0, terminal = 0;
  bool discrete = false, continuous = false, hasRateInfo = false;
  std::vector<int> rates;
  int minRate = 0, maxRate = 0;

  DescWalker w{alt.extra, alt.extra_length};
  while (w.has()) {
    if (w.dtype() == 0x24 && w.dlen() >= 3) {
      const uint8_t* d = w.p;
      uint8_t len = d[0];
      uint8_t sub = d[2];
      if (sub == 0x01) {  // AS_GENERAL
        if (proto == 1) {
          if (len >= 7 && rd16(d + 5) == 0x0001) {
            haveGeneral = true;
            terminal = d[3];
          }
        } else {
          if (len >= 11 && d[5] == 0x01 && (d[6] & 0x01)) {
            haveGeneral = true;
            terminal = d[3];
            channels = d[10];
          }
        }
      } else if (sub == 0x02) {  // FORMAT_TYPE
        if (proto == 1) {
          if (len >= 8 && d[3] == 0x01) {
            haveFormat = true;
            if (channels == 0) channels = d[4];
            subslot = d[5];
            bits = d[6];
            int count = d[7];
            if (count > 0) {
              discrete = true;
              hasRateInfo = true;
              for (int i = 0; i < count && 8 + i * 3 + 2 < len; i++) {
                rates.push_back((int)rd24(d + 8 + i * 3));
              }
            } else if (len >= 14) {
              continuous = true;
              hasRateInfo = true;
              minRate = (int)rd24(d + 8);
              maxRate = (int)rd24(d + 11);
            }
          }
        } else {
          if (len >= 6 && d[3] == 0x01) {
            haveFormat = true;
            subslot = d[4];
            bits = d[5];
          }
        }
      }
    }
    if (!w.next()) break;
  }
  if (!haveGeneral || !haveFormat) return;
  if (channels <= 0 || bits <= 0 || subslot <= 0) return;
  if (bits > subslot * 8) return;

  int dataOutIdx = -1;
  for (int i = 0; i < alt.bNumEndpoints; i++) {
    const libusb_endpoint_descriptor& ep = alt.endpoint[i];
    bool isIn = (ep.bEndpointAddress & 0x80) != 0;
    bool isIso = (ep.bmAttributes & 0x03) == 0x01;
    int usage = ep.bmAttributes & 0x30;
    if (isIso && !isIn && usage == 0x00) {
      dataOutIdx = i;
      break;
    }
  }
  if (dataOutIdx < 0) return;
  const libusb_endpoint_descriptor& dep = alt.endpoint[dataOutIdx];
  uint32_t wMax = dep.wMaxPacketSize;
  int maxPacket = (int)(wMax & 0x7FF) * (1 + (int)((wMax >> 11) & 3));
  if (maxPacket <= 0) return;

  int syncBits = dep.bmAttributes & 0x0C;
  int syncType = 0;  // async
  if (syncBits == 0x04) syncType = 0;
  else if (syncBits == 0x08) syncType = 1;
  else if (syncBits == 0x0C) syncType = 2;
  else return;

  // 显式反馈端点：IN + 等时 + 用途 0x10；UAC1 兼容 bSynchAddress 写法
  int fbAddr = 0, fbInterval = 1;
  int fbCount = 0;
  for (int i = 0; i < alt.bNumEndpoints; i++) {
    const libusb_endpoint_descriptor& ep = alt.endpoint[i];
    bool isIn = (ep.bEndpointAddress & 0x80) != 0;
    bool isIso = (ep.bmAttributes & 0x03) == 0x01;
    int usage = ep.bmAttributes & 0x30;
    if (isIn && isIso && usage == 0x10) {
      fbAddr = ep.bEndpointAddress;
      fbInterval = ep.bInterval;
      fbCount++;
    }
  }
  if (fbCount == 0 && proto == 1 && dep.bSynchAddress != 0) {
    for (int i = 0; i < alt.bNumEndpoints; i++) {
      const libusb_endpoint_descriptor& ep = alt.endpoint[i];
      bool isIn = (ep.bEndpointAddress & 0x80) != 0;
      bool isIso = (ep.bmAttributes & 0x03) == 0x01;
      if (isIn && isIso && ep.bEndpointAddress == dep.bSynchAddress) {
        fbAddr = ep.bEndpointAddress;
        fbInterval = ep.bInterval;
        fbCount = 1;
      }
    }
  }
  bool hasFeedback = (fbCount == 1);
  if (fbCount > 1) {
    // 多个反馈端点无法确定，异步端点将被拒绝
    hasFeedback = false;
  }

  bool rateSettable = false;
  if (proto == 1) {
    DescWalker ew{alt.extra, alt.extra_length};
    while (ew.has()) {
      if (ew.dtype() == 0x25 && ew.dlen() >= 7 && ew.p[2] == 0x01) {
        rateSettable = (ew.p[3] & 0x01) != 0;
      }
      if (!ew.next()) break;
    }
  }

  Candidate c;
  c.protocol = proto;
  c.asIface = alt.bInterfaceNumber;
  c.alt = alt.bAlternateSetting;
  c.channels = channels;
  c.bits = bits;
  c.subslot = subslot;
  c.terminalId = terminal;
  c.discrete = discrete;
  c.continuous = continuous;
  c.hasRateInfo = hasRateInfo;
  c.rates = std::move(rates);
  c.minRate = minRate;
  c.maxRate = maxRate;
  c.rateSettableDesc = rateSettable;
  c.addrOut = dep.bEndpointAddress;
  c.syncType = syncType;
  c.maxPacket = maxPacket;
  c.interval = std::max(1, std::min(16, (int)dep.bInterval));
  c.hasFeedback = hasFeedback;
  c.addrFeedback = fbAddr;
  c.fbInterval = std::max(1, (int)fbInterval);
  if (c.protocol == 2 && fbCount > 1) c.hasFeedback = false;
  (void)speedN0;
  out->push_back(std::move(c));
}

/* ============================ 会话 ============================ */

struct UsbSession : public std::enable_shared_from_this<UsbSession> {
  libusb_context* ctx = nullptr;
  libusb_device_handle* handle = nullptr;
  bool handleOpen = false;
  bool claimedCtrl = false, claimedAs = false;

  int protocol = 0;
  int ctrlIface = -1, asIface = -1, alt = 0;
  int srcRate = 0, srcCh = 0, srcBits = 0, srcSubslot = 0;
  int outRate = 0, outCh = 0, outBits = 0, outSubslot = 0;
  int outFrameBytes = 0;
  int maxPacket = 0;         // 对齐到帧后的最大包长（字节）
  int interval = 1;
  int N = 1000;              // 每秒间隔数
  bool highSpeed = true;
  bool hasFeedback = false;
  uint8_t addrOut = 0, addrFeedback = 0;
  bool resampled = false;
  bool bitPerfect = false;
  std::string clockControl = "none";
  std::string description;

  // 传输窗口
  int packetsPerTransfer = 8;
  int numTransfers = 8;
  int maxPacketBytes = 0;
  std::vector<libusb_transfer*> transfers;
  std::vector<libusb_transfer*> fbTransfers;
  int fbPacketsPerTransfer = 8;

  std::mutex submitMutex;
  std::atomic<int> inFlight{0};
  std::atomic<int> fbInFlight{0};
  std::atomic<bool> stop{false};
  std::atomic<bool> running{false};
  std::atomic<bool> paused{true};
  std::atomic<bool> transportFailed{false};
  std::atomic<bool> deviceGone{false};
  std::atomic<bool> eventDone{false};
  std::thread eventThread;
  bool orphaned = false;

  // 包调度
  uint64_t rem = 0;
  uint64_t phi = 0;
  uint64_t fbNominalR = 0;
  uint64_t fbR = 0;
  uint64_t fbWindow[5] = {0, 0, 0, 0, 0};
  int fbWindowCount = 0;
  int fbValidSamples = 0;
  bool fbValid = false;
  bool fbShiftSet = false;
  int fbShift = 0;
  std::atomic<int64_t> lastFeedbackMs{0};

  int errorScore = 0;
  int64_t lastCompleteMs = 0;

  // 音频管线
  FloatRing ring;
  Resampler resampler;
  std::mutex ringMutex;
  std::mutex pipelineMutex;
  std::atomic<float> volume{1.0f};
  std::atomic<uint64_t> playedFrames{0};
  std::atomic<uint64_t> underrunEvents{0};
  std::atomic<int64_t> basePositionMs{0};
  std::vector<float> scratchOut;
  std::vector<float> scratchIn;
  int maxFramesPerPacket = 0;

  ~UsbSession() {
    if (orphaned) return;
    for (auto* tr : transfers) {
      if (!tr) continue;
      if (tr->buffer) free(tr->buffer);
      libusb_free_transfer(tr);
    }
    transfers.clear();
    for (auto* tr : fbTransfers) {
      if (!tr) continue;
      if (tr->buffer) free(tr->buffer);
      libusb_free_transfer(tr);
    }
    fbTransfers.clear();
  }
};

/* ---------------------------- 控制传输与采样率协商 ---------------------------- */

int ctrlGet(libusb_device_handle* h, uint8_t bmRequestType, uint8_t bRequest, uint16_t wValue,
            uint16_t wIndex, uint8_t* data, uint16_t wLength) {
  return libusb_control_transfer(h, bmRequestType, bRequest, wValue, wIndex, data, wLength, 1000);
}

int ctrlSet(libusb_device_handle* h, uint8_t bmRequestType, uint8_t bRequest, uint16_t wValue,
            uint16_t wIndex, uint8_t* data, uint16_t wLength) {
  return libusb_control_transfer(h, bmRequestType, bRequest, wValue, wIndex, data, wLength, 1000);
}

int readClockSelectorPin(libusb_device_handle* h, int ctrlIface, int selectorId) {
  uint8_t pin = 0;
  int r = ctrlGet(h, 0xA1, 0x81, 0x0B00, (uint16_t)(ctrlIface | (selectorId << 8)), &pin, 1);
  if (r != 1) return -1;
  return pin;
}

// 沿 UAC2 时钟图找到时钟源；返回 0 成功。
int findClockSource(libusb_device_handle* h, const ControlInfo& ci, int startId, int* outSourceId,
                    std::string* err) {
  if (startId <= 0) {
    if (err) *err = "clock_not_found";
    return -1;
  }
  int id = startId;
  int visited[16];
  int visitedCount = 0;
  for (int depth = 0; depth < 16; depth++) {
    for (int i = 0; i < visitedCount; i++) {
      if (visited[i] == id) {
        if (err) *err = "clock_cycle";
        return -1;
      }
    }
    visited[visitedCount++] = id;
    auto it = ci.clocks.find(id);
    if (it == ci.clocks.end()) {
      if (err) *err = "clock_entity_missing";
      return -1;
    }
    const ClockEntity& e = it->second;
    if (e.type == 0x0A) {
      *outSourceId = id;
      return 0;
    }
    if (e.type == 0x0B) {
      int pin = readClockSelectorPin(h, ci.iface, id);
      if (pin < 1 || pin > (int)e.sources.size()) pin = 1;
      if (e.sources.empty()) {
        if (err) *err = "clock_selector_empty";
        return -1;
      }
      id = e.sources[pin - 1];
    } else if (e.type == 0x0C) {
      if (e.sources.empty() || e.sources[0] <= 0) {
        if (err) *err = "clock_multiplier_empty";
        return -1;
      }
      id = e.sources[0];
    } else {
      if (err) *err = "clock_entity_unknown";
      return -1;
    }
  }
  if (err) *err = "clock_depth";
  return -1;
}

bool clockSourceWritable(const ControlInfo& ci, int sourceId) {
  auto it = ci.clocks.find(sourceId);
  if (it == ci.clocks.end()) return false;
  return (it->second.attr & 0x03) == 0x03;
}

int readClockSourceRate(libusb_device_handle* h, const ControlInfo& ci, int sourceId) {
  uint8_t buf[4] = {0, 0, 0, 0};
  int r = ctrlGet(h, 0xA1, 0x81, 0x0100, (uint16_t)(ci.iface | (sourceId << 8)), buf, 4);
  if (r != 4) return -1;
  return (int)rd32(buf);
}

bool writeClockSourceRate(libusb_device_handle* h, const ControlInfo& ci, int sourceId, int rate) {
  uint8_t buf[4];
  buf[0] = (uint8_t)(rate & 0xFF);
  buf[1] = (uint8_t)((rate >> 8) & 0xFF);
  buf[2] = (uint8_t)((rate >> 16) & 0xFF);
  buf[3] = (uint8_t)((rate >> 24) & 0xFF);
  int r = ctrlSet(h, 0x21, 0x01, 0x0100, (uint16_t)(ci.iface | (sourceId << 8)), buf, 4);
  return r == 4;
}

int readUac1Rate(libusb_device_handle* h, int epAddr) {
  uint8_t buf[3] = {0, 0, 0};
  int r = ctrlGet(h, 0xA2, 0x81, 0x0100, (uint16_t)epAddr, buf, 3);
  if (r != 3) return -1;
  return (int)rd24(buf);
}

bool writeUac1Rate(libusb_device_handle* h, int epAddr, int rate) {
  uint8_t buf[3];
  buf[0] = (uint8_t)(rate & 0xFF);
  buf[1] = (uint8_t)((rate >> 8) & 0xFF);
  buf[2] = (uint8_t)((rate >> 16) & 0xFF);
  int r = ctrlSet(h, 0x22, 0x01, 0x0100, (uint16_t)epAddr, buf, 3);
  return r == 3;
}

// 判定候选是否支持某个采样率；成功时 *settable 表示需要/可以 SET_CUR。
bool candidateSupportsRate(libusb_device_handle* h, const Candidate& c,
                           const std::vector<ControlInfo>& controls, int rate, bool* settable,
                           int* clockSourceOut, std::string* reason) {
  *settable = false;
  *clockSourceOut = 0;
  if (c.protocol == 1) {
    if (c.discrete) {
      if (std::find(c.rates.begin(), c.rates.end(), rate) != c.rates.end()) {
        *settable = c.rateSettableDesc;
        return true;
      }
      if (reason) *reason = "uac1_rate_not_listed";
      return false;
    }
    if (c.continuous) {
      if (rate < c.minRate || rate > c.maxRate) {
        if (reason) *reason = "uac1_rate_out_of_range";
        return false;
      }
      *settable = c.rateSettableDesc;
      return true;
    }
    if (c.rateSettableDesc) {
      *settable = true;
      return true;
    }
    if (reason) *reason = "uac1_rate_fixed_unknown";
    return false;
  }
  // UAC2
  if (c.controlIndex < 0 || c.controlIndex >= (int)controls.size()) {
    if (reason) *reason = "uac2_no_control_interface";
    return false;
  }
  const ControlInfo& ci = controls[(size_t)c.controlIndex];
  int sourceId = 0;
  std::string cerr;
  if (findClockSource(h, ci, c.clockId, &sourceId, &cerr) != 0) {
    if (reason) *reason = "uac2_" + cerr;
    return false;
  }
  *clockSourceOut = sourceId;
  if (clockSourceWritable(ci, sourceId)) {
    *settable = true;
    return true;
  }
  // 只读时钟：必须 GET_CUR == rate
  int cur = readClockSourceRate(h, ci, sourceId);
  if (cur == rate) {
    *settable = false;
    return true;
  }
  if (reason) *reason = cur < 0 ? "uac2_clock_unreadable" : "uac2_clock_readonly_mismatch";
  return false;
}

/* ---------------------------- 重采样/环形管线辅助 ---------------------------- */

int nextPacketFramesLocked(UsbSession* s) {
  int maxFrames = s->maxFramesPerPacket;
  int n = 0;
  if (s->hasFeedback) {
    int64_t lastFb = s->lastFeedbackMs.load();
    int64_t since = nowMs() - lastFb;
    bool useFb = s->fbValid && lastFb > 0 && since < 300;
    uint64_t R = useFb ? s->fbR : s->fbNominalR;
    s->phi += R;
    n = (int)(s->phi >> 32);
    s->phi &= 0xFFFFFFFFULL;
  } else {
    s->rem += (uint64_t)s->outRate;
    n = (int)(s->rem / (uint64_t)s->N);
    s->rem %= (uint64_t)s->N;
  }
  if (n < 0) n = 0;
  if (n > maxFrames) n = maxFrames;
  return n;
}

// 读取 nFrames 音频帧到 out（outCh 交错 float）；返回实际来自音频的帧数。
// 调用者须持有 pipelineMutex。
int fillAudioLocked(UsbSession* s, float* out, int frames, bool* underrun) {
  *underrun = false;
  size_t nOut = (size_t)frames * (size_t)s->outCh;
  memset(out, 0, sizeof(float) * nOut);
  if (s->paused.load()) return 0;

  int produced = 0;
  {
    std::lock_guard<std::mutex> rl(s->ringMutex);
    if (!s->resampled) {
      produced = s->ring.readMappedLocked(out, frames, s->outCh);
    } else {
      int L = s->resampler.lookaheadFrames();
      double ratio = (double)s->srcRate / (double)s->outRate;
      int needIn = (int)std::ceil((double)(frames + L) * ratio) + 8;
      int want = std::min(needIn, s->ring.availableLocked());
      if (s->scratchIn.size() < (size_t)needIn * (size_t)s->outCh) {
        s->scratchIn.assign((size_t)needIn * (size_t)s->outCh, 0.0f);
      }
      int got = want > 0 ? s->ring.readMappedLocked(s->scratchIn.data(), want, s->outCh) : 0;
      if (got > 0) s->resampler.push(s->scratchIn.data(), got);
      produced = s->resampler.produce(out, frames);
    }
  }
  if (produced < frames) *underrun = true;

  float g = s->volume.load();
  if (s->bitPerfect) {
    if (g <= 0.0001f) {
      memset(out, 0, sizeof(float) * nOut);
      return frames;  // 静音但位置仍推进
    }
    // 单位增益，逐样本不变
  } else if (g < 0.9999f) {
    for (size_t i = 0; i < nOut; i++) out[i] *= g;
  }
  return produced;
}

void floatToPcm(const float* in, int frames, int channels, int bits, int subslot, uint8_t* out) {
  int frameBytes = channels * subslot;
  memset(out, 0, (size_t)frames * (size_t)frameBytes);
  for (int i = 0; i < frames * channels; i++) {
    float v = in[i];
    if (!std::isfinite(v)) v = 0.0f;
    if (v > 1.0f) v = 1.0f;
    if (v < -1.0f) v = -1.0f;
    uint8_t* d = out + (size_t)i * (size_t)subslot;
    if (bits <= 16) {
      long s = lrint((double)v * 32768.0);
      if (s > 32767) s = 32767;
      if (s < -32768) s = -32768;
      d[0] = (uint8_t)(s & 0xFF);
      d[1] = (uint8_t)((s >> 8) & 0xFF);
      if (subslot > 2) {
        uint8_t fill = (s < 0) ? 0xFF : 0x00;
        for (int b = 2; b < subslot; b++) d[b] = fill;
      }
    } else if (bits <= 24) {
      long long s = llrint((double)v * 8388608.0);
      if (s > 8388607) s = 8388607;
      if (s < -8388608) s = -8388608;
      int32_t s32 = (int32_t)s;
      d[0] = (uint8_t)(s32 & 0xFF);
      d[1] = (uint8_t)((s32 >> 8) & 0xFF);
      d[2] = (uint8_t)((s32 >> 16) & 0xFF);
      if (subslot > 3) {
        uint8_t fill = (s32 < 0) ? 0xFF : 0x00;
        for (int b = 3; b < subslot; b++) d[b] = fill;
      }
    } else {
      long long s = llrint((double)v * 2147483648.0);
      if (s > 2147483647LL) s = 2147483647LL;
      if (s < -2147483648LL) s = -2147483648LL;
      int32_t s32 = (int32_t)s;
      d[0] = (uint8_t)(s32 & 0xFF);
      d[1] = (uint8_t)((s32 >> 8) & 0xFF);
      d[2] = (uint8_t)((s32 >> 16) & 0xFF);
      d[3] = (uint8_t)((s32 >> 24) & 0xFF);
    }
  }
}

/* ---------------------------- 传输回调 ---------------------------- */

void fillTransfer(UsbSession* s, libusb_transfer* tr) {
  std::lock_guard<std::mutex> pl(s->pipelineMutex);
  int offset = 0;
  for (int i = 0; i < s->packetsPerTransfer; i++) {
    int nFrames = nextPacketFramesLocked(s);
    int bytes = nFrames * s->outFrameBytes;
    if (bytes > s->maxPacketBytes) {
      bytes = (s->maxPacketBytes / s->outFrameBytes) * s->outFrameBytes;
      nFrames = bytes / s->outFrameBytes;
    }
    uint8_t* dst = tr->buffer + offset;
    if (nFrames > 0) {
      if (s->paused.load()) {
        memset(dst, 0, (size_t)bytes);
      } else {
        bool under = false;
        int produced = fillAudioLocked(s, s->scratchOut.data(), nFrames, &under);
        if (under) s->underrunEvents.fetch_add(1);
        floatToPcm(s->scratchOut.data(), nFrames, s->outCh, s->outBits, s->outSubslot, dst);
        if (produced > 0) s->playedFrames.fetch_add((uint64_t)produced);
      }
    }
    tr->iso_packet_desc[i].length = (unsigned int)bytes;
    offset += bytes;
  }
  tr->length = offset;
}

void handleFeedbackBytes(UsbSession* s, const uint8_t* data, int len);

void LIBUSB_CALL dataTransferCb(libusb_transfer* tr) {
  UsbSession* s = static_cast<UsbSession*>(tr->user_data);
  if (!s) return;
  bool resubmitted = false;
  {
    std::lock_guard<std::mutex> lk(s->submitMutex);
    s->inFlight.fetch_sub(1);
    if (s->stop.load() || !s->running.load()) {
      return;
    }
    if (s->transportFailed.load() || s->deviceGone.load()) return;
    int scoreAdd = 0;
    switch (tr->status) {
      case LIBUSB_TRANSFER_COMPLETED: {
        int badPackets = 0;
        for (int i = 0; i < tr->num_iso_packets; i++) {
          if (tr->iso_packet_desc[i].status != LIBUSB_TRANSFER_COMPLETED) badPackets++;
        }
        if (badPackets == 0) {
          if (s->errorScore > 0) s->errorScore--;
          s->lastCompleteMs = nowMs();
        } else {
          scoreAdd = badPackets + 1;
        }
        break;
      }
      case LIBUSB_TRANSFER_NO_DEVICE:
        s->deviceGone.store(true);
        s->transportFailed.store(true);
        LOGW("usb transfer: no device");
        return;
      case LIBUSB_TRANSFER_CANCELLED:
        return;
      default:
        scoreAdd = 4;
        break;
    }
    if (scoreAdd > 0) {
      s->errorScore = std::min(8, s->errorScore + scoreAdd);
      if (s->errorScore >= 8) {
        s->transportFailed.store(true);
        LOGE("usb transport failed: error score reached 8");
        return;
      }
    }
    fillTransfer(s, tr);
    int rc = libusb_submit_transfer(tr);
    if (rc == 0) {
      s->inFlight.fetch_add(1);
      resubmitted = true;
    } else {
      int newScore = s->errorScore + 4;
      s->errorScore = std::min(8, newScore);
      if (newScore >= 8) {
        s->transportFailed.store(true);
        if (rc == LIBUSB_ERROR_NO_DEVICE) s->deviceGone.store(true);
        LOGE("usb submit failed: %d", rc);
      }
    }
  }
  (void)resubmitted;
}

void LIBUSB_CALL feedbackTransferCb(libusb_transfer* tr) {
  UsbSession* s = static_cast<UsbSession*>(tr->user_data);
  if (!s) return;
  s->fbInFlight.fetch_sub(1);
  if (s->stop.load() || !s->running.load()) return;
  if (s->transportFailed.load() || s->deviceGone.load()) return;

  if (tr->status == LIBUSB_TRANSFER_COMPLETED) {
    for (int i = 0; i < tr->num_iso_packets; i++) {
      const libusb_iso_packet_descriptor& d = tr->iso_packet_desc[i];
      if (d.status != LIBUSB_TRANSFER_COMPLETED) continue;
      if (d.actual_length <= 0) continue;  // 零长度包：DAC 暂无新值
      const uint8_t* pkt = tr->buffer;
      for (int j = 0; j < i; j++) pkt += tr->iso_packet_desc[j].length;
      handleFeedbackBytes(s, pkt, (int)d.actual_length);
    }
  } else if (tr->status == LIBUSB_TRANSFER_NO_DEVICE) {
    s->deviceGone.store(true);
    s->transportFailed.store(true);
    return;
  } else if (tr->status == LIBUSB_TRANSFER_CANCELLED) {
    return;
  }
  if (libusb_submit_transfer(tr) == 0) {
    s->fbInFlight.fetch_add(1);
  } else {
    s->deviceGone.store(true);
    s->transportFailed.store(true);
  }
}

uint64_t feedbackToQ32(uint32_t v, int fracBits, int unitsPerSec, int N) {
  // R = round(v * unitsPerSec * 2^32 / (2^fracBits * N))
  // 不使用 128 位整数，兼容 32 位 ARM：先约去公因子，再把余数左移 32 位做长除法。
  uint64_t den = ((uint64_t)1 << fracBits) * (uint64_t)N;
  uint64_t num = (uint64_t)v * (uint64_t)unitsPerSec;
  if (den == 0) return 0;
  uint64_t a = num, b = den;
  while (b != 0) {
    uint64_t t = a % b;
    a = b;
    b = t;
  }
  uint64_t g = a ? a : 1;
  num /= g;
  den /= g;
  if (den >= (1ULL << 31)) return 0;
  uint64_t q = num / den;
  uint64_t rem = num % den;
  if (q > 0xFFFFFFFEULL) return 0;
  uint64_t frac = (rem << 32) / den;
  uint64_t rem2 = (rem << 32) % den;
  if (rem2 >= (den + 1) / 2) frac++;
  if (frac > 0xFFFFFFFFULL) {
    q++;
    frac = 0;
  }
  if (q > 0xFFFFFFFFULL) return 0;
  return (q << 32) | frac;
}

uint64_t shiftQ32(uint64_t r, int shift) {
  if (shift > 0) {
    if (shift >= 8) return 0;
    return r << shift;
  }
  if (shift < 0) {
    int k = -shift;
    if (k >= 8) return 0;
    return r >> k;
  }
  return r;
}

void handleFeedbackBytes(UsbSession* s, const uint8_t* data, int len) {
  if (len != 3 && len != 4) return;
  uint32_t v = 0;
  for (int i = 0; i < len; i++) v |= (uint32_t)data[i] << (8 * i);
  if (v == 0) return;
  if (v == 0xFFFFFFu || v == 0xFFFFFFFFu) return;
  if (len == 4 && s->highSpeed && (v >> 28) != 0) return;  // 高速 16.16 最高 4 位必须为 0
  if (len == 4 && !s->highSpeed && v > 0xFFFFFFu) return;

  int q = s->highSpeed ? 16 : 14;
  int unitsPerSec = s->highSpeed ? 8000 : 1000;
  uint64_t R = feedbackToQ32(v, q, unitsPerSec, s->N);
  if (R == 0) return;

  int64_t now = nowMs();
  int64_t lastFb = s->lastFeedbackMs.load();
  if (lastFb > 0 && now - lastFb > 300) {
    s->fbWindowCount = 0;
    s->fbValidSamples = 0;
    s->fbValid = false;
  }
  uint64_t R0 = s->fbNominalR;
  if (R0 == 0) return;

  if (!s->fbShiftSet) {
    double ratio = (double)R / (double)R0;
    int shift = 0;
    while (ratio < 0.75 && shift < 8) {
      ratio *= 2.0;
      shift++;
    }
    while (ratio > 1.5 && shift > -8) {
      ratio /= 2.0;
      shift--;
    }
    if (ratio < 0.75 || ratio > 1.5) return;
    s->fbShift = shift;
    s->fbShiftSet = true;
    LOGI("feedback shift detected: %d", shift);
  }
  uint64_t Rs = shiftQ32(R, s->fbShift);
  double ratio = (double)Rs / (double)R0;
  if (ratio < 0.75 || ratio > 1.5) {
    s->fbShiftSet = false;
    s->fbValidSamples = 0;
    s->fbValid = false;
    return;
  }

  if (s->fbWindowCount < 5) {
    s->fbWindow[s->fbWindowCount++] = Rs;
  } else {
    for (int i = 0; i < 4; i++) s->fbWindow[i] = s->fbWindow[i + 1];
    s->fbWindow[4] = Rs;
  }
  uint64_t sorted[5];
  int cnt = s->fbWindowCount;
  for (int i = 0; i < cnt; i++) sorted[i] = s->fbWindow[i];
  for (int i = 1; i < cnt; i++) {
    uint64_t key = sorted[i];
    int j = i - 1;
    while (j >= 0 && sorted[j] > key) {
      sorted[j + 1] = sorted[j];
      j--;
    }
    sorted[j + 1] = key;
  }
  uint64_t m = sorted[cnt / 2];  // 偶数个取上中位数
  if (s->fbR == 0) {
    s->fbR = m;
  } else {
    int64_t diff = (int64_t)m - (int64_t)s->fbR;
    int64_t step = diff >> 2;
    if (step == 0) step = diff > 0 ? 1 : -1;
    s->fbR = (uint64_t)((int64_t)s->fbR + step);
  }
  s->fbValidSamples++;
  if (s->fbValidSamples >= 3) s->fbValid = true;
  s->lastFeedbackMs.store(now);
}

/* ---------------------------- 打开与关闭 ---------------------------- */

std::atomic<int64_t> g_lastCloseMs{0};

void sleepMs(int ms) {
  if (ms > 0) usleep((useconds_t)ms * 1000);
}

void cancelTransfers(UsbSession* s) {
  for (auto* tr : s->transfers) {
    if (tr) libusb_cancel_transfer(tr);
  }
  for (auto* tr : s->fbTransfers) {
    if (tr) libusb_cancel_transfer(tr);
  }
}

void eventLoop(std::shared_ptr<UsbSession> s) {
  while (true) {
    struct timeval tv;
    tv.tv_sec = 0;
    tv.tv_usec = 3000;
    int rc = libusb_handle_events_timeout_completed(s->ctx, &tv, nullptr);
    if (rc < 0 && rc != LIBUSB_ERROR_INTERRUPTED) {
      sleepMs(2);
    }
    if (s->stop.load()) {
      if (s->inFlight.load() <= 0 && s->fbInFlight.load() <= 0) break;
    }
  }
  s->eventDone.store(true);
}

void stopStream(UsbSession* s) {
  {
    std::lock_guard<std::mutex> lk(s->submitMutex);
    s->stop.store(true);
    s->running.store(false);
  }
  cancelTransfers(s);
  if (s->eventThread.joinable()) {
    int64_t deadline = nowMs() + 3000;
    while (nowMs() < deadline && !s->eventDone.load()) {
      sleepMs(2);
    }
    if (s->eventDone.load()) {
      s->eventThread.join();
    } else {
      // 传输未归还：保持会话与事件线程存活，不释放任何缓冲，避免内核访问已释放内存。
      s->orphaned = true;
      s->eventThread.detach();
      LOGW("stopStream: transfers still in flight, orphaning session");
      return;
    }
  }
}

void releaseInterfaces(UsbSession* s) {
  if (!s->handleOpen || !s->handle) return;
  if (s->claimedAs && s->asIface >= 0) {
    libusb_release_interface(s->handle, s->asIface);
    s->claimedAs = false;
  }
  if (s->claimedCtrl && s->ctrlIface >= 0 && s->ctrlIface != s->asIface) {
    libusb_release_interface(s->handle, s->ctrlIface);
    s->claimedCtrl = false;
  } else if (s->claimedCtrl && s->ctrlIface >= 0 && s->ctrlIface == s->asIface) {
    s->claimedCtrl = false;
  }
}

void freeSessionBuffers(UsbSession* s) {
  for (auto* tr : s->transfers) {
    if (!tr) continue;
    if (tr->buffer) {
      free(tr->buffer);
      tr->buffer = nullptr;
    }
    libusb_free_transfer(tr);
  }
  s->transfers.clear();
  for (auto* tr : s->fbTransfers) {
    if (!tr) continue;
    if (tr->buffer) {
      free(tr->buffer);
      tr->buffer = nullptr;
    }
    libusb_free_transfer(tr);
  }
  s->fbTransfers.clear();
}

void closeSession(std::shared_ptr<UsbSession> s, bool closeHandle) {
  if (!s) return;
  if (s->orphaned) {
    // 事件线程仍在运行，句柄与缓冲都保留
    return;
  }
  bool wasRunning = s->running.load() || s->eventThread.joinable();
  if (wasRunning) stopStream(s.get());
  if (s->orphaned) return;
  freeSessionBuffers(s.get());
  if (closeHandle) {
    if (s->handleOpen) {
      releaseInterfaces(s.get());
      if (s->handle) libusb_close(s->handle);
      s->handle = nullptr;
      s->handleOpen = false;
    }
    if (s->ctx) {
      libusb_exit(s->ctx);
      s->ctx = nullptr;
    }
  }
  g_lastCloseMs.store(nowMs());
}

// 组装错误诊断字符串
// 尝试对一个候选执行：认领接口 → 采样率协商 → 切换备用设置 → 建立传输。
// 成功返回 true，并填好 session 的流参数；失败返回 false 并填 *err。
bool attemptCandidate(libusb_device_handle* handle, const Candidate& c,
                      const std::vector<ControlInfo>& controls, int targetRate, int srcCh,
                      int srcBits, int srcSubslot, int speedN0, bool highSpeed, bool wantBitPerfect,
                      UsbSession* s, std::string* err) {
  // 认领接口（UAC1 无独立控制接口时两者相同，只认领一次）
  if (!s->claimedCtrl && !s->claimedAs) {
    int r = libusb_claim_interface(handle, c.ctrlIface);
    if (r != 0) {
      *err = "claim_ctrl_" + std::to_string(r);
      return false;
    }
    s->claimedCtrl = true;
    s->ctrlIface = c.ctrlIface;
    if (c.asIface == c.ctrlIface) {
      s->claimedAs = true;
      s->asIface = c.asIface;
    }
  }
  if (!s->claimedAs) {
    int r = libusb_claim_interface(handle, c.asIface);
    if (r != 0) {
      *err = "claim_as_" + std::to_string(r);
      releaseInterfaces(s);
      return false;
    }
    s->claimedAs = true;
    s->asIface = c.asIface;
  }
  if (s->ctrlIface != c.ctrlIface || s->asIface != c.asIface) {
    *err = "iface_mismatch";
    releaseInterfaces(s);
    return false;
  }

  int frameBytes = c.channels * c.subslot;
  int maxPacket = (c.maxPacket / frameBytes) * frameBytes;
  if (maxPacket <= 0) {
    *err = "capacity_zero";
    return false;
  }
  int interval = std::max(1, std::min(16, c.interval));
  int N = std::max(1, speedN0 >> (interval - 1));
  int needFrames = (targetRate + N - 1) / N;
  if (needFrames * frameBytes > maxPacket) {
    *err = "capacity_insufficient";
    return false;
  }
  if (c.syncType == 0 && !c.hasFeedback) {
    *err = "async_without_feedback";
    return false;
  }

  bool settable = false;
  int clockSource = 0;
  std::string rreason;
  if (!candidateSupportsRate(handle, c, controls, targetRate, &settable, &clockSource, &rreason)) {
    *err = rreason.empty() ? "rate_unsupported" : rreason;
    return false;
  }

  const ControlInfo* ci =
      (c.controlIndex >= 0 && c.controlIndex < (int)controls.size()) ? &controls[(size_t)c.controlIndex]
                                                                     : nullptr;
  std::string clockControl;
  bool doSetRate = false;

  if (c.protocol == 1) {
    // UAC1：先切换备用设置，再设置采样率
    int r = libusb_set_interface_alt_setting(handle, c.asIface, c.alt);
    if (r != 0) {
      *err = "set_alt_" + std::to_string(r);
      return false;
    }
    bool listed = !c.discrete || (std::find(c.rates.begin(), c.rates.end(), targetRate) != c.rates.end());
    if (settable) {
      if (!writeUac1Rate(handle, c.addrOut, targetRate)) {
        if (c.discrete && listed) {
          clockControl = "fixed_descriptor_set_cur_unsupported";
          *err = "uac1_set_cur_failed";
          // 描述符声明了该速率但设备拒绝 SET_CUR：仅当只有一个固定速率时可接受
          bool single = c.discrete && c.rates.size() == 1 && c.rates[0] == targetRate;
          if (single) {
            clockControl = "fixed_descriptor_set_cur_unsupported";
            *err = "uac1_rate_unverified";
          } else {
            return false;
          }
        } else {
          *err = "uac1_set_cur_failed";
          return false;
        }
      } else {
        doSetRate = true;
      }
    }
    // 回读校验
    if (clockControl != "fixed_descriptor_set_cur_unsupported") {
      bool verified = false;
      bool unknown = false;
      for (int attempt = 0; attempt < 4; attempt++) {
        int r2 = readUac1Rate(handle, c.addrOut);
        if (r2 <= 0) {
          unknown = true;
          break;
        }
        if (r2 == targetRate) {
          verified = true;
          break;
        }
        if (attempt < 3) sleepMs(5 << attempt);
      }
      if (verified) {
        clockControl = doSetRate ? (settable ? "set_cur_verified" : "fixed_get_cur_verified")
                                 : "fixed_get_cur_verified";
      } else if (unknown) {
        clockControl = doSetRate ? "set_cur_unverified" : "fixed_unverified";
        if (!settable && c.hasRateInfo) {
          // 固定速率且回读不可用
          clockControl = "fixed_descriptor_no_control";
        }
      } else {
        *err = "uac1_readback_mismatch";
        return false;
      }
    }
  } else {
    // UAC2：先设置时钟源采样率（UAC2 时钟可写时），再切换备用设置
    int r = libusb_set_interface_alt_setting(handle, c.asIface, 0);
    if (r != 0 && r != LIBUSB_ERROR_NOT_FOUND && r != LIBUSB_ERROR_PIPE) {
      *err = "set_alt0_" + std::to_string(r);
      return false;
    }
    if (settable && ci) {
      if (!writeClockSourceRate(handle, *ci, clockSource, targetRate)) {
        *err = "uac2_set_cur_failed";
        return false;
      }
      doSetRate = true;
    }
    // 回读
    if (ci) {
      bool verified = false;
      bool unknown = false;
      for (int attempt = 0; attempt < 4; attempt++) {
        int r2 = readClockSourceRate(handle, *ci, clockSource);
        if (r2 <= 0) {
          unknown = true;
          break;
        }
        if (r2 == targetRate) {
          verified = true;
          break;
        }
        if (attempt < 3) sleepMs(10 << attempt);
      }
      if (verified) {
        clockControl = doSetRate ? "set_cur_verified" : "read_only_get_cur_verified";
      } else if (unknown) {
        clockControl = doSetRate ? "set_cur_unverified" : "read_only_get_cur_unverified";
        if (!doSetRate) {
          *err = "uac2_clock_unreadable";
          return false;
        }
      } else {
        *err = "uac2_readback_mismatch";
        return false;
      }
    }
    r = libusb_set_interface_alt_setting(handle, c.asIface, c.alt);
    if (r != 0) {
      *err = "set_alt_" + std::to_string(r);
      return false;
    }
  }

  // 填会话参数
  s->protocol = c.protocol;
  s->ctrlIface = c.ctrlIface;
  s->asIface = c.asIface;
  s->alt = c.alt;
  s->outCh = c.channels;
  s->outBits = c.bits;
  s->outSubslot = c.subslot;
  s->outFrameBytes = frameBytes;
  s->maxPacket = c.maxPacket;
  s->maxPacketBytes = maxPacket;
  s->interval = interval;
  s->N = N;
  s->highSpeed = highSpeed;
  s->hasFeedback = c.hasFeedback;
  s->addrOut = (uint8_t)c.addrOut;
  s->addrFeedback = (uint8_t)c.addrFeedback;
  s->outRate = targetRate;
  s->srcRate = s->srcRate > 0 ? s->srcRate : targetRate;
  s->srcCh = srcCh > 0 ? srcCh : c.channels;
  s->srcBits = srcBits;
  s->srcSubslot = srcSubslot;
  s->clockControl = clockControl;
  s->resampled = (s->outRate != s->srcRate);
  s->bitPerfect = wantBitPerfect && !s->resampled && s->outBits >= s->srcBits && s->outCh == srcCh;
  if (s->bitPerfect == false && wantBitPerfect) {
    LOGI("bit-perfect requested but falls back: outRate=%d srcRate=%d outBits=%d srcBits=%d",
         s->outRate, s->srcRate, s->outBits, s->srcBits);
  }
  return true;
}

// 组装传输窗口并提交
bool setupTransfers(UsbSession* s, std::string* err) {
  int N = s->N;
  int p, c;
  if (s->hasFeedback) {
    p = std::max(8, std::min(128, N * 8 / 1000));
    c = 16;
  } else {
    int ms = std::max(1, N / 1000);
    p = std::max(32, std::min(128, 32 * ms));
    if (N > 1000) {
      int p8 = std::max(32, std::min(128, N * 8 / 1000));
      p = std::min(p, p8);
    }
    int targetPackets = (N > 1000 ? 160 : 320) * N / 1000;
    c = (targetPackets + p - 1) / p;
    c = std::max(8, std::min(16, c));
  }
  int maxBytesPerPacket = s->maxPacketBytes;
  if (!s->hasFeedback) {
    int needFrames = (s->outRate + N - 1) / N;
    maxBytesPerPacket = needFrames * s->outFrameBytes;
  }
  if (maxBytesPerPacket <= 0 || p <= 0 || c <= 0) {
    *err = "bad_window";
    return false;
  }
  s->packetsPerTransfer = p;
  s->numTransfers = c;
  s->maxFramesPerPacket = s->maxPacketBytes / s->outFrameBytes;
  s->scratchOut.assign((size_t)s->maxFramesPerPacket * (size_t)s->outCh, 0.0f);
  s->scratchIn.assign((size_t)(s->maxFramesPerPacket + 2 * 400 + 32) * (size_t)s->outCh, 0.0f);

  for (int i = 0; i < c; i++) {
    libusb_transfer* tr = libusb_alloc_transfer(p);
    if (!tr) {
      *err = "alloc_transfer";
      return false;
    }
    unsigned char* buf = (unsigned char*)calloc((size_t)p * (size_t)maxBytesPerPacket, 1);
    if (!buf) {
      libusb_free_transfer(tr);
      *err = "alloc_buffer";
      return false;
    }
    libusb_fill_iso_transfer(tr, s->handle, s->addrOut, buf, p * maxBytesPerPacket, p, dataTransferCb,
                             s, 0);
    for (int k = 0; k < p; k++) tr->iso_packet_desc[k].length = maxBytesPerPacket;
    tr->length = p * maxBytesPerPacket;
    s->transfers.push_back(tr);
  }

  if (s->hasFeedback) {
    int fbp = 8;
    s->fbPacketsPerTransfer = fbp;
    for (int i = 0; i < 4; i++) {
      libusb_transfer* tr = libusb_alloc_transfer(fbp);
      if (!tr) {
        *err = "alloc_fb_transfer";
        return false;
      }
      unsigned char* buf = (unsigned char*)calloc((size_t)fbp * 4, 1);
      if (!buf) {
        libusb_free_transfer(tr);
        *err = "alloc_fb_buffer";
        return false;
      }
      libusb_fill_iso_transfer(tr, s->handle, s->addrFeedback, buf, fbp * 4, fbp, feedbackTransferCb, s,
                               0);
      for (int k = 0; k < fbp; k++) tr->iso_packet_desc[k].length = 4;
      tr->length = fbp * 4;
      s->fbTransfers.push_back(tr);
    }
  }
  LOGI("usb window: N=%d p=%d c=%d maxPkt=%d fb=%d out=%d/%d/%d src=%d/%d bestEffort=%d",
       N, p, c, s->maxPacketBytes, s->hasFeedback ? 1 : 0, s->outRate, s->outBits, s->outSubslot,
       s->srcRate, s->srcCh, s->bitPerfect ? 1 : 0);
  return true;
}

void fillTransferAll(UsbSession* s) {
  // 初次提交前填充全部数据包
  for (auto* tr : s->transfers) {
    fillTransfer(s, tr);
  }
}

std::string doOpen(int fd, int srcRate, int srcChannels, int srcBits, int srcSubslot, bool wantBitPerfect,
                   float volume, std::shared_ptr<UsbSession>* outSession) {
  if (fd < 0) return failJson("invalid_fd");
  if (srcRate <= 0 || srcChannels <= 0) return failJson("invalid_source_format");
  if (srcBits <= 0) srcBits = 16;
  if (srcSubslot <= 0) srcSubslot = srcBits <= 16 ? 2 : (srcBits <= 24 ? 3 : 4);

  // 两次打开之间留有间隔，避免接口切换过快
  int64_t sinceClose = nowMs() - g_lastCloseMs.load();
  if (g_lastCloseMs.load() > 0 && sinceClose < 120) sleepMs(120 - (int)sinceClose);

  auto s = std::make_shared<UsbSession>();
  s->srcRate = srcRate;
  s->srcCh = srcChannels;
  s->srcBits = srcBits;
  s->srcSubslot = srcSubslot;
  s->volume.store(std::max(0.0f, std::min(1.0f, volume)));

  int rc = libusb_set_option(nullptr, LIBUSB_OPTION_NO_DEVICE_DISCOVERY);
  if (rc != 0 && rc != LIBUSB_ERROR_NOT_SUPPORTED) {
    LOGW("libusb_set_option NO_DEVICE_DISCOVERY: %d", rc);
  }
  rc = libusb_init(&s->ctx);
  if (rc != 0) return failJson("libusb_init_" + std::to_string(rc));

  rc = libusb_wrap_sys_device(s->ctx, (intptr_t)fd, &s->handle);
  if (rc != 0 || !s->handle) {
    int e = rc;
    if (s->ctx) libusb_exit(s->ctx);
    s->ctx = nullptr;
    return failJson("wrap_sys_device_" + std::to_string(e));
  }
  s->handleOpen = true;

  libusb_device* dev = libusb_get_device(s->handle);
  int speed = dev ? libusb_get_device_speed(dev) : LIBUSB_SPEED_UNKNOWN;
  const libusb_device_descriptor* dd = nullptr;
  libusb_device_descriptor ddLocal;
  if (dev && libusb_get_device_descriptor(dev, &ddLocal) == 0) dd = &ddLocal;

  libusb_config_descriptor* cfg = nullptr;
  rc = libusb_get_active_config_descriptor(dev, &cfg);
  if (rc != 0 || !cfg) {
    rc = libusb_get_config_descriptor(dev, 0, &cfg);
  }
  if (rc != 0 || !cfg) {
    int e = rc;
    closeSession(s, true);
    return failJson("config_descriptor_" + std::to_string(e));
  }

  // 总线速度推断
  bool highSpeed = false;
  if (speed == LIBUSB_SPEED_HIGH || speed == LIBUSB_SPEED_SUPER || speed == LIBUSB_SPEED_SUPER_PLUS) {
    highSpeed = true;
  } else if (speed == LIBUSB_SPEED_FULL || speed == LIBUSB_SPEED_LOW) {
    highSpeed = false;
  } else {
    // 未知：bcdUSB >= 3.0 → 高速；存在高带宽等时端点或包长 > 1023 → 高速；bcdUSB < 2.0 → 全速
    uint16_t bcd = dd ? dd->bcdUSB : 0;
    if (bcd >= 0x0300) {
      highSpeed = true;
    } else if (bcd < 0x0200) {
      highSpeed = false;
    } else {
      bool hb = false;
      for (int i = 0; i < cfg->bNumInterfaces && !hb; i++) {
        for (int a = 0; a < cfg->interface[i].num_altsetting && !hb; a++) {
          const libusb_interface_descriptor& id = cfg->interface[i].altsetting[a];
          for (int e = 0; e < id.bNumEndpoints; e++) {
            uint32_t wm = id.endpoint[e].wMaxPacketSize;
            if ((wm & 0x7FF) > 1023 || ((wm >> 11) & 3) > 0) {
              hb = true;
              break;
            }
          }
        }
      }
      highSpeed = hb;
    }
  }
  int speedN0 = highSpeed ? 8000 : 1000;

  // 解析控制接口与音频流候选
  std::vector<ControlInfo> controls;
  for (int i = 0; i < cfg->bNumInterfaces; i++) {
    for (int a = 0; a < cfg->interface[i].num_altsetting; a++) {
      const libusb_interface_descriptor& id = cfg->interface[i].altsetting[a];
      if (id.bInterfaceClass == 0x01 && id.bInterfaceSubClass == 0x01) {
        ControlInfo ci;
        parseControlInterface(id, &ci);
        controls.push_back(std::move(ci));
      }
    }
  }
  std::vector<Candidate> cands;
  for (int i = 0; i < cfg->bNumInterfaces; i++) {
    for (int a = 0; a < cfg->interface[i].num_altsetting; a++) {
      const libusb_interface_descriptor& id = cfg->interface[i].altsetting[a];
      if (id.bInterfaceClass == 0x01 && id.bInterfaceSubClass == 0x02) {
        parseStreamingAlt(id, speedN0, &cands);
      }
    }
  }
  // 关联候选到控制接口
  for (auto& c : cands) {
    if (c.protocol == 2) {
      for (int ci = 0; ci < (int)controls.size(); ci++) {
        auto it = controls[(size_t)ci].terminalClock.find(c.terminalId);
        if (it != controls[(size_t)ci].terminalClock.end()) {
          c.controlIndex = ci;
          c.clockId = it->second;
          break;
        }
      }
      if (c.controlIndex < 0 && !controls.empty()) {
        c.controlIndex = 0;
      }
    } else {
      if (controls.empty()) {
        // UAC1 无控制接口也能设置采样率（wIndex 为端点），使用 AS 接口号占位
        c.controlIndex = -1;
        c.ctrlIface = c.asIface;
      } else {
        c.controlIndex = 0;
        c.ctrlIface = controls[0].iface;
      }
    }
    if (c.protocol == 2 && c.controlIndex >= 0) c.ctrlIface = controls[(size_t)c.controlIndex].iface;
  }

  std::string devDesc = "USB Audio";
  if (dd) {
    char buf[64];
    snprintf(buf, sizeof(buf), "%04x:%04x", dd->idVendor, dd->idProduct);
    devDesc = buf;
  }

  if (cands.empty()) {
    libusb_free_config_descriptor(cfg);
    closeSession(s, true);
    return failJson("no_uac_pcm_streaming_interface");
  }

  // 尝试顺序：先比特完美（源采样率、位深 >= 源、声道一致），再普通模式逐采样率尝试
  int ratesPool[] = {44100, 48000, 88200, 96000, 176400, 192000, 352800, 384000,
                     32000, 24000, 16000, 8000,  22050, 11025};
  std::vector<int> rateOrder;
  rateOrder.push_back(srcRate);
  bool srcFamily48 = (srcRate % 48000 == 0) || (srcRate == 8000) || (srcRate == 16000) || (srcRate == 24000) || (srcRate == 32000) || (srcRate == 192000) || (srcRate == 96000) || (srcRate == 384000);
  std::vector<std::pair<int, double>> others;
  for (int r : ratesPool) {
    if (r == srcRate) continue;
    bool fam48 = (r % 48000 == 0) || (r == 8000) || (r == 16000) || (r == 24000) || (r == 32000) || (r == 192000) || (r == 96000) || (r == 384000);
    double d = std::fabs(std::log((double)r / (double)srcRate));
    double key = (fam48 == srcFamily48 ? 0.0 : 10.0) + d;
    others.push_back({r, key});
  }
  std::sort(others.begin(), others.end(),
            [](const std::pair<int, double>& a, const std::pair<int, double>& b) {
              return a.second < b.second;
            });
  for (auto& p : others) rateOrder.push_back(p.first);

  auto layoutScore = [&](const Candidate& c) -> int {
    int score = (c.protocol == 2) ? 11000 : 10000;
    if (c.bits == srcBits && c.subslot == srcSubslot) score += 300;
    else if (c.bits == srcBits) score += 260;
    else if (c.bits > srcBits) score += 200;
    else score += 100;
    if (c.channels == srcChannels) score += 100;
    else if (c.channels == 2) score += 50;
    if (c.syncType == 1) score += 40;
    else if (c.syncType == 2) score += 30;
    else score += 20;
    return score;
  };

  auto tryAll = [&](bool bpPass) -> bool {
    for (size_t ri = 0; ri < rateOrder.size(); ri++) {
      int rate = rateOrder[ri];
      if (bpPass && rate != srcRate) break;
      struct Ranked {
        int idx;
        int score;
      };
      std::vector<Ranked> ranked;
      for (int i = 0; i < (int)cands.size(); i++) {
        const Candidate& c = cands[(size_t)i];
        if (bpPass) {
          if (rate != srcRate) continue;
          if (c.channels != srcChannels) continue;
          if (c.bits < srcBits) continue;
          if (c.syncType == 0 && !c.hasFeedback) continue;
        }
        int frameBytes = c.channels * c.subslot;
        int maxPkt = (c.maxPacket / frameBytes) * frameBytes;
        int interval = std::max(1, std::min(16, c.interval));
        int N = std::max(1, speedN0 >> (interval - 1));
        int needFrames = (rate + N - 1) / N;
        if (maxPkt <= 0 || needFrames * frameBytes > maxPkt) continue;
        ranked.push_back({i, layoutScore(c)});
      }
      std::sort(ranked.begin(), ranked.end(), [](const Ranked& a, const Ranked& b) {
        return a.score != b.score ? a.score > b.score : a.idx < b.idx;
      });
      for (const auto& rk : ranked) {
        const Candidate& c = cands[(size_t)rk.idx];
        std::string why;
        bool ok = attemptCandidate(s.get()->handle, c, controls, rate, srcChannels, srcBits, srcSubslot,
                                   speedN0, highSpeed, bpPass && wantBitPerfect, s.get(), &why);
        if (ok) {
          s->resampled = (s->outRate != s->srcRate);
          s->bitPerfect = (bpPass && wantBitPerfect) && !s->resampled && s->outBits >= s->srcBits &&
                          s->outCh == srcChannels;
          s->description = devDesc;
          LOGI("usb opened: proto=%d rate=%d bits=%d/%d ch=%d resampled=%d bp=%d clock=%s why=%s",
               s->protocol, s->outRate, s->outBits, s->outSubslot, s->outCh, s->resampled ? 1 : 0,
               s->bitPerfect ? 1 : 0, s->clockControl.c_str(), why.c_str());
          return true;
        }
        if (!s->orphaned) releaseInterfaces(s.get());
        LOGD("candidate rejected: proto=%d as=%d alt=%d %d/%d/%d rate=%d reason=%s", c.protocol,
             c.asIface, c.alt, c.bits, c.subslot, c.channels, rate, why.c_str());
      }
      // 比特完美尝试只针对源采样率
      if (bpPass) break;
    }
    return false;
  };

  bool opened = false;
  if (wantBitPerfect) {
    opened = tryAll(true);
  }
  if (!opened) {
    opened = tryAll(false);
  }

  if (!opened) {
    libusb_free_config_descriptor(cfg);
    closeSession(s, true);
    return failJson("no_compatible_output_format");
  }
  libusb_free_config_descriptor(cfg);
  cfg = nullptr;

  // 初始化管线
  size_t capFrames = (size_t)s->srcRate * 3;
  size_t maxFramesByMem = (64u * 1024u * 1024u) / (sizeof(float) * (size_t)std::max(1, s->srcCh));
  if (capFrames > maxFramesByMem) capFrames = maxFramesByMem;
  if (capFrames < (size_t)s->outRate) capFrames = (size_t)s->outRate;
  s->ring.init(s->srcCh, capFrames);
  if (s->resampled) {
    if (!s->resampler.init(s->srcRate, s->outRate, s->outCh)) {
      closeSession(s, true);
      return failJson("resampler_init_failed");
    }
  }
  s->fbNominalR = ((uint64_t)s->outRate << 32) / (uint64_t)s->N;

  std::string werr;
  if (!setupTransfers(s.get(), &werr)) {
    closeSession(s, true);
    return failJson("setup_transfers_" + werr);
  }

  *outSession = s;
  char buf[768];
  snprintf(buf, sizeof(buf),
           "{\"ok\":true,\"rate\":%d,\"channels\":%d,\"bits\":%d,\"subslot\":%d,\"protocol\":%d,"
           "\"resampled\":%s,\"bitPerfect\":%s,\"feedback\":%s,\"clockControl\":\"%s\","
           "\"srcRate\":%d,\"srcChannels\":%d,\"requestedBitPerfect\":%s,\"description\":\"%s\"}",
           s->outRate, s->outCh, s->outBits, s->outSubslot, s->protocol, s->resampled ? "true" : "false",
           s->bitPerfect ? "true" : "false", s->hasFeedback ? "true" : "false",
           jsonEscape(s->clockControl).c_str(), s->srcRate, s->srcCh,
           wantBitPerfect ? "true" : "false", jsonEscape(s->description).c_str());
  return std::string(buf);
}

}  // namespace

/* ============================ 对外 API ============================ */

namespace {
std::mutex g_apiMutex;
std::shared_ptr<UsbSession> g_session;
}  // namespace

std::string usbAudioOpen(int fd, int srcRate, int srcChannels, int srcBits, int srcSubslot,
                         bool bitPerfect, float volume) {
  std::lock_guard<std::mutex> lk(g_apiMutex);
  if (g_session) {
    closeSession(g_session, true);
    g_session.reset();
  }
  std::shared_ptr<UsbSession> s;
  std::string res = doOpen(fd, srcRate, srcChannels, srcBits, srcSubslot, bitPerfect, volume, &s);
  if (s) g_session = s;
  return res;
}

int usbAudioWrite(const float* data, int frames) {
  std::shared_ptr<UsbSession> s;
  {
    std::lock_guard<std::mutex> lk(g_apiMutex);
    s = g_session;
  }
  if (!s || frames <= 0) return 0;
  std::lock_guard<std::mutex> rl(s->ringMutex);
  return s->ring.writeLocked(data, frames);
}

int usbAudioBufferedFrames() {
  std::shared_ptr<UsbSession> s;
  {
    std::lock_guard<std::mutex> lk(g_apiMutex);
    s = g_session;
  }
  if (!s) return 0;
  std::lock_guard<std::mutex> rl(s->ringMutex);
  return s->ring.availableLocked();
}

int usbAudioCapacityFrames() {
  std::shared_ptr<UsbSession> s;
  {
    std::lock_guard<std::mutex> lk(g_apiMutex);
    s = g_session;
  }
  if (!s) return 0;
  return (int)s->ring.capacity();
}

void usbAudioPlay() {
  std::shared_ptr<UsbSession> s;
  {
    std::lock_guard<std::mutex> lk(g_apiMutex);
    s = g_session;
  }
  if (!s || s->transportFailed.load() || s->deviceGone.load()) return;
  {
    std::lock_guard<std::mutex> lk(s->submitMutex);
    if (s->running.load()) {
      s->paused.store(false);
      return;
    }
    if (s->stop.load()) return;
    s->paused.store(false);
    s->running.store(true);
    s->errorScore = 0;
    s->lastCompleteMs = nowMs();
    s->inFlight.store(0);
    s->fbInFlight.store(0);
  }
  fillTransferAll(s.get());
  // 提交数据与反馈传输
  for (auto* tr : s->transfers) {
    int rc = libusb_submit_transfer(tr);
    if (rc != 0) {
      LOGE("initial submit failed: %d", rc);
      if (rc == LIBUSB_ERROR_NO_DEVICE) s->deviceGone.store(true);
      s->transportFailed.store(true);
      break;
    }
    s->inFlight.fetch_add(1);
  }
  if (!s->transportFailed.load()) {
    for (auto* tr : s->fbTransfers) {
      int rc = libusb_submit_transfer(tr);
      if (rc != 0) {
        s->deviceGone.store(true);
        s->transportFailed.store(true);
        break;
      }
      s->fbInFlight.fetch_add(1);
    }
  }
  s->stop.store(false);
  s->eventDone.store(false);
  s->eventThread = std::thread(eventLoop, s);
}

void usbAudioPause() {
  std::shared_ptr<UsbSession> s;
  {
    std::lock_guard<std::mutex> lk(g_apiMutex);
    s = g_session;
  }
  if (!s) return;
  s->paused.store(true);
}

void usbAudioFlush(int64_t basePositionMs) {
  std::shared_ptr<UsbSession> s;
  {
    std::lock_guard<std::mutex> lk(g_apiMutex);
    s = g_session;
  }
  if (!s) return;
  {
    std::lock_guard<std::mutex> pl(s->pipelineMutex);
    {
      std::lock_guard<std::mutex> rl(s->ringMutex);
      // 清空环形缓冲
      s->ring.init(s->srcCh, s->ring.capacity());
    }
    if (s->resampled) s->resampler.reset();
    s->rem = 0;
    s->phi = 0;
    s->playedFrames.store(0);
    s->basePositionMs.store(basePositionMs);
  }
}

void usbAudioSetVolume(float volume) {
  std::shared_ptr<UsbSession> s;
  {
    std::lock_guard<std::mutex> lk(g_apiMutex);
    s = g_session;
  }
  if (!s) return;
  s->volume.store(std::max(0.0f, std::min(1.0f, volume)));
}

std::string usbAudioStats() {
  std::shared_ptr<UsbSession> s;
  {
    std::lock_guard<std::mutex> lk(g_apiMutex);
    s = g_session;
  }
  if (!s) return "{\"active\":false}";
  int buffered = 0;
  size_t cap = 0;
  {
    std::lock_guard<std::mutex> rl(s->ringMutex);
    buffered = s->ring.availableLocked();
    cap = s->ring.capacity();
  }
  int64_t positionMs = s->basePositionMs.load();
  if (s->outRate > 0) {
    positionMs += (int64_t)((s->playedFrames.load() * 1000ULL) / (uint64_t)s->outRate);
  }
  int64_t lastFb = s->lastFeedbackMs.load();
  int64_t fbAge = nowMs() - lastFb;
  bool fbValid = s->fbValid && lastFb > 0 && fbAge < 300;
  char buf[512];
  snprintf(buf, sizeof(buf),
           "{\"active\":true,\"positionMs\":%lld,\"bufferedFrames\":%d,\"capacityFrames\":%zu,"
           "\"underruns\":%llu,\"transportFailed\":%s,\"deviceGone\":%s,\"running\":%s,"
           "\"paused\":%s,\"outRate\":%d,\"outBits\":%d,\"outChannels\":%d,\"outSubslot\":%d,"
           "\"bitPerfect\":%s,\"resampled\":%s,\"feedbackValid\":%s,\"clockControl\":\"%s\"}",
           (long long)positionMs, buffered, cap, (unsigned long long)s->underrunEvents.load(),
           s->transportFailed.load() ? "true" : "false", s->deviceGone.load() ? "true" : "false",
           s->running.load() ? "true" : "false", s->paused.load() ? "true" : "false", s->outRate,
           s->outBits, s->outCh, s->outSubslot, s->bitPerfect ? "true" : "false",
           s->resampled ? "true" : "false", fbValid ? "true" : "false", s->clockControl.c_str());
  return std::string(buf);
}

void usbAudioClose() {
  std::shared_ptr<UsbSession> s;
  {
    std::lock_guard<std::mutex> lk(g_apiMutex);
    s = g_session;
    g_session.reset();
  }
  if (s) closeSession(s, true);
}
