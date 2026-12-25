import 'package:flutter/foundation.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter/widgets.dart';

/// Android'de TalkBack açıksa `true`: uygulama TTS ile konuşmaz, cümleyi
/// ekrandaki canlı bölgeye yazar ve TalkBack onu kendi sesiyle okur.
/// iOS'ta VoiceOver için henüz uygulanmadı (test edilemedi).
bool screenReaderSpeaks(BuildContext context) =>
    defaultTargetPlatform == TargetPlatform.android &&
    MediaQuery.accessibleNavigationOf(context);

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
  nextSubFunction('Sonraki alt işlev'),
  previousSubFunction('Önceki alt işlev'),
  whereAmI('Neredeyim'),
  toggleMute('Sustur veya devam et'),
  toggleTorch('Feneri aç veya kapat'),
  stopActive('Durdur');

  const EyesFreeAction(this.label);

  /// Ekran okuyucunun söylediği Türkçe ad.
  final String label;

  CustomSemanticsAction get semanticsAction =>
      CustomSemanticsAction(label: label);
}
