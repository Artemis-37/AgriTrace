import 'package:flutter_test/flutter_test.dart';

import 'package:agritrace_mobile/screens/history_screen.dart';

void main() {
  test('les états d\'un achat se regroupent en cours / terminé / refusé pour les filtres', () {
    for (final s in ['draft', 'received', 'in_review', 'to_correct']) { expect(purchaseGroup(s), 'ongoing'); }
    for (final s in ['accepted', 'partially_received', 'received_confirmed']) { expect(purchaseGroup(s), 'done'); }
    for (final s in ['rejected', 'cancelled']) { expect(purchaseGroup(s), 'refused'); }
    expect(purchaseGroup(null), 'ongoing');
    expect(purchaseStates.keys.every((k) => const ['ongoing', 'done', 'refused'].contains(purchaseGroup(k))), isTrue);
  });
}
