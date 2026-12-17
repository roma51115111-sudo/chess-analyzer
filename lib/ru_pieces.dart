// lib/ru_pieces.dart
//
// Названия фигур по падежам. Общие для coach.dart и tactic_text.dart.
// Тип фигуры — одна буква p n b r q k (регистр не важен).

String pieceKey(String? p) {
  final k = (p ?? '').toLowerCase();
  return 'pnbrqk'.contains(k) && k.isNotEmpty ? k : '';
}

/// Винительный (кого? что?): «коня», «слона», «ладью».
String pieceAcc(String? p) => switch (pieceKey(p)) {
      'p' => 'пешку',
      'n' => 'коня',
      'b' => 'слона',
      'r' => 'ладью',
      'q' => 'ферзя',
      'k' => 'короля',
      _ => 'фигуру',
    };

/// Творительный (кем? чем?): «конём», «ладьёй».
String pieceIns(String? p) => switch (pieceKey(p)) {
      'p' => 'пешкой',
      'n' => 'конём',
      'b' => 'слоном',
      'r' => 'ладьёй',
      'q' => 'ферзём',
      'k' => 'королём',
      _ => 'фигурой',
    };

/// Именительный: «конь», «ладья».
String pieceNom(String? p) => switch (pieceKey(p)) {
      'p' => 'пешка',
      'n' => 'конь',
      'b' => 'слон',
      'r' => 'ладья',
      'q' => 'ферзь',
      'k' => 'король',
      _ => 'фигура',
    };

/// Родительный: «коня», «ладьи» (для «защиты коня»).
String pieceGen(String? p) => switch (pieceKey(p)) {
      'p' => 'пешки',
      'n' => 'коня',
      'b' => 'слона',
      'r' => 'ладьи',
      'q' => 'ферзя',
      'k' => 'короля',
      _ => 'фигуры',
    };

/// Женский род? (пешка, ладья)
bool pieceIsFeminine(String? p) {
  final k = pieceKey(p);
  return k == 'p' || k == 'r';
}

/// Прошедшее время по роду: pastForm('b', 'остался', 'осталась') -> «остался».
String pastForm(String? p, String masculine, String feminine) =>
    pieceIsFeminine(p) ? feminine : masculine;
