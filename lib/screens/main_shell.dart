import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../utils/constants.dart';
import 'dictionary_screen.dart';
import 'pronunciation_screen.dart';

/// VocaTone: главная — Словарь; из него переход в Тренажёр.
class MainShell extends StatelessWidget {
  const MainShell({super.key});

  @override
  Widget build(BuildContext context) {
    return const DictionaryScreen();
  }
}

/// Открыть тренажёр произношения поверх словаря.
Future<void> openTrainer(BuildContext context) async {
  await Navigator.of(context).push(
    MaterialPageRoute<void>(
      builder: (_) => PronunciationScreen(
        onBack: () => Navigator.of(context).maybePop(),
      ),
    ),
  );
}

Future<void> showDonateSheet(BuildContext context) async {
  await showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
    ),
    builder: (ctx) => const _DonateSheetBody(),
  );
}

class _DonateSheetBody extends StatefulWidget {
  const _DonateSheetBody();

  @override
  State<_DonateSheetBody> createState() => _DonateSheetBodyState();
}

class _DonateSheetBodyState extends State<_DonateSheetBody> {
  bool _showQr = false;

  Future<void> _openDonate() async {
    final uri = Uri.parse(AppConstants.donateUrl);
    try {
      await launchUrl(uri, mode: LaunchMode.externalApplication);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Не удалось открыть: $e')),
        );
      }
    }
  }

  Future<void> _openMail() async {
    final uri = Uri(scheme: 'mailto', path: AppConstants.donateEmail);
    try {
      await launchUrl(uri);
    } catch (_) {}
  }

  Future<void> _openGithub() async {
    final uri = Uri.parse(AppConstants.githubUrl);
    try {
      await launchUrl(uri, mode: LaunchMode.externalApplication);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Не удалось открыть: $e')),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final bottomPad =
        MediaQuery.of(context).viewInsets.bottom +
        MediaQuery.of(context).padding.bottom +
        24;
    return SafeArea(
      top: false,
      child: SingleChildScrollView(
        padding: EdgeInsets.fromLTRB(20, 12, 20, bottomPad),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 40,
              height: 4,
              decoration: BoxDecoration(
                color: Colors.black26,
                borderRadius: BorderRadius.circular(2),
              ),
            ),
            const SizedBox(height: 16),
            const Text('☕', style: TextStyle(fontSize: 36)),
            const SizedBox(height: 8),
            const Text(
              'Поддержать разработку',
              style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700),
            ),
            const SizedBox(height: 8),
            const Text(
              'VocaTone бесплатен. Если приложение полезно — можно угостить разработчика кофе через СБП.',
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 14, color: Colors.black54),
            ),
            const SizedBox(height: 20),
            FilledButton.icon(
              onPressed: _openDonate,
              icon: const Icon(Icons.coffee_outlined),
              label: const Text('Угостить кофе (СБП)'),
              style: FilledButton.styleFrom(
                minimumSize: const Size.fromHeight(48),
              ),
            ),
            const SizedBox(height: 12),
            InkWell(
              onTap: () => setState(() => _showQr = !_showQr),
              child: const Text(
                'QR код',
                style: TextStyle(
                  color: Colors.blue,
                  decoration: TextDecoration.underline,
                  fontSize: 15,
                ),
              ),
            ),
            if (_showQr) ...[
              const SizedBox(height: 12),
              GestureDetector(
                onTap: _openDonate,
                child: Image.asset(
                  'assets/donate_qr.png',
                  width: 200,
                  height: 200,
                  fit: BoxFit.contain,
                  errorBuilder: (_, __, ___) => const Text(
                    'QR недоступен',
                    style: TextStyle(color: Colors.black54),
                  ),
                ),
              ),
              const SizedBox(height: 6),
              const Text(
                'Нажмите на QR или кнопку СБП выше',
                style: TextStyle(fontSize: 12, color: Colors.black45),
              ),
            ],
            const SizedBox(height: 20),
            const Text('Связь с разработчиком'),
            const SizedBox(height: 4),
            GestureDetector(
              onTap: _openMail,
              child: Text(
                'email: ${AppConstants.donateEmail}',
                style: const TextStyle(color: Colors.black54),
              ),
            ),
            const SizedBox(height: 8),
            GestureDetector(
              onTap: _openGithub,
              child: Text(
                AppConstants.githubUrl,
                textAlign: TextAlign.center,
                style: const TextStyle(
                  color: Colors.blue,
                  fontSize: 13,
                  decoration: TextDecoration.underline,
                ),
              ),
            ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
  }
}
