/// Görüntü hattında algılanan arıza.
enum VisionFault {
  /// Kameradan kare gelmiyor.
  noFrames(
    'Dikkat, kamera görüntüsü durdu, şu an göremiyorum. Kamerayı yeniden başlatıyorum.',
    'Kamera hâlâ çalışmıyor. Uygulamayı kapatıp yeniden açmayı dene.',
  ),

  /// Kare geliyor ama engel analizi sonuç üretmiyor.
  noAnalysis(
    'Dikkat, engel algılama durdu. Şu an engel uyarısı veremiyorum.',
    'Engel algılama hâlâ çalışmıyor. Uygulamayı kapatıp yeniden açmayı dene.',
  ),

  /// Yapay zeka modeli yüklenemedi.
  aiUnavailable(
    'Dikkat, yapay zeka modeli yüklenemedi. Şu an engel uyarısı veremiyorum.',
    'Engel algılama hâlâ çalışmıyor. Uygulamayı kapatıp yeniden açmayı dene.',
  );

  const VisionFault(this.firstMessage, this.reminderMessage);

  final String firstMessage;
  final String reminderMessage;
}

enum VisionReportKind {
  /// Arıza ilk kez bildiriliyor.
  first,

  /// Söylenemeyen bildirim yeniden deneniyor.
  retry,

  /// Arıza sürüyor, hatırlatma.
  reminder,

  /// Görüntü geri geldi.
  recovered,
}

class VisionReport {
  const VisionReport(this.fault, this.kind);

  final VisionFault fault;
  final VisionReportKind kind;

  static const String recoveredMessage =
      'Kamera yeniden çalışıyor, uyarılar devam ediyor.';

  String get message => switch (kind) {
    VisionReportKind.recovered => recoveredMessage,
    VisionReportKind.reminder => fault.reminderMessage,
    VisionReportKind.first || VisionReportKind.retry => fault.firstMessage,
  };
}

/// Görüntünün sessizce durduğunu fark eden denetleyici (saf mantık).
///
/// Uyarı gelmemesi görme engelli kullanıcı için "yol açık" demektir; kamera
/// veya model durduğunda bunun açıkça söylenmesi gerekir. Ana ekran [check]'i
/// saniyede bir çağırır.
class VisionWatchdog {
  VisionWatchdog({
    this.frameTimeout = const Duration(seconds: 5),
    this.analysisTimeout = const Duration(seconds: 8),
    this.aiStartupTimeout = const Duration(seconds: 40),
    this.reminderInterval = const Duration(seconds: 30),
    this.maxCheckGap = const Duration(seconds: 4),
  });

  final Duration frameTimeout;
  final Duration analysisTimeout;

  /// Model henüz yüklenirken analiz için tanınan süre.
  final Duration aiStartupTimeout;
  final Duration reminderInterval;

  /// Denetimler arası bu süreyi aşarsa (telefon uyudu) süreler baştan sayılır.
  final Duration maxCheckGap;

  DateTime? _watchingSince;
  DateTime? _analysisSince;
  DateTime? _lastCheckAt;
  DateTime? _faultAt;
  DateTime? _reportedAt;
  VisionFault? _active;
  bool _retry = false;

  /// Süren arıza (yoksa `null`).
  VisionFault? get activeFault => _active;

  /// Kamera bilerek kapalı (arka plan, izin yok, yeniden başlatılıyor).
  /// Süren arıza unutulmaz; yalnızca süre sayımı durur.
  void pause() => _watchingSince = null;

  /// Son bildirim söylenemedi (ses kanalı kapalı); sonraki denetimde yinelenir.
  void postpone() => _retry = true;

  /// Söylenecek bir şey varsa döner.
  VisionReport? check(
    DateTime now, {
    required bool analysisExpected,
    required bool aiReady,
    required bool aiFailed,
    DateTime? lastFrameAt,
    DateTime? lastAnalysisAt,
  }) {
    final lastCheck = _lastCheckAt;
    _lastCheckAt = now;
    if (_watchingSince == null ||
        lastCheck == null ||
        now.difference(lastCheck) > maxCheckGap) {
      _watchingSince = now;
      _analysisSince = now;
      return null;
    }
    if (!analysisExpected) _analysisSince = now;

    bool silentFor(DateTime? last, DateTime since, Duration limit) {
      final from = last != null && last.isAfter(since) ? last : since;
      return now.difference(from) >= limit;
    }

    final VisionFault? fault;
    if (silentFor(lastFrameAt, _watchingSince!, frameTimeout)) {
      fault = VisionFault.noFrames;
    } else if (!analysisExpected) {
      fault = null;
    } else if (aiFailed) {
      fault = VisionFault.aiUnavailable;
    } else if (silentFor(
      lastAnalysisAt,
      _analysisSince!,
      aiReady ? analysisTimeout : aiStartupTimeout,
    )) {
      fault = VisionFault.noAnalysis;
    } else {
      fault = null;
    }

    final active = _active;
    if (fault == null) {
      if (active == null) return null;
      return _checkRecovery(active, analysisExpected, lastFrameAt, lastAnalysisAt);
    }
    if (fault != active) {
      _active = fault;
      _faultAt = now;
      _reportedAt = now;
      _retry = false;
      return VisionReport(fault, VisionReportKind.first);
    }
    if (_retry) {
      _retry = false;
      return VisionReport(fault, VisionReportKind.retry);
    }
    if (now.difference(_reportedAt!) >= reminderInterval) {
      _reportedAt = now;
      return VisionReport(fault, VisionReportKind.reminder);
    }
    return null;
  }

  /// "Düzeldi" demek için arızadan sonra gerçekten yeni veri gelmiş olmalı;
  /// yalnızca sürenin baştan sayılması yetmez.
  VisionReport? _checkRecovery(
    VisionFault active,
    bool analysisExpected,
    DateTime? lastFrameAt,
    DateTime? lastAnalysisAt,
  ) {
    final needsAnalysis = active != VisionFault.noFrames;
    if (needsAnalysis && !analysisExpected) {
      _clear(); // engel analizi istemeyen moda geçildi
      return null;
    }
    final evidence = needsAnalysis ? lastAnalysisAt : lastFrameAt;
    if (evidence == null || !evidence.isAfter(_faultAt!)) return null;
    _clear();
    return VisionReport(active, VisionReportKind.recovered);
  }

  void _clear() {
    _active = null;
    _faultAt = null;
    _reportedAt = null;
    _retry = false;
  }
}
