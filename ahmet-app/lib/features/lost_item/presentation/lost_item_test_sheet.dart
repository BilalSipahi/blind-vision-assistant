import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../app/service_providers.dart';
import '../evaluation/trial_log.dart';
import '../evaluation/trial_log_controller.dart';

/// Kayıp Eşya test ve ayar sayfası: VLM sunucu ayarı, bağlantı denemesi,
/// deneme kaydı ve başarı raporu. Sesli komutla da açılır ("test ayarları").
class LostItemTestSheet extends ConsumerStatefulWidget {
  const LostItemTestSheet({super.key, required this.onSpeak});

  /// Sonuçların sesli okunması (ana ekranın ses hakemi üzerinden).
  final Future<void> Function(String text) onSpeak;

  @override
  ConsumerState<LostItemTestSheet> createState() => _LostItemTestSheetState();
}

class _LostItemTestSheetState extends ConsumerState<LostItemTestSheet> {
  late final TextEditingController _url;
  late final TextEditingController _model;
  late final TextEditingController _key;
  String _connection = '';
  bool _testing = false;

  @override
  void initState() {
    super.initState();
    final cfg = ref.read(vlmDetectorProvider).config;
    _url = TextEditingController(text: cfg.baseUrl);
    _model = TextEditingController(text: cfg.model);
    _key = TextEditingController(text: cfg.apiKey);
    unawaited(ref.read(trialLogProvider.notifier).load());
  }

  @override
  void dispose() {
    _url.dispose();
    _model.dispose();
    _key.dispose();
    super.dispose();
  }

  Future<void> _say(String text) async {
    if (mounted) setState(() => _connection = text);
    await widget.onSpeak(text);
  }

  Future<void> _save() async {
    final detector = ref.read(vlmDetectorProvider);
    final cfg = detector.config.copyWith(
      baseUrl: _url.text.trim(),
      model: _model.text.trim(),
      apiKey: _key.text.trim(),
    );
    detector.config = cfg;
    try {
      await ref.read(vlmConfigStoreProvider).save(cfg);
      await _say(cfg.isConfigured ? 'Sunucu ayarı kaydedildi.' : 'Ayar kaydedildi ama adres veya model boş.');
    } catch (_) {
      await _say('Ayar kaydedilemedi.');
    }
  }

  Future<void> _test() async {
    setState(() => _testing = true);
    await _save();
    final ok = await ref.read(vlmDetectorProvider).ping();
    if (mounted) setState(() => _testing = false);
    await _say(ok ? 'Bağlantı başarılı. Akıllı tarama hazır.' : 'Sunucuya ulaşılamadı. Adresi, Wi-Fi ağını ve güvenlik duvarını kontrol et.');
  }

  Future<void> _confirmClear() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Kayıtlar silinsin mi?'),
        content: const Text('Tüm deneme kayıtları ve dosyalar silinir. Geri alınamaz.'),
        actions: <Widget>[
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Vazgeç')),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Sil')),
        ],
      ),
    );
    if (ok == true) {
      ref.read(trialLogProvider.notifier).clear();
      await _say('Deneme kayıtları silindi.');
    }
  }

  Future<void> _copyPaths() async {
    final store = ref.read(trialLogProvider.notifier).store;
    final text = '${await store.csvPath}\n${await store.jsonPath}';
    await Clipboard.setData(ClipboardData(text: text));
    if (mounted) setState(() => _connection = text);
    await widget.onSpeak('Dosya yolları panoya kopyalandı.');
  }

  @override
  Widget build(BuildContext context) {
    final log = ref.watch(trialLogProvider);
    final notifier = ref.read(trialLogProvider.notifier);
    final summary = log.summary;
    final last = log.last;
    final text = Theme.of(context).textTheme;

    Widget button(String label, VoidCallback? onPressed, {String? hint}) => Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: Semantics(
            hint: hint,
            child: SizedBox(width: double.infinity, child: FilledButton(onPressed: onPressed, child: Text(label))),
          ),
        );

    return SafeArea(
      child: Padding(
        padding: EdgeInsets.only(bottom: MediaQuery.of(context).viewInsets.bottom),
        child: ListView(
          padding: const EdgeInsets.all(16),
          shrinkWrap: true,
          children: <Widget>[
            Semantics(header: true, child: Text('Kayıp Eşya: Test ve Ayarlar', style: text.titleLarge)),
            const SizedBox(height: 16),
            Semantics(header: true, child: Text('Akıllı tarama sunucusu', style: text.titleMedium)),
            const SizedBox(height: 8),
            TextField(
              key: const Key('vlm_url'),
              controller: _url,
              keyboardType: TextInputType.url,
              decoration: const InputDecoration(labelText: 'Sunucu adresi', hintText: 'http://192.168.1.20:11434'),
            ),
            const SizedBox(height: 8),
            TextField(
              key: const Key('vlm_model'),
              controller: _model,
              decoration: const InputDecoration(labelText: 'Model adı', hintText: 'qwen2.5vl:7b'),
            ),
            const SizedBox(height: 8),
            TextField(
              key: const Key('vlm_key'),
              controller: _key,
              obscureText: true,
              decoration: const InputDecoration(labelText: 'API anahtarı (gerekmiyorsa boş)'),
            ),
            const SizedBox(height: 12),
            button('Kaydet', _save),
            button(_testing ? 'Deneniyor…' : 'Bağlantıyı dene', _testing ? null : _test, hint: 'Ayarı kaydeder ve sunucuya ulaşmayı dener'),
            Semantics(
              liveRegion: true,
              child: Text(_connection, style: text.bodyLarge),
            ),
            const Divider(height: 32),
            Semantics(header: true, child: Text('Deneme kaydı', style: text.titleMedium)),
            SwitchListTile(
              key: const Key('trial_logging_switch'),
              title: const Text('Her aramayı deneme olarak kaydet'),
              value: log.enabled,
              onChanged: (v) {
                notifier.setEnabled(v);
                unawaited(widget.onSpeak(v ? 'Deneme kaydı açık.' : 'Deneme kaydı kapalı.'));
              },
            ),
            if (log.activeNo != null) Text('Süren deneme: ${log.activeNo}', style: text.bodyLarge),
            const SizedBox(height: 8),
            Semantics(
              key: const Key('trial_summary'),
              container: true,
              label: summary.spoken,
              excludeSemantics: true,
              child: _SummaryView(summary: summary),
            ),
            const SizedBox(height: 8),
            if (last != null)
              Text(
                'Son deneme ${last.denemeNo}: ${last.hedefSorgu} · ${last.algilamaKatmani} · '
                '${last.bulundu ? 'bulundu' : 'bulunamadı'}${last.bulmaSuresiSn == null ? '' : ' · ${last.bulmaSuresiSn!.toStringAsFixed(1)} sn'}'
                '${last.hataNedeni == null ? '' : ' · ${last.hataNedeni}'}',
                style: text.bodyLarge,
              ),
            const SizedBox(height: 12),
            button('Sonuçları sesli oku', () => unawaited(widget.onSpeak(summary.spoken))),
            button('Yanlış alarm', () => unawaited(_say(notifier.markFalseAlarm())),
                hint: 'Arama sürüyorsa sayar, bittiyse son denemeyi yanlış eşya yapar'),
            button('Son deneme doğru bulundu', last == null ? null : () => unawaited(_say(notifier.markLastCorrect()))),
            button('Dosya yollarını kopyala', () => unawaited(_copyPaths()), hint: 'CSV ve JSON dosyalarının yeri'),
            button('Kayıtları sil', log.records.isEmpty ? null : () => unawaited(_confirmClear())),
          ],
        ),
      ),
    );
  }
}

class _SummaryView extends StatelessWidget {
  const _SummaryView({required this.summary});
  final TrialSummary summary;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final o = summary.overall;
    if (o.total == 0) return Text('Henüz kayıtlı deneme yok.', style: text.bodyLarge);
    final rows = <String>[
      'Genel: ${o.successes}/${o.total} (%${o.percent})${summary.meetsTarget ? ' · hedef tuttu' : ''}',
      for (final e in summary.byLayer.entries)
        if (e.value.total > 0) '${TrialSummary.layerNames[e.key]}: ${e.value.successes}/${e.value.total} (%${e.value.percent})',
      'Model sınıfı içi: ${summary.inVocabulary.successes}/${summary.inVocabulary.total} · dışı: '
          '${summary.outOfVocabulary.successes}/${summary.outOfVocabulary.total}',
      'Yanlış alarm: ${summary.falseAlarms}',
      if (summary.averageFindSeconds != null) 'Ortalama bulma süresi: ${summary.averageFindSeconds!.toStringAsFixed(1)} sn',
      if (summary.averageLatencyMs != null) 'Ortalama gecikme: ${summary.averageLatencyMs!.round()} ms',
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [for (final r in rows) Text(r, style: text.bodyLarge)],
    );
  }
}
