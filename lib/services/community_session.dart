import 'account_service.dart';

Future<Map<String, dynamic>> withCommunitySession(
    Future<Map<String, dynamic>> Function(Map<String, String>) request) async {
  final account = AccountService.instance;
  final revision = account.sessionRevision;
  final headers = await account.headers();
  void check() {
    if (account.account == null || account.sessionRevision != revision) {
      throw StateError('Account changed');
    }
  }

  check();
  final result = await request(headers);
  check();
  return result;
}
