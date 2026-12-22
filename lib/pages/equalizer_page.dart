import 'dart:async';

import 'package:flutter/material.dart';

import '../api/netease_client.dart';
import '../app_scope.dart';
import '../player/player_controller.dart';
import '../theme.dart';
import '../widgets/common.dart';
import '../widgets/meilox_ui.dart';

/// MeiloX 风格「均衡器」页：开关 + 预设 + 5 段垂直滑块，调节后立即作用于播放。
class EqualizerPage extends StatefulWidget {
  const EqualizerPage({super.key});

  @override
  State<EqualizerPage> createState() => _EqualizerPageState();
}

class _EqualizerPageState extends State<EqualizerPage> {
  final ScrollController _scroll = ScrollController();

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _setEnabled(bool v) async {
    final api = AppScope.of(context).api;
    try {
      await api.updateSettings(eqEnabled: v);
      if (mounted) showToast(context, v ? '已开启均衡器' : '已关闭均衡器');
    } catch (_) {}
  }

  Future<void> _pickPreset(EqPreset p) async {
    final api = AppScope.of(context).api;
    try {
      // 选预设时若均衡器还关着，顺手打开，方便直接听到效果。
      await api.updateSettings(
        eqPreset: p.id,
        eqEnabled: api.eqEnabled ? null : true,
      );
      if (mounted) showToast(context, '已切换为「${p.name}」');
    } catch (_) {}
  }

  void _setGain(int index, double value) {
    final api = AppScope.of(context).api;
    final next = List<double>.of(api.eqGains);
    next[index] = value
        .roundToDouble()
        .clamp(-kEqGainBound, kEqGainBound)
        .toDouble();
    unawaited(
      api.updateSettings(
        eqPreset: api.eqPreset == 'custom' ? null : 'custom',
        eqGains: next,
      ),
    );
  }

  Future<void> _reset() async {
    final api = AppScope.of(context).api;
    try {
      await api.updateSettings(eqPreset: 'flat');
      if (mounted) showToast(context, '已恢复平坦');
    } catch (_) {}
  }

  String _presetName(NetEaseClient api) {
    if (api.eqPreset == 'custom') return '自定义';
    return eqPresetById(api.eqPreset).name;
  }

  @override
  Widget build(BuildContext context) {
    watchAppTheme(context);
    final api = AppScope.of(context).api;
    return Scaffold(
      backgroundColor: mGrouped,
      body: ListenableBuilder(
        listenable: api,
        builder: (context, _) {
          final enabled = api.eqEnabled;
          final gains = api.eqGains;
          return CustomScrollView(
            controller: _scroll,
            physics: const AlwaysScrollableScrollPhysics(
              parent: BouncingScrollPhysics(),
            ),
            slivers: [
              MeiloXSliverHeader(
                title: '均衡器',
                controller: _scroll,
                showBack: true,
                background: mGrouped,
              ),
              SliverToBoxAdapter(
                child: Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 760),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        if (!PlayerController.eqSupported) ...[
                          const SizedBox(height: 16),
                          _card(
                            child: Padding(
                              padding: const EdgeInsets.all(14),
                              child: Row(
                                children: [
                                  Icon(
                                    Icons.info_outline_rounded,
                                    size: 18,
                                    color: mText2,
                                  ),
                                  const SizedBox(width: 8),
                                  Expanded(
                                    child: Text(
                                      '当前系统不支持系统均衡器音效，均衡器调节仅 Android 端生效。',
                                      style: TextStyle(
                                        fontSize: 12.5,
                                        color: mText2,
                                        height: 1.4,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ],
                        _sectionLabel('开关'),
                        _card(
                          child: Padding(
                            padding: const EdgeInsets.fromLTRB(16, 10, 8, 10),
                            child: Row(
                              children: [
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        '启用均衡器',
                                        style: TextStyle(
                                          fontSize: 15.5,
                                          fontWeight: FontWeight.w500,
                                          color: mText,
                                        ),
                                      ),
                                      SizedBox(height: 3),
                                      Text(
                                        '使用系统均衡器调节各频段增益，播放中实时生效',
                                        style: TextStyle(
                                          fontSize: 12.5,
                                          color: mText2,
                                          height: 1.35,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                                Switch(value: enabled, onChanged: _setEnabled),
                              ],
                            ),
                          ),
                        ),
                        _sectionLabel('预设'),
                        _card(
                          child: Padding(
                            padding: const EdgeInsets.fromLTRB(12, 12, 12, 14),
                            child: Wrap(
                              spacing: 8,
                              runSpacing: 8,
                              children: [
                                for (final p in kEqPresets)
                                  _PresetChip(
                                    label: p.name,
                                    selected: enabled && api.eqPreset == p.id,
                                    onTap: () => _pickPreset(p),
                                  ),
                              ],
                            ),
                          ),
                        ),
                        _sectionLabel('频段调节'),
                        _card(
                          child: Padding(
                            padding: const EdgeInsets.fromLTRB(4, 12, 4, 8),
                            child: Column(
                              children: [
                                Opacity(
                                  opacity: enabled ? 1 : 0.45,
                                  child: IgnorePointer(
                                    ignoring: !enabled,
                                    child: Row(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.end,
                                      children: [
                                        for (
                                          var i = 0;
                                          i < kEqBandFreqs.length;
                                          i++
                                        )
                                          Expanded(
                                            child: _BandColumn(
                                              label: kEqBandLabels[i],
                                              gain: gains[i],
                                              onChanged: (v) => _setGain(i, v),
                                            ),
                                          ),
                                      ],
                                    ),
                                  ),
                                ),
                                if (!enabled)
                                  Padding(
                                    padding: EdgeInsets.fromLTRB(12, 2, 12, 6),
                                    child: Text(
                                      '开启均衡器后可拖动滑块调节各频段',
                                      style: TextStyle(
                                        fontSize: 12.5,
                                        color: mText2,
                                      ),
                                    ),
                                  ),
                                const SizedBox(height: 4),
                                Padding(
                                  padding: const EdgeInsets.only(
                                    left: 12,
                                    right: 4,
                                  ),
                                  child: Row(
                                    children: [
                                      Expanded(
                                        child: Text(
                                          api.eqPreset == 'custom'
                                              ? '当前：自定义'
                                              : '当前预设：${enabled ? _presetName(api) : '${_presetName(api)}（未启用）'}',
                                          style: TextStyle(
                                            fontSize: 13,
                                            color: mText2,
                                          ),
                                        ),
                                      ),
                                      TextButton(
                                        onPressed: api.eqPreset == 'flat'
                                            ? null
                                            : _reset,
                                        style: TextButton.styleFrom(
                                          foregroundColor: mAccent,
                                          disabledForegroundColor: mText3,
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 10,
                                            vertical: 6,
                                          ),
                                          minimumSize: Size.zero,
                                          tapTargetSize:
                                              MaterialTapTargetSize.shrinkWrap,
                                        ),
                                        child: const Text(
                                          '重置',
                                          style: TextStyle(
                                            fontSize: 14,
                                            fontWeight: FontWeight.w600,
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                        Padding(
                          padding: EdgeInsets.fromLTRB(20, 14, 20, 0),
                          child: Text(
                            '增益范围 -12 dB ~ +12 dB。均衡器基于安卓系统音效，不同机型支持的频段数量略有差异，应用会按频率自动映射；部分机型或蓝牙设备可能不支持，此时设置不会生效。',
                            style: TextStyle(
                              fontSize: 12,
                              color: mText2,
                              height: 1.55,
                            ),
                          ),
                        ),
                        SizedBox(height: 32 + MeiloX.bottomInset(context)),
                      ],
                    ),
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  Widget _sectionLabel(String s) => Padding(
    padding: const EdgeInsets.fromLTRB(20, 20, 20, 8),
    child: Text(
      s,
      style: TextStyle(
        fontSize: 13,
        fontWeight: FontWeight.w600,
        color: mText2,
        letterSpacing: 0.3,
      ),
    ),
  );

  Widget _card({required Widget child}) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 16),
    child: DecoratedBox(
      decoration: BoxDecoration(
        color: mCard,
        borderRadius: BorderRadius.circular(16),
      ),
      child: child,
    ),
  );
}

/// 预设胶囊。
class _PresetChip extends StatelessWidget {
  const _PresetChip({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    watchAppTheme(context);
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 160),
        curve: Curves.easeOut,
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
        decoration: BoxDecoration(
          color: selected ? mAccent : mFill,
          borderRadius: BorderRadius.circular(999),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 13.5,
            fontWeight: FontWeight.w600,
            color: selected ? Colors.white : mText,
          ),
        ),
      ),
    );
  }
}

/// 单个频段：顶部 dB 数值 + 垂直滑块 + 底部频率标签。
class _BandColumn extends StatelessWidget {
  const _BandColumn({
    required this.label,
    required this.gain,
    required this.onChanged,
  });

  final String label;
  final double gain;
  final ValueChanged<double> onChanged;

  @override
  Widget build(BuildContext context) {
    watchAppTheme(context);
    final rounded = gain.round();
    final text = rounded > 0 ? '+$rounded' : '$rounded';
    final neutral = rounded == 0;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
          decoration: BoxDecoration(
            color: neutral ? mFill : mAccent.withValues(alpha: 0.10),
            borderRadius: BorderRadius.circular(6),
          ),
          child: Text(
            text,
            style: TextStyle(
              fontSize: 11.5,
              fontWeight: FontWeight.w700,
              color: neutral ? mText2 : mAccent,
            ),
          ),
        ),
        const SizedBox(height: 2),
        SizedBox(
          height: 176,
          width: 48,
          child: RotatedBox(
            quarterTurns: 3,
            child: SliderTheme(
              data: SliderTheme.of(context).copyWith(
                trackHeight: 4,
                activeTrackColor: mAccent,
                inactiveTrackColor: mFill2,
                thumbColor: Colors.white,
                overlayColor: mAccent.withValues(alpha: 0.12),
                thumbShape: const RoundSliderThumbShape(
                  enabledThumbRadius: 9,
                  elevation: 2,
                ),
                overlayShape: const RoundSliderOverlayShape(overlayRadius: 18),
                trackShape: const RoundedRectSliderTrackShape(),
              ),
              child: Slider(
                value: gain.clamp(-kEqGainBound, kEqGainBound).toDouble(),
                min: -kEqGainBound,
                max: kEqGainBound,
                divisions: (kEqGainBound * 2).round(),
                onChanged: onChanged,
              ),
            ),
          ),
        ),
        Text(
          label,
          style: TextStyle(
            fontSize: 11.5,
            fontWeight: FontWeight.w500,
            color: mText2,
          ),
        ),
        const SizedBox(height: 2),
      ],
    );
  }
}
