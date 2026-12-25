import 'dart:convert';

import '../../../core/text/turkish_text.dart';
import '../../../services/vision/frame_source.dart';
import '../../lost_item/data/openai_compatible_vlm_detector.dart';
import '../../lost_item/domain/item_detector.dart';
import '../domain/market_quality.dart';
import '../domain/packaging_text.dart';

enum MarketVlmStatus {
  /// Doğrulanmış cevap var.
  answered,

  /// Model okuyamadığını söyledi ya da cevabı doğrulanamadı.
  unreadable,

  /// Sunucu ayarlı değil, erişilemiyor, süre doldu.
  unavailable,
}

class MarketVlmAnswer {
  const MarketVlmAnswer(this.status, {this.answer, this.quote, this.verified = false, this.issue});
  final MarketVlmStatus status;
  final String? answer;

  /// Modelin ambalajdan aynen aktardığı yazı.
  final String? quote;

  /// Alıntı, cihaz içi yazı okuyucunun okuduğu metinde de var mı?
  final bool verified;
  final MarketQualityIssue? issue;
}

/// Katman 3: ürün hakkında serbest soru.
abstract interface class MarketVlm {
  bool get isAvailable;

  /// [packText] cihaz içi okuyucunun aynı ambalajda okuduğu yazıdır; modelin
  /// yazdığı sayı ve alıntılar buna karşı denetlenir.
  Future<MarketVlmAnswer> ask(String question, VisionFrame frame, {PackagingText? packText});
}

/// Kayıp eşya aramasıyla aynı yerel sunucuyu ve istemciyi kullanır.
class LocalMarketVlm implements MarketVlm {
  LocalMarketVlm(this._client);
  final OpenAiCompatibleVlmDetector _client;

  @override
  bool get isAvailable => _client.availability == DetectorAvailability.ready;

  static const String systemPrompt =
      'You read product packaging and shelf labels for a blind shopper from one phone photo. '
      'Answer only from text or pictures you can clearly see in the photo. '
      'Never guess and never use general knowledge about the product. '
      'If the needed part is blurry, reflective, cut off or not visible, set "readable" to false. '
      'Never say a product is free of an allergen or safe to eat. '
      'Copy dates, prices and amounts exactly as printed. '
      'Reply with a single JSON object and nothing else.';

  static String userPrompt(String question) =>
      'Question (Turkish): "$question". '
      'JSON schema: {"readable": true|false, "answer": "one short Turkish sentence", '
      '"quote": "exact text from the package that supports the answer, or empty", '
      '"problem": "none"|"blurry"|"glare"|"dark"|"cut_off"|"not_visible"}';

  @override
  Future<MarketVlmAnswer> ask(String question, VisionFrame frame, {PackagingText? packText}) async {
    final result = await _client.ask(system: systemPrompt, user: userPrompt(question), frame: frame);
    final issue = switch (result.qualityIssue) {
      FrameQualityIssue.dark => MarketQualityIssue.dark,
      FrameQualityIssue.blurry => MarketQualityIssue.blurry,
      FrameQualityIssue.occluded => MarketQualityIssue.covered,
      null => null,
    };
    if (issue != null) return MarketVlmAnswer(MarketVlmStatus.unreadable, issue: issue);
    final content = result.content;
    if (content == null) return const MarketVlmAnswer(MarketVlmStatus.unavailable);
    return validate(content, packText: packText);
  }

  static final RegExp _number = RegExp(r'\d+(?:[.,/\-]\d+)*');
  static final RegExp _safetyClaim = RegExp(
    r'icermiyor|icermez|bulunmuyor|bulunmamakta|icinde yok|alerjen yok|guvenli|guvenle|free from',
  );

  /// Çıktı doğrulayıcısı. İstemdeki kurallara modelin uyduğu varsayılmaz:
  /// - okunamıyorsa ya da cevap boşsa: güvenli ret,
  /// - "içermiyor / güvenli" iddiası: hiçbir zaman aktarılmaz,
  /// - cevaptaki her sayı (tarih, fiyat, gram, dakika) cihazın kendi okuduğu
  ///   yazıda da geçmelidir; geçmiyorsa ret.
  static MarketVlmAnswer validate(String content, {PackagingText? packText}) {
    final start = content.indexOf('{'), end = content.lastIndexOf('}');
    if (start < 0 || end <= start) return const MarketVlmAnswer(MarketVlmStatus.unreadable);
    Object? json;
    try {
      json = jsonDecode(content.substring(start, end + 1));
    } on FormatException {
      return const MarketVlmAnswer(MarketVlmStatus.unreadable);
    }
    if (json is! Map) return const MarketVlmAnswer(MarketVlmStatus.unreadable);
    final issue = switch ('${json['problem']}'.toLowerCase()) {
      'blurry' => MarketQualityIssue.blurry,
      'glare' => MarketQualityIssue.glare,
      'dark' => MarketQualityIssue.dark,
      'cut_off' => MarketQualityIssue.cropped,
      _ => null,
    };
    final answer = '${json['answer'] ?? ''}'.replaceAll(RegExp(r'\s+'), ' ').trim();
    final quote = '${json['quote'] ?? ''}'.replaceAll(RegExp(r'\s+'), ' ').trim();
    final readable = json['readable'] == true || '${json['readable']}'.toLowerCase() == 'true';
    if (!readable || answer.isEmpty || _safetyClaim.hasMatch(normalizeTurkish(answer))) {
      return MarketVlmAnswer(MarketVlmStatus.unreadable, issue: issue);
    }
    final seen = _numbersOf(packText?.fullText ?? '');
    if (!seen.containsAll(_numbersOf('$answer $quote'))) {
      return MarketVlmAnswer(MarketVlmStatus.unreadable, issue: issue);
    }
    return MarketVlmAnswer(
      MarketVlmStatus.answered,
      answer: answer,
      quote: quote.isEmpty ? null : quote,
      verified: _supports(quote, packText),
    );
  }

  static Set<String> _numbersOf(String text) => <String>{
        for (final m in _number.allMatches(text)) ...m[0]!.split(RegExp(r'[.,/\-]')),
      };

  /// Alıntıdaki kelimelerin en az %60'ı okunan yazıda da var mı?
  static bool _supports(String quote, PackagingText? packText) {
    final words = normalizeTurkish(quote).split(' ').where((w) => w.length >= 3).toSet();
    if (words.isEmpty || packText == null) return false;
    final seen = normalizeTurkish(packText.fullText).split(' ').toSet();
    return words.where(seen.contains).length >= words.length * 0.6;
  }
}
