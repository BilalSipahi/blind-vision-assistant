import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../application/market_controller.dart';

/// Market modunun görünen özeti: alt işlev, tarama durumu, ürün ve uyarı.
///
/// Sesli geri bildirimin yerine geçmez; az gören kullanıcı ve yanındaki kişi
/// içindir. Canlı bölge değildir, yoksa aynı cümle iki kez okunurdu.
class MarketStatusCard extends ConsumerWidget {
  const MarketStatusCard({super.key});

  static String describe(MarketUiState s) => <String>[
        s.aktifAltIslev.title,
        s.bulunanUrun?.spokenTitle ?? s.taramaDurumu.title,
        if (s.aktifKatman != null) 'Kaynak: ${s.aktifKatman!.spokenName}',
        if (s.hataDurumu == MarketError.offline) 'İnternet yok',
        if (s.hataDurumu == MarketError.unreadable) 'Bilgi net okunamadı',
      ].join(' • ');

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(marketControllerProvider);
    final warning = state.alerjenUyarisi.map((h) => h.allergen.title).join(', ');
    final hasWarning = warning.isNotEmpty;
    return Semantics(
      key: const Key('market_status_card'),
      container: true,
      label: '${hasWarning ? 'Alerjen uyarısı: $warning. ' : ''}${describe(state)}',
      excludeSemantics: true,
      child: Container(
        width: double.infinity,
        color: hasWarning ? const Color(0xFFB00020) : const Color(0xFF171C24),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
        child: Row(
          children: <Widget>[
            Icon(hasWarning ? Icons.warning_rounded : Icons.qr_code_scanner_rounded, color: Colors.white, size: 24),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                hasWarning ? 'ALERJEN: $warning • ${describe(state)}' : describe(state),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(color: Colors.white, fontSize: 16, fontWeight: FontWeight.w700, height: 1.3),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
