import 'package:flutter_test/flutter_test.dart';

import 'package:agritrace_mobile/screens/convoy_history_screen.dart';

void main() {
  test('un chargement terminé affiche le poids net pesé, sinon le poids déclaré', () {
    final done = ChargementRow({'convoy_no': 'CHRG-1', 'status': 'received', 'declared_kg': '40500', 'total_kg': '40761.180', 'created_at': '2026-10-16T08:34:00'}, local: false);
    expect(done.done, isTrue);
    expect(done.kg, 40761.18);
    expect(fmtKg(done.kg), '40761.18 kg');
    final route = ChargementRow({'convoy_no': 'CHRG-2', 'status': 'in_transit', 'declared_kg': '40200'}, local: false);
    expect(route.done, isFalse);
    expect(fmtKg(route.kg), '40200 kg');
  });

  test('un connaissement de l\'appareil est « en cours » et reste trouvable par la recherche', () {
    final r = ChargementRow({'convoy_no': 'CN-9', 'driver_name': 'Koné Ibrahim', 'truck_no': '1234 AB 01', 'declared_kg': 3000}, local: true);
    expect(r.done, isFalse);
    expect(r.search, contains('koné'));
    expect(r.search, contains('1234 ab'));
  });

  test('date et heure au format jj-mm-aaaa hh:mm', () {
    expect(fmtWhen(DateTime(2026, 10, 16, 8, 34)), '16-10-2026 08:34');
    expect(fmtWhen(parseWhen(DateTime(2026, 1, 5, 20, 8).millisecondsSinceEpoch)), '05-01-2026 20:08');
    expect(fmtWhen(null), '');
  });
}
