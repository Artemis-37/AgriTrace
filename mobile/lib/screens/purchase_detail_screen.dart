import 'package:flutter/material.dart';

import '../data/format.dart';
import 'convoy_history_screen.dart' show fmtWhen, parseWhen;
import 'history_screen.dart' show purchaseGroup, purchaseStates;

/// Détails d'un achat déjà envoyé : producteur, quantité, sacs, n° de reçu, prix et montant, état. Consultation seule : une fois envoyé,
/// l'achat ne se corrige plus sur le téléphone, mais sur le logiciel Windows de la coopérative.
class PurchaseDetailScreen extends StatelessWidget {
  const PurchaseDetailScreen({super.key, required this.data});
  final Map<String, dynamic> data;

  static const _ink = Color(0xFF1F2A44);

  Map<String, dynamic> get d => data;

  static String _fcfa(Object? v, Object? cur) {
    final n = double.tryParse('$v');
    if (n == null) return '—';
    return '${n.toStringAsFixed(0).replaceAllMapped(RegExp(r'\B(?=(\d{3})+(?!\d))'), (m) => ' ')} ${cur == null || cur == 'XOF' ? 'FCFA' : cur}';
  }

  Widget _line(String k, String v) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 5),
        child: Text.rich(TextSpan(children: [
          TextSpan(text: '$k : ', style: const TextStyle(color: Color(0xFF4B5563), fontSize: 16)),
          TextSpan(text: v, style: const TextStyle(color: _ink, fontSize: 17, fontWeight: FontWeight.w700)),
        ])),
      );

  @override
  Widget build(BuildContext context) {
    final group = purchaseGroup(d['status']);
    final label = group == 'done' ? 'Terminé' : group == 'refused' ? 'Refusé' : 'En cours';
    final color = group == 'done' ? const Color(0xFF6B8E0A) : group == 'refused' ? Colors.red.shade700 : const Color(0xFFB26A00);
    final when = parseWhen(d['operation_date']);
    final place = [d['producer_village'], d['producer_section']].where((x) => x != null && '$x'.isNotEmpty).join(' · ');
    return Scaffold(
      appBar: AppBar(
        toolbarHeight: 84,
        shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(bottom: Radius.circular(28))),
        title: const Text('Détails de l\'achat', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 20)),
      ),
      body: Column(children: [
        Expanded(child: ListView(padding: EdgeInsets.zero, children: [
          Container(
            color: const Color(0xFFE6EBD8), padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
            child: Stack(children: [
              Padding(padding: const EdgeInsets.only(right: 50), child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                _line('Producteur', '${d['producer_name'] ?? '—'}'.toUpperCase()),
                if (d['producer_code'] != null) _line('Code producteur', '${d['producer_code']}'),
                if (place.isNotEmpty) _line('Village', place),
                _line('N° du reçu', '${d['purchase_receipt_no'] ?? '—'}'),
                _line('Quantité', '${fmtQty(d['quantity'])} ${d['unit'] ?? ''}'),
                _line('Nombre de sacs', d['bags'] == null ? '—' : '${d['bags']}'),
                if (d['unit_price'] != null) _line('Prix unitaire', _fcfa(d['unit_price'], d['currency'])),
                if (d['amount'] != null) _line('Montant', _fcfa(d['amount'], d['currency'])),
              ])),
              const Positioned(right: 0, top: 0, child: CircleAvatar(radius: 22, backgroundColor: Color(0xFF3F7F12), child: Icon(Icons.shopping_basket_outlined, color: Colors.white))),
            ]),
          ),
          if ((d['notes'] ?? '').toString().isNotEmpty) Padding(padding: const EdgeInsets.fromLTRB(16, 16, 16, 0), child: _line('Notes', '${d['notes']}')),
          if ((d['status_reason'] ?? '').toString().isNotEmpty) Padding(padding: const EdgeInsets.fromLTRB(16, 8, 16, 0), child: _line('Motif', '${d['status_reason']}')),
          if (d['receipt_conflict_with'] != null && d['receipt_override_by'] == null)
            Padding(padding: const EdgeInsets.fromLTRB(16, 8, 16, 0), child: Text('Ce numéro de reçu est déjà utilisé par un autre achat : à résoudre par la coopérative.', style: TextStyle(color: Colors.red.shade700))),
          const Padding(
            padding: EdgeInsets.fromLTRB(16, 24, 16, 16),
            child: Text('Cet achat est envoyé : il ne se modifie plus sur le téléphone. Pour le corriger, demandez à la coopérative (logiciel Windows).', style: TextStyle(color: Color(0xFF6B7280))),
          ),
        ])),
        Container(
          width: double.infinity, margin: const EdgeInsets.fromLTRB(10, 0, 10, 10), padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 14),
          decoration: BoxDecoration(color: const Color(0xFFF1EFD2), borderRadius: BorderRadius.circular(24)),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Row(mainAxisAlignment: MainAxisAlignment.center, children: [
              const Text('Statut Achat : ', style: TextStyle(fontSize: 16, color: Color(0xFF374151))),
              if (group == 'done') const CircleAvatar(radius: 13, backgroundColor: Colors.white, child: Icon(Icons.check, size: 18, color: Color(0xFF3F7F12))),
              const SizedBox(width: 6),
              Text(label, style: TextStyle(fontSize: 22, fontWeight: FontWeight.w800, color: color)),
            ]),
            if (purchaseStates['${d['status']}'] != null && purchaseStates['${d['status']}'] != label)
              Text(purchaseStates['${d['status']}']!, style: const TextStyle(color: Color(0xFF4B5563))),
            const SizedBox(height: 4),
            Text('Date de l\'achat : ${when == null ? '—' : fmtWhen(when).substring(0, 10)}', style: const TextStyle(fontSize: 16, color: Color(0xFF374151))),
          ]),
        ),
      ]),
    );
  }
}
