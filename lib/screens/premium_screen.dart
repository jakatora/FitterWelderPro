// ignore_for_file: prefer_const_constructors

import '../widgets/workshop_app_bar.dart';
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';

import '../widgets/workspace_body.dart';
import '../config/backend_config.dart';
import '../config/feature_flags.dart';
import '../i18n/app_language.dart';
import '../services/premium_service.dart';

// Persisted across cold starts so that if the user kills the app after being
// bounced to Stripe Checkout (slow network, accidental swipe), the next launch
// of this screen still runs the post-checkout verification poll instead of
// silently dropping it on the floor.
const String _kPendingCheckoutKey = 'fitter_premium_pending_checkout';
const String _kPendingCheckoutSetAtKey = 'fitter_premium_pending_checkout_at';
// If a pending-checkout flag is older than this we silently drop it and
// don't re-run verification on screen reopen — covers the "user opened
// Stripe a week ago, never paid, now opens Premium screen again" path
// that was leaving the app stuck in "Weryfikuję płatność…" forever.
const Duration _kPendingCheckoutMaxAge = Duration(minutes: 30);

const _kGreen = Color(0xFF2ECC71);

class PremiumScreen extends StatefulWidget {
  const PremiumScreen({super.key});

  @override
  State<PremiumScreen> createState() => _PremiumScreenState();
}

class _PremiumScreenState extends State<PremiumScreen> with WidgetsBindingObserver {
  // True while we're waiting on the user to come back from Stripe Checkout.
  // When that happens AppLifecycleState.resumed fires; we re-poll status.
  bool _awaitingReturn = false;
  // True during the post-checkout polling window. Drives a full-screen
  // overlay so the user knows we're verifying the payment instead of
  // staring at the same plan picker as before they paid.
  bool _verifying = false;
  // Re-entrancy guard so concurrent triggers (e.g. AppLifecycleState.resumed
  // firing while initState's recovery path is still polling) don't stack
  // two verification loops at once — they used to ping-pong _verifying and
  // never settle, locking the user under the overlay.
  bool _verifyInFlight = false;
  // True while we're hitting the backend to create a Stripe Checkout
  // session. Without this the user taps "Wybierz" and stares at an
  // unchanged plan picker for 1-3s on bad signal, often double-tapping.
  bool _creatingCheckout = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    if (!kPaidFeaturesEnabled) return;
    // Cheap re-check on screen open in case backend status changed since
    // last app start (e.g. webhook fired while app was backgrounded).
    PremiumService.instance.refreshFromBackend();
    // Deep-link recovery: if the previous session launched Stripe Checkout
    // but never got the resume callback (user force-killed the app, OS
    // reaped it in background), pick the verification poll up here.
    _resumePendingCheckoutIfAny();
  }

  Future<void> _resumePendingCheckoutIfAny() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      if (prefs.getBool(_kPendingCheckoutKey) != true) return;
      // Stale-flag guard: if the pending was set more than 30 min ago, the
      // user almost certainly abandoned that Stripe session. Clear it and
      // skip — otherwise opening Premium screen days later still pops the
      // "Weryfikuję płatność…" overlay.
      final setAtMs = prefs.getInt(_kPendingCheckoutSetAtKey);
      if (setAtMs != null) {
        final age = DateTime.now()
            .difference(DateTime.fromMillisecondsSinceEpoch(setAtMs));
        if (age > _kPendingCheckoutMaxAge) {
          await prefs.remove(_kPendingCheckoutKey);
          await prefs.remove(_kPendingCheckoutSetAtKey);
          return;
        }
      }
      if (!mounted) return;
      _refreshAfterCheckout();
    } catch (_) {
      // Best-effort recovery — never block the screen on a prefs error.
    }
  }

  @override
  void dispose() {
    // P2-06: stop rotating sample prompts the moment the screen leaves the
    // tree — periodic Timer holds a reference to setState and would crash
    // mounted-safe assertions if it kept firing.
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && _awaitingReturn) {
      _awaitingReturn = false;
      _refreshAfterCheckout();
    }
  }

  /// Wall-clock cap for the whole verification loop (regardless of polling
  /// internals). Worst-case before: 6 polls × 8s backend timeout = 48s of
  /// frozen overlay if the backend was slow. Now we hard-cap and bail.
  /// P1-11: bumped 15s → 30s — basement / workshop signal routinely makes
  /// the legitimate Stripe webhook land 15-25s after checkout completes,
  /// the old budget was tripping on real payers and forcing them through
  /// the "Nie zarejestrowaliśmy płatności" branch.
  static const Duration _kVerifyBudget = Duration(seconds: 30);

  /// Manually break out of an in-flight verification — wired to the
  /// "Anuluj" button in the overlay. Clears the persisted flag so the
  /// overlay doesn't come back on the next screen reopen.
  Future<void> _cancelVerification() async {
    if (!_verifying) return;
    setState(() {
      _verifying = false;
      _verifyInFlight = false;
    });
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove(_kPendingCheckoutKey);
      await prefs.remove(_kPendingCheckoutSetAtKey);
    } catch (_) {}
  }

  // Poll a few times after Stripe Checkout — webhook usually fires within a
  // couple of seconds but can lag. Hard wall-clock cap protects against
  // backend timeouts stretching the overlay; in-flight guard prevents
  // concurrent loops from a resume re-trigger.
  Future<void> _refreshAfterCheckout() async {
    if (!mounted) return;
    if (_verifyInFlight) return;
    _verifyInFlight = true;
    setState(() => _verifying = true);
    final deadline = DateTime.now().add(_kVerifyBudget);
    try {
      while (DateTime.now().isBefore(deadline)) {
        if (!mounted) return;
        if (!_verifying) return; // user hit Anuluj mid-poll
        final s = await PremiumService.instance.refreshFromBackend();
        if (!mounted) return;
        if (!_verifying) return;
        if (s.isActive) {
          setState(() {
            _verifying = false;
            _verifyInFlight = false;
          });
          try {
            final prefs = await SharedPreferences.getInstance();
            await prefs.remove(_kPendingCheckoutKey);
            await prefs.remove(_kPendingCheckoutSetAtKey);
          } catch (_) {}
          if (!mounted) return;
          ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            backgroundColor: _kGreen,
            content: Text(context.tr(
              pl: 'Premium aktywne — dzięki za zakup!',
              en: 'Premium active — thanks for upgrading!',
            )),
            duration: const Duration(seconds: 4),
          ));
          await Future.delayed(const Duration(milliseconds: 900));
          if (!mounted) return;
          Navigator.maybePop(context);
          return;
        }
        await Future.delayed(const Duration(milliseconds: 1500));
      }
      // Wall-clock cap reached. Assume the user either didn't pay or the
      // webhook is more than 30s late — either way, get them OFF the
      // overlay and give them an actionable next step.
      if (!mounted) return;
      setState(() {
        _verifying = false;
        _verifyInFlight = false;
      });
      try {
        final prefs = await SharedPreferences.getInstance();
        await prefs.remove(_kPendingCheckoutKey);
        await prefs.remove(_kPendingCheckoutSetAtKey);
      } catch (_) {}
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(context.tr(
          pl: 'Brak potwierdzenia z serwera. Odśwież status subskrypcji.',
          en: 'Payment has not been confirmed by the server. Refresh your subscription status.',
        )),
        duration: const Duration(seconds: 5),
        action: SnackBarAction(
          label: context.tr(pl: 'Odśwież', en: 'Refresh'),
          onPressed: () => PremiumService.instance.refreshFromBackend(),
        ),
      ));
    } catch (_) {
      if (mounted) {
        setState(() {
          _verifying = false;
          _verifyInFlight = false;
        });
      }
    } finally {
      _verifyInFlight = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Scaffold(
      backgroundColor: Theme.of(context).scaffoldBackgroundColor,
      appBar: workshopAppBar(context,
        backgroundColor: colors.surface,
        title: Text(context.tr(pl: 'Premium', en: 'Premium')),
      ),
      body: !kPaidFeaturesEnabled
          ? WorkspaceBody(maxWidth: 620, child: Center(child: SingleChildScrollView(
              padding: const EdgeInsets.all(24),
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                Icon(Icons.workspace_premium_outlined, color: colors.primary, size: 44),
                const SizedBox(height: 16),
                Text(context.tr(pl: 'Narzędzia dostępne bez subskrypcji',
                    en: 'Tools available without a subscription'),
                    textAlign: TextAlign.center, style: Theme.of(context).textTheme.titleLarge),
                const SizedBox(height: 8),
                Text(context.tr(pl: 'Z projektów i kalkulatorów możesz korzystać bez kupowania planu.',
                    en: 'You can use projects and calculators without buying a plan.'),
                    textAlign: TextAlign.center, style: TextStyle(color: colors.onSurfaceVariant)),
                if (Navigator.canPop(context)) ...[
                  const SizedBox(height: 14),
                  OutlinedButton(onPressed: () => Navigator.maybePop(context),
                      child: Text(context.tr(pl: 'Wróć', en: 'Back'))),
                ],
              ]),
            )))
          : Stack(
        children: [
      // Pull-to-refresh lets the user manually re-verify their plan if the
      // webhook lagged — useful right after a successful Stripe payment
      // when the background poll hasn't picked the activation up yet.
      WorkspaceBody(maxWidth: 800, child: RefreshIndicator(
        color: colors.primary,
        onRefresh: () => PremiumService.instance.refreshFromBackend(),
        child: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          _Hero(),
          const SizedBox(height: 16),
          _SectionLabel(context.tr(pl: 'Co dostajesz', en: 'What you get')),
          const SizedBox(height: 10),
          _FeatureTile(
            icon: Icons.straighten,
            title: context.tr(pl: 'Szablony odgałęzień i siodeł (PDF)', en: 'Coping & saddle templates (PDF)'),
            body: context.tr(
              pl: 'Generuj szablony do owinięcia na rurze przed cięciem fish-mouth. '
                  'Druk 1:1 dla dowolnej kombinacji DN/kąt.',
              en: 'Print 1:1 wrap-around templates for fish-mouth branch cuts. '
                  'Any DN/angle combination.',
            ),
          ),
          _FeatureTile(
            icon: Icons.bolt_outlined,
            title: context.tr(pl: 'Kalkulator momentu śrub', en: 'Bolt torque calculator'),
            body: context.tr(
              pl: 'Flange + klasa + gatunek śrub (B7/B7M/B16/B8M) + smar → torque Nm/ft-lb. '
                  'Star pattern dla 4/8/12/16/20/24 śrub.',
              en: 'Flange + class + bolt grade + lube → torque Nm/ft-lb. '
                  'Star pattern for 4/8/12/16/20/24 bolts.',
            ),
          ),
          _FeatureTile(
            icon: Icons.local_fire_department_outlined,
            title: context.tr(pl: 'Energia liniowa i podgrzewanie wstępne', en: 'Heat input + preheat (CE)'),
            body: context.tr(
              pl: 'Heat input kJ/mm z kontrolą out-of-WPS-range. '
                  'Carbon equivalent (IIW + Pcm) → wymóg preheatu.',
              en: 'Heat input kJ/mm with out-of-WPS-range alarm. '
                  'Carbon equivalent (IIW + Pcm) → preheat requirement.',
            ),
          ),
          const SizedBox(height: 20),
          _SectionLabel(context.tr(pl: 'Plany', en: 'Plans')),
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(
                child: _PlanCard(
                  title: context.tr(pl: 'Miesięczny', en: 'Monthly'),
                  price: '19 PLN',
                  per: context.tr(pl: '/mc', en: '/mo'),
                  badge: null,
                  onTap: () => _startCheckout(context, PremiumPlan.monthly),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: _PlanCard(
                  title: context.tr(pl: 'Roczny', en: 'Yearly'),
                  price: '149 PLN',
                  per: context.tr(pl: '/rok', en: '/yr'),
                  badge: context.tr(
                      pl: '35% taniej w skali roku',
                      en: 'Save 35% per year'),
                  // P2-06: per-month equivalent line under the yearly price —
                  // 149 PLN / 12 ≈ 12.42 PLN/mc; we surface "≈12 zł/mc" so a
                  // buyer comparing the two plans sees the yearly is ~35%
                  // cheaper per month at a glance instead of doing mental
                  // long division in gloves.
                  perMonthEquivalent: context.tr(
                    pl: '≈ 12 zł/mc',
                    en: '≈ 12 PLN/mo',
                  ),
                  highlight: true,
                  onTap: () => _startCheckout(context, PremiumPlan.yearly),
                ),
              ),
            ],
          ),
          const SizedBox(height: 16),
          // P1-27: "Anuluj w każdej chwili" promoted to its own 13 pt line
          // so the reassurance reads first instead of being buried in the
          // payment-providers run-on. BLIK kept in EN copy for parity with
          // the PL string (Polish payers using EN UI still see it).
          Text(
            context.tr(
              pl: 'Anuluj w każdej chwili.',
              en: 'Cancel anytime.',
            ),
            style: TextStyle(
              fontSize: 13,
              color: colors.onSurfaceVariant,
              fontWeight: FontWeight.w700,
              height: 1.4,
            ),
            textAlign: TextAlign.center,
          ),
          const SizedBox(height: 6),
          Text(
            context.tr(
              pl: 'Metody i warunki płatności sprawdzisz w przeglądarce przed zakupem.',
              en: 'Review payment options and terms in your browser before purchasing.',
            ),
            style: TextStyle(fontSize: 11, color: colors.onSurfaceVariant, height: 1.4),
            textAlign: TextAlign.center,
          ),
          const SizedBox(height: 6),
          // P1-27: invoice footnote so accounting-conscious buyers (sole
          // traders, B2B fitters) see the VAT option without having to
          // contact support pre-purchase. Fakturownia automation lands in
          // a later milestone — for now the channel is manual e-mail.
          Text(
            context.tr(
              pl: 'Faktura VAT na żądanie — napisz po zakupie.',
              en: 'VAT invoice on request — message us after purchase.',
            ),
            style: TextStyle(fontSize: 11, color: colors.onSurfaceVariant, height: 1.4),
            textAlign: TextAlign.center,
          ),
          // P1-41: subtle "Maybe later" handoff. A paywall with no clear
          // way out reads as a trap on first contact — a single muted line
          // ("Pomiń teraz") + a 48 dp tap target lets the user defer the
          // decision without having to hunt for the back gesture. Kept
          // visually quiet so it doesn't compete with the FilledButtons.
          const SizedBox(height: 14),
          Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 48, minWidth: 48),
              child: TextButton(
                onPressed: () {
                  if (!mounted) return;
                  // If a verification or checkout-prep overlay happens to be
                  // up we dismiss it first; otherwise pop the route. Either
                  // path gives the user the obvious "out" the hint promises.
                  if (_verifying || _creatingCheckout) {
                    setState(() {
                      _verifying = false;
                      _verifyInFlight = false;
                      _creatingCheckout = false;
                    });
                    return;
                  }
                  Navigator.maybePop(context);
                },
                child: Text(
                  context.tr(pl: 'Pomiń teraz', en: 'Maybe later'),
                  style: TextStyle(
                    fontSize: 12,
                    color: colors.onSurfaceVariant,
                    fontWeight: FontWeight.w600,
                    decoration: TextDecoration.underline,
                    decorationColor: colors.onSurfaceVariant,
                  ),
                ),
              ),
            ),
          ),
          const SizedBox(height: 4),
        ],
      ),
        )),
      if (_verifying || _creatingCheckout)
        Positioned.fill(
          // GestureDetector swallows taps on the dimmer area so they don't
          // leak through to the plan-picker tiles behind. We deliberately
          // avoid AbsorbPointer here — it pointed at the whole subtree and
          // killed taps on the "Anuluj" / "Już zapłaciłem" buttons inside
          // the overlay, locking the user under the spinner until the
          // wall-clock budget elapsed. The user-reported bug.
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () {},
            child: Container(
              color: Colors.black.withValues(alpha: 0.65),
              alignment: Alignment.center,
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 24),
                decoration: BoxDecoration(
                  color: colors.surface,
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(color: colors.primary.withValues(alpha: 0.5)),
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    CircularProgressIndicator(color: colors.primary),
                    const SizedBox(height: 14),
                    Text(
                      _verifying
                          ? context.tr(
                              pl: 'Weryfikuję płatność…',
                              en: 'Verifying payment…',
                            )
                          : context.tr(
                              pl: 'Przygotowuję płatność…',
                              en: 'Preparing checkout…',
                            ),
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w800,
                        color: colors.onSurface,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      _verifying
                          ? context.tr(
                              pl: 'Stripe potwierdza zakup — to chwilę potrwa.',
                              en: 'Stripe is confirming — give it a moment.',
                            )
                          : context.tr(
                              pl: 'Otwieram bezpieczną stronę Stripe…',
                              en: 'Opening Stripe secure checkout…',
                            ),
                      style: TextStyle(fontSize: 11, color: colors.onSurfaceVariant),
                      textAlign: TextAlign.center,
                    ),
                    // P1-11: linear progress under the spinner — a flat bar
                    // reads as "something is happening" even when the
                    // spinner blends into the gold/dark palette on dimmer
                    // workshop screens; gives the user a second visual cue
                    // that the verification is still in flight.
                    if (_verifying) ...[
                      const SizedBox(height: 14),
                      SizedBox(
                        width: 220,
                        child: LinearProgressIndicator(
                          minHeight: 3,
                          backgroundColor: colors.outlineVariant,
                          valueColor: AlwaysStoppedAnimation<Color>(colors.primary),
                        ),
                      ),
                    ],
                    // Escape hatch — only on the verifying overlay, NOT on
                    // the brief "preparing checkout" one. Without this the
                    // user is locked in the overlay until the wall-clock
                    // budget elapses, which is the bug they reported.
                    if (_verifying) ...[
                      const SizedBox(height: 16),
                      // P1-11: lets the payer who already saw "Payment
                      // successful" on Stripe re-trigger the verification
                      // poll without waiting for the budget to expire. We
                      // also reset the in-flight flag so the call isn't
                      // short-circuited by the re-entrancy guard.
                      ConstrainedBox(
                        constraints: const BoxConstraints(minHeight: 48),
                        child: TextButton(
                          onPressed: () {
                            _verifyInFlight = false;
                            _refreshAfterCheckout();
                          },
                          child: Text(
                            context.tr(
                              pl: 'Już zapłaciłem',
                              en: 'I already paid',
                            ),
                            style: TextStyle(
                              color: colors.primary,
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(height: 4),
                      ConstrainedBox(
                        constraints: const BoxConstraints(minHeight: 48),
                        child: TextButton(
                          onPressed: _cancelVerification,
                          child: Text(
                            context.tr(pl: 'Anuluj', en: 'Cancel'),
                            style: TextStyle(
                              color: colors.onSurfaceVariant,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
        ),
        ],
      ),
    );
  }

  Future<void> _startCheckout(BuildContext context, PremiumPlan plan) async {
    if (_creatingCheckout || _awaitingReturn || _verifyInFlight) return;
    if (!kPaidFeaturesEnabled || !BackendConfig.stripeBackendLive) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(
          context.tr(
            pl: 'Zakup subskrypcji jest obecnie wyłączony.',
            en: 'Subscription purchases are currently disabled.',
          ),
        ),
      ));
      return;
    }

    if (mounted) setState(() => _creatingCheckout = true);
    try {
      // Make sure we have a device id available (it's lazy-loaded otherwise).
      await PremiumService.instance.init();
      // P0r-10: clear any pending downgrade state machine from a prior
      // backend race — without this, a previously-armed grace timer can
      // fire mid-checkout and momentarily strip PRO even though the user
      // is about to (re-)purchase.
      PremiumService.instance.clearPendingDowngrade();
      final url = await PremiumService.instance.createCheckoutSession(
        plan: plan,
        deviceId: PremiumService.instance.deviceId,
      );
      if (url == null) {
        if (mounted) setState(() => _creatingCheckout = false);
        if (!context.mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(context.tr(
            pl: 'Nie udało się utworzyć sesji płatności.',
            en: 'Failed to create checkout session.',
          )),
        ));
        return;
      }
      // Open Stripe Checkout in the user's default browser. Stripe redirects
      // back to /api/fitter/billing/success once payment goes through.
      _awaitingReturn = true;
      // Mirror the in-memory flag to disk so a cold start during the Stripe
      // round-trip still resumes the verification poll on next launch.
      // Timestamp accompanies the bool so the recovery path can drop the
      // flag silently if it's been sitting around for >30 min (user
      // abandoned the Stripe session and reopened Premium screen later).
      try {
        final prefs = await SharedPreferences.getInstance();
        await prefs.setBool(_kPendingCheckoutKey, true);
        await prefs.setInt(
          _kPendingCheckoutSetAtKey,
          DateTime.now().millisecondsSinceEpoch,
        );
      } catch (_) {}
      final ok = await launchUrl(
        Uri.parse(url),
        mode: LaunchMode.externalApplication,
      );
      if (mounted) setState(() => _creatingCheckout = false);
      if (!ok && context.mounted) {
        _awaitingReturn = false;
        try {
          final prefs = await SharedPreferences.getInstance();
          await prefs.remove(_kPendingCheckoutKey);
          await prefs.remove(_kPendingCheckoutSetAtKey);
        } catch (_) {}
        if (!context.mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(context.tr(
            pl: 'Nie udało się otworzyć przeglądarki.',
            en: 'Failed to open browser.',
          )),
        ));
      }
    } catch (e) {
      _awaitingReturn = false;
      if (mounted) setState(() => _creatingCheckout = false);
      try {
        final prefs = await SharedPreferences.getInstance();
        await prefs.remove(_kPendingCheckoutKey);
        await prefs.remove(_kPendingCheckoutSetAtKey);
      } catch (_) {}
      if (!context.mounted) return;
      // Don't leak raw exception strings (HTTP codes, library names) to a
      // user about to part with money — show a clear, actionable message
      // and keep the technical detail in the debug console for support.
      debugPrint('PremiumScreen checkout error: $e');
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(context.tr(
          pl: 'Coś poszło nie tak przy płatności. Sprawdź połączenie.',
          en: 'Payment setup failed. Check your connection.',
        )),
        duration: const Duration(seconds: 4),
        action: SnackBarAction(
          label: context.tr(pl: 'Ponów', en: 'Retry'),
          onPressed: () => _startCheckout(context, plan),
        ),
      ));
    }
  }
}

class _Hero extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Container(
      // P1-41: tightened vertical padding from 20 → 14 so the hero plus the
      // price pill below fit above the fold on 360 dp phones (Pixel 4a class)
      // without forcing the user to scroll to see what Premium costs.
      padding: const EdgeInsets.fromLTRB(20, 14, 20, 14),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          colors: [Color.alphaBlend(colors.primary.withValues(alpha: .10), colors.surface), colors.surface],
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
        ),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: colors.primary.withValues(alpha: 0.3), width: 1),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.workspace_premium, color: colors.primary, size: 28),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  context.tr(pl: 'Fitter Welder Pro+', en: 'Fitter Welder Pro+'),
                  style: TextStyle(
                    fontSize: 20,
                    fontWeight: FontWeight.w800,
                    color: colors.onSurface,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            context.tr(
              pl: 'Narzędzia monterskie i spawalnicze w jednej aplikacji.',
              en: 'Fitting and welding tools in one app.',
            ),
            style: TextStyle(fontSize: 13, color: colors.onSurfaceVariant),
          ),
          const SizedBox(height: 10),
          // P1-41: compact price pill — the actual numbers (19 PLN/mc and 149
          // PLN/rok) MUST be visible without scrolling on a 360 dp phone, so
          // we surface them inside the hero. The full _PlanCard row stays
          // further down for the tap target + badges.
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            decoration: BoxDecoration(
              color: colors.primary.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: colors.primary.withValues(alpha: 0.4)),
            ),
            child: Text(
              context.tr(
                pl: '19 PLN/mc  ·  149 PLN/rok (-35%)',
                en: '19 PLN/mo  ·  149 PLN/yr (-35%)',
              ),
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w900,
                color: colors.primary,
                letterSpacing: 0.2,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _SectionLabel extends StatelessWidget {
  final String text;
  const _SectionLabel(this.text);

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Text(
      text.toUpperCase(),
      style: TextStyle(
        fontSize: 11,
        fontWeight: FontWeight.w700,
        color: colors.onSurfaceVariant,
        letterSpacing: 1.5,
      ),
    );
  }
}

class _FeatureTile extends StatelessWidget {
  final IconData icon;
  final String title;
  final String body;
  const _FeatureTile({required this.icon, required this.title, required this.body});

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: colors.surface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: colors.outlineVariant),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 38,
            height: 38,
            decoration: BoxDecoration(
              color: colors.primary.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(10),
            ),
            child: Icon(icon, size: 20, color: colors.primary),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w700,
                    color: colors.onSurface,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  body,
                  style: TextStyle(fontSize: 12, color: colors.onSurfaceVariant, height: 1.4),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _PlanCard extends StatelessWidget {
  final String title;
  final String price;
  final String per;
  final String? badge;
  // P2-06: per-month equivalent caption (e.g. "≈ 12 zł/mc") so the yearly
  // card communicates its monthly cost directly instead of asking the buyer
  // to divide 149 by 12 in their head.
  final String? perMonthEquivalent;
  final bool highlight;
  final VoidCallback onTap;

  const _PlanCard({
    required this.title,
    required this.price,
    required this.per,
    required this.badge,
    required this.onTap,
    this.perMonthEquivalent,
    this.highlight = false,
  });

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: colors.surface,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(
            color: highlight ? colors.primary : colors.outlineVariant,
            width: highlight ? 2 : 1,
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              title,
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w700,
                color: colors.onSurface,
              ),
            ),
            const SizedBox(height: 8),
            Row(
              crossAxisAlignment: CrossAxisAlignment.baseline,
              textBaseline: TextBaseline.alphabetic,
              children: [
                Text(
                  price,
                  style: TextStyle(
                    fontSize: 22,
                    fontWeight: FontWeight.w900,
                    color: highlight ? colors.primary : colors.onSurface,
                  ),
                ),
                Text(
                  per,
                  style: TextStyle(fontSize: 12, color: colors.onSurfaceVariant),
                ),
              ],
            ),
            if (perMonthEquivalent != null) ...[
              // P2-06: per-month equivalent line ("≈ 12 zł/mc") rendered
              // immediately under the headline price — small, muted, so it
              // reads as supporting math rather than a second price tag.
              const SizedBox(height: 2),
              Text(
                perMonthEquivalent!,
                style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w600,
                  color: colors.onSurfaceVariant,
                ),
              ),
            ],
            if (badge != null) ...[
              const SizedBox(height: 8),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: _kGreen.withValues(alpha: 0.15),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Text(
                  badge!,
                  style: TextStyle(
                    fontSize: 10,
                    fontWeight: FontWeight.w800,
                    color: _kGreen,
                    letterSpacing: 0.5,
                  ),
                ),
              ),
            ],
            const SizedBox(height: 10),
            SizedBox(
              width: double.infinity,
              child: FilledButton(
                onPressed: onTap,
                style: FilledButton.styleFrom(
                  backgroundColor: highlight ? colors.primary : colors.surface,
                  side: BorderSide(color: highlight ? colors.primary : colors.outlineVariant),
                  foregroundColor: highlight ? colors.onPrimary : colors.onSurface,
                ),
                child: Text(
                  context.tr(pl: 'Wybierz', en: 'Choose'),
                  style: const TextStyle(fontWeight: FontWeight.w700),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
