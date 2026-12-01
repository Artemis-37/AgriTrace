import 'package:flutter/material.dart';

import '../config.dart';
import '../main.dart';
import 'convoy_history_screen.dart';
import 'new_convoy_screen.dart';

/// Détails d'un chargement (connaissement) : produit, code, poids demandé et poids net chargé, sacs, chauffeur, magasin ; puis la
/// pesée au magasin (ou « Pas de pesée enregistrée ») et les achats chargés ; en bas, le statut et la date du chargement.
class ConvoyDetailScreen extends StatelessWidget {
  const ConvoyDetailScreen({super.key, required this.row});
  final ChargementRow row;

  static const _ink = Color(0xFF1F2A44);

  Map<String, dynamic> get c => row.data;

  static String _fcfa(Object? v) {
    final n = double.tryParse('$v');
    return n == null ? '—' : '${n.toStringAsFixed(0).replaceAllMapped(RegExp(r'\B(?=(\d{3})+(?!\d))'), (m) => ' ')} FCFA';
  }

  Widget _line(String k, String v, {bool bold = true}) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 5),
        child: Text.rich(TextSpan(children: [
          TextSpan(text: '$k : ', style: const TextStyle(color: Color(0xFF4B5563), fontSize: 16)),
          TextSpan(text: v, style: TextStyle(color: _ink, fontSize: 17, fontWeight: bold ? FontWeight.w700 : FontWeight.w500)),
        ])),
      );

  @override
  Widget build(BuildContext context) {
    final bags = row.weighed ? c['bags'] : c['declared_bags'];
    final declared = double.tryParse('${c['declared_kg']}');
    final status = row.local ? 'En cours' : (row.done ? 'Terminé' : 'En cours');
    final statusDetail = row.local
        ? 'À envoyer'
        : switch ('${c['status']}') { 'settled' => 'Réglé', 'received' => c['reception_status'] == 'awaiting_cashier' ? 'Réceptionné · attend la caisse' : 'Réceptionné', _ => 'En route' };
    return Scaffold(
      appBar: AppBar(
        toolbarHeight: 84,
        shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(bottom: Radius.circular(28))),
        title: const Text('Détails du chargement', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 20)),
      ),
      body: Column(children: [
        Expanded(child: ListView(padding: EdgeInsets.zero, children: [
          Container(
            color: const Color(0xFFE6EBD8), padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
            child: Stack(children: [
              Padding(padding: const EdgeInsets.only(right: 50), child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                _line('Produit', row.product.toUpperCase()),
                _line('Code', row.code),
                _line('Poids demandé', declared == null ? '—' : '${declared.round()} Kg'),
                _line('Poids net Chargé', row.weighed ? fmtKg(row.kg).replaceFirst(' kg', ' Kg') : '—'),
                _line('Nombre de sacs', bags == null ? '—' : '$bags'),
                _line('Nom et Prénom(s)', '${c['driver_name'] ?? '—'}'),
                if ((c['truck_no'] ?? '').toString().isNotEmpty) _line('Camion', '${c['truck_no']}${(c['trailer_no'] ?? '').toString().isNotEmpty ? ' / ${c['trailer_no']}' : ''}'),
                if ((c['warehouse_name'] ?? '').toString().isNotEmpty) _line('Magasin', '${c['warehouse_name']}'.toUpperCase()),
              ])),
              const Positioned(right: 0, top: 0, child: CircleAvatar(radius: 22, backgroundColor: Color(0xFF3F7F12), child: Icon(Icons.local_shipping_outlined, color: Colors.white))),
            ]),
          ),
          if (row.local && '${c['idempotency_key']}'.startsWith('convoy-') && const ['pending', 'to_verify', 'to_correct', 'rejected'].contains('${c['local_status']}'))
            Padding(padding: const EdgeInsets.fromLTRB(16, 16, 16, 0), child: FilledButton.icon(
              onPressed: () async {
                final nav = Navigator.of(context);
                await nav.push(MaterialPageRoute(builder: (_) => NewConvoyScreen(editKey: '${c['idempotency_key']}')));
                if (nav.mounted) nav.pop();                      // retour à la liste, relue avec la correction
              },
              icon: const Icon(Icons.edit_outlined), label: Text(const ['to_correct', 'rejected'].contains('${c['local_status']}') ? 'Corriger puis renvoyer' : 'Modifier avant l\'envoi'))),
          if (row.weighed) _weighing() else _noWeighing(),
          if (!row.local) Padding(padding: const EdgeInsets.fromLTRB(16, 0, 16, 16), child: _Purchases(convoyId: '${c['id']}')),
        ])),
        Container(
          width: double.infinity, margin: const EdgeInsets.fromLTRB(10, 0, 10, 10), padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 14),
          decoration: BoxDecoration(color: const Color(0xFFF1EFD2), borderRadius: BorderRadius.circular(24)),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Row(mainAxisAlignment: MainAxisAlignment.center, children: [
              const Text('Statut Chargement : ', style: TextStyle(fontSize: 16, color: Color(0xFF374151))),
              if (status == 'Terminé') const CircleAvatar(radius: 13, backgroundColor: Colors.white, child: Icon(Icons.check, size: 18, color: Color(0xFF3F7F12))),
              const SizedBox(width: 6),
              Text(status, style: TextStyle(fontSize: 22, fontWeight: FontWeight.w800, color: status == 'Terminé' ? const Color(0xFF6B8E0A) : const Color(0xFFB26A00))),
            ]),
            if (statusDetail != status) Text(statusDetail, style: const TextStyle(color: Color(0xFF4B5563))),
            const SizedBox(height: 4),
            Text('Date et heure Chargement : ${fmtWhen(row.when)}', style: const TextStyle(fontSize: 16, color: Color(0xFF374151))),
          ]),
        ),
      ]),
    );
  }

  Widget _noWeighing() => Padding(
        padding: const EdgeInsets.symmetric(vertical: 36),
        child: Column(children: [
          Container(
            padding: const EdgeInsets.all(18), decoration: BoxDecoration(color: const Color(0xFFEFF3FB), borderRadius: BorderRadius.circular(18)),
            child: const Icon(Icons.scale_outlined, size: 64, color: Color(0xFF6B7DB3)),
          ),
          const SizedBox(height: 16),
          const Text('Pas de pesée enregistrée.', style: TextStyle(fontSize: 20, color: Color(0xFF6B7280))),
        ]),
      );

  Widget _weighing() => Padding(
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Row(children: [Icon(Icons.scale_outlined, color: Color(Brand.forest)), SizedBox(width: 8), Text('Pesée au magasin', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700, color: _ink))]),
          const SizedBox(height: 6),
          _line('Poids pesé', fmtKg(double.tryParse('${c['total_kg']}'))),
          if (c['bags'] != null) _line('Sacs déchargés', '${c['bags']}'),
          if (c['variance_kg'] != null) _line('Écart avec le déclaré', fmtKg(double.tryParse('${c['variance_kg']}'))),
          if (c['amount'] != null) _line('Montant', _fcfa(c['amount'])),
          if ((c['notes'] ?? '').toString().isNotEmpty) _line('Notes', '${c['notes']}', bold: false),
        ]),
      );
}

/// Achats chargés dans le connaissement (lus sur le serveur, ou dans la copie gardée sur l'appareil hors connexion).
class _Purchases extends StatefulWidget {
  const _Purchases({required this.convoyId});
  final String convoyId;
  @override
  State<_Purchases> createState() => _PurchasesState();
}

class _PurchasesState extends State<_Purchases> {
  List<dynamic>? _rows;
  bool _failed = false;
  @override
  void initState() {
    super.initState();
    services.repo.cachedGet('convoy-decl-${widget.convoyId}', () => services.api.get('/convoys/${widget.convoyId}/declarations')).then((r) {
      if (!mounted) return;
      if (r == null) { setState(() => _failed = true); } else { setState(() => _rows = r.data as List<dynamic>); }
    });
  }

  @override
  Widget build(BuildContext context) {
    if (_failed) return const Padding(padding: EdgeInsets.only(top: 6), child: Text('Achats non encore chargés : ouvrez ce chargement une fois avec du réseau (ou lancez la synchronisation).', style: TextStyle(color: Colors.black54)));
    if (_rows == null) return const Padding(padding: EdgeInsets.only(top: 8), child: LinearProgressIndicator());
    if (_rows!.isEmpty) return const Padding(padding: EdgeInsets.only(top: 6), child: Text('Aucun achat rattaché.', style: TextStyle(color: Colors.black54)));
    String d(Object? v) { final s = parseWhen(v); return s == null ? '' : fmtWhen(s).substring(0, 10); }
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      const Padding(padding: EdgeInsets.only(top: 8, bottom: 4), child: Text('Achats chargés', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 17, color: Color(0xFF1F2A44)))),
      for (final r in _rows!) Container(
        padding: const EdgeInsets.symmetric(vertical: 8),
        decoration: const BoxDecoration(border: Border(bottom: BorderSide(color: Color(0xFFD1D5DB)))),
        child: Row(children: [
          Expanded(child: Text('${(r as Map)['producer_name']}\n${d(r['operation_date'])}', style: const TextStyle(color: Color(0xFF1F2A44)))),
          Text('${fmtKg(double.tryParse('${r['kg']}'))}${r['bags'] != null ? ' · ${r['bags']} sacs' : ''}', style: const TextStyle(fontWeight: FontWeight.w600, color: Color(0xFF1F2A44))),
        ]),
      ),
    ]);
  }
}
