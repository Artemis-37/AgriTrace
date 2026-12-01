import 'package:flutter/material.dart';

import '../config.dart';
import '../main.dart';
import 'convoy_detail_screen.dart';

/// Historique des chargements du délégué (ses connaissements) : recherche, filtres Tous / En cours / Terminé, puis une ligne par
/// chargement (pastille camion, poids, code, produit, date et heure). Les connaissements créés sur l'appareil et pas encore envoyés
/// sont en tête, ceux du serveur ensuite. Toucher une ligne ouvre le détail du chargement.
class ConvoyHistoryScreen extends StatefulWidget {
  const ConvoyHistoryScreen({super.key});
  @override
  State<ConvoyHistoryScreen> createState() => _ConvoyHistoryScreenState();
}

/// Une ligne de l'historique, qu'elle vienne de l'appareil ou du serveur.
class ChargementRow {
  ChargementRow(this.data, {required this.local});
  final Map<String, dynamic> data;
  final bool local;

  String get code => '${data['convoy_no'] ?? 'Numéro automatique'}';
  String get product => '${data['product'] ?? 'Cacao'}';
  DateTime? get when => parseWhen(data['received_at'] ?? data['created_at']);
  bool get weighed => !local && data['total_kg'] != null;

  /// Poids affiché : le poids net pesé au magasin quand il existe, sinon le poids déclaré.
  double? get kg => double.tryParse('${weighed ? data['total_kg'] : data['declared_kg']}');

  /// Terminé = reçu et pesé au magasin (puis éventuellement réglé) ; tout le reste est « en cours ».
  bool get done => !local && const ['received', 'settled'].contains('${data['status']}');

  String get search => '$code ${data['driver_name'] ?? ''} ${data['truck_no'] ?? ''} $product'.toLowerCase();
}

DateTime? parseWhen(Object? v) {
  if (v == null) return null;
  if (v is int) return DateTime.fromMillisecondsSinceEpoch(v);
  final s = '$v';
  final n = int.tryParse(s);
  if (n != null && s.length >= 10) return DateTime.fromMillisecondsSinceEpoch(n);
  return DateTime.tryParse(s)?.toLocal();
}

String fmtWhen(DateTime? d) {
  if (d == null) return '';
  String two(int n) => n.toString().padLeft(2, '0');
  return '${two(d.day)}-${two(d.month)}-${d.year} ${two(d.hour)}:${two(d.minute)}';
}

String fmtKg(double? n) {
  if (n == null) return '—';
  final s = n == n.roundToDouble() ? n.toStringAsFixed(0) : n.toStringAsFixed(2);
  return '$s kg';
}

class _ConvoyHistoryScreenState extends State<ConvoyHistoryScreen> {
  List<Map<String, Object?>> _local = [];
  List<dynamic>? _remote;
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
    final local = await services.repo.localConvoys();
    if (mounted) setState(() => _local = local);
    final r = await services.repo.cachedGet('convoys', () => services.api.get('/convoys'));
    if (!mounted) return;
    if (r == null) {
      setState(() => _error = 'Hors connexion : seuls les chargements de cet appareil sont affichés. Tirez pour réessayer.');
    } else {
      setState(() { _remote = r.data as List<dynamic>; _error = r.stale ? 'Hors connexion : dernière copie des chargements. Tirez pour actualiser.' : null; });
    }
  }

  List<ChargementRow> get _rows {
    final all = <ChargementRow>[
      for (final c in _local) ChargementRow(Map<String, dynamic>.from(c), local: true),
      for (final c in _remote ?? const []) ChargementRow(Map<String, dynamic>.from(c as Map), local: false),
    ];
    final q = _q.text.trim().toLowerCase();
    final out = all.where((r) => (_filter == 'all' || (_filter == 'done') == r.done) && (q.isEmpty || r.search.contains(q))).toList();
    out.sort((a, b) => (b.when ?? DateTime(1970)).compareTo(a.when ?? DateTime(1970)));
    return out;
  }

  @override
  Widget build(BuildContext context) {
    final rows = _rows;
    return Scaffold(
      appBar: AppBar(
        toolbarHeight: 84,
        shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(bottom: Radius.circular(28))),
        title: const Row(children: [
          Icon(Icons.local_shipping_outlined, size: 34),
          SizedBox(width: 14),
          Expanded(child: Text('Historique\ndes chargements', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 20, height: 1.2))),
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
          Wrap(spacing: 10, children: [
            for (final f in const [('all', 'Tous'), ('ongoing', 'En cours'), ('done', 'Terminé')])
              ChoiceChip(
                label: Text(f.$2), selected: _filter == f.$1, showCheckmark: false,
                selectedColor: const Color(Brand.forest), labelStyle: TextStyle(color: _filter == f.$1 ? Colors.white : const Color(Brand.forest), fontWeight: FontWeight.w600),
                backgroundColor: Colors.white, side: const BorderSide(color: Color(0xFF6B7280)), shape: const StadiumBorder(),
                onSelected: (_) => setState(() => _filter = f.$1),
              ),
          ]),
          if (_error != null) Padding(padding: const EdgeInsets.only(top: 10), child: Text(_error!, style: const TextStyle(color: Colors.black54))),
          const SizedBox(height: 6),
          if (_remote == null && _error == null && _local.isEmpty) const Padding(padding: EdgeInsets.all(32), child: Center(child: CircularProgressIndicator())),
          if ((_remote != null || _error != null) && rows.isEmpty) const Padding(padding: EdgeInsets.all(32), child: Center(child: Text('Aucun chargement.'))),
          for (final r in rows) _line(r),
        ]),
      ),
    );
  }

  Widget _line(ChargementRow r) {
    return InkWell(
      onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => ConvoyDetailScreen(row: r))),
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: 14, horizontal: 4),
        decoration: const BoxDecoration(border: Border(bottom: BorderSide(color: Color(0xFF9CA3AF)))),
        child: Row(children: [
          const CircleAvatar(radius: 30, backgroundColor: Color(0xFF3F7F12), child: Icon(Icons.local_shipping_outlined, color: Colors.white, size: 34)),
          Expanded(flex: 4, child: Center(child: Text(fmtKg(r.kg), style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w600, color: Color(0xFF1F2A44))))),
          Expanded(flex: 6, child: Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
            Text(r.code, textAlign: TextAlign.right, style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700, color: Color(0xFF6B8E0A))),
            Text(r.product, style: const TextStyle(fontSize: 15, color: Color(0xFF1F2A44))),
            Text(fmtWhen(r.when), style: const TextStyle(fontSize: 15, color: Color(0xFF1F2A44))),
            if (r.local) Text(const ['pending', 'pending_validation'].contains('${r.data['local_status']}') ? 'À envoyer' : 'À corriger', style: const TextStyle(color: Color(0xFFB26A00), fontWeight: FontWeight.w600)),
          ])),
        ]),
      ),
    );
  }
}
