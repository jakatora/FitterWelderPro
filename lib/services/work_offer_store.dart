import 'dart:convert';
import 'dart:io';
import 'package:share_plus/share_plus.dart';
import '../database/local_record_owner.dart';
import '../domain/work_offers.dart';
import 'owned_prefs.dart';
import 'share_workshop_file.dart';

class OfferChanged implements Exception {}

/// One explicit comparison per owner. A second editor must reload before
/// overwriting a comparison that changed while the first one was open.
class OfferStore {
  static const key = 'work_offers_v1';
  final OwnedPrefs prefs;
  Object? _original;
  OfferStore(this.prefs);
  static Future<void>? _tail;
  static Future<T> _queue<T>(Future<T> Function() task) {
    final result = (_tail ?? Future<void>.value()).then((_) => task());
    late final Future<void> current;
    void release() {
      if (identical(current, _tail)) _tail = null;
    }

    current =
        result.then<void>((_) => release(), onError: (Object _) => release());
    _tail = current;
    return result;
  }

  /// Profile erasure also removes malformed comparisons. Serialize with saves.
  static Future<void> clear(LocalRecordOwner owner) => _queue(() async {
        owner.requireCurrent();
        final scoped = await OwnedPrefs.instance(() async => owner);
        await scoped.reload();
        owner.requireCurrent();
        if (!scoped.containsKey(key)) return;
        if (!await scoped.remove(key)) {
          throw StateError('Could not clear comparison');
        }
        await scoped.reload();
        owner.requireCurrent();
        if (scoped.containsKey(key)) {
          throw StateError('Comparison still present');
        }
      });

  Future<OfferPair?> load() => _queue(() async {
        await prefs.reload();
        prefs.owner.requireCurrent();
        final value = _original = prefs.get(key);
        if (value == null) return null;
        try {
          return OfferPair.decode(value as String);
        } catch (_) {
          throw const FormatException('Damaged comparison');
        }
      });
  Future<void> write(OfferPair? pair) => _queue(() async {
        final encoded = pair?.encode();
        await prefs.reload();
        prefs.owner.requireCurrent();
        final current = prefs.get(key);
        if (current != _original && current != encoded) throw OfferChanged();
        if (current != null && encoded != null) {
          // A damaged record can only be removed explicitly.
          if (current is! String) {
            throw const FormatException('Damaged comparison');
          }
          OfferPair.decode(current);
        }
        final ok = encoded == null
            ? await prefs.remove(key)
            : await prefs.setString(key, encoded);
        await prefs.reload();
        prefs.owner.requireCurrent();
        if (!ok || prefs.get(key) != encoded) throw StateError('Save failed');
        _original = encoded;
      });
}

typedef OfferDelivery = Future<ShareResult> Function(
    String contents, bool Function() current);
Future<ShareResult> deliverOfferCsv(
    String contents, bool Function() current) async {
  const cancelled = ShareResult('', ShareResultStatus.dismissed);
  if (!current()) return cancelled;
  final dir = await createWorkshopShareDirectory('offers_');
  final file = File('${dir.path}${Platform.pathSeparator}FWP-offers.csv');
  var keep = false;
  try {
    if (!current()) return cancelled;
    await file.writeAsBytes(utf8.encode(contents), flush: true);
    if (!current()) return cancelled;
    final result = await shareWorkshopFile(
        XFile(file.path, mimeType: 'text/csv'),
        subject: 'Fitter Welder Pro',
        canDeliver: current);
    keep = result.status != ShareResultStatus.dismissed;
    return result;
  } finally {
    if (!keep) {
      if (await file.exists()) await file.delete();
      await dir.delete();
    }
  }
}
