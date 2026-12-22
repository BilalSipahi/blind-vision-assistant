import 'package:flutter/semantics.dart';

/// Ekrana bakmadan yapılan işlerin ekran okuyucu karşılıkları.
///
/// TalkBack / VoiceOver açıkken tek parmakla kaydırma ve dokunma ekran
/// okuyucuya gider; kaydırma jestleri uygulamaya ulaşmaz. Bu eylemler kamera
/// alanının "Eylemler" menüsünde görünür (TalkBack: üç parmakla dokunma veya
/// yukarı-sağ kaydırma; VoiceOver: yukarı/aşağı kaydırma).
/// Sıra menüdeki sıradır: en sık kullanılanlar önde.
enum EyesFreeAction {
  nextMode('Sonraki mod'),
  previousMode('Önceki mod'),
  modeSummary('Mod özetini oku'),
  voiceCommand('Sesli komut'),
  whereAmI('Neredeyim'),
  toggleMute('Sustur veya devam et'),
  toggleTorch('Feneri aç veya kapat');

  const EyesFreeAction(this.label);

  /// Ekran okuyucunun söylediği Türkçe ad.
  final String label;

  CustomSemanticsAction get semanticsAction =>
      CustomSemanticsAction(label: label);
}
