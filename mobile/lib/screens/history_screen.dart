import 'package:flutter/material.dart';

import '../config.dart';
import '../data/format.dart';
import '../main.dart';
import 'convoy_history_screen.dart' show fmtWhen, parseWhen;
import 'purchase_detail_screen.dart';

/// Historique des achats du délégué : tous ses achats enregistrés sur le serveur, du plus récent au plus ancien, présentés comme
/// l'historique des chargements (recherche, filtres, une ligne par achat). Toucher une ligne ouvre le détail de l'achat. Consultation seule :
/// un achat envoyé ne se modifie plus sur le téléphone.
class HistoryScreen extends StatefulWidget {
  const HistoryScreen({super.key});
  @override
  State<HistoryScreen> createState() => _HistoryScreenState();
}

/// Libellés des états d'un achat sur le serveur, et leur regroupement pour les filtres.
const purchaseStates = {
  'draft': 'Brouillon', 'received': 'Reçu', 'in_review': 'En vérification', 'to_correct': 'À corriger', 'accepted': 'Acceptée',
  'partially_received': 'Reçue en partie', 'received_confirmed': 'Réception confirmée', 'rejected': 'Refusée', 'cancelled': 'Annulée',
};

/// 'ongoing' : pas encore accepté ; 'done' : accepté ou reçu ; 'refused' : refusé ou annulé.
String purchaseGroup(Object? status) {
  switch ('$status') {
    case 'accepted': case 'partially_received': case 'received_confirmed': return 'done';
    case 'rejected': case 'cancelled': return 'refused';
    default: return 'ongoing';
  }
}

class _HistoryScreenState extends State<HistoryScreen> {
  List<dynamic>? _rows;
  String? _error;
  String _filter = 'all';
  final _q = TextEditingController();

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _q.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final r = await services.repo.cachedGet('purchases-', () => services.api.get('/purchase-declarations', query: {'limit': '200'}));
    if (!mounted) return;
    if (r == null) {
      setState(() => _error = 'Pas encore de copie de l\'historique. Les achats de cet appareil sont sur l\'accueil, dans « Éléments à synchroniser ».');
    } else {
      setState(() { _rows = r.data as List<dynamic>; _error = r.stale ? 'Hors connexion : dernière copie de l\'historique.' : null; });
    }
  }

  List<Map<String, dynamic>> get _filtered {
    final q = _q.text.trim().toLowerCase();
    return [
      for (final r in _rows ?? const [])
        if ((_filter == 'all' || purchaseGroup((r as Map)['status']) == _filter) &&
            (q.isEmpty || '${r['producer_name']} ${r['producer_code']} ${r['purchase_receipt_no']}'.toLowerCase().contains(q)))
          Map<String, dynamic>.from(r as Map),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final rows = _filtered;
    return Scaffold(
      appBar: AppBar(
        toolbarHeight: 84,
        shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(bottom: Radius.circular(28))),
        title: const Row(children: [
          Icon(Icons.receipt_long_outlined, size: 34),
          SizedBox(width: 14),
          Expanded(child: Text('Historique\ndes achats', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 20, height: 1.2))),
        ]),
      ),
      body: RefreshIndicator(
        onRefresh: _load,
        child: ListView(padding: const EdgeInsets.fromLTRB(14, 14, 14, 24), children: [
          TextField(
            controller: _q,
            onChanged: (_) => setState(() {}),
            decoration: InputDecoration(
              hintText: 'Recherche', suffixIcon: const Icon(Icons.search), filled: true, fillColor: const Color(0xFFE9EAF3),
              contentPadding: const EdgeInsets.symmetric(horizontal: 18, vertical: 16),
              border: OutlineInputBorder(borderRadius: BorderRadius.circular(14), borderSide: const BorderSide(color: Color(0xFFB8BCD0))),
              enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(14), borderSide: const BorderSide(color: Color(0xFFB8BCD0))),
            ),
          ),
          const SizedBox(height: 12),
          Wrap(spacing: 10, runSpacing: 4, children: [
            for (final f in const [('all', 'Tous'), ('ongoing', 'En cours'), ('done', 'Terminé'), ('refused', 'Refusé')])
              ChoiceChip(
                label: Text(f.$2), selected: _filter == f.$1, showCheckmark: false,
                selectedColor: const Color(Brand.forest), labelStyle: TextStyle(color: _filter == f.$1 ? Colors.white : const Color(Brand.forest), fontWeight: FontWeight.w600),
                backgroundColor: Colors.white, side: const BorderSide(color: Color(0xFF6B7280)), shape: const StadiumBorder(),
                onSelected: (_) => setState(() => _filter = f.$1),
              ),
          ]),
          if (_error != null) Padding(padding: const EdgeInsets.only(top: 10), child: Text(_error!, style: const TextStyle(color: Colors.black54))),
          const SizedBox(height: 6),
          if (_rows == null && _error == null) const Padding(padding: EdgeInsets.all(32), child: Center(child: CircularProgressIndicator())),
          if ((_rows != null || _error != null) && rows.isEmpty) const Padding(padding: EdgeInsets.all(32), child: Center(child: Text('Aucun achat.'))),
          for (final d in rows) _line(d),
        ]),
      ),
    );
  }

  Widget _line(Map<String, dynamic> d) {
    final when = parseWhen(d['operation_date']);
    final date = when == null ? '' : fmtWhen(when).substring(0, 10);
    return InkWell(
      onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => PurchaseDetailScreen(data: d))),
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: 14, horizontal: 4),
        decoration: const BoxDecoration(border: Border(bottom: BorderSide(color: Color(0xFF9CA3AF)))),
        child: Row(children: [
          const CircleAvatar(radius: 30, backgroundColor: Color(0xFF3F7F12), child: Icon(Icons.shopping_basket_outlined, color: Colors.white, size: 32)),
          Expanded(flex: 4, child: Center(child: Text('${fmtQty(d['quantity'])} ${d['unit'] ?? ''}', style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w600, color: Color(0xFF1F2A44))))),
          Expanded(flex: 6, child: Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
            Text('${d['purchase_receipt_no'] ?? 'Sans n° de reçu'}', textAlign: TextAlign.right, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700, color: Color(0xFF6B8E0A))),
            Text('${d['producer_name'] ?? 'Producteur'}', textAlign: TextAlign.right, style: const TextStyle(fontSize: 15, color: Color(0xFF1F2A44))),
            Text(date, style: const TextStyle(fontSize: 15, color: Color(0xFF1F2A44))),
          ])),
        ]),
      ),
    );
  }
}
