import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../evaluation/money_eval_controller.dart';

/// Para modeli ölçüm sayfası: telefona `adb push` ile atılan etiketli
/// fotoğrafları mevcut para hattından geçirir ve CSV yazar.
class MoneyEvalSheet extends ConsumerStatefulWidget {
  const MoneyEvalSheet({super.key, required this.onSpeak});

  final Future<void> Function(String text) onSpeak;

  @override
  ConsumerState<MoneyEvalSheet> createState() => _MoneyEvalSheetState();
}

class _MoneyEvalSheetState extends ConsumerState<MoneyEvalSheet> {
  int _lastSpokenTenth = 0;

  @override
  void initState() {
    super.initState();
    unawaited(ref.read(moneyEvalProvider.notifier).scan());
  }

  Future<void> _scan() async {
    final n = await ref.read(moneyEvalProvider.notifier).scan();
    final skipped = ref.read(moneyEvalProvider).skipped.length;
    await widget.onSpeak(
      n == 0
          ? 'Klasörde ölçülecek fotoğraf yok.'
          : '$n fotoğraf bulundu.${skipped > 0 ? ' $skipped dosya adlandırma kuralına uymadığı için atlanacak.' : ''}',
    );
  }

  Future<void> _start() async {
    _lastSpokenTenth = 0;
    final n = ref.read(moneyEvalProvider).sampleCount;
    await widget.onSpeak('Ölçüm başladı. $n fotoğraf.');
    final summary = await ref.read(moneyEvalProvider.notifier).start();
    final error = ref.read(moneyEvalProvider).error;
    await widget.onSpeak(summary?.spoken ?? error ?? 'Ölçüm durduruldu.');
  }

  Future<void> _copy(String text, String spoken) async {
    await Clipboard.setData(ClipboardData(text: text));
    await widget.onSpeak(spoken);
  }

  @override
  Widget build(BuildContext context) {
    final s = ref.watch(moneyEvalProvider);
    final text = Theme.of(context).textTheme;
    final notifier = ref.read(moneyEvalProvider.notifier);

    ref.listen<MoneyEvalState>(moneyEvalProvider, (prev, next) {
      if (!next.running || next.sampleCount == 0) return;
      final tenth = next.done * 10 ~/ next.sampleCount;
      if (tenth > _lastSpokenTenth && tenth < 10) {
        _lastSpokenTenth = tenth;
        unawaited(widget.onSpeak('Yüzde ${tenth * 10}.'));
      }
    });

    Widget button(String label, VoidCallback? onPressed, {String? hint}) => Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: Semantics(
            hint: hint,
            child: SizedBox(width: double.infinity, child: FilledButton(onPressed: onPressed, child: Text(label))),
          ),
        );

    final summary = s.summary;
    return SafeArea(
      child: ListView(
        padding: const EdgeInsets.all(16),
        shrinkWrap: true,
        children: <Widget>[
          Semantics(header: true, child: Text('Para Modeli Ölçümü', style: text.titleLarge)),
          const SizedBox(height: 12),
          Text(
            'Fotoğrafları şu klasöre koy (ayrıntı: docs/para-test-protokolu.md):\n${s.rootPath ?? '…'}',
            style: text.bodyLarge,
          ),
          const SizedBox(height: 8),
          Text('Bulunan fotoğraf: ${s.sampleCount}${s.skipped.isEmpty ? '' : ' · atlanan: ${s.skipped.length}'}',
              style: text.bodyLarge),
          const SizedBox(height: 12),
          if (s.rootPath != null)
            button('Klasör yolunu kopyala', () => unawaited(_copy(s.rootPath!, 'Klasör yolu panoya kopyalandı.'))),
          button('Klasörü yeniden tara', s.running ? null : () => unawaited(_scan())),
          if (s.running)
            button('Ölçümü durdur', notifier.cancel)
          else
            button('Ölçümü başlat', s.sampleCount == 0 ? null : () => unawaited(_start()),
                hint: 'Her fotoğraf para modelinden geçirilir; başka modda olman önerilir'),
          Semantics(
            liveRegion: true,
            child: Text(
              s.running
                  ? 'İşleniyor: ${s.done} / ${s.sampleCount}'
                  : (s.error ?? summary?.spoken ?? ''),
              style: text.bodyLarge,
            ),
          ),
          if (s.running) ...[
            const SizedBox(height: 8),
            LinearProgressIndicator(value: s.sampleCount == 0 ? null : s.done / s.sampleCount),
          ],
          if (s.csvPath != null) ...[
            const SizedBox(height: 12),
            Text('Sonuç dosyası:\n${s.csvPath}', style: text.bodyLarge),
            const SizedBox(height: 8),
            button('Sonuç yolunu kopyala', () => unawaited(_copy(s.csvPath!, 'Sonuç dosyasının yolu panoya kopyalandı.'))),
          ],
          if (summary != null) ...[
            const SizedBox(height: 8),
            Text(
              'Net banknot: ${summary.goodCorrect}/${summary.goodTotal} · yanlış tutar: ${summary.wrongAnnouncements}'
              ' · tehlikeli: ${summary.dangerous} · red: ${summary.rejected}/${summary.rejectTotal}',
              style: text.bodyLarge,
            ),
          ],
        ],
      ),
    );
  }
}
