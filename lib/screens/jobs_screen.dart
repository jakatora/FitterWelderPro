// ignore_for_file: prefer_const_constructors

import '../widgets/workshop_app_bar.dart';
import 'dart:async';

import 'package:flutter/material.dart';

import '../widgets/workspace_body.dart';
import '../i18n/app_language.dart';
import '../models/job_listing.dart';
import '../services/jobs_service.dart';
import '../utils/clipboard_helper.dart';
import 'job_add_screen.dart';

const _kAccent = Color(0xFFA83C39);

class JobsScreen extends StatefulWidget {
  final Future<List<JobListing>> Function({String? locationLike})?
      loadListings;

  const JobsScreen({super.key, this.loadListings});

  @override
  State<JobsScreen> createState() => _JobsScreenState();
}

class _JobsScreenState extends State<JobsScreen> {
  final _filterCtrl = TextEditingController();
  List<JobListing> _listings = const [];
  bool _loading = true;
  int _loadGeneration = 0;
  String? _visibleLocation;
  Timer? _filterDebounce;
  String? _error;
  // P1-11 — set while we're inside the post-Stripe webhook poll loop so we can
  // render a "waiting for payment confirmation" banner and disable the Add FAB
  // (prevents a second Stripe Checkout session being created while the first
  // webhook is still in flight on flaky basement/jobsite cellular).
  bool _waitingForWebhook = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _filterDebounce?.cancel();
    _filterCtrl.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    _filterDebounce?.cancel();
    final generation = ++_loadGeneration;
    final query = _filterCtrl.text.trim();
    final locationLike = query.isEmpty ? null : query;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final all = widget.loadListings == null
          ? await JobsService.instance.listPublic(locationLike: locationLike)
          : await widget.loadListings!(locationLike: locationLike);
      if (!mounted || generation != _loadGeneration) return;
      setState(() {
        _visibleLocation = locationLike;
        _listings = all;
        _loading = false;
      });
    } catch (e) {
      // P1-01 — DAO/HTTP failure must always reset the spinner AND surface a
      // Ponów/Retry SnackBar (frozen orange spinner is the #1 "is the app
      // broken?" symptom on slow workshop signal — users force-quit).
      debugPrint('[JobsScreen._load] failed: $e');
      if (!mounted || generation != _loadGeneration) return;
      // P2-08 — if we already have cached listings on screen (refresh-after-
      // stale-cache: pull-to-refresh or filter-change failed but the list is
      // populated), DON'T blank the list — keep the cached rows visible and
      // surface a distinct "showing saved data" SnackBar so the fitter knows
      // the numbers may be out of date. Only on a cold-start failure do we
      // expose the generic "could not load" + empty-state error path.
      final hasStaleCache = _visibleLocation == locationLike && _listings.isNotEmpty;
      setState(() {
        if (!hasStaleCache) _listings = const [];
        _error = e.toString();
        _loading = false;
      });
      final messenger = ScaffoldMessenger.of(context);
      messenger.hideCurrentSnackBar();
      if (!hasStaleCache) return;
      messenger.showSnackBar(SnackBar(
          content: Text(context.tr(
            pl: 'Nie udało się odświeżyć — pokazuję zapisane dane.',
            en: 'Could not refresh — showing saved data.',
          )),
          action: SnackBarAction(
            label: context.tr(pl: 'Ponów', en: 'Retry'),
            onPressed: _load,
          ),
        ));
    }
  }

  Future<void> _addNew() async {
    if (_waitingForWebhook) return;
    final listingId = await Navigator.push<String>(
      context,
      MaterialPageRoute(builder: (_) => const JobAddScreen()),
    );
    if (listingId != null && mounted) await _checkPublication(listingId);
  }

  Future<void> _checkPublication(String listingId) async {
    if (_waitingForWebhook) return;
    setState(() => _waitingForWebhook = true);
    var receivedListingState = false;
    try {
      for (var attempt = 0; attempt < 8; attempt++) {
        await Future<void>.delayed(const Duration(milliseconds: 1500));
        if (!mounted) return;
        try {
          final owned = await JobsService.instance.listMine();
          if (!mounted) return;
          for (final listing in owned) {
            if (listing.id != listingId) continue;
            receivedListingState = true;
            if (!listing.isPaid ||
                (listing.expiresAt ?? 0) <= DateTime.now().millisecondsSinceEpoch) {
              break;
            }
            await _load();
            return;
          }
        } catch (error) {
          debugPrint('[JobsScreen] Could not verify listing: $error');
        }
      }
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(receivedListingState ? context.tr(
          pl: 'Publikacja tego ogłoszenia czeka na potwierdzenie płatności.',
          en: 'This listing is awaiting payment confirmation.',
        ) : context.tr(
          pl: 'Nie udało się sprawdzić stanu tego ogłoszenia.',
          en: 'Could not verify the status of this listing.',
        )),
        action: SnackBarAction(
          label: context.tr(pl: 'Sprawdź', en: 'Check'),
          onPressed: () => _checkPublication(listingId),
        ),
      ));
    } finally {
      if (mounted) setState(() => _waitingForWebhook = false);
    }
  }

  Future<void> _openDetail(JobListing j) async {
    await Navigator.push<void>(
      context,
      MaterialPageRoute(builder: (_) => _JobDetailScreen(listing: j)),
    );
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final actionColor = colors.brightness == Brightness.dark ? _kAccent : colors.primary;
    return Scaffold(
      backgroundColor: Theme.of(context).scaffoldBackgroundColor,
      appBar: workshopAppBar(context,
        backgroundColor: colors.surface,
        title: Text(context.tr(pl: 'Praca', en: 'Jobs')),
      ),
      body: WorkspaceBody(maxWidth: 840, child: Column(
        children: [
          // P1-11 — webhook-polling banner. Pinned to top of body so it sits
          // above the filter + list and is visible regardless of scroll.
          if (_waitingForWebhook)
            Container(
              width: double.infinity,
              padding:
                  const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              color: colors.primary.withValues(alpha: 0.15),
              child: Row(
                children: [
                  SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: colors.primary,
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      context.tr(
                        pl: 'Czekamy na potwierdzenie płatności…',
                        en: 'Waiting for payment confirmation…',
                      ),
                      style: TextStyle(
                          fontSize: 13,
                          color: colors.onSurface,
                          fontWeight: FontWeight.w600),
                    ),
                  ),
                ],
              ),
            ),
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 12, 12, 6),
            child: TextField(
              controller: _filterCtrl,
              style: TextStyle(color: colors.onSurface),
              textInputAction: TextInputAction.search,
              decoration: InputDecoration(
                hintText: context.tr(pl: 'Miejscowość lub kraj', en: 'City or country'),
                hintStyle: TextStyle(color: colors.onSurfaceVariant, fontSize: 13),
                prefixIcon: Icon(Icons.search, color: colors.onSurfaceVariant),
                suffixIcon: _filterCtrl.text.isNotEmpty
                    ? IconButton(
                        icon: Icon(Icons.close, color: colors.onSurfaceVariant),
                        tooltip: context.tr(pl: 'Wyczyść filtr', en: 'Clear filter'),
                        onPressed: () {
                          _filterCtrl.clear();
                          _load();
                        },
                      )
                    : null,
                filled: true,
                fillColor: colors.surface,
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                  borderSide: BorderSide(color: colors.outlineVariant),
                ),
                enabledBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                  borderSide: BorderSide(color: colors.outlineVariant),
                ),
              ),
              onSubmitted: (_) => _load(),
              onChanged: (_) {
                _loadGeneration++;
                _filterDebounce?.cancel();
                setState(() => _loading = true);
                _filterDebounce = Timer(const Duration(milliseconds: 300), _load);
              },
            ),
          ),
          Expanded(
            child: _loading
                // P2-15 — replace the centred CircularProgressIndicator with a
                // 3-card shimmer skeleton + "Ładuję ogłoszenia…" label and a
                // 6 s slow-network prompt. Mirrors the actual _JobCard layout
                // so the LCP shift on success is minimal — the fitter sees the
                // list materialise rather than a blank flash.
                ? _LoadingSkeleton(key: ValueKey(_loadGeneration), onRetry: _load)
                : _error != null && _listings.isEmpty
                    ? Center(
                        child: SingleChildScrollView(
                          padding: const EdgeInsets.all(24),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(Icons.cloud_off,
                                  color: colors.onSurfaceVariant, size: 40),
                              const SizedBox(height: 10),
                              Text(
                                context.tr(
                                  pl: 'Brak połączenia z modułem Praca.',
                                  en: 'Jobs module unreachable.',
                                ),
                                style: TextStyle(color: colors.onSurfaceVariant),
                                textAlign: TextAlign.center,
                              ),
                              const SizedBox(height: 10),
                              FilledButton.icon(
                                onPressed: _load,
                                icon: const Icon(Icons.refresh),
                                label: Text(context.tr(
                                    pl: 'Ponów', en: 'Retry')),
                              ),
                            ],
                          ),
                        ),
                      )
                : _listings.isEmpty
                    // P1-10 — distinguish "no listings match this filter" from
                    // "no listings at all". A filter-empty state must offer a
                    // "Wyczyść filtr" action so the user doesn't conclude the
                    // module is broken when they typed e.g. "Płlock".
                    ? (_filterCtrl.text.trim().isNotEmpty
                        ? _FilterEmptyState(
                            query: _filterCtrl.text.trim(),
                            onClear: () {
                              _filterCtrl.clear();
                              setState(() {});
                              _load();
                            },
                          )
                        : _EmptyState(onAdd: _waitingForWebhook ? null : _addNew))
                    : RefreshIndicator(
                        color: actionColor,
                        onRefresh: _load,
                        child: ListView.builder(
                          padding: const EdgeInsets.fromLTRB(12, 4, 12, 96),
                          itemCount: _listings.length,
                          itemBuilder: (context, i) {
                            final j = _listings[i];
                            return _JobCard(
                              listing: j,
                              onTap: () => _openDetail(j),
                            );
                          },
                        ),
                      ),
          ),
        ],
      )),
      floatingActionButton: _loading || (_error != null && _listings.isEmpty) || (_listings.isEmpty && _filterCtrl.text.trim().isEmpty)
          ? null
          : FloatingActionButton.extended(
        // P1-11 — disable while a Stripe webhook poll is in flight so the user
        // can't tap-mash a second Checkout session into existence.
        backgroundColor: _waitingForWebhook
            ? actionColor.withValues(alpha: 0.4)
            : actionColor,
        foregroundColor: colors.brightness == Brightness.dark ? Colors.black : colors.onPrimary,
        icon: const Icon(Icons.add),
        label: Text(context.tr(pl: 'Dodaj', en: 'Add')),
        onPressed: _waitingForWebhook ? null : _addNew,
      ),
    );
  }
}

// ════════════════════════════════════════════════════════════════════════════
// Job card (list item)
// ════════════════════════════════════════════════════════════════════════════
class _JobCard extends StatelessWidget {
  final JobListing listing;
  final VoidCallback onTap;
  const _JobCard({required this.listing, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final actionColor = colors.brightness == Brightness.dark ? _kAccent : colors.primary;
    final reqs = listing.requirements;
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      decoration: BoxDecoration(
        color: colors.surface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: colors.outlineVariant,
        ),
      ),
      clipBehavior: Clip.hardEdge,
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(listing.title, style: TextStyle(
                  fontSize: 16, fontWeight: FontWeight.w700, color: colors.onSurface,
                )),
                const SizedBox(height: 4),
                Row(
                  children: [
                    Icon(Icons.business_outlined, size: 13, color: colors.onSurfaceVariant),
                    const SizedBox(width: 4),
                    Flexible(
                      child: Text(
                        listing.company,
                        style: TextStyle(fontSize: 12, color: colors.onSurfaceVariant),
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    const SizedBox(width: 10),
                    Icon(Icons.place_outlined, size: 13, color: colors.onSurfaceVariant),
                    const SizedBox(width: 4),
                    Flexible(
                      child: Text(
                        listing.location,
                        style: TextStyle(fontSize: 12, color: colors.onSurfaceVariant),
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ],
                ),
                if (listing.rate != null && listing.rate!.isNotEmpty) ...[
                  const SizedBox(height: 6),
                  Row(
                    children: [
                      Icon(Icons.payments_outlined, size: 13, color: actionColor),
                      const SizedBox(width: 4),
                      Expanded(child: Text(
                        listing.rate!,
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w700,
                          color: actionColor,
                        ),
                      )),
                    ],
                  ),
                ],
                if (reqs.isNotEmpty) ...[
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 4,
                    runSpacing: 4,
                    children: reqs.take(6).map((r) {
                      return Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 6, vertical: 2),
                        decoration: BoxDecoration(
                          color: colors.outlineVariant.withValues(alpha: 0.5),
                          borderRadius: BorderRadius.circular(4),
                        ),
                        child: Text(
                          r,
                          style: TextStyle(
                              fontSize: 10, color: colors.onSurfaceVariant),
                        ),
                      );
                    }).toList(),
                  ),
                ],
                const SizedBox(height: 8),
                Text(
                  _formatPostedAt(context, listing.createdAt),
                  style: TextStyle(fontSize: 10, color: colors.onSurfaceVariant),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  String _formatPostedAt(BuildContext context, int ms) {
    final diff = DateTime.now()
        .difference(DateTime.fromMillisecondsSinceEpoch(ms))
        .inHours;
    // Clamp future timestamps (device-clock skew or backend timezone drift)
    // so we never show "Dodano -3 h temu".
    if (diff < 1) {
      return context.tr(pl: 'Dodano przed chwilą', en: 'Just posted');
    } else if (diff < 24) {
      return context.tr(pl: 'Dodano $diff h temu', en: 'Posted ${diff}h ago');
    } else {
      final days = (diff / 24).round();
      // Polish plural: 1 → "dzień", 2-4 / 22-24 / ... → "dni" (was always "dni",
      // which is wrong for the singular "1 dni temu" edge case).
      final plDay = days == 1 ? 'dzień' : 'dni';
      return context.tr(
          pl: 'Dodano $days $plDay temu', en: 'Posted ${days}d ago');
    }
  }
}

// ════════════════════════════════════════════════════════════════════════════
// Empty state
// ════════════════════════════════════════════════════════════════════════════
class _EmptyState extends StatelessWidget {
  final VoidCallback? onAdd;
  const _EmptyState({required this.onAdd});

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final actionColor = colors.brightness == Brightness.dark ? _kAccent : colors.primary;
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 88,
              height: 88,
              decoration: BoxDecoration(
                color: actionColor.withValues(alpha: 0.1),
                shape: BoxShape.circle,
                border: Border.all(color: actionColor.withValues(alpha: 0.3)),
              ),
              child: Icon(Icons.work_outline,
                  size: 44, color: actionColor),
            ),
            const SizedBox(height: 14),
            Text(
              context.tr(pl: 'Brak ogłoszeń', en: 'No listings yet'),
              style: TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.w800,
                color: colors.onSurface,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              context.tr(
                pl: 'Nie ma jeszcze aktywnych ofert pracy.',
                en: 'There are no active job listings yet.',
              ),
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 13, color: colors.onSurfaceVariant, height: 1.5),
            ),
            const SizedBox(height: 16),
            FilledButton.icon(
              onPressed: onAdd,
              icon: const Icon(Icons.add),
              label: Text(
                  context.tr(pl: 'Dodaj ogłoszenie', en: 'Add listing')),
              style: FilledButton.styleFrom(
                backgroundColor: actionColor,
                foregroundColor: colors.brightness == Brightness.dark ? Colors.black : colors.onPrimary,
                padding:
                    const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// ════════════════════════════════════════════════════════════════════════════
// Filter-empty state (P1-10) — separate from no-data empty state so a typoed
// filter doesn't look like a broken module.
// ════════════════════════════════════════════════════════════════════════════
class _FilterEmptyState extends StatelessWidget {
  final String query;
  final VoidCallback onClear;
  const _FilterEmptyState({required this.query, required this.onClear});

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final actionColor = colors.brightness == Brightness.dark ? _kAccent : colors.primary;
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.search_off, color: colors.onSurfaceVariant, size: 44),
            const SizedBox(height: 12),
            Text(
              context.tr(
                pl: 'Brak ogłoszeń dla "$query"',
                en: 'No listings for "$query"',
              ),
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 15,
                fontWeight: FontWeight.w700,
                color: colors.onSurface,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              context.tr(
                pl: 'Spróbuj innej lokalizacji lub wyczyść filtr.',
                en: 'Try another location or clear the filter.',
              ),
              textAlign: TextAlign.center,
              style: TextStyle(
                  fontSize: 13, color: colors.onSurfaceVariant, height: 1.5),
            ),
            const SizedBox(height: 14),
            FilledButton.icon(
              onPressed: onClear,
              icon: const Icon(Icons.clear),
              label: Text(context.tr(pl: 'Wyczyść filtr', en: 'Clear filter')),
              style: FilledButton.styleFrom(
                backgroundColor: actionColor,
                foregroundColor: colors.brightness == Brightness.dark ? Colors.black : colors.onPrimary,
                padding:
                    const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// ════════════════════════════════════════════════════════════════════════════
// Detail screen
// ════════════════════════════════════════════════════════════════════════════
class _JobDetailScreen extends StatelessWidget {
  final JobListing listing;
  const _JobDetailScreen({required this.listing});

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final actionColor = colors.brightness == Brightness.dark ? _kAccent : colors.primary;
    return Scaffold(
      backgroundColor: Theme.of(context).scaffoldBackgroundColor,
      appBar: workshopAppBar(context,
        backgroundColor: colors.surface,
        title: Text(context.tr(pl: 'Ogłoszenie', en: 'Listing')),
      ),
      body: WorkspaceBody(maxWidth: 720, child: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Text(
            listing.title,
            style: TextStyle(
              fontSize: 22,
              fontWeight: FontWeight.w900,
              color: colors.onSurface,
            ),
          ),
          const SizedBox(height: 6),
          Row(
            children: [
              Icon(Icons.business_outlined, size: 16, color: colors.onSurfaceVariant),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  '${listing.company}  •  ${listing.location}',
                  style: TextStyle(fontSize: 14, color: colors.onSurfaceVariant),
                ),
              ),
            ],
          ),
          if (listing.rate != null && listing.rate!.isNotEmpty) ...[
            const SizedBox(height: 14),
            Container(
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: actionColor.withValues(alpha: 0.1),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: actionColor.withValues(alpha: 0.3)),
              ),
              child: Row(
                children: [
                  Icon(Icons.payments, color: actionColor),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          context.tr(pl: 'Stawka', en: 'Rate'),
                          style: TextStyle(
                              fontSize: 11, color: colors.onSurfaceVariant, letterSpacing: 1),
                        ),
                        Text(
                          listing.rate!,
                          style: TextStyle(
                            fontSize: 17,
                            fontWeight: FontWeight.w800,
                            color: colors.onSurface,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ],
          if (listing.requirements.isNotEmpty) ...[
            const SizedBox(height: 18),
            Text(
              context.tr(pl: 'WYMAGANIA', en: 'REQUIREMENTS'),
              style: TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w800,
                color: colors.onSurfaceVariant,
                letterSpacing: 1.2,
              ),
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: listing.requirements.map((r) {
                return Container(
                  padding: const EdgeInsets.symmetric(
                      horizontal: 10, vertical: 5),
                  decoration: BoxDecoration(
                    color: colors.surface,
                    borderRadius: BorderRadius.circular(6),
                    border: Border.all(color: colors.outlineVariant),
                  ),
                  child: Text(
                    r,
                    style: TextStyle(
                        fontSize: 12, color: colors.onSurface),
                  ),
                );
              }).toList(),
            ),
          ],
          const SizedBox(height: 18),
          Text(
            context.tr(pl: 'OPIS', en: 'DESCRIPTION'),
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w800,
              color: colors.onSurfaceVariant,
              letterSpacing: 1.2,
            ),
          ),
          const SizedBox(height: 8),
          Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: colors.surface,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: colors.outlineVariant),
            ),
            child: SelectableText(
              listing.description,
              style: TextStyle(
                fontSize: 14, color: colors.onSurface, height: 1.5,
              ),
            ),
          ),
          const SizedBox(height: 18),
          if ((listing.contactEmail?.isNotEmpty ?? false) ||
              (listing.contactPhone?.isNotEmpty ?? false)) ...[
            Text(
              context.tr(pl: 'KONTAKT', en: 'CONTACT'),
              style: TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w800,
                color: colors.onSurfaceVariant,
                letterSpacing: 1.2,
              ),
            ),
            const SizedBox(height: 8),
            if (listing.contactEmail?.isNotEmpty ?? false)
              _ContactRow(
                icon: Icons.email_outlined,
                label: listing.contactEmail!,
                onCopy: () => copyToClipboard(context, listing.contactEmail!),
              ),
            if (listing.contactPhone?.isNotEmpty ?? false)
              _ContactRow(
                icon: Icons.phone_outlined,
                label: listing.contactPhone!,
                onCopy: () => copyToClipboard(context, listing.contactPhone!),
              ),
          ],
          const SizedBox(height: 24),
        ],
      )),
    );
  }


}

// ════════════════════════════════════════════════════════════════════════════
// Loading skeleton (P2-15) — 3 shimmer-pulse placeholder job cards + label
// "Ładuję ogłoszenia…" + 6 s slow-network nudge ("Wolne połączenie? Ponów").
// Stateful so we own the shimmer AnimationController + the 6 s Timer and can
// dispose both cleanly when _loading flips false (parent re-creates this
// subtree on every list state transition).
// ════════════════════════════════════════════════════════════════════════════
class _LoadingSkeleton extends StatefulWidget {
  final VoidCallback onRetry;
  const _LoadingSkeleton({super.key, required this.onRetry});

  @override
  State<_LoadingSkeleton> createState() => _LoadingSkeletonState();
}

class _LoadingSkeletonState extends State<_LoadingSkeleton>
    with SingleTickerProviderStateMixin {
  late final AnimationController _pulse;
  Timer? _slowTimer;
  bool _slow = false;

  @override
  void initState() {
    super.initState();
    _pulse = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1100),
    )..repeat(reverse: true);
    // P2-15 — 6 s threshold; after that, surface a slow-network prompt with
    // Ponów so the fitter on basement / depot signal can choose to retry
    // rather than stare at the shimmer indefinitely.
    _slowTimer = Timer(const Duration(seconds: 6), () {
      if (!mounted) return;
      setState(() => _slow = true);
    });
  }

  @override
  void dispose() {
    _slowTimer?.cancel();
    _pulse.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final actionColor = colors.brightness == Brightness.dark ? _kAccent : colors.primary;
    return ListView(
      padding: const EdgeInsets.fromLTRB(12, 4, 12, 24),
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 10),
          child: Row(
            children: [
              SizedBox(
                width: 14,
                height: 14,
                child: CircularProgressIndicator(
                  strokeWidth: 2,
                  color: actionColor,
                ),
              ),
              const SizedBox(width: 10),
              Text(
                context.tr(
                  pl: 'Ładuję ogłoszenia…',
                  en: 'Loading listings…',
                ),
                style: TextStyle(
                  fontSize: 13,
                  color: colors.onSurfaceVariant,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
        ),
        if (_slow) ...[
          const SizedBox(height: 8),
          Container(
            constraints: const BoxConstraints(minHeight: 48),
            padding:
                const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
            decoration: BoxDecoration(
              color: colors.primary.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: colors.primary.withValues(alpha: 0.35)),
            ),
            child: Wrap(
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: 12,
              runSpacing: 4,
              children: [
                Text(
                    context.tr(
                      pl: 'Połączenie trwa dłużej.',
                      en: 'Taking longer than usual.',
                    ),
                    style: TextStyle(
                      fontSize: 13,
                      color: colors.onSurface,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ConstrainedBox(
                  constraints:
                      const BoxConstraints(minWidth: 48, minHeight: 48),
                  child: TextButton(
                    onPressed: widget.onRetry,
                    child: Text(
                      context.tr(pl: 'Ponów', en: 'Retry'),
                      style: TextStyle(
                        color: actionColor,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
        for (var i = 0; i < 3; i++)
          _SkeletonJobCard(pulse: _pulse, indexSeed: i),
      ],
    );
  }
}

// Single shimmer-pulsing skeleton card. Mirrors _JobCard padding/shape so the
// transition to real data looks like content materialising in place rather
// than a flash. `indexSeed` desynchronises the pulse a touch between cards.
class _SkeletonJobCard extends StatelessWidget {
  final AnimationController pulse;
  final int indexSeed;
  const _SkeletonJobCard({required this.pulse, required this.indexSeed});

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return AnimatedBuilder(
      animation: pulse,
      builder: (context, _) {
        // Offset each card's phase slightly so they don't strobe in lockstep.
        final phased = (pulse.value + indexSeed * 0.18) % 1.0;
        // Triangle wave 0.35 → 0.75 → 0.35 — keeps contrast above the kBg.
        final t = phased < 0.5 ? phased * 2 : (1 - phased) * 2;
        final alpha = 0.35 + 0.40 * t;
        final barColor = colors.outlineVariant.withValues(alpha: alpha);
        return Container(
          margin: const EdgeInsets.only(bottom: 10),
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: colors.surface,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: colors.outlineVariant),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _bar(width: 200, height: 14, color: barColor),
              const SizedBox(height: 10),
              Row(
                children: [
                  _bar(width: 110, height: 10, color: barColor),
                  const SizedBox(width: 12),
                  _bar(width: 90, height: 10, color: barColor),
                ],
              ),
              const SizedBox(height: 12),
              _bar(width: 70, height: 10, color: barColor),
              const SizedBox(height: 12),
              Row(
                children: [
                  _bar(width: 40, height: 14, color: barColor),
                  const SizedBox(width: 6),
                  _bar(width: 52, height: 14, color: barColor),
                  const SizedBox(width: 6),
                  _bar(width: 36, height: 14, color: barColor),
                ],
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _bar({required double width, required double height, required Color color}) {
    return Container(
      width: width,
      height: height,
      decoration: BoxDecoration(
        color: color,
        borderRadius: BorderRadius.circular(4),
      ),
    );
  }
}

class _ContactRow extends StatelessWidget {
  final IconData icon;
  final String label;
  final VoidCallback onCopy;
  const _ContactRow({
    required this.icon,
    required this.label,
    required this.onCopy,
  });

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final actionColor = colors.brightness == Brightness.dark ? _kAccent : colors.primary;
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        decoration: BoxDecoration(
          color: colors.surface,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: colors.outlineVariant),
        ),
        child: Row(
          children: [
            Icon(icon, size: 18, color: actionColor),
            const SizedBox(width: 10),
            Expanded(
              child: SelectableText(
                label,
                style: TextStyle(fontSize: 14, color: colors.onSurface),
              ),
            ),
            IconButton(
              icon: Icon(Icons.copy, size: 16, color: colors.onSurfaceVariant),
              tooltip: context.tr(pl: 'Kopiuj', en: 'Copy'),
              onPressed: onCopy,
            ),
          ],
        ),
      ),
    );
  }
}
