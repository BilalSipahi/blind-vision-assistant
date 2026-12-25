import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../app/service_providers.dart';
import '../../../services/logging/app_logger.dart';
import '../data/product_catalog.dart';
import '../domain/allergen.dart';

/// Alerji profili ve ek ürün kataloğu ("market ayarları"). Profil sesle de
/// değiştirilebilir ("süt alerjim var").
class MarketSettingsSheet extends ConsumerStatefulWidget {
  const MarketSettingsSheet({super.key, required this.onSpeak});
  final Future<void> Function(String text) onSpeak;

  @override
  ConsumerState<MarketSettingsSheet> createState() => _MarketSettingsSheetState();
}

class _MarketSettingsSheetState extends ConsumerState<MarketSettingsSheet> {
  final TextEditingController _url = TextEditingController();
  Set<Allergen> _profile = const <Allergen>{};
  String _message = '';

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  @override
  void dispose() {
    _url.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final db = ref.read(marketDatabaseProvider);
      final profile = await db.allergenProfile();
      final url = await db.setting(marketCatalogUrlKey);
      if (!mounted) return;
      setState(() => _profile = profile);
      _url.text = url ?? '';
    } catch (e, st) {
      log.warning('Market', 'Ayarlar okunamadı', e, st);
      if (mounted) setState(() => _message = 'Ayarlar okunamadı.');
    }
  }

  Future<void> _say(String text) async {
    if (mounted) setState(() => _message = text);
    await widget.onSpeak(text);
  }

  Future<void> _toggle(Allergen allergen, bool enabled) async {
    final session = ref.read(marketSessionProvider);
    try {
      await ref.read(marketDatabaseProvider).setAllergen(allergen, enabled: enabled);
    } catch (e, st) {
      log.warning('Market', 'Alerji profili yazılamadı', e, st);
      await _say('Kaydedilemedi, tekrar deneyin.');
      return;
    }
    session.profileChanged();
    if (mounted) {
      setState(() => _profile = enabled ? <Allergen>{..._profile, allergen} : _profile.difference(<Allergen>{allergen}));
    }
    await _say('${allergen.title} ${enabled ? 'profile eklendi' : 'profilden silindi'}.');
  }

  Future<void> _saveUrl() async {
    final url = _url.text.trim();
    if (url.isNotEmpty && !OpenFactsCatalog.isValidTemplate(url)) {
      await _say('Adres geçersiz. İçinde süslü parantezle barcode yazmalı.');
      return;
    }
    await ref.read(marketDatabaseProvider).setSetting(marketCatalogUrlKey, url);
    await _say(url.isEmpty ? 'Ek katalog kaldırıldı.' : 'Ek katalog kaydedildi.');
  }

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    return SafeArea(
      child: Padding(
        padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
        child: ListView(
          padding: const EdgeInsets.all(16),
          shrinkWrap: true,
          children: <Widget>[
            Semantics(header: true, child: Text('Market Ayarları', style: text.titleLarge)),
            const SizedBox(height: 16),
            Semantics(header: true, child: Text('Alerji profilim', style: text.titleMedium)),
            Text('Seçtikleriniz bir üründe görülürse ayrı ses ve titreşimle uyarılırsınız.', style: text.bodyLarge),
            for (final a in Allergen.values)
              SwitchListTile(
                key: Key('allergen_${a.id}'),
                title: Text(a.title),
                value: _profile.contains(a),
                onChanged: (v) => unawaited(_toggle(a, v)),
              ),
            const Divider(height: 32),
            Semantics(header: true, child: Text('Ek ürün kataloğu', style: text.titleMedium)),
            const SizedBox(height: 8),
            TextField(
              key: const Key('market_catalog_url'),
              controller: _url,
              keyboardType: TextInputType.url,
              decoration: const InputDecoration(
                labelText: 'Adres (isteğe bağlı)',
                hintText: 'https://ornek.com/urun/{barcode}',
              ),
            ),
            const SizedBox(height: 12),
            SizedBox(
              width: double.infinity,
              child: FilledButton(onPressed: () => unawaited(_saveUrl()), child: const Text('Kataloğu kaydet')),
            ),
            const SizedBox(height: 8),
            Semantics(liveRegion: true, child: Text(_message, style: text.bodyLarge)),
            const Divider(height: 32),
            Text(
              'Ürün bilgileri Open Food Facts ve Open Beauty Facts katkıcılarından gelir (ODbL lisansı). '
              'Kayıtlar eksik olabilir; alerjide son söz paketin üzerindedir. '
              'Ürün aranırken internete yalnızca barkod numarası ile uygulamanın adı ve sürümü gönderilir.',
              style: text.bodyMedium,
            ),
          ],
        ),
      ),
    );
  }
}
