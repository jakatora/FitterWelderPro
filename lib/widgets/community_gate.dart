import 'package:flutter/material.dart';

import '../screens/consent_screen.dart';
import '../screens/account_screen.dart';
import '../services/legal_consent.dart';
import '../services/account_service.dart';
import '../services/user_profile.dart';

/// Existing local profiles retain their access; new members use their account.
bool get hasCommunityAccess =>
    (AccountService.instance.account != null || UserProfileService.instance.hasProfile) &&
    LegalConsent.instance.isAccepted;

Future<bool> ensureCommunityAccess(BuildContext context) async {
  final account = AccountService.instance;
  final profile = await UserProfileService.instance.get();
  if (account.account == null && profile == null) {
    try {
      await account.load();
    } catch (_) {
      // The account screen can retry authentication after a storage failure.
    }
  }
  await LegalConsent.instance.load();
  if (hasCommunityAccess) return true;
  if (!context.mounted) return false;
  final navigator = Navigator.of(context, rootNavigator: true);
  if (account.account == null && profile == null) {
    final signedIn = await navigator.push<bool>(MaterialPageRoute(
      builder: (routeContext) => AccountScreen(
        onAuthenticated: () => Navigator.of(routeContext).pop(true),
      ),
    ));
    if (signedIn != true || account.account == null) return false;
  }
  if (hasCommunityAccess) return true;
  if (!navigator.mounted) return false;
  final revision = account.sessionRevision;
  final accepted = await navigator.push<bool>(MaterialPageRoute(
    builder: (routeContext) => ConsentScreen(
      onAccepted: () => Navigator.of(routeContext).pop(true),
    ),
  ));
  return accepted == true && account.sessionRevision == revision && hasCommunityAccess;
}
