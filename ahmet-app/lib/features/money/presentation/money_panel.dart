import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:para_tanima/para_tanima.dart' show describe, moneyText;

import '../domain/money_tally.dart';

/// Para modunun toplam alanı: tutar, hangi paradan kaç tane olduğu ve
/// Bilal'in uygulamasındaki "Tek tek say / Geri al / Bitir" düğmeleri.
///
/// Kamera alanının altına biner. Yazılı kısma dokunuş kameraya geçer, yani
/// ekrana bakmayan kullanıcı için ölü alan yoktur; dokunuşu yalnızca düğmeler alır.
/// Canlı bölge değildir; tutar zaten sesli söylenir.
class MoneyPanel extends StatelessWidget {
  const MoneyPanel({
    super.key,
    required this.tally,
    required this.hidden,
    required this.onStart,
    required this.onUndo,
    required this.onFinish,
  });

  final ValueListenable<MoneyTally> tally;

  /// Gizli modda tutar ve döküm yazılmaz.
  final bool hidden;
  final VoidCallback onStart;
  final VoidCallback onUndo;
  final VoidCallback onFinish;

  static String title(MoneyTally t) => switch (t.phase) {
    TallyPhase.reading => 'OKUNUYOR…',
    TallyPhase.visible => 'KAMERADAKİ TOPLAM',
    TallyPhase.counting => 'TEK TEK SAYMA • ${t.pieces} PARA',
    TallyPhase.finished => 'SAYMA BİTTİ • ${t.pieces} PARA',
    TallyPhase.receipt => 'FİŞ VE POS',
  };

  static String total(MoneyTally t, {required bool hidden}) {
    if (t.phase == TallyPhase.receipt) return 'Fişi gösterin';
    if (t.isEmpty) return t.phase == TallyPhase.counting ? '0 lira' : 'Para bekleniyor';
    return hidden ? 'Tutar gizli' : moneyText(t.kurus);
  }

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<MoneyTally>(
    valueListenable: tally,
    builder: (context, t, _) {
      final counting = t.phase == TallyPhase.counting;
      return Stack(
        key: const Key('money_panel'),
        children: <Widget>[
          const Positioned.fill(
            child: IgnorePointer(child: ColoredBox(color: Color(0xE60E1116))),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            child: Row(
              children: <Widget>[
                Expanded(child: IgnorePointer(child: _amount(t))),
                const SizedBox(width: 10),
                if (counting) ...<Widget>[
                  _button('btn_money_undo', 'Geri al', onUndo, width: 88, filled: false),
                  const SizedBox(width: 8),
                  _button('btn_money_finish', 'Bitir', onFinish, width: 80),
                ] else
                  _button('btn_money_count', 'Tek tek say', onStart, width: 128),
              ],
            ),
          ),
        ],
      );
    },
  );

  Widget _amount(MoneyTally t) => MergeSemantics(
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        Text(
          title(t),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(color: Color(0xFF00E676), fontSize: 13, fontWeight: FontWeight.w800),
        ),
        FittedBox(
          fit: BoxFit.scaleDown,
          alignment: Alignment.centerLeft,
          child: Text(
            total(t, hidden: hidden),
            key: const Key('money_total'),
            maxLines: 1,
            style: const TextStyle(color: Colors.white, fontSize: 30, fontWeight: FontWeight.w900),
          ),
        ),
        if (!t.isEmpty && !hidden)
          Text(
            describe(t.counts),
            key: const Key('money_breakdown'),
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(color: Color(0xFFCFD8DC), fontSize: 14, height: 1.25),
          ),
      ],
    ),
  );

  static Widget _button(
    String key,
    String label,
    VoidCallback onPressed, {
    required double width,
    bool filled = true,
  }) => SizedBox(
    width: width,
    height: 56,
    child: ElevatedButton(
      key: Key(key),
      onPressed: onPressed,
      style: ElevatedButton.styleFrom(
        backgroundColor: filled ? const Color(0xFF00E676) : const Color(0xFF1A202B),
        foregroundColor: filled ? Colors.black : Colors.white,
        padding: const EdgeInsets.symmetric(horizontal: 10),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(14),
          side: const BorderSide(color: Color(0xFF00E676), width: 1.5),
        ),
      ),
      // Sistem yazısı büyütülünce düğme taşmasın.
      child: FittedBox(
        fit: BoxFit.scaleDown,
        child: Text(label, style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w900)),
      ),
    ),
  );
}
