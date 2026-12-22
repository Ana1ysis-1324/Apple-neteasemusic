import 'package:flutter/material.dart';

import '../api/netease_client.dart';
import '../theme.dart';

/// 音质选择底部面板（设置页默认音质 / 下载音质共用）。
///
/// 返回选中的音质 level，取消时返回 null。
Future<String?> showQualityPickerSheet(
  BuildContext context, {
  required String title,
  String? current,
  String? note,
}) {
  return showModalBottomSheet<String>(
    context: context,
    backgroundColor: Colors.transparent,
    isScrollControlled: true,
    builder: (_) => SafeArea(
      top: false,
      child: Container(
        decoration: const BoxDecoration(
          color: mCard,
          borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
        ),
        padding: const EdgeInsets.only(top: 8, bottom: 10),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 36,
                height: 4,
                margin: const EdgeInsets.only(bottom: 12),
                decoration: BoxDecoration(
                  color: mText3,
                  borderRadius: BorderRadius.circular(999),
                ),
              ),
              Padding(
                padding: const EdgeInsets.only(bottom: 6),
                child: Text(
                  title,
                  style: const TextStyle(
                    fontSize: 17,
                    fontWeight: FontWeight.w700,
                    color: mText,
                  ),
                ),
              ),
              if (note != null)
                Padding(
                  padding: const EdgeInsets.fromLTRB(24, 0, 24, 8),
                  child: Text(
                    note,
                    textAlign: TextAlign.center,
                    style: const TextStyle(
                      fontSize: 12.5,
                      height: 1.4,
                      color: mText2,
                    ),
                  ),
                ),
              for (final level in kQualityLevels)
                GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: () => Navigator.of(context).pop(level),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 20,
                      vertical: 12,
                    ),
                    child: Row(
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                kQualityLabels[level] ?? level,
                                style: const TextStyle(
                                  fontSize: 15.5,
                                  fontWeight: FontWeight.w500,
                                  color: mText,
                                ),
                              ),
                              const SizedBox(height: 2),
                              Text(
                                kQualityDescriptions[level] ?? '',
                                style: const TextStyle(
                                  fontSize: 12,
                                  color: mText2,
                                ),
                              ),
                            ],
                          ),
                        ),
                        if (level == current)
                          const Icon(
                            Icons.check_rounded,
                            size: 22,
                            color: mAccent,
                          ),
                      ],
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    ),
  );
}
