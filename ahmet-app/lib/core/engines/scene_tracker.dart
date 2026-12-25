import '../../services/vision/yolo_nms.dart';
import '../models/detection_result.dart';

/// Zamansal doğrulamadan geçmiş ve mesafesi yumuşatılmış kararlı bir tespit.
class TrackedDetection {
  const TrackedDetection({
    required this.detection,
    required this.turkishLabel,
    required this.smoothedDistanceCm,
    required this.seenFrames,
  });

  final DetectionResult detection;
  final String turkishLabel;
  final int smoothedDistanceCm;
  final int seenFrames;
}

/// Hız ve kesinlik odaklı Zamansal Sahne Takipçisi:
/// 1. Çakışan OIV7 etiketlerini birleştirir (`mobilya` + `masa` -> yalnızca `masa`).
/// 2. Düşük güvenli tek karelik hayalet tespitleri 2-kare onayıyla eler;
///    yüksek güvenli (`>= 0.38`) veya merdiven/trafik ışığı tespitlerini anında geçirir.
/// 3. Mesafeyi EMA ile yumuşatarak dururken `0.9 m <-> 1.3 m` sıçramalarını keser.
/// 4. **Durgunluk 3-Tekrar Kuralı:** Sabit durulan aynı nesneyi kullanıcı duymamış
///    olabilir diye en fazla **3 kez** tam cümleyle tekrarlar, ardından hareket veya
///    mesafe/yön değişikliği olana kadar sessizce bekler.
class SceneTracker {
  SceneTracker({
    this.immediateConfidenceThreshold = 0.48,
    this.highPriorityImmediateThreshold = 0.62,
    this.maxStationaryRepeats = 3,
    this.stationaryDistanceToleranceCm = 35,
    this.presenceWindow = const Duration(milliseconds: 1200),
    this.reappearResetWindow = const Duration(seconds: 6),
  });

  final double immediateConfidenceThreshold;
  final double highPriorityImmediateThreshold;
  final int maxStationaryRepeats;
  final int stationaryDistanceToleranceCm;
  final Duration presenceWindow;
  final Duration reappearResetWindow;

  final Map<String, _FrameTrackState> _tracks = <String, _FrameTrackState>{};
  final Map<String, _SpeechMemory> _speechMemory = <String, _SpeechMemory>{};
  final Map<String, _SpeechMemory?> _rollbackSnapshots =
      <String, _SpeechMemory?>{};

  /// Genel şemsiye etiketleri: aynı kutuda daha spesifik bir etiket varsa elenir.
  static const Set<String> _genericLabels = <String>{
    'nesne',
    'yakın nesne',
    'mobilya',
    'araç',
    'ev aleti',
    'mutfak aleti',
  };

  /// Ham tespit listesini çakışma birleştirme + 2-kare onay + EMA mesafe
  /// yumuşatmasından geçirir.
  ///
  /// [isNewFrame] `false` ise aynı kare yeniden değerlendiriliyordur (ör. yeni
  /// bir sensör ölçümü geldi): kare onayı ve mesafe yumuşatması ilerletilmez,
  /// yoksa tek karelik hayalet tespit "ikinci kare" sayılıp onaylanırdı.
  List<TrackedDetection> updateAndFilter({
    required List<({DetectionResult detection, String turkishLabel, int rawDistanceCm})>
        rawCandidates,
    required DateTime now,
    bool isNewFrame = true,
  }) {
    // 1. Örtüşen kutularda genel/tekrar etiketleri birleştir (IoU > 0.55)
    final deduped = _deduplicateOverlapping(rawCandidates);

    // 2. Eski izleri temizle
    _tracks.removeWhere((_, st) => now.difference(st.lastSeenAt) > presenceWindow);

    final confirmed = <TrackedDetection>[];
    for (final item in deduped) {
      final zoneKey = '${item.turkishLabel}|${item.detection.shortDirection}';
      final prev = _tracks[zoneKey];

      final int smoothedCm;
      final int seenFrames;
      if (prev != null && !isNewFrame) {
        smoothedCm = prev.smoothedDistanceCm;
        seenFrames = prev.seenFrames;
      } else if (prev != null && now.difference(prev.lastSeenAt) <= presenceWindow) {
        smoothedCm = ((prev.smoothedDistanceCm * 0.50) + (item.rawDistanceCm * 0.50)).round();
        seenFrames = prev.seenFrames + 1;
      } else {
        smoothedCm = item.rawDistanceCm;
        seenFrames = 1;
      }

      if (isNewFrame) {
        _tracks[zoneKey] = _FrameTrackState(
          smoothedDistanceCm: smoothedCm,
          seenFrames: seenFrames,
          lastSeenAt: now,
        );
      }

      // Kritik uyarılar (merdiven, yaya ışığı, trafik ışığı) da tek karelik hayalet olmaması
      // için yüksek güven (>= 0.62) yoksa en az 2 kare onayı bekler.
      final isSensitiveHazard = item.turkishLabel == 'merdiven' ||
          item.turkishLabel == 'kırmızı yaya ışığı' ||
          item.turkishLabel == 'yeşil yaya ışığı' ||
          item.turkishLabel == 'trafik ışığı';
      final isInstantPass = isSensitiveHazard
          ? item.detection.confidence >= highPriorityImmediateThreshold
          : item.detection.confidence >= immediateConfidenceThreshold;

      if (isInstantPass || seenFrames >= 2) {
        confirmed.add(
          TrackedDetection(
            detection: item.detection,
            turkishLabel: item.turkishLabel,
            smoothedDistanceCm: smoothedCm,
            seenFrames: seenFrames,
          ),
        );
      }
    }

    return confirmed;
  }

  /// Durgunluk 3-tekrar kuralına göre bu nesnenin şu an seslendirilmeye uygun
  /// olup olmadığını kontrol eder.
  bool canAnnounce({
    required String objectKey,
    required String direction,
    required int distanceCm,
    required Duration cooldown,
    required DateTime now,
  }) {
    final mem = _speechMemory[objectKey];
    if (mem == null) return true;

    final elapsed = now.difference(mem.lastSpokenAt);
    final movedDirection = mem.lastDirection != direction;
    final movedDistance =
        (distanceCm - mem.lastDistanceCm).abs() >= stationaryDistanceToleranceCm;
    final returnedAfterAbsence =
        now.difference(mem.lastSeenAt) > reappearResetWindow;

    // Kullanıcı hareket etti / mesafe belirgin değişti -> sayaç sıfırlanır, cooldown dolduysa konuş
    if (movedDirection || movedDistance || returnedAfterAbsence) {
      return elapsed >= cooldown;
    }

    // Sabit durulan aynı nesne: en fazla `maxStationaryRepeats` (3) kez tekrar et, sonra bekle!
    if (mem.repeatCount >= maxStationaryRepeats) {
      return false;
    }
    return elapsed >= cooldown;
  }

  /// Nesnenin hala kadrajda görüldüğünü işaretler (yok olup yeniden gelme tespiti için).
  void markSeen(String objectKey, DateTime now) {
    final mem = _speechMemory[objectKey];
    if (mem != null) {
      mem.lastSeenAt = now;
    }
  }

  /// Nesne seslendirildiğinde durgunluk sayacını günceller (geri alma anlık görüntüsüyle).
  void recordSpoken({
    required String objectKey,
    required String direction,
    required int distanceCm,
    required DateTime now,
  }) {
    final prev = _speechMemory[objectKey];
    _rollbackSnapshots[objectKey] = prev?.copy();

    final isStationaryRepeat = prev != null &&
        prev.lastDirection == direction &&
        (distanceCm - prev.lastDistanceCm).abs() < stationaryDistanceToleranceCm &&
        now.difference(prev.lastSeenAt) <= reappearResetWindow;

    final nextRepeatCount = isStationaryRepeat ? (prev.repeatCount + 1) : 1;

    _speechMemory[objectKey] = _SpeechMemory(
      lastDirection: direction,
      lastDistanceCm: distanceCm,
      lastSpokenAt: now,
      lastSeenAt: now,
      repeatCount: nextRepeatCount,
    );
  }

  /// Konuşma ses kanalı tarafından oynatılmadıysa son kaydı eksiksiz geri alır.
  void rollbackSpoken(String objectKey) {
    if (!_rollbackSnapshots.containsKey(objectKey)) return;
    final prev = _rollbackSnapshots.remove(objectKey);
    if (prev == null) {
      _speechMemory.remove(objectKey);
    } else {
      _speechMemory[objectKey] = prev;
    }
  }

  /// Bir nesne için o ana kadar yapılan sabit tekrar sayısını döndürür (test/tanılama için).
  int repeatCountFor(String objectKey) => _speechMemory[objectKey]?.repeatCount ?? 0;

  void reset() {
    _tracks.clear();
    _speechMemory.clear();
    _rollbackSnapshots.clear();
  }

  List<({DetectionResult detection, String turkishLabel, int rawDistanceCm})>
      _deduplicateOverlapping(
    List<({DetectionResult detection, String turkishLabel, int rawDistanceCm})>
        items,
  ) {
    if (items.length <= 1) return items;

    // Spesifik etiketler genel etiketlerden önce, yüksek güvenliler önce gelsin
    final sorted = List.of(items)
      ..sort((a, b) {
        final aGen = _genericLabels.contains(a.turkishLabel) ? 1 : 0;
        final bGen = _genericLabels.contains(b.turkishLabel) ? 1 : 0;
        if (aGen != bGen) return aGen.compareTo(bGen);
        return b.detection.confidence.compareTo(a.detection.confidence);
      });

    final kept =
        <({DetectionResult detection, String turkishLabel, int rawDistanceCm})>[];
    for (final cand in sorted) {
      var shadowed = false;
      for (final existing in kept) {
        final overlap = YoloPostProcessor.computeIoU(cand.detection, existing.detection);
        if (overlap > 0.55) {
          final sameLabel = cand.turkishLabel == existing.turkishLabel;
          final candIsGeneric = _genericLabels.contains(cand.turkishLabel);
          if (sameLabel || candIsGeneric) {
            shadowed = true;
            break;
          }
        }
      }
      if (!shadowed) {
        kept.add(cand);
      }
    }
    return kept;
  }
}

class _FrameTrackState {
  _FrameTrackState({
    required this.smoothedDistanceCm,
    required this.seenFrames,
    required this.lastSeenAt,
  });

  final int smoothedDistanceCm;
  final int seenFrames;
  final DateTime lastSeenAt;
}

class _SpeechMemory {
  _SpeechMemory({
    required this.lastDirection,
    required this.lastDistanceCm,
    required this.lastSpokenAt,
    required this.lastSeenAt,
    required this.repeatCount,
  });

  final String lastDirection;
  final int lastDistanceCm;
  final DateTime lastSpokenAt;
  DateTime lastSeenAt;
  final int repeatCount;

  _SpeechMemory copy() => _SpeechMemory(
        lastDirection: lastDirection,
        lastDistanceCm: lastDistanceCm,
        lastSpokenAt: lastSpokenAt,
        lastSeenAt: lastSeenAt,
        repeatCount: repeatCount,
      );
}
