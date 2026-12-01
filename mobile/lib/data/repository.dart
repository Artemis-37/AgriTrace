import 'format.dart';
import 'dart:convert';

import 'bag_rules.dart';

import 'dart:io';

import 'package:decimal/decimal.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:sqflite_sqlcipher/sqflite.dart';
import 'package:uuid/uuid.dart';

import '../geo/polygon.dart' show GeoPoint;
import 'app_database.dart';
import 'photo_vault.dart';
import 'session_store.dart';

/// Accès aux données locales et création d'opérations hors connexion.
/// Produits proposés à la déclaration d'un connaissement : les produits actifs seulement.
List<Map<String, Object?>> activeProducts(List<dynamic> rows) => [for (final r in rows) if ((r as Map)['active'] != false) Map<String, Object?>.from(r)];

class Repository {
  final AppDatabase db;
  Repository(this.db);
  static const _uuid = Uuid();

  Future<List<String>> permissions() async {
    final v = await db.getKv('permissions');
    return v == null ? <String>[] : (jsonDecode(v) as List).cast<String>();
  }

  /// Nom de l'utilisateur et de la coopérative, mémorisés à la synchronisation (accueil).
  Future<({String name, String org, String zone})> identity() async {
    final zone = await db.raw.query('my_assignments', columns: ['zone'], where: "coalesce(zone,'') != ''", limit: 1);
    return (name: (await db.getKv('me_name')) ?? '', org: (await db.getKv('org_name')) ?? '', zone: zone.isEmpty ? '' : '${zone.first['zone']}');
  }

  Future<String?> myCollectorId() async {
    final v = await db.getKv('my_collector_id');
    return (v == null || v.isEmpty) ? null : v;
  }

  Future<List<Map<String, Object?>>> searchProducers(String q, {String? section, int limit = 200}) {
    final like = '%${q.trim().toLowerCase()}%';
    return db.raw.query('producers',
        where: "status = 'active' AND (lower(last_name) LIKE ? OR lower(first_names) LIKE ? OR lower(internal_code) LIKE ? OR coalesce(phone,'') LIKE ? OR lower(coalesce(village,'')) LIKE ?)"
            "${section == null ? '' : ' AND section = ?'}",
        whereArgs: [like, like, like, like, like, if (section != null) section], orderBy: 'last_name, first_names', limit: limit);
  }

  /// Sections présentes parmi les producteurs de l'appareil, avec leur effectif (filtre de la recherche, utilisable hors connexion).
  Future<List<Map<String, Object?>>> producerSections() => db.raw.rawQuery(
      "SELECT section, count(*) AS n FROM producers WHERE status = 'active' AND section IS NOT NULL AND trim(section) <> '' GROUP BY section ORDER BY section");

  /// Produits que ce délégué peut déclarer (affectation du délégué ; tous les produits sont liés à tous les producteurs).
  Future<List<Map<String, Object?>>> chainsFor(String producerId) async {
    final p = await db.raw.query('producers', where: 'id = ?', whereArgs: [producerId]);
    if (p.isEmpty) return [];
    final assigns = await db.raw.query('my_assignments');
    // Sans affectation de collecteur (coach, cartographe…) : toutes les filières du producteur ; sinon seulement celles affectées.
    final allChains = assigns.isEmpty || assigns.any((a) => a['value_chain_id'] == null);
    final assigned = assigns.map((a) => a['value_chain_id']).whereType<String>().toSet();
    final chains = await db.raw.query('value_chains', where: "status = 'active'");
    return chains.where((c) {
      final id = c['id'] as String;
      const okProducer = true; // tout produit de la coopérative est lié à tous les producteurs
      return okProducer && (allChains || assigned.contains(id));
    }).toList();
  }

  Future<List<Map<String, Object?>>> openCampaigns(String chainId) =>
      db.raw.query('campaigns', where: "value_chain_id = ? AND status = 'open'", whereArgs: [chainId], orderBy: 'starts_on DESC');

  Future<List<String>> unitsFor(String chainId) async {
    final c = await db.raw.query('unit_conversions', where: 'value_chain_id = ?', whereArgs: [chainId]);
    final v = await db.raw.query('value_chains', where: 'id = ?', whereArgs: [chainId]);
    final base = v.isEmpty ? 'kg' : (v.first['default_unit'] as String? ?? 'kg');
    return {base, 'kg', ...c.map((x) => x['from_unit'] as String)}.toList();
  }

  /// Estimation affichée à l'écran : le montant définitif est toujours calculé par le serveur à la soumission.
  /// Arithmétique décimale exacte (jamais de flottants pour de l'argent).
  Future<({String amount, String currency})?> estimate({
    required String chainId, required String campaignId, required String date, required String quantity, required String unit,
  }) async {
    if (!RegExp(r'^\d+(\.\d+)?$').hasMatch(quantity)) return null;
    final prices = await db.raw.query('price_versions',
        where: 'value_chain_id = ? AND campaign_id = ? AND valid_from <= ? AND (valid_to IS NULL OR valid_to >= ?)',
        whereArgs: [chainId, campaignId, date, date], orderBy: 'valid_from DESC, version_no DESC');
    if (prices.isEmpty) return null;
    final sameUnit = prices.where((p) => p['unit'] == unit).toList();
    final price = sameUnit.isNotEmpty ? sameUnit.first : prices.first;
    var factor = Decimal.one;
    if (price['unit'] != unit) {
      final f = await db.raw.query('unit_conversions',
          where: 'value_chain_id = ? AND from_unit = ? AND to_unit = ?', whereArgs: [chainId, unit, price['unit']]);
      if (f.isEmpty) return null;
      factor = Decimal.parse(f.first['factor'] as String);
    }
    final amount = Decimal.parse(quantity) * factor * Decimal.parse(price['unit_price'] as String);
    return (amount: amount.round(scale: 0).toString(), currency: (price['currency'] as String?) ?? 'XOF');
  }

  /// Enregistre une déclaration sur l'appareil et met en file d'attente sa création puis sa soumission.
  /// Aucune connexion n'est nécessaire ; chaque opération porte sa clé d'idempotence stable.
  Future<String> createDeclaration({
    required String producerId, required String chainId, required String campaignId, required String date,
    required String quantity, required String unit, int? bags, String? notes, String? receiptNo,
  }) async {
    final bad = bagCheck(quantity: quantity, bags: bags, unit: unit);
    if (bad != null) throw ArgumentError(bad);        // refusé dès la saisie : rien n'est enregistré
    final id = _uuid.v4();
    final createKey = 'decl-${_uuid.v4()}';
    final submitKey = 'submit-${_uuid.v4()}';
    final now = DateTime.now().toIso8601String();
    final payload = {
      'id': id, 'idempotency_key': createKey, 'producer_id': producerId, 'value_chain_id': chainId, 'campaign_id': campaignId,
      'operation_date': date, if (bags != null) 'bags': bags, 'quantity': quantity, 'unit': unit, if (notes != null && notes.isNotEmpty) 'notes': notes,
      if (receiptNo != null && receiptNo.isNotEmpty) 'purchase_receipt_no': receiptNo,
    };
    await db.raw.transaction((txn) async {
      await txn.insert('declarations', {
        'id': id, 'producer_id': producerId, 'value_chain_id': chainId, 'campaign_id': campaignId, 'operation_date': date,
        'bags': bags, 'quantity': quantity, 'unit': unit, 'notes': notes, 'purchase_receipt_no': (receiptNo == null || receiptNo.isEmpty) ? null : receiptNo.trim().toUpperCase(), 'local_state': 'pending', 'created_at': now,
      });
      await txn.insert('outbox', {'idempotency_key': createKey, 'op_type': 'purchase_declaration.create', 'payload': jsonEncode(payload), 'entity_id': id, 'created_at': now});
      await txn.insert('outbox', {'idempotency_key': submitKey, 'op_type': 'purchase_declaration.submit', 'payload': jsonEncode({'id': id}), 'entity_id': id, 'created_at': now});
    });
    return id;
  }

  /// Achat encore sur l'appareil, pas encore confirmé par le serveur : le délégué peut le rouvrir, le vérifier et le corriger.
  Future<bool> isEditableDeclaration(String? id) async {
    if (id == null) return false;
    final d = await db.raw.query('declarations', where: "id = ? AND local_state IN ('pending','local_only','error')", whereArgs: [id]);
    if (d.isEmpty) return false;
    // En attente d'envoi, retenu pour vérification, ou refusé par le serveur AVANT toute création (contenu à corriger, permission) :
    // le serveur n'a rien gardé, l'achat peut être corrigé puis renvoyé. Un achat déjà enregistré par le serveur (conflit de n° de reçu) ne l'est pas.
    final o = await db.raw.query('outbox', where: "entity_id = ? AND op_type = 'purchase_declaration.create' AND status IN ('pending','to_verify','to_correct','rejected')", whereArgs: [id]);
    return o.isNotEmpty;
  }

  /// L'achat existe sur cet appareil (même s'il n'est plus modifiable).
  Future<bool> isLocalDeclaration(String id) async => (await db.raw.query('declarations', columns: ['id'], where: 'id = ?', whereArgs: [id])).isNotEmpty;

  Future<Map<String, Object?>?> localDeclaration(String id) async {
    final r = await db.raw.query('declarations', where: 'id = ?', whereArgs: [id]);
    return r.isEmpty ? null : r.first;
  }

  /// Corrige un achat non encore envoyé. La règle des 50 à 75 kg par sac s'applique comme à la saisie ; une fois l'achat
  /// vérifié, il repart dans la file d'envoi (il n'y part jamais tant qu'il est « à vérifier »).
  Future<void> updateDeclaration(String id, {
    required String producerId, required String chainId, required String campaignId, required String date,
    required String quantity, required String unit, int? bags, String? notes, String? receiptNo,
  }) async {
    final bad = bagCheck(quantity: quantity, bags: bags, unit: unit);
    if (bad != null) throw ArgumentError(bad);
    if (!await isEditableDeclaration(id)) throw StateError("Cet achat a déjà été envoyé : il ne peut plus être modifié ici.");
    final now = DateTime.now().toIso8601String();
    final receipt = (receiptNo == null || receiptNo.isEmpty) ? null : receiptNo.trim().toUpperCase();
    await db.raw.transaction((txn) async {
      await txn.update('declarations', {
        'producer_id': producerId, 'value_chain_id': chainId, 'campaign_id': campaignId, 'operation_date': date, 'bags': bags,
        'quantity': quantity, 'unit': unit, 'notes': notes, 'purchase_receipt_no': receipt, 'local_state': 'pending', 'local_error': null,
      }, where: 'id = ?', whereArgs: [id]);
      final create = await txn.query('outbox', where: "entity_id = ? AND op_type = 'purchase_declaration.create'", whereArgs: [id]);
      final old = jsonDecode(create.first['payload'] as String) as Map<String, dynamic>;
      // Refusé par le serveur : il garde la clé et l'ancien contenu, un renvoi sous la même clé serait rejeté. Nouvelles clés pour le renvoi.
      final refused = const ['to_correct', 'rejected'].contains(create.first['status']);
      final createKey = refused ? 'decl-${_uuid.v4()}' : old['idempotency_key'];
      if (refused) {
        await txn.update('outbox', {'idempotency_key': 'submit-${_uuid.v4()}', 'status': 'pending', 'error': null, 'updated_at': now},
            where: "entity_id = ? AND op_type = 'purchase_declaration.submit'", whereArgs: [id]);
      }
      final payload = {
        'id': id, 'idempotency_key': createKey, 'producer_id': producerId, 'value_chain_id': chainId, 'campaign_id': campaignId,
        'operation_date': date, if (bags != null) 'bags': bags, 'quantity': quantity, 'unit': unit, if (notes != null && notes.isNotEmpty) 'notes': notes,
        if (receipt != null) 'purchase_receipt_no': receipt,
      };
      await txn.update('outbox', {'idempotency_key': createKey, 'payload': jsonEncode(payload), 'status': 'pending', 'error': null, 'updated_at': now},
          where: "entity_id = ? AND op_type = 'purchase_declaration.create'", whereArgs: [id]);
      await txn.update('outbox', {'status': 'pending', 'error': null, 'updated_at': now},
          where: "entity_id = ? AND op_type = 'purchase_declaration.submit' AND status = 'to_verify'", whereArgs: [id]);
    });
  }

  /// Achats en attente dont le poids par sac sort de l'intervalle (saisis avant la règle, ou par une ancienne version) :
  /// ils sont retenus (« à vérifier ») et ne partent pas tant que le délégué ne les a pas rouverts et validés.
  Future<int> holdImplausiblePurchases() async {
    var held = 0;
    final ops = await db.raw.query('outbox', where: "op_type = 'purchase_declaration.create' AND status = 'pending'");
    for (final o in ops) {
      Map<String, dynamic> p;
      try { p = jsonDecode(o['payload'] as String) as Map<String, dynamic>; } catch (_) { continue; }
      final msg = bagCheck(quantity: '${p['quantity']}', bags: (p['bags'] as num?)?.toInt(), unit: '${p['unit'] ?? 'kg'}');
      if (msg == null) continue;
      held++;
      await db.raw.transaction((txn) async {
        await txn.update('outbox', {'status': 'to_verify', 'error': msg}, where: 'entity_id = ? AND op_type LIKE ? AND status = ?', whereArgs: [o['entity_id'], 'purchase_declaration.%', 'pending']);
      });
    }
    return held;
  }

  /// Photo du reçu : copiée dans le stockage de l'application (le cache de l'appareil peut être vidé) et mise en attente d'envoi.
  /// Elle part après la déclaration, avec une clé propre : un renvoi ne crée jamais de doublon.
  Future<void> queueReceiptPhoto({required String declarationId, required String sourcePath}) =>
      queuePhoto(subjectType: 'declaration', subjectId: declarationId, kind: 'Photo du reçu', sourcePath: sourcePath);

  /// Photo d'un objet du serveur (reçu, parcelle) : même mécanisme, même garantie contre les doublons.
  final PhotoVault _vault = PhotoVault();
  Future<void> queuePhoto({required String subjectType, required String subjectId, required String kind, required String sourcePath}) async {
    final dir = Directory(p.join((await getApplicationDocumentsDirectory()).path, 'pending_photos'));
    await dir.create(recursive: true);
    final key = 'photo-${_uuid.v4()}';
    final dest = p.join(dir.path, '$key.enc');
    await _vault.encryptTo(sourcePath, dest);
    // La copie en clair (cache de l'appareil photo, signature temporaire) est supprimée : seule la copie chiffrée reste.
    try { if (sourcePath.startsWith(Directory.systemTemp.path) || sourcePath.contains('/cache/')) await File(sourcePath).delete(); } catch (_) { /* déjà supprimée */ }
    await db.raw.insert('pending_uploads', {'client_key': key, 'subject_type': subjectType, 'declaration_id': subjectId, 'kind': kind, 'file_path': dest, 'created_at': DateTime.now().toIso8601String()});
  }

  Future<int> pendingPhotos() async => Sqflite.firstIntValue(await db.raw.rawQuery("SELECT count(*) FROM pending_uploads WHERE status = 'pending'")) ?? 0;

  /// Connaissement vers le magasin central : mis en file d'envoi, envoyé dès que le réseau revient (idempotent).
  Future<void> queueConvoy({String? convoyNo, required String driverName, required String truckNo, int? declaredBags, String? declaredKg, String? productId, List<String> declarationIds = const []}) async {
    final key = 'convoy-${_uuid.v4()}';
    final payload = {
      'idempotency_key': key, if (convoyNo != null && convoyNo.trim().isNotEmpty) 'convoy_no': convoyNo.trim(), 'driver_name': driverName.trim(), 'truck_no': truckNo.trim(),
      if (declaredBags != null) 'declared_bags': declaredBags, if (declaredKg != null && declaredKg.isNotEmpty) 'declared_kg': declaredKg,
      if (productId != null && productId.isNotEmpty) 'product_id': productId,
      if (declarationIds.isNotEmpty) 'declaration_ids': declarationIds,
    };
    await db.raw.insert('outbox', {'idempotency_key': key, 'op_type': 'convoy.create', 'payload': jsonEncode(payload), 'entity_id': key, 'created_at': DateTime.now().toIso8601String()});
  }

  /// Connaissement de l'appareil encore modifiable : jamais reçu par le serveur (en attente d'envoi ou retenu pour vérification).
  Future<Map<String, Object?>?> editableConvoy(String? key) async {
    if (key == null || !key.startsWith('convoy-')) return null;
    final o = await db.raw.query('outbox', where: "idempotency_key = ? AND op_type = 'convoy.create' AND status IN ('pending','to_verify','to_correct','rejected')", whereArgs: [key]);
    if (o.isEmpty) return null;
    try { return Map<String, Object?>.from(jsonDecode(o.first['payload'] as String) as Map); } catch (_) { return null; }
  }

  /// Corrige un connaissement pas encore envoyé : même clé d'envoi, nouveau contenu. Refusé s'il est déjà parti.
  Future<void> updateConvoy(String key, {String? convoyNo, required String driverName, required String truckNo, int? declaredBags, String? declaredKg, String? productId, List<String> declarationIds = const []}) async {
    if (await editableConvoy(key) == null) throw StateError('Ce connaissement a déjà été envoyé : il ne peut plus être modifié ici.');
    final prior = await db.raw.query('outbox', columns: ['status'], where: "idempotency_key = ? AND op_type = 'convoy.create'", whereArgs: [key]);
    final refused = const ['to_correct', 'rejected'].contains(prior.first['status']);      // refusé : nouvelle clé pour le renvoi
    final newKey = refused ? 'convoy-${_uuid.v4()}' : key;
    final payload = {
      'idempotency_key': newKey, if (convoyNo != null && convoyNo.trim().isNotEmpty) 'convoy_no': convoyNo.trim(), 'driver_name': driverName.trim(), 'truck_no': truckNo.trim(),
      if (declaredBags != null) 'declared_bags': declaredBags, if (declaredKg != null && declaredKg.isNotEmpty) 'declared_kg': declaredKg,
      if (productId != null && productId.isNotEmpty) 'product_id': productId,
      if (declarationIds.isNotEmpty) 'declaration_ids': declarationIds,
    };
    await db.raw.update('outbox', {'idempotency_key': newKey, 'entity_id': newKey, 'payload': jsonEncode(payload), 'status': 'pending', 'error': null, 'updated_at': DateTime.now().toIso8601String()},
        where: "idempotency_key = ? AND op_type = 'convoy.create'", whereArgs: [key]);
  }

  /// Produits actifs (cacao, café…) : lus sur le serveur, gardés en cache pour la saisie hors connexion.
  Future<List<Map<String, Object?>>> products(Future<dynamic> Function() fetch) async {
    List<dynamic>? rows;
    try {
      rows = await fetch() as List<dynamic>;
      await db.setKv('products', jsonEncode(rows));
    } catch (_) {
      final c = await db.getKv('products');
      if (c != null) { try { rows = jsonDecode(c) as List<dynamic>; } catch (_) {/* cache illisible */} }
    }
    return activeProducts(rows ?? const []);
  }

  /// Lecture avec copie locale : renvoie les données du serveur (et les garde), ou à défaut la dernière copie
  /// avec `stale: true`. Renvoie null si le serveur est injoignable et qu'aucune copie n'existe encore.
  Future<({dynamic data, bool stale})?> cachedGet(String key, Future<dynamic> Function() fetch) async {
    try {
      final d = await fetch();
      try { await db.setKv('cache:$key', jsonEncode(d)); } catch (_) {/* copie facultative */}
      return (data: d, stale: false);
    } catch (_) {
      final c = await db.getKv('cache:$key');
      if (c != null) { try { return (data: jsonDecode(c), stale: true); } catch (_) {/* copie illisible */} }
      return null;
    }
  }

  /// États d'une opération encore à la charge de l'appareil : une fois acceptée par le serveur, elle quitte la file d'attente.
  static const _unsentStatuses = "('pending','pending_validation','to_correct','rejected','conflict','to_verify')";

  /// Connaissements créés sur l'appareil et pas encore envoyés : sert à prévoir le prochain numéro automatique hors connexion.
  Future<int> pendingConvoys() async => Sqflite.firstIntValue(await db.raw.rawQuery("SELECT count(*) FROM outbox WHERE op_type = 'convoy.create' AND status IN $_unsentStatuses")) ?? 0;

  /// Connaissements créés sur l'appareil, pas encore envoyés ou refusés : affichés en tête de l'historique. Dès que la synchronisation
  /// les a fait accepter par le serveur, ils disparaissent d'ici (ils figurent alors dans la liste du serveur).
  Future<List<Map<String, Object?>>> localConvoys() async {
    final out = <Map<String, Object?>>[];
    for (final o in await db.raw.query('outbox', where: "op_type = 'convoy.create' AND status IN $_unsentStatuses", orderBy: 'created_at DESC')) {
      final p = Map<String, Object?>.from(jsonDecode(o['payload'] as String) as Map);
      out.add({...p, 'local_status': o['status'] ?? 'pending', 'created_at': o['created_at']});
    }
    return out;
  }

  /// Achats que le délégué peut charger dans un connaissement : envoyés (ou en attente d'envoi) et pas déjà chargés dans un convoi de cet appareil.
  /// [serverAvailableIds] : achats que le serveur déclare libres (null hors connexion) ; un achat déjà parti sur le serveur absent de la liste est écarté.
  Future<List<Map<String, Object?>>> linkableDeclarations({Set<String>? serverAvailableIds, String? exceptConvoyKey}) async {
    final rows = await db.raw.rawQuery('''
      SELECT d.*, p.last_name || ' ' || p.first_names AS producer_name FROM declarations d LEFT JOIN producers p ON p.id = d.producer_id
       WHERE d.local_state IN ('pending','synced') AND coalesce(d.status, '') NOT IN ('rejected','to_correct') ORDER BY d.operation_date DESC, d.created_at DESC LIMIT 300''');
    final used = <String>{};
    for (final o in await db.raw.query('outbox', where: "op_type = 'convoy.create' AND status NOT IN ('rejected','to_correct','conflict')")) {
      if (o['idempotency_key'] == exceptConvoyKey) continue;          // les achats du connaissement qu'on modifie restent proposés
      final ids = (jsonDecode(o['payload'] as String) as Map)['declaration_ids'];
      if (ids is List) used.addAll(ids.cast<String>());
    }
    return rows.where((r) => !used.contains(r['id']) && (r['local_state'] == 'pending' || serverAvailableIds == null || serverAvailableIds.contains(r['id']))).toList();
  }

  /// Parcelle relevée au GPS : mise en file d'envoi (idempotente), créée côté serveur dès que le réseau revient.
  /// Le serveur recalcule la surface, détecte les doublons et les chevauchements.
  Future<void> queueParcel({required String producerId, required String valueChainId, required String declaredAreaHa, required Map<String, Object> geometry, GeoPoint? center}) async {
    final key = 'parcel-${_uuid.v4()}';
    final payload = {
      'idempotency_key': key, 'producer_id': producerId, 'value_chain_id': valueChainId,
      'declared_area_ha': declaredAreaHa, 'geometry': geometry,
      if (center != null) ...{'latitude': double.parse(center.lat.toStringAsFixed(6)), 'longitude': double.parse(center.lon.toStringAsFixed(6))},
    };
    await db.raw.insert('outbox', {'idempotency_key': key, 'op_type': 'parcel.create', 'payload': jsonEncode(payload), 'entity_id': key, 'created_at': DateTime.now().toIso8601String()});
  }

  /// Nouveau tracé d'une parcelle existante : envoyé à la synchronisation, le serveur recalcule la surface et revérifie les chevauchements.
  /// Le tracé local est remplacé tout de suite ; la prochaine synchronisation le confirme (ou le corrige).
  Future<void> queueParcelUpdate({required String parcelId, required String declaredAreaHa, required Map<String, Object> geometry, GeoPoint? center}) async {
    final key = 'parcel-upd-${_uuid.v4()}';
    final lat = center == null ? null : center.lat.toStringAsFixed(6), lon = center == null ? null : center.lon.toStringAsFixed(6);
    final payload = {'id': parcelId, 'declared_area_ha': declaredAreaHa, 'geometry': geometry, if (center != null) ...{'latitude': double.parse(lat!), 'longitude': double.parse(lon!)}};
    await db.raw.transaction((txn) async {
      await txn.insert('outbox', {'idempotency_key': key, 'op_type': 'parcel.update', 'payload': jsonEncode(payload), 'entity_id': parcelId, 'created_at': DateTime.now().toIso8601String()});
      await txn.update('parcels', {'geometry': jsonEncode(geometry), 'declared_area_ha': declaredAreaHa, 'verification_status': 'declared', if (center != null) ...{'latitude': lat, 'longitude': lon}},
          where: 'id = ?', whereArgs: [parcelId]);
    });
  }

  /// Centre de la parcelle placé à la main par l'utilisateur (il doit rester dans le polygone : le serveur le refuse sinon).
  /// Enregistré tout de suite sur l'appareil, envoyé à la prochaine synchronisation.
  Future<void> queueParcelCenter({required String parcelId, required GeoPoint center}) async {
    final key = 'parcel-upd-${_uuid.v4()}';
    final lat = center.lat.toStringAsFixed(6), lon = center.lon.toStringAsFixed(6);
    final payload = {'id': parcelId, 'latitude': double.parse(lat), 'longitude': double.parse(lon), 'reason': 'Centre placé au téléphone'};
    await db.raw.transaction((txn) async {
      await txn.insert('outbox', {'idempotency_key': key, 'op_type': 'parcel.update', 'payload': jsonEncode(payload), 'entity_id': parcelId, 'created_at': DateTime.now().toIso8601String()});
      await txn.update('parcels', {'latitude': lat, 'longitude': lon}, where: 'id = ?', whereArgs: [parcelId]);
    });
  }

  /// Toutes les parcelles d'un producteur (relevées par le téléphone ou importées côté serveur), rattachées par l'identifiant du producteur — sans plafond de nombre.
  Future<List<Map<String, Object?>>> parcelsOfProducer(String producerId) => db.raw.rawQuery('''
    SELECT c.*, p.internal_code AS producer_code, p.last_name, p.first_names,
           (SELECT count(*) FROM outbox o WHERE o.entity_id = c.id AND o.op_type = 'parcel.update' AND o.status IN ('pending','pending_validation')) AS pending_updates
      FROM parcels c LEFT JOIN producers p ON p.id = c.producer_id WHERE c.producer_id = ? ORDER BY c.code''', [producerId]);

  /// Parcelles connues de l'appareil, avec le producteur et l'envoi en attente éventuel.
  Future<List<Map<String, Object?>>> parcels() => db.raw.rawQuery('''
    SELECT c.*, p.last_name || ' ' || p.first_names AS producer_name, p.internal_code AS producer_code,
           (SELECT count(*) FROM outbox o WHERE o.entity_id = c.id AND o.op_type = 'parcel.update' AND o.status IN ('pending','pending_validation')) AS pending_updates
      FROM parcels c LEFT JOIN producers p ON p.id = c.producer_id ORDER BY c.code LIMIT 500''');

  /// Polygones de tous les producteurs (écran « Polygones ») : les parcelles connues de l'appareil, plus celles qui attendent leur envoi
  /// (importées ou relevées hors connexion). `q` filtre sur le nom, le code du producteur ou celui de la parcelle.
  Future<List<Map<String, Object?>>> polygons({String q = ''}) async {
    final needle = q.trim().toLowerCase();
    final like = '%$needle%';
    final rows = await db.raw.rawQuery('''
      SELECT c.*, p.last_name AS last_name, p.first_names AS first_names, p.last_name || ' ' || p.first_names AS producer_name, p.internal_code AS producer_code, 0 AS pending_create,
             (SELECT count(*) FROM outbox o WHERE o.entity_id = c.id AND o.op_type = 'parcel.update' AND o.status IN ('pending','pending_validation')) AS pending_updates
        FROM parcels c LEFT JOIN producers p ON p.id = c.producer_id
       WHERE ? = '' OR lower(coalesce(p.last_name,'')) LIKE ? OR lower(coalesce(p.first_names,'')) LIKE ?
          OR lower(coalesce(p.internal_code,'')) LIKE ? OR lower(coalesce(c.code,'')) LIKE ?
       ORDER BY p.last_name, p.first_names, c.code''', [needle, like, like, like, like]);
    final out = <Map<String, Object?>>[...rows];
    final producers = {for (final p in await db.raw.query('producers')) p['id'] as String: p};
    for (final o in await db.raw.query('outbox', where: "op_type = 'parcel.create' AND status IN ('pending','pending_validation')", orderBy: 'seq')) {
      final pl = jsonDecode(o['payload'] as String) as Map<String, dynamic>;
      final prod = producers[pl['producer_id']];
      final row = <String, Object?>{
        'id': o['idempotency_key'], 'code': null, 'producer_id': pl['producer_id'], 'value_chain_id': pl['value_chain_id'],
        'declared_area_ha': pl['declared_area_ha'], 'geometry_area_ha': pl['declared_area_ha'], 'geometry': jsonEncode(pl['geometry']),
        'verification_status': 'pending', 'last_name': prod?['last_name'], 'first_names': prod?['first_names'], 'producer_name': prod == null ? null : '${prod['last_name']} ${prod['first_names']}', 'producer_code': prod?['internal_code'],
        'pending_create': 1, 'pending_updates': 0,
      };
      final hay = '${row['last_name'] ?? ''} ${row['first_names'] ?? ''} ${row['producer_code'] ?? ''}'.toLowerCase();
      if (needle.isEmpty || hay.contains(needle)) out.add(row);
    }
    return out;
  }

  /// Tous les producteurs de l'appareil (rattachement des polygones importés).
  Future<List<Map<String, Object?>>> allProducers() => db.raw.query('producers', orderBy: 'last_name, first_names');

  /// Filière d'une parcelle importée : la première filière du producteur, sinon la première filière active.
  Future<String?> defaultChainId(String producerId) async {
    final p = await db.raw.query('producers', where: 'id = ?', whereArgs: [producerId]);
    if (p.isNotEmpty && p.first['value_chain_ids'] is String) {
      try {
        final ids = (jsonDecode(p.first['value_chain_ids'] as String) as List).whereType<String>().toList();
        if (ids.isNotEmpty) return ids.first;
      } catch (_) { /* liste illisible : on prend la première filière active */ }
    }
    final chains = await db.raw.query('value_chains', where: "status = 'active'", limit: 1);
    return chains.isEmpty ? null : chains.first['id'] as String?;
  }

  /// Nouveau producteur enregistré sur le terrain : disponible tout de suite sur le téléphone (relevé de parcelle, formation),
  /// créé côté serveur à la prochaine connexion avec le même identifiant. Le code officiel est attribué par le serveur.
  Future<String> queueProducer({
    required String lastName, required String firstNames, String? gender, String? birthDate, String? idDocType, String? idDocNumber,
    String? phone, String? region, String? department, String? subPrefecture, String? section, String? village, String? internalCode, required bool consent,
  }) async {
    final id = _uuid.v4();
    final key = 'producer-${_uuid.v4()}';
    final payload = <String, Object?>{
      'id': id, 'last_name': lastName, 'first_names': firstNames, 'consent': consent,
      if (gender != null) 'gender': gender, if (birthDate != null) 'birth_date': birthDate,
      if (idDocType != null) 'id_doc_type': idDocType, if (idDocNumber != null) 'id_doc_number': idDocNumber,
      if (phone != null) 'phone': phone, if (region != null) 'region': region, if (internalCode != null) 'internal_code': internalCode, if (department != null) 'department': department, if (subPrefecture != null) 'sub_prefecture': subPrefecture, if (section != null) 'section': section, if (village != null) 'village': village,
    };
    await db.raw.transaction((txn) async {
      await txn.insert('outbox', {'idempotency_key': key, 'op_type': 'producer.create', 'payload': jsonEncode(payload), 'entity_id': id, 'created_at': DateTime.now().toIso8601String()});
      await txn.insert('producers', {'id': id, 'internal_code': internalCode ?? '(en attente)', 'last_name': lastName, 'first_names': firstNames, 'phone': phone, 'section': section, 'village': village, 'status': 'active', 'value_chain_ids': '[]'}, conflictAlgorithm: ConflictAlgorithm.replace);
    });
    return id;
  }

  /// Opération simple conservée sur l'appareil et envoyée à la synchronisation (idempotente).
  Future<void> queueOp(String type, Map<String, Object?> payload, {String? entityId}) async {
    final key = 'op-${_uuid.v4()}';
    await db.raw.insert('outbox', {'idempotency_key': key, 'op_type': type, 'payload': jsonEncode(payload), 'entity_id': entityId ?? key, 'created_at': DateTime.now().toIso8601String()});
  }

  /// Brouillons « non terminés » (tâche, formation, distribution, infrastructure sociale) : gardés sur l'appareil, jamais envoyés ni comptés dans « Éléments à soumettre ».
  Future<List<Map<String, dynamic>>> drafts({String? kind}) async {
    final raw = await db.getKv('drafts');
    if (raw == null) return [];
    try {
      final all = (jsonDecode(raw) as List).map((e) => Map<String, dynamic>.from(e as Map)).toList();
      return kind == null ? all : all.where((d) => d['kind'] == kind).toList();
    } catch (_) { return []; }
  }
  Future<String> saveDraft({String? id, required String kind, required String title, List<String> producerIds = const [], Object? targetId, required Map<String, Object?> state}) async {
    final all = await drafts();
    final did = id ?? 'draft-${_uuid.v4()}';
    all.removeWhere((d) => d['id'] == did);
    all.insert(0, {'id': did, 'kind': kind, 'title': title, 'producer_ids': producerIds, 'target_id': targetId, 'updated_at': DateTime.now().toIso8601String(), 'state': state});
    await db.setKv('drafts', jsonEncode(all));
    return did;
  }
  Future<void> deleteDraft(String? id) async {
    if (id == null) return;
    final all = await drafts();
    all.removeWhere((d) => d['id'] == id);
    await db.setKv('drafts', jsonEncode(all));
  }

  /// Copies des tâches et des éléments ajoutés aux profils, mises à jour à chaque synchronisation.
  Future<List<dynamic>> _cache(String k) async {
    final raw = await db.getKv(k);
    if (raw == null) return [];
    try { return jsonDecode(raw) as List<dynamic>; } catch (_) { return []; }
  }
  Future<List<dynamic>> cachedAssignments() => _cache('assignments_cache');
  Future<void> _patch(String k, String idField, Object id, Map<String, Object?> changes) async {
    final rows = await _cache(k);
    for (final r in rows) { if (r is Map && r[idField] == id) r.addAll(changes); }
    await db.setKv(k, jsonEncode(rows));
  }
  Future<void> patchCachedAssignment(Object targetId, Map<String, Object?> changes) => _patch('assignments_cache', 'target_id', targetId, changes);

  /// Infrastructure sociale, formation ou distribution enregistrée sur le terrain (envoi idempotent). Renvoie l'identifiant du dossier.
  Future<String> queueFieldRecord({required String kind, required String title, double? latitude, double? longitude, required Map<String, Object?> data}) async {
    final id = _uuid.v4();
    final key = 'field-${_uuid.v4()}';
    final payload = {'id': id, 'idempotency_key': key, 'kind': kind, 'title': title, if (latitude != null) 'latitude': latitude, if (longitude != null) 'longitude': longitude, 'data': data};
    await db.raw.insert('outbox', {'idempotency_key': key, 'op_type': 'field_record.create', 'payload': jsonEncode(payload), 'entity_id': id, 'created_at': DateTime.now().toIso8601String()});
    return id;
  }

  /// Noms des producteurs visés par des opérations (pour nommer chaque élément à envoyer).
  Future<Map<String, String>> producerNames(List<Map<String, Object?>> ops) async {
    final ids = <String>{};
    for (final o in ops) {
      try { final p = jsonDecode(o['payload'] as String); if (p is Map && p['producer_id'] is String) ids.add(p['producer_id'] as String); } catch (_) {}
    }
    if (ids.isEmpty) return {};
    final rows = await db.raw.query('producers', columns: ['id', 'last_name', 'first_names'], where: 'id IN (${List.filled(ids.length, '?').join(',')})', whereArgs: ids.toList());
    return {for (final r in rows) r['id'] as String: '${r['last_name'] ?? ''} ${r['first_names'] ?? ''}'.trim().toUpperCase()};
  }

  /// Libellé d'une opération en attente : ce qu'elle est et à quoi elle se rapporte (producteur, connaissement, titre…).
  static ({String label, String detail}) opLabel(String t, Map<String, dynamic> p, [Map<String, String> producers = const {}]) {
    final who = producers['${p['producer_id']}'] ?? '';
    String label, detail = '';
    switch (t) {
      case 'producer.create': label = 'Nouveau producteur'; detail = '${p['last_name'] ?? ''} ${p['first_names'] ?? ''}'.trim().toUpperCase(); break;
      case 'field_record.create':
        label = const {'social_infrastructure': 'Infrastructure sociale', 'training': 'Formation', 'distribution': 'Distribution'}[p['kind']] ?? 'Enregistrement';
        detail = '${p['title'] ?? ''}'; break;
      case 'parcel.create': label = 'Parcelle relevée'; detail = [who, if (p['declared_area_ha'] != null) '${p['declared_area_ha']} ha'].where((x) => x.isNotEmpty).join(' · '); break;
      case 'parcel.update': label = 'Nouveau tracé de parcelle'; detail = who; break;
      case 'purchase_declaration.create': label = 'Achat'; detail = [who, '${fmtQty(p['quantity'])} ${p['unit'] ?? ''}'.trim()].where((x) => x.isNotEmpty).join(' · '); break;
      case 'purchase_declaration.submit': label = 'Achat à soumettre'; break;
      case 'convoy.create': label = 'Connaissement'; detail = '${p['convoy_no'] ?? ''}'; break;
      case 'producer_assignment.done': label = 'Élément du profil marqué fait'; break;
      case 'questionnaire.answer': label = 'Questionnaire rempli'; detail = who; break;
      case 'training_result.create': label = 'Résultats de formation'; detail = '${p['village'] ?? ''}'; break;
      default: label = t;
    }
    return (label: label, detail: detail);
  }

  /// Éléments conservés sur l'appareil et pas encore confirmés par le serveur (opérations puis photos), du plus récent au plus ancien.
  Future<List<({String label, String detail, String state, String? error, String? entity})>> pendingItems() async {
    final ops = await db.raw.query('outbox', where: "status IN ('pending','pending_validation','to_correct','rejected','conflict','to_verify')", orderBy: 'seq DESC', limit: 100);
    final out = <({String label, String detail, String state, String? error, String? entity})>[];
    final names = await producerNames(ops);
    for (final o in ops) {
      Map<String, dynamic> p = {};
      try { p = jsonDecode(o['payload'] as String) as Map<String, dynamic>; } catch (_) { /* illisible : libellé générique */ }
      final d = opLabel(o['op_type'] as String, p, names);
      final label = d.label, detail = d.detail;
      out.add((label: label, detail: detail, state: o['status'] as String, error: o['error'] as String?, entity: o['entity_id'] as String?));
    }
    final photos = await db.raw.query('pending_uploads', where: "status IN ('pending','error')", orderBy: 'created_at DESC', limit: 50);
    for (final f in photos) {
      out.add((label: 'Photo', detail: '${f['kind'] ?? ''}', state: f['status'] == 'error' ? 'rejected' : 'pending', error: f['error'] as String?, entity: f['declaration_id'] as String?));
    }
    return out;
  }

  /// Dossiers de ce type encore conservés sur l'appareil (avant confirmation du serveur).
  Future<List<Map<String, dynamic>>> localFieldRecords(String kind) async {
    final ops = await db.raw.query('outbox', where: "op_type = 'field_record.create' AND status IN ('pending','pending_validation','to_correct','rejected','conflict')", orderBy: 'seq DESC');
    final out = <Map<String, dynamic>>[];
    for (final o in ops) {
      try { final p = jsonDecode(o['payload'] as String) as Map<String, dynamic>; if (p['kind'] == kind) out.add({...p, 'local_status': o['status']}); } catch (_) {}
    }
    return out;
  }

  Future<List<Map<String, Object?>>> declarations() => db.raw.rawQuery('''
    SELECT d.*, p.last_name || ' ' || p.first_names AS producer_name, p.internal_code AS producer_code
      FROM declarations d LEFT JOIN producers p ON p.id = d.producer_id
     ORDER BY d.created_at DESC LIMIT 300''');

  /// Une déclaration refusée ou à corriger peut être abandonnée localement (jamais celle déjà confirmée).
  Future<void> discardFailed(String id) async {
    await db.raw.transaction((txn) async {
      final d = await txn.query('declarations', where: "id = ? AND local_state = 'error'", whereArgs: [id]);
      if (d.isEmpty) return;
      await txn.delete('outbox', where: "entity_id = ? AND status IN ('to_correct','rejected','conflict','pending')", whereArgs: [id]);
      await txn.delete('declarations', where: 'id = ?', whereArgs: [id]);
    });
  }

  /// Chaque compte a sa propre base sur le téléphone : ses producteurs, son curseur de synchronisation et ses saisies non envoyées.
  /// Changer de compte ouvre l'autre base, sans rien effacer ni retélécharger : la synchronisation ne compare et ne transfère que
  /// ce qui diffère entre ce téléphone et le serveur. Les saisies d'un compte ne partent jamais sous le nom d'un autre.
  Future<void> switchUser(String email, SessionStore store) async {
    final me = email.trim().toLowerCase();
    if (me.isEmpty) return;
    final map = await store.dbMap();
    if (map.isEmpty) {
      // Première utilisation de cette version : la base existante appartient au dernier compte qui l'a utilisée (sinon à celui-ci).
      final owner = (await db.getKv('device_user')) ?? me;
      map[owner] = db.file;
    }
    final file = map.putIfAbsent(me, () => 'agritrace_${map.length}.db');
    await store.setDbMap(map);
    await db.useFile(file);
    await store.setCurrentDbFile(file);
    await db.setKv('device_user', me);
  }

  /// Anciennes versions : des achats d'un autre compte, refusés ici faute de droit, restaient dans « Éléments à soumettre ».
  /// On les met de côté (propriétaire inconnu) ; ils sont repris par le premier compte qui a le droit de les envoyer.
  Future<void> parkPermissionFailures() async {
    final bad = await db.raw.query('outbox', where: "status IN ('to_correct','rejected') AND error LIKE 'Permission manquante%' AND op_type LIKE 'purchase_declaration.%'");
    if (bad.isEmpty) return;
    await db.raw.transaction((txn) async {
      for (final r in bad) {
        await txn.insert('outbox_parked', {for (final k in ['idempotency_key', 'op_type', 'payload', 'entity_id', 'status', 'error', 'attempts', 'created_at', 'updated_at']) k: r[k], 'owner': '?'}, conflictAlgorithm: ConflictAlgorithm.replace);
        await txn.delete('outbox', where: 'idempotency_key = ?', whereArgs: [r['idempotency_key']]);
        final id = r['entity_id'];
        if (id != null) {
          final d = await txn.query('declarations', where: 'id = ?', whereArgs: [id]);
          if (d.isNotEmpty) {
            await txn.insert('declarations_parked', {'owner': '?', 'id': id, 'data': jsonEncode(d.first)}, conflictAlgorithm: ConflictAlgorithm.replace);
            await txn.delete('declarations', where: 'id = ?', whereArgs: [id]);
          }
        }
      }
    });
  }

  /// Reprend les achats mis de côté (propriétaire inconnu) quand le compte connecté a le droit de les envoyer.
  Future<void> claimOrphans(List<String> perms) async {
    if (!perms.contains('declarations:create')) return;
    final rows = await db.raw.query('outbox_parked', where: "owner = '?'");
    if (rows.isEmpty) return;
    await db.raw.transaction((txn) async {
      for (final r in rows) {
        final m = {for (final k in ['idempotency_key', 'op_type', 'payload', 'entity_id', 'created_at']) k: r[k], 'status': 'pending', 'error': null, 'attempts': 0};
        await txn.insert('outbox', m, conflictAlgorithm: ConflictAlgorithm.replace);
      }
      for (final r in await txn.query('declarations_parked', where: "owner = '?'")) {
        final d = Map<String, Object?>.from(jsonDecode(r['data'] as String) as Map)..['local_state'] = 'pending'..['local_error'] = null;
        await txn.insert('declarations', d, conflictAlgorithm: ConflictAlgorithm.replace);
      }
      await txn.delete('outbox_parked', where: "owner = '?'");
      await txn.delete('declarations_parked', where: "owner = '?'");
    });
  }

  /// Changement d'organisation : refusé s'il reste des opérations non envoyées, sinon on repart d'une base propre.
  Future<bool> switchOrganization(String orgId) async {
    final current = await db.getKv('org_id');
    if (current == orgId) return true;
    if (current != null && await db.pendingCount() > 0) return false;
    await db.raw.transaction((txn) async {
      for (final t in ['value_chains', 'campaigns', 'unit_conversions', 'price_versions', 'producers', 'my_assignments', 'declarations', 'outbox', 'parcels', 'pending_uploads']) {
        await txn.delete(t);
      }
      await txn.delete('kv', where: "k IN ('cursor','permissions','my_collector_id','me_name','org_name') OR k LIKE 'cache:%'");
      await txn.insert('kv', {'k': 'org_id', 'v': orgId}, conflictAlgorithm: ConflictAlgorithm.replace);
    });
    return true;
  }

  /// Accès révoqué par le serveur (compte suspendu) : on efface tout ce qui vient du serveur (producteurs, parcelles, prix,
  /// déclarations déjà envoyées, droits). Seules les saisies jamais envoyées restent, dans la base chiffrée, pour ne pas
  /// perdre le travail du délégué : elles partiront si le compte est réactivé.
  Future<void> purgeAfterRevocation() async {
    await db.raw.transaction((txn) async {
      for (final t in ['value_chains', 'campaigns', 'unit_conversions', 'price_versions', 'producers', 'my_assignments', 'parcels']) {
        await txn.delete(t);
      }
      await txn.delete('declarations', where: "local_state NOT IN ('local_only','pending','pending_validation','error')");
      await txn.delete('outbox', where: "status NOT IN ('pending','pending_validation')");
      await txn.delete('pending_uploads', where: "status != 'pending'");
      await txn.delete('kv', where: "k IN ('cursor','permissions','my_collector_id','me_name','org_name') OR k LIKE 'cache:%'");
      await txn.insert('kv', {'k': 'revoked', 'v': '1'}, conflictAlgorithm: ConflictAlgorithm.replace);
    });
  }
}
