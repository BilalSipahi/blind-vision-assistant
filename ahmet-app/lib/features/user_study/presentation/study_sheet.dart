import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../application/study_controller.dart';
import '../domain/study_record.dart';

/// Test Modu sayfası ("test modu"). Katılımcı değil, testi yöneten kişi
/// kullanır; bu yüzden konuşmaz ve katılımcının dinlediğine karışmaz.
class StudySheet extends ConsumerStatefulWidget {
  const StudySheet({super.key, required this.checks});

  /// Oturum öncesi hazırlık: açıklama → uygun mu?
  final Map<String, bool> checks;

  @override
  ConsumerState<StudySheet> createState() => _StudySheetState();
}

class _StudySheetState extends ConsumerState<StudySheet> {
  StudyOutcome? _outcome;
  int _help = 0, _critical = 0, _refusals = 0;
  String _message = '';

  @override
  void initState() {
    super.initState();
    unawaited(ref.read(studyProvider.notifier).load());
  }

  Future<void> _save() async {
    final outcome = _outcome;
    if (outcome == null) return;
    await ref.read(studyProvider.notifier).save(
          outcome,
          helpCount: _help,
          criticalErrors: _critical,
          safeRefusals: _refusals,
        );
    if (!mounted) return;
    setState(() {
      _outcome = null;
      _help = _critical = _refusals = 0;
      _message = ref.read(studyProvider).storageFailed ? '' : 'Kaydedildi.';
    });
  }

  Future<void> _copyPath() async {
    final path = (await ref.read(studyProvider.notifier).store.folder()).path;
    await Clipboard.setData(ClipboardData(text: path));
    if (mounted) setState(() => _message = 'Klasör panoya kopyalandı: $path');
  }

  Future<bool> _confirm(String title, String detail) async =>
      await showDialog<bool>(
        context: context,
        builder: (c) => AlertDialog(
          title: Text(title),
          content: Text(detail),
          actions: <Widget>[
            TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Vazgeç')),
            FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Sil')),
          ],
        ),
      ) ??
      false;

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(studyProvider);
    final study = ref.read(studyProvider.notifier);
    final text = Theme.of(context).textTheme;
    final active = state.active;

    Widget heading(String s) => Padding(
          padding: const EdgeInsets.only(top: 20, bottom: 8),
          child: Semantics(header: true, child: Text(s, style: text.titleMedium)),
        );
    Widget button(String label, VoidCallback? onPressed, {Key? key, bool quiet = false}) => Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: SizedBox(
            width: double.infinity,
            height: 52,
            child: quiet
                ? OutlinedButton(key: key, onPressed: onPressed, child: Text(label))
                : FilledButton(key: key, onPressed: onPressed, child: Text(label)),
          ),
        );
    Widget counter(String label, String id, int value, ValueChanged<int> onChanged) => Row(
          children: <Widget>[
            Expanded(child: Text(label, style: text.bodyLarge)),
            IconButton(
              tooltip: '$label azalt',
              onPressed: value == 0 ? null : () => setState(() => onChanged(value - 1)),
              icon: const Icon(Icons.remove_rounded),
            ),
            Text('$value', key: Key('count_$id'), style: text.titleMedium),
            IconButton(
              key: Key('add_$id'),
              tooltip: '$label artır',
              onPressed: () => setState(() => onChanged(value + 1)),
              icon: const Icon(Icons.add_rounded),
            ),
          ],
        );

    return SafeArea(
      child: ListView(
        padding: const EdgeInsets.all(16),
        shrinkWrap: true,
        children: <Widget>[
          Semantics(header: true, child: Text('Test Modu', style: text.titleLarge)),
          Text('Ad, tarih, konuşma, ses ve görüntü kaydedilmez.', style: text.bodyLarge),
          if (state.storageFailed)
            Semantics(
              liveRegion: true,
              child: Text(
                'Dikkat: kayıtlar dosyaya yazılamadı ya da okunamadı. Kâğıda yazmayı sürdürün.',
                style: text.bodyLarge?.copyWith(color: const Color(0xFFFFAB40), fontWeight: FontWeight.w700),
              ),
            ),
          if (active != null && active.end != null) ...<Widget>[
            heading('${active.task.id}: ${active.task.title}'),
            Text('Süre: ${(active.end! - active.start).toStringAsFixed(1)} saniye', style: text.bodyLarge),
            const SizedBox(height: 8),
            for (final o in StudyOutcome.values)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: ChoiceChip(
                  key: Key('outcome_${o.score}'),
                  label: SizedBox(width: double.infinity, child: Text('${o.score}: ${o.title}')),
                  selected: _outcome == o,
                  onSelected: (_) => setState(() => _outcome = o),
                ),
              ),
            counter('Yardım', 'yardim', _help, (v) => _help = v),
            counter('Kritik hata', 'kritik', _critical, (v) => _critical = v),
            counter('Güvenli ret', 'ret', _refusals, (v) => _refusals = v),
            const SizedBox(height: 8),
            button('Kaydet', _outcome == null ? null : () => unawaited(_save()), key: const Key('study_save')),
            button('Yanlış bastım, görev sürsün', () {
              study.resume();
              Navigator.maybePop(context);
            }, key: const Key('study_resume'), quiet: true),
            button('Bu denemeyi sil', () async {
              if (await _confirm('Deneme silinsin mi?', 'Bu görevin süresi kaydedilmez.')) study.discard();
            }, quiet: true),
          ] else if (active != null) ...<Widget>[
            heading('${active.task.id} sürüyor'),
            button('Görevi bitir', study.stop, key: const Key('study_stop')),
          ] else ...<Widget>[
            heading('Hazırlık'),
            for (final c in widget.checks.entries)
              Row(
                children: <Widget>[
                  Icon(
                    c.value ? Icons.check_circle_rounded : Icons.error_rounded,
                    color: c.value ? const Color(0xFF00E676) : const Color(0xFFFFAB40),
                    semanticLabel: c.value ? 'Tamam' : 'Eksik',
                  ),
                  const SizedBox(width: 8),
                  Expanded(child: Text(c.key, style: text.bodyLarge)),
                ],
              ),
            heading('Katılımcı kodu'),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: <Widget>[
                for (final code in StudyController.participants)
                  ChoiceChip(
                    key: Key('participant_$code'),
                    label: Text(code),
                    selected: state.participant == code,
                    onSelected: (_) => study.selectParticipant(code),
                  ),
              ],
            ),
            heading('Görevi başlat'),
            Text(
              state.participant == null ? 'Önce katılımcı kodunu seçin.' : 'Basınca süre başlar ve bu sayfa kapanır.',
              style: text.bodyLarge,
            ),
            const SizedBox(height: 8),
            for (final t in StudyTask.values)
              button(
                '${t.id}  ${t.title}${state.of(state.participant).any((r) => r.task == t) ? '  (yapıldı)' : ''}',
                state.participant == null
                    ? null
                    : () {
                        study.start(t);
                        Navigator.maybePop(context);
                      },
                key: Key('task_${t.id}'),
              ),
            heading('Kayıtlar'),
            Text(
              state.records.isEmpty
                  ? 'Henüz kayıt yok.'
                  : <String>[
                      for (final code in StudyController.participants)
                        if (state.of(code).isNotEmpty) '$code: ${state.of(code).length} görev',
                    ].join(' • '),
              style: text.bodyLarge,
            ),
            const SizedBox(height: 8),
            button('Kayıt klasörünü kopyala', () => unawaited(_copyPath()), quiet: true),
            button(
              'Kayıtları sil',
              state.records.isEmpty
                  ? null
                  : () async {
                      if (await _confirm('Bütün kayıtlar silinsin mi?', 'Geri alınamaz. Önce bilgisayara aldığınızdan emin olun.')) {
                        await study.clear();
                      }
                    },
              quiet: true,
            ),
          ],
          Semantics(liveRegion: true, child: Text(_message, style: text.bodyLarge)),
        ],
      ),
    );
  }
}
