import 'package:flutter/material.dart';

import '../theme.dart';
import '../widgets/common.dart';
import 'web_login_page.dart';

/// 登录弹层：仅保留网页登录（在 App 内置浏览器中打开网易云官方登录页）。
Future<bool?> showLoginSheet(BuildContext context) {
  return showModalBottomSheet<bool>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    barrierColor: Colors.black.withValues(alpha: 0.35),
    builder: (_) => const LoginSheet(),
  );
}

class LoginSheet extends StatelessWidget {
  const LoginSheet({super.key});

  Future<void> _openWebLogin(BuildContext context) async {
    if (!webLoginSupported) {
      showToast(context, '网页登录仅支持 Android / iOS 手机端');
      return;
    }
    final ok = await openWebLogin(context);
    if (ok == true && context.mounted) Navigator.of(context).pop(true);
  }

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      top: false,
      child: Container(
        decoration: const BoxDecoration(
          color: mBg,
          borderRadius: BorderRadius.vertical(top: Radius.circular(26)),
        ),
        padding: const EdgeInsets.fromLTRB(20, 10, 20, 20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Center(
              child: Container(
                width: 38,
                height: 4.5,
                decoration: BoxDecoration(
                  color: mText3,
                  borderRadius: BorderRadius.circular(3),
                ),
              ),
            ),
            const SizedBox(height: 20),
            Row(
              children: [
                Container(
                  width: 42,
                  height: 42,
                  decoration: BoxDecoration(
                    color: mAccent.withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: const Icon(Icons.language_rounded, color: mAccent, size: 23),
                ),
                const SizedBox(width: 12),
                const Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('登录网易云音乐', style: TextStyle(fontSize: 19, fontWeight: FontWeight.w700, color: mText)),
                      SizedBox(height: 3),
                      Text('通过官方网页登录，登录后自动同步账号', style: TextStyle(fontSize: 12.5, color: mText2)),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 18),
            const Text(
              '将在 App 内打开网易云音乐官方登录页，使用手机号验证码、密码或扫码完成登录。登录成功后页面会自动关闭并返回，无需手动复制任何信息。',
              style: TextStyle(fontSize: 13.5, color: mText2, height: 1.6),
            ),
            const SizedBox(height: 18),
            SizedBox(
              width: double.infinity,
              child: AppButton(
                label: '打开官方登录页',
                icon: Icons.language_rounded,
                onTap: () => _openWebLogin(context),
              ),
            ),
            if (!webLoginSupported) ...[
              const SizedBox(height: 10),
              const Center(
                child: Text(
                  '网页登录目前仅支持 Android / iOS 手机端',
                  style: TextStyle(fontSize: 12, color: Color(0xFFFF9F0A)),
                ),
              ),
            ],
            const SizedBox(height: 18),
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(color: mFill, borderRadius: BorderRadius.circular(14)),
              child: const Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('操作步骤', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: mText)),
                  SizedBox(height: 8),
                  Text(
                    '1. 点击上方按钮，等待网易云官方登录页加载完成；\n2. 在页面里选择手机号验证码 / 密码 / 扫码登录；\n3. 登录成功后页面会自动关闭，回到 App 即为已登录状态。',
                    style: TextStyle(fontSize: 12.5, color: mText2, height: 1.65),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
