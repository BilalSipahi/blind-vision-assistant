import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../app/service_providers.dart';
import '../evaluation/market_trial_controller.dart';
import '../evaluation/market_trial_log.dart';
import '../evaluation/ocr_sample_store.dart';

/// Market deneme kaydı ("market testi"): ambalaj tipi, doğru/yanlış işareti,
/// rapor ve yazı okuyucu karşılaştırma örnekleri.
class MarketTestSheet extends ConsumerStatefulWidget {
  const MarketTestSheet({super.key, required this.onSpeak});
  final Future<void> Function(String text) onSpeak;

  @override
  ConsumerState<MarketTestSheet> createState() => _MarketTestSheetState();
}

class _MarketTestSheetState extends ConsumerState<MarketTestSheet> {
  String _message = '';
  bool _sampling = false;

  static const Map<TrialField, String> _fieldNames = <TrialField, String>{
    TrialField.expiry: 'Son kullanma tarihi',
    TrialField.allergen: 'Alerjen',
    TrialField.price: 'Fiyat',
  };

  static const Map<ReadingVerdict, String> _verdictNames = <ReadingVerdict, String>{
    ReadingVerdict.notAsked: 'sorulmadı',
    ReadingVerdict.unmarked: 'işaretlenmedi',
    ReadingVerdict.correct: 'doğru',
    ReadingVerdict.safeRefusal: 'güvenli ret',
    ReadingVerdict.wrong: 'yanlış',
  };

  @override
  void initState() {
    super.initState();
    unawaited(ref.read(marketTrialProvider.notifier).load());
  }

  Future<void> _say(String text) async {
    if (mounted) setState(() => _message = text);
    await widget.onSpeak(text);
  }

  Future<void> _copyPaths() async {
    final store = ref.read(marketTrialProvider.notifier).store;
    final paths = '${await store.csvPath}\n${await store.jsonPath}\n${(await OcrSampleStore().folder()).path}';
    await Clipboard.setData(ClipboardData(text: paths));
    if (mounted) setState(() => _message = paths);
    await widget.onSpeak('Dosya yolları panoya kopyalandı.');
  }

  Future<void> _sample() async {
    setState(() => _sampling = true);
    final packaging = ref.read(marketTrialProvider).packaging;
    final count = await ref
        .read(visionPipelineServiceProvider)
        .samplePhoto((path, reader) => OcrSampleStore().add(path, reader, packaging));
    if (mounted) setState(() => _sampling = false);
    await _say(count == null ? 'Fotoğraf çekilemedi.' : '$count numaralı örnek saklandı.');
  }

  Future<void> _confirmClear() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Kayıtlar silinsin mi?'),
        content: const Text('Tüm market denemeleri silinir. Geri alınamaz.'),
        actions: <Widget>[
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Vazgeç')),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Sil')),
        ],
      ),
    );
    if (ok != true) return;
    ref.read(marketTrialProvider.notifier).clear();
    await _say('Market denemeleri silindi.');
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(marketTrialProvider);
    final notifier = ref.read(marketTrialProvider.notifier);
    final report = state.report;
    final latest = state.latest;
    final text = Theme.of(context).textTheme;

    Widget button(String label, VoidCallback? onPressed) => Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: SizedBox(width: double.infinity, child: FilledButton(onPressed: onPressed, child: Text(label))),
        );

    return SafeArea(
      child: ListView(
        padding: const EdgeInsets.all(16),
        shrinkWrap: true,
        children: <Widget>[
          Semantics(header: true, child: Text('Market: Deneme Kaydı', style: text.titleLarge)),
          SwitchListTile(
            key: const Key('market_trial_switch'),
            title: const Text('Her paketi deneme olarak kaydet'),
            value: state.enabled,
            onChanged: (v) {
              notifier.setEnabled(v);
              unawaited(widget.onSpeak(v ? 'Market deneme kaydı açık.' : 'Market deneme kaydı kapalı.'));
            },
          ),
          Semantics(header: true, child: Text('Ambalaj tipi', style: text.titleMedium)),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: <Widget>[
              for (final t in PackagingType.values)
                ChoiceChip(
                  key: Key('packaging_${t.logName}'),
                  label: Text(t.title),
                  selected: state.packaging == t,
                  onSelected: (_) => notifier.setPackaging(t),
                ),
            ],
          ),
          const Divider(height: 32),
          if (latest != null) ...<Widget>[
            Semantics(header: true, child: Text('Deneme ${latest.no}', style: text.titleMedium)),
            Text(
              '${latest.query.isEmpty ? 'Ürün henüz okunmadı' : latest.query} • ${latest.packaging.title} • '
              '${latest.found ? (MarketTrialReport.layerNames[latest.layer] ?? 'bulundu') : 'bulunamadı'}',
              style: text.bodyLarge,
            ),
            for (final f in TrialField.values)
              if (latest.verdict(f) != ReadingVerdict.notAsked) ...<Widget>[
                const SizedBox(height: 8),
                Text('${_fieldNames[f]}: ${_verdictNames[latest.verdict(f)]}', style: text.bodyLarge),
                Row(
                  children: <Widget>[
                    Expanded(
                      child: Semantics(
                        label: '${_fieldNames[f]} doğru okundu',
                        excludeSemantics: true,
                        button: true,
                        onTap: () => notifier.mark(f, correct: true),
                        child: FilledButton(onPressed: () => notifier.mark(f, correct: true), child: const Text('Doğru')),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Semantics(
                        label: '${_fieldNames[f]} yanlış okundu',
                        excludeSemantics: true,
                        button: true,
                        onTap: () => notifier.mark(f, correct: false),
                        child: FilledButton(onPressed: () => notifier.mark(f, correct: false), child: const Text('Yanlış')),
                      ),
                    ),
                  ],
                ),
              ],
            const Divider(height: 32),
          ],
          Semantics(header: true, child: Text('Rapor', style: text.titleMedium)),
          if (report.overall.total == 0)
            Text('Henüz kayıtlı market denemesi yok.', style: text.bodyLarge)
          else ...<Widget>[
            Text('Genel: ${report.overall.line}', style: text.bodyLarge),
            for (final e in report.byPackaging.entries) Text('${e.key}: ${e.value.line}', style: text.bodyLarge),
            for (final e in report.byLayer.entries) Text('${e.key}: ${e.value.line}', style: text.bodyLarge),
          ],
          const SizedBox(height: 12),
          button('Raporu sesli oku', () => unawaited(widget.onSpeak(report.spoken))),
          button(
            _sampling ? 'Çekiliyor…' : 'Karşılaştırma için fotoğraf sakla',
            _sampling ? null : () => unawaited(_sample()),
          ),
          button('Dosya yollarını kopyala', () => unawaited(_copyPaths())),
          button('Kayıtları sil', state.trials.isEmpty ? null : () => unawaited(_confirmClear())),
          Semantics(liveRegion: true, child: Text(_message, style: text.bodyLarge)),
        ],
      ),
    );
  }
}
