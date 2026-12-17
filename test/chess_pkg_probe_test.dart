import 'package:chess/chess.dart' as ch;
import 'package:flutter_test/flutter_test.dart';

// Диагностика: как пакет chess отдаёт ходы в режиме verbose.
// Запуск: flutter test test\chess_pkg_probe_test.dart  (ищите строку PROBE)
void main() {
  test('probe: форма ходов пакета chess', () {
    final c = ch.Chess.fromFEN('4k3/8/3p4/4N3/3P4/8/8/4K3 b - - 0 1');
    final list = c.moves({'verbose': true});
    final mv = list.firstWhere((m) => (m as Map)['to'].toString() == 'e5') as Map;
    // ignore: avoid_print
    print('PROBE piece=${mv['piece']} (${mv['piece'].runtimeType}) '
        'captured=${mv['captured']} (${mv['captured'].runtimeType}) '
        'san=${mv['san']} keys=${mv.keys.toList()}');
  });
}
