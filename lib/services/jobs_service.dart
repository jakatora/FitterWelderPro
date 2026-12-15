import '../database/local_record_owner.dart';
import '../config/backend_config.dart';
import '../config/feature_flags.dart';
import '../models/job_listing.dart';
import 'api_client.dart';
import 'premium_service.dart';

// Backend-backed job listings (49 PLN per posting via Stripe one-time).
// Flow per posting:
//   1. createCheckout(draft) → returns { listing_id, checkout_url }
//   2. Client launches checkout_url in external browser
//   3. After Stripe success, client polls listMine() until the new id appears
//      with isPaid = true (set by webhook)
//   4. Listing is then visible in listPublic() for everyone

class JobsService {
  JobsService._();
  static final JobsService instance = JobsService._();

  static final _reader = JobReader(
      ApiClient.instance.getJson, PremiumService.instance.authHeaders);

  Future<List<JobListing>> listPublic(
      {String? locationLike, int limit = 100}) async {
    if (!kJobsEnabled || !BackendConfig.stripeBackendLive) return const [];
    return _reader.listPublic(locationLike: locationLike, limit: limit);
  }

  Future<List<JobStatus>> listMine() async {
    if (!kJobsEnabled || !BackendConfig.stripeBackendLive) return const [];
    return _reader.listMine();
  }

  /// Create a DRAFT listing + Stripe Checkout session. Returns the URL the
  /// client should open. The listing won't be public until the user pays
  /// and the webhook fires.
  Future<({String listingId, String checkoutUrl, String sessionId})>
      createCheckout({
    required String title,
    required String company,
    required String location,
    String? rate,
    required String description,
    String requirementsCsv = '',
    String? contactEmail,
    String? contactPhone,
  }) async {
    if (!kJobsEnabled || !BackendConfig.stripeBackendLive) {
      throw StateError('Job publishing is disabled');
    }
    final headers = await PremiumService.instance.authHeaders();
    final deviceId = headers[kDeviceIdHeader]!;
    final body = <String, dynamic>{
      'device_id': deviceId,
      'title': title,
      'company': company,
      'location': location,
      'description': description,
      if (rate != null && rate.isNotEmpty) 'rate': rate,
      if (requirementsCsv.isNotEmpty) 'requirements_csv': requirementsCsv,
      if (contactEmail != null && contactEmail.isNotEmpty)
        'contact_email': contactEmail,
      if (contactPhone != null && contactPhone.isNotEmpty)
        'contact_phone': contactPhone,
    };
    final j = await ApiClient.instance.postJson(
      '${BackendConfig.jobsList}/checkout',
      body: body,
      headers: headers,
    );
    return (
      listingId: j['listing_id'] as String,
      checkoutUrl: j['checkout_url'] as String,
      sessionId: j['session_id'] as String,
    );
  }
}

/// Read-only transport, independent of publishing. Never keep a second copy
/// of draft text or contact details on a shared installation.
class JobReader {
  final Future<Map<String, dynamic>> Function(String path,
      {Map<String, String>? query, Map<String, String>? headers}) _get;
  final Future<Map<String, String>> Function() _auth;

  JobReader(this._get, this._auth);

  List<Map<String, dynamic>> _rows(Map<String, dynamic> body) {
    final rows = body['listings'];
    if (rows is! List || rows.any((row) => row is! Map<String, dynamic>)) {
      throw const FormatException('Invalid job list');
    }
    return rows.cast<Map<String, dynamic>>();
  }

  Future<List<JobListing>> listPublic(
      {String? locationLike, int limit = 100}) async {
    final location = locationLike?.trim() ?? '';
    if (location.length > 120 || location.contains('\u0000')) {
      throw const FormatException('Invalid location');
    }
    final rows = _rows(await _get(BackendConfig.jobsList, query: {
      'limit': '${limit.clamp(1, 100)}',
      if (location.isNotEmpty) 'location': location,
    }));
    final now = DateTime.now().millisecondsSinceEpoch;
    final result = <JobListing>[];
    for (final row in rows) {
      final status = _status(row);
      if (!status.isPaid || (status.expiresAt ?? 0) <= now) continue;
      final created = _timestamp(row['created_at']);
      if (created == null || created <= 0) {
        throw const FormatException('Invalid listing date');
      }
      String field(String key, {bool optional = false}) {
        final value = row[key];
        if (value == null && optional) return '';
        if (value is! String || (!optional && value.trim().isEmpty)) {
          throw const FormatException('Invalid listing');
        }
        return value.trim();
      }

      result.add(JobListing(
        id: status.id,
        createdAt: created,
        expiresAt: status.expiresAt,
        isPaid: true,
        title: field('title'),
        company: field('company'),
        location: field('location'),
        description: field('description'),
        requirementsCsv: field('requirements_csv', optional: true),
        rate: row['rate'] == null ? null : field('rate', optional: true),
        contactEmail: row['contact_email'] == null
            ? null
            : field('contact_email', optional: true),
        contactPhone: row['contact_phone'] == null
            ? null
            : field('contact_phone', optional: true),
      ));
    }
    return result;
  }

  Future<List<JobStatus>> listMine() async {
    final owner = await LocalRecordOwner.capture();
    final headers = await _auth();
    owner.requireCurrent();
    if ((headers[kDeviceIdHeader]?.isEmpty ?? true) ||
        (headers[kInstallSecretHeader]?.isEmpty ?? true)) {
      throw StateError('Missing installation identity');
    }
    final data = await _get('${BackendConfig.jobsList}/mine', headers: headers);
    owner.requireCurrent();
    return _rows(data).map(_status).toList();
  }

  int? _timestamp(Object? value) {
    if (value is int && value > 0 && value <= 8640000000000000) return value;
    if (value is! String) return null;
    final parsed = DateTime.tryParse(value);
    if (parsed == null || !parsed.isUtc) return null;
    return parsed.millisecondsSinceEpoch;
  }

  JobStatus _status(Map<String, dynamic> row) {
    final id = row['id'];
    if (id is! String || id.trim().isEmpty) {
      throw const FormatException('Invalid listing ID');
    }
    final paid = row['is_paid'];
    return (
      id: id,
      isPaid: paid == 1 || paid == true,
      expiresAt: _timestamp(row['expires_at'])
    );
  }
}

typedef JobStatus = ({String id, bool isPaid, int? expiresAt});
