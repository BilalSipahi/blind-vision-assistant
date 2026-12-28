/// İnternetli konuşma tanıma için bir kerelik izin sorusu.
///
/// Sesin internete gideceğini söyleyen ilk cümle sonuna kadar duyulduktan
/// sonraki basış izin sayılır. Ardından başka bir uyarının konuşuyor olması
/// izni engellemez; ilk cümle yarıda kesildiyse soru yinelenir.
class OnlineSpeechOffer {
  OnlineSpeechOffer({
    required this.noticeDuration,
    this.validFor = const Duration(minutes: 1),
    DateTime Function()? clock,
  }) : _clock = clock ?? DateTime.now;

  /// İlk cümlenin okunma süresi.
  final Duration noticeDuration;
  final Duration validFor;
  final DateTime Function() _clock;

  DateTime? _startedAt;

  /// Bir cümle söylenmeye başladı; [isOffer] ise izin sorusudur.
  void speechStarted({required bool isOffer}) {
    if (isOffer) {
      _startedAt = _clock();
    } else if (!_noticeHeard) {
      _startedAt = null;
    }
  }

  bool get _noticeHeard {
    final at = _startedAt;
    return at != null && _clock().difference(at) >= noticeDuration;
  }

  /// Kullanıcı bastı: izin verdiyse `true` (yalnızca bir kez).
  bool accept() {
    final at = _startedAt;
    final accepted = _noticeHeard && _clock().difference(at!) < validFor;
    _startedAt = null;
    return accepted;
  }
}
