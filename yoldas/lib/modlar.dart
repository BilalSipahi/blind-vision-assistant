import 'package:flutter/material.dart';

/// Uygulamadaki modlar. Sıraları aynı zamanda titreşim sayısıdır:
/// 1 titreşim kayıp eşya, 2 titreşim para, 3 titreşim market.
enum Mod {
  kayipEsya('Kayıp eşya bulucu', Icons.search),
  paraOdeme('Para ve ödeme modu', Icons.payments),
  market('Market modu', Icons.shopping_cart);

  const Mod(this.ad, this.ikon);

  final String ad;
  final IconData ikon;
}
