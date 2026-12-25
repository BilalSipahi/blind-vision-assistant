/// Kuruş cinsinden para; ondalık hatası olmasın diye tam sayı.
class Money {
  const Money(this.kurus);
  final int kurus;

  String get spoken {
    final lira = kurus ~/ 100, k = kurus % 100;
    if (k == 0) return '$lira lira';
    return lira == 0 ? '$k kuruş' : '$lira lira $k kuruş';
  }

  @override
  bool operator ==(Object other) => other is Money && other.kurus == kurus;
  @override
  int get hashCode => kurus.hashCode;
  @override
  String toString() => spoken;
}
