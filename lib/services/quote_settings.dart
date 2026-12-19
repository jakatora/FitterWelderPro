/// „Moje stawki" i dane firmy do ofert — SharedPreferences
/// (`quote_settings_v1`).
///
/// Ustawienia są SZABLONEM nowej wyceny: przy tworzeniu wyceny stawki i ceny
/// kopiują się do niej (weld_quote.dart) i od tej chwili żyją w wycenie.
/// Zmiana tutaj nie przelicza ofert już wysłanych.
///
/// Uwaga: SharedPreferences nie wchodzą do kopii zapasowej (data_backup.dart),
/// ale same wyceny — z kopią stawek — wchodzą.
library;

import 'dart:convert';

import 'owned_prefs.dart';

import '../domain/quotes/hourly_rate.dart';
import '../domain/quotes/quote_process.dart';
import '../domain/quotes/weld_quote.dart';
import '../domain/quotes/quote_validity.dart';

/// Dane kalkulatora „Ile muszę brać za godzinę?" (`hourly_rate_v1`).
class HourlyRateStore {
  static const String key = 'hourly_rate_v1';

  const HourlyRateStore();

  // A missing record starts the calculator with example values. A damaged
  // record must never look like the user's saved minimum in Piecework.
  static HourlyRateInput _decode(Object raw) {
    if (raw is! String) throw const FormatException('Invalid hourly rate');
    final decoded = jsonDecode(raw);
    bool numeric(Object? value) => value is num && value.isFinite;
    if (decoded is! Map ||
        !const ['net', 'taxPct', 'days', 'hours', 'util', 'off', 'reserve']
            .every((field) => numeric(decoded[field])) ||
        !TaxBase.values.any((base) => base.code == decoded['tax'])) {
      throw const FormatException('Invalid hourly inputs');
    }
    final costs = decoded['costs'];
    if (costs is! List ||
        costs.length != kDefaultFixedCosts.length ||
        !costs.every(numeric)) {
      throw const FormatException('Invalid hourly costs');
    }
    final input = HourlyRateInput.fromJson(decoded);
    if (computeHourlyRate(input).problem != null) {
      throw const FormatException('Hourly rate cannot be calculated');
    }
    return input;
  }

  Future<HourlyRateInput?> loadSaved() async {
    final prefs = await OwnedPrefs.instance();
    await prefs.reload();
    prefs.owner.requireCurrent();
    final raw = prefs.get(key);
    return raw == null ? null : _decode(raw);
  }

  Future<HourlyRateInput> load() async =>
      await loadSaved() ?? const HourlyRateInput();

  Future<void> save(HourlyRateInput i) async {
    if (i.costs.length != kDefaultFixedCosts.length ||
        computeHourlyRate(i).problem != null) {
      throw const FormatException('Invalid hourly rate');
    }
    final prefs = await OwnedPrefs.instance();
    await prefs.reload();
    prefs.owner.requireCurrent();
    final raw = prefs.get(key);
    if (raw != null) {
      try {
        _decode(raw);
      } on FormatException {
        await _preserve(prefs, raw);
      }
    }
    final encoded = jsonEncode(i.toJson());
    if (!await prefs.setString(key, encoded)) {
      throw StateError('Preferences write failed');
    }
    await prefs.reload();
    prefs.owner.requireCurrent();
    if (prefs.get(key) != encoded) throw StateError('Hourly rate not saved');
  }

  static Future<void> _preserve(OwnedPrefs prefs, Object raw) async {
    final text = raw is String ? raw : raw.toString();
    for (final name in const ['${key}_corrupt', '${key}_corrupt_2']) {
      final current = prefs.get(name);
      if (current == text) return;
      if (current != null) continue;
      if (!await prefs.setString(name, text)) throw StateError('Backup failed');
      await prefs.reload();
      prefs.owner.requireCurrent();
      if (prefs.get(name) != text) throw StateError('Backup not saved');
      return;
    }
    throw StateError('No free hourly backup slot');
  }
}

/// Dane wystawcy oferty (nagłówek PDF).
class QuoteCompany {
  final String name;
  final String taxId;
  final String address;
  final String phone;
  final String email;

  /// Osoba wystawiająca / kontakt.
  final String person;

  const QuoteCompany({
    this.name = '',
    this.taxId = '',
    this.address = '',
    this.phone = '',
    this.email = '',
    this.person = '',
  });

  bool get isEmpty => [name, taxId, address, phone, email, person]
      .every((s) => s.trim().isEmpty);

  QuoteCompany copyWith({
    String? name,
    String? taxId,
    String? address,
    String? phone,
    String? email,
    String? person,
  }) =>
      QuoteCompany(
        name: name ?? this.name,
        taxId: taxId ?? this.taxId,
        address: address ?? this.address,
        phone: phone ?? this.phone,
        email: email ?? this.email,
        person: person ?? this.person,
      );

  Map<String, Object?> toJson() => {
        'name': name,
        'nip': taxId,
        'addr': address,
        'phone': phone,
        'email': email,
        'person': person,
      };

  static QuoteCompany fromJson(Object? raw) {
    if (raw is! Map) return const QuoteCompany();
    String s(String k) => raw[k] is String ? raw[k] as String : '';
    return QuoteCompany(
      name: s('name'),
      taxId: s('nip'),
      address: s('addr'),
      phone: s('phone'),
      email: s('email'),
      person: s('person'),
    );
  }
}

class QuoteSettings {
  /// Stawki bazowe (robocizna, gazy, energia, narzut, zysk, VAT, NDT).
  /// Ceny spoiw są osobno, per materiał — [fillerPrices].
  final QuoteRates baseRates;

  /// Zapamiętane ceny spoiw per materiał (nadpisują [kDefaultFillerPrices]).
  final Map<QuoteMaterial, Map<QuoteProcess, double>> fillerPrices;

  final QuoteCompany company;
  final QuoteMaterial material;
  final WeldScheme scheme;
  final QuoteSite site;
  final int validityDays;

  /// Warunki na ofercie (płatność, termin realizacji, co nie wchodzi).
  final String terms;

  const QuoteSettings({
    this.baseRates = const QuoteRates(),
    this.fillerPrices = const {},
    this.company = const QuoteCompany(),
    this.material = QuoteMaterial.carbon,
    this.scheme =
        const WeldScheme(root: QuoteProcess.tig, fill: QuoteProcess.mma),
    this.site = QuoteSite.shop,
    this.validityDays = 30,
    this.terms = '',
  });

  /// Stawki dla nowej wyceny z danego materiału.
  QuoteRates ratesFor(QuoteMaterial m) => QuoteRates.defaultsFor(m,
      base: baseRates, savedFillerPrices: fillerPrices[m]);

  QuoteSettings copyWith({
    QuoteRates? baseRates,
    Map<QuoteMaterial, Map<QuoteProcess, double>>? fillerPrices,
    QuoteCompany? company,
    QuoteMaterial? material,
    WeldScheme? scheme,
    QuoteSite? site,
    int? validityDays,
    String? terms,
  }) =>
      QuoteSettings(
        baseRates: baseRates ?? this.baseRates,
        fillerPrices: fillerPrices ?? this.fillerPrices,
        company: company ?? this.company,
        material: material ?? this.material,
        scheme: scheme ?? this.scheme,
        site: site ?? this.site,
        validityDays: validityDays ?? this.validityDays,
        terms: terms ?? this.terms,
      );

  /// Zapamiętuje ceny spoiw [prices] dla materiału [m].
  QuoteSettings withFillerPrices(
          QuoteMaterial m, Map<QuoteProcess, double> prices) =>
      copyWith(fillerPrices: {...fillerPrices, m: Map.of(prices)});

  Map<String, Object?> toJson() => {
        'rates': baseRates.copyWith(fillerPrices: const {}).toJson(),
        'filler': {
          for (final e in fillerPrices.entries)
            e.key.code: {for (final p in e.value.entries) p.key.code: p.value},
        },
        'company': company.toJson(),
        'material': material.code,
        'scheme': scheme.code,
        'site': site.code,
        'validity': validityDays,
        'terms': terms,
      };

  static QuoteSettings fromJson(Object? raw) {
    if (raw is! Map) return const QuoteSettings();
    final filler = <QuoteMaterial, Map<QuoteProcess, double>>{};
    final fr = raw['filler'];
    if (fr is Map) {
      for (final e in fr.entries) {
        final m =
            QuoteMaterial.values.where((x) => x.code == e.key).firstOrNull;
        if (m == null || e.value is! Map) continue;
        final prices = <QuoteProcess, double>{};
        for (final p in (e.value as Map).entries) {
          final proc = QuoteProcess.fromCode(_s(p.key));
          if (proc != null && p.value is num && (p.value as num).isFinite) {
            prices[proc] = (p.value as num).toDouble();
          }
        }
        filler[m] = prices;
      }
    }
    return QuoteSettings(
      baseRates: QuoteRates.fromJson(raw['rates']),
      fillerPrices: filler,
      company: QuoteCompany.fromJson(raw['company']),
      material: QuoteMaterial.fromCode(_s(raw['material'])),
      scheme: WeldScheme.fromCode(_s(raw['scheme'])) ??
          const WeldScheme(root: QuoteProcess.tig, fill: QuoteProcess.mma),
      site: QuoteSite.fromCode(_s(raw['site'])),
      validityDays: raw['validity'] is num && (raw['validity'] as num).isFinite
          ? (raw['validity'] as num).toInt()
          : 30,
      terms: raw['terms'] is String ? raw['terms'] as String : '',
    );
  }
}

String? _s(Object? v) => v is String ? v : null;

class QuoteSettingsStore {
  static const String key = 'quote_settings_v1';

  const QuoteSettingsStore();

  Future<QuoteSettings> load() async {
    final prefs = await OwnedPrefs.instance();
    final raw = prefs.getString(key);
    if (raw == null || raw.isEmpty) return const QuoteSettings();
    try {
      return QuoteSettings.fromJson(jsonDecode(raw));
    } catch (_) {
      // Obcięty JSON, zły typ albo 1e400 (Infinity) nie mogą wywalić
      // ekranu stawek — nowa wycena startuje z wartości domyślnych.
      return const QuoteSettings();
    }
  }

  /// Assistant previews must not silently replace damaged saved prices with
  /// defaults. Missing fields from older templates keep the native defaults.
  Future<({QuoteSettings settings, bool saved})> loadForAssistant() async {
    final prefs = await OwnedPrefs.instance();
    final raw = prefs.get(key);
    if (raw == null || raw == '') {
      return (settings: const QuoteSettings(), saved: false);
    }
    if (raw is! String) throw const FormatException('Invalid quote template');
    final decoded = jsonDecode(raw);
    if (decoded is! Map) throw const FormatException('Invalid quote template');
    final settings = QuoteSettings.fromJson(decoded);
    bool preserved(Object? original, Object? parsed) {
      if (original is Map && parsed is Map) {
        return original.entries.every((e) =>
            parsed.containsKey(e.key) && preserved(e.value, parsed[e.key]));
      }
      if (original is List && parsed is List) {
        return original.length == parsed.length &&
            original.indexed.every((e) => preserved(e.$2, parsed[e.$1]));
      }
      if (original is num && (!original.isFinite || original < 0)) return false;
      return original == parsed;
    }

    if (!preserved(decoded, settings.toJson()) ||
        quoteExpiryDate(DateTime.now(), settings.validityDays) == null ||
        settings.baseRates.profiles.values.any((p) => !p.isValid)) {
      throw const FormatException('Lossy quote template');
    }
    return (settings: settings, saved: true);
  }

  Future<void> save(QuoteSettings s) async {
    if (quoteExpiryDate(DateTime.now(), s.validityDays) == null) {
      throw const FormatException('Invalid quote validity');
    }
    final prefs = await OwnedPrefs.instance();
    if (!await prefs.setString(key, jsonEncode(s.toJson()))) {
      throw StateError('Preferences write failed');
    }
  }
}
