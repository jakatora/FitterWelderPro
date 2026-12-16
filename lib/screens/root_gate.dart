import 'dart:async';
import '../services/community_push.dart';
import '../services/android_photo_recovery.dart';
import '../database/local_record_owner.dart';
import '../widgets/account_session_popup.dart';
import 'iso_scanner_screen.dart';
import 'community_activity_screen.dart';
import 'package:flutter/material.dart';
import '../widgets/work_tab_scope.dart';
import '../config/feature_flags.dart';
import '../features/pid_model/pid_model_page.dart';
import '../i18n/app_language.dart';
import '../services/account_service.dart';
import '../services/legal_consent.dart';
import '../services/user_profile.dart';
import '../widgets/community_gate.dart';
import 'chat_screen.dart';
import 'home_screen.dart';
import 'product_feedback_screen.dart';
import 'profile_screen.dart';
import 'projects_screen.dart';

class RootGate extends StatefulWidget {
  const RootGate({super.key, this.startupDrawing});
  final String? startupDrawing;
  @override
  State<RootGate> createState() => _RootGateState();
}

class _RootGateState extends State<RootGate> with WidgetsBindingObserver {
  int tab = 0;
  bool _startupPending = true;
  bool _selected = false;
  ({String name, WidgetBuilder builder})? _drawing;

  // A translucent Android picker can recreate Flutter before the user has
  // chosen a photo. Reading lost data while inactive consumes an empty slot.
  Future<void> _resumeDrawing() async {
    if (!mounted || !_startupPending || !kCommunityEnabled || _selected ||
        widget.startupDrawing != null ||
        WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed) {
      return;
    }
    _startupPending = false;
    final ({LocalRecordOwner owner, DrawingTarget target})? pending;
    try {
      pending = await AndroidPhotoRecovery.startupDrawing();
    } catch (_) {
      // Storage or identity unavailable. Leave the marker for manual recovery.
      return;
    }
    if (!mounted || pending == null) return;
    // A restored identity replaces the board navigator on the next frame.
    if (stacks[0].currentState == null) {
      await WidgetsBinding.instance.endOfFrame;
    }
    if (!mounted || !pending.owner.isCurrent ||
        _selected || widget.startupDrawing != null ||
        stacks[0].currentState?.canPop() != false ||
        ModalRoute.of(context)?.isCurrent != true) {
      return;
    }
    if (WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed) {
      _startupPending = true;
      return;
    }
    final pid = pending.target == DrawingTarget.pid;
    _drawing = (
      name: pid ? 'tool:pid_model' : 'tool:iso_scanner',
      builder: ownerBoundPopupBuilder((_) =>
          pid ? const PidModelPage() : const IsoScannerScreen()),
    );
    select(1);
  }

  final stacks = List.generate(5, (_) => GlobalKey<NavigatorState>());
  final visited = <int>{0};
  int accessGeneration = 0;
  late int accountRevision;
  bool access = false;
  StreamSubscription<int?>? pushOpened, pushReceived;
  void _openActivity(int? activityId) {
    if (!mounted || !access || AccountService.instance.account == null) return;
    final revision = accountRevision;
    select(0);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !access || revision != accountRevision) return;
      stacks[0].currentState?.push(MaterialPageRoute(
          builder: (c) => CommunityActivityScreen(
              initialActivityId: activityId,
              openPost: (id) => openActivityPost(c, id))));
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    if (widget.startupDrawing != null) {
      tab = 1;
      visited
        ..clear()
        ..add(tab);
    }
    accountRevision = AccountService.instance.sessionRevision;
    AccountService.instance.addListener(_identity);
    pushOpened = CommunityPush.instance.opened.listen(_openActivity);
    pushReceived = CommunityPush.instance.received.listen((activityId) {
      if (!mounted || !access || AccountService.instance.account == null) {
        return;
      }
      final revision = accountRevision;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(
              context.tr(pl: 'Nowe powiadomienie', en: 'New notification')),
          action: SnackBarAction(
              label: context.tr(pl: 'Otwórz', en: 'Open'),
              onPressed: () {
                if (mounted && revision == accountRevision) {
                  _openActivity(activityId);
                }
              })));
    });
    _readAccess();
    WidgetsBinding.instance.addPostFrameCallback((_) => _resumeDrawing());
  }

  Future<void> _readAccess() async {
    final revision = accountRevision;
    try {
      await Future.wait([
        LegalConsent.instance.load(),
        UserProfileService.instance.get(),
        AccountService.instance.load()
      ]);
    } catch (_) {
      // The offline tools remain available when storage is unavailable.
    }
    if (mounted && revision == accountRevision) {
      _syncAccess();
      if (access || AccountService.instance.account == null) {
        unawaited(CommunityPush.instance.restore().catchError((_) {}));
      }
    }
  }

  void _syncAccess() {
    if (access != hasCommunityAccess) {
      setState(() {
        access = hasCommunityAccess;
        for (final i in [0, 3]) {
          stacks[i] = GlobalKey<NavigatorState>();
        }
        accessGeneration++;
      });
    }
  }

  void _identity() {
    final next = AccountService.instance.sessionRevision;
    if (next == accountRevision) return;
    setState(() {
      accountRevision = next;
      // Drop nested project editors when their owner changes.
      stacks[2] = GlobalKey<NavigatorState>();
      // An unopened board only holds its welcome screen. Keep it alive so
      // the ongoing sign-in can finish the community consent step.
      if (access || AccountService.instance.account == null) {
        access = false;
        for (final i in [0, 3]) {
          stacks[i] = GlobalKey<NavigatorState>();
        }
        accessGeneration++;
      }
    });
    _readAccess();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) unawaited(_resumeDrawing());
    // OS permissions may have been withdrawn in system settings.
    if (state == AppLifecycleState.resumed && (access ||
        AccountService.instance.account == null)) {
      unawaited(CommunityPush.instance.restore().catchError((_) {}));
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    pushOpened?.cancel();
    pushReceived?.cancel();
    AccountService.instance.removeListener(_identity);
    super.dispose();
  }

  void select(int next) {
    _selected = true;
    _syncAccess();
    if (tab == next) {
      // Preserve unfinished edits when the active destination is tapped again.
      return;
    }
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() {
      tab = next;
      visited.add(next);
    });
  }

  Widget page(int index) {
    if (index == 1) return const HomeScreen();
    if (index == 4) return const ProfileScreen();
    if (index == 2) return const ProjectsScreen();
    if (index == 3) return _CommunityHub(access: access, onAccess: _syncAccess);
    return access
        ? const CommunityBoardScreen()
        : _BoardWelcome(section: BoardSection.feed, onAccess: _syncAccess);
  }

  @override
  Widget build(BuildContext context) {
    if (!kCommunityEnabled) return const HomeScreen();
    final tr = context.tr;
    final destinations = [
      (Icons.view_stream_outlined, tr(pl: 'Tablica', en: 'Board')),
      (Icons.handyman_outlined, tr(pl: 'Narzędzia', en: 'Tools')),
      (Icons.folder_outlined, tr(pl: 'Projekty', en: 'Projects')),
      (Icons.people_outline, tr(pl: 'Społeczność', en: 'Community')),
      (Icons.person_outline, tr(pl: 'Profil', en: 'Profile')),
    ];
    final tabWidth = MediaQuery.sizeOf(context).width / destinations.length;
    final theme = Theme.of(context);
    final labelStyle = theme.textTheme.labelMedium!.merge(
      theme.navigationBarTheme.labelTextStyle?.resolve({WidgetState.selected}),
    );
    var maxLabelScale = 1.5;
    for (final destination in destinations) {
      final painter = TextPainter(
        text: TextSpan(text: destination.$2, style: labelStyle),
        textDirection: Directionality.of(context),
      )..layout();
      maxLabelScale = maxLabelScale.clamp(
          0.0, (tabWidth - 8).clamp(1.0, double.infinity) / painter.width);
      painter.dispose();
    }
    return Scaffold(
      body: IndexedStack(index: tab, children: [
        for (int i = 0; i < destinations.length; i++)
          if (!visited.contains(i))
            const SizedBox.shrink()
          else
            TickerMode(
                enabled: tab == i,
                child: NavigatorPopHandler<Object?>(
                  enabled: tab == i,
                  onPopWithResult: (result) {
                    final nav = stacks[i].currentState;
                    if (tab == i && nav != null && nav.canPop()) {
                      unawaited(nav.maybePop(result));
                    }
                  },
                  child: HeroControllerScope.none(
                      child: WorkTabScope(
                    active: tab == i,
                    key: ValueKey(i == 1 || i == 2 || i == 4
                        ? 'work-$i'
                        : 'social-$i-$accessGeneration'),
                    child: Navigator(
                        key: stacks[i],
                        onGenerateInitialRoutes: i == 1 &&
                                (widget.startupDrawing != null || _drawing != null)
                            ? (_, __) => [
                                  MaterialPageRoute<void>(
                                    settings: const RouteSettings(name: '/'),
                                    builder: (_) => page(i),
                                  ),
                                  MaterialPageRoute<void>(
                                    settings: RouteSettings(
                                        name: _drawing?.name ?? 'tool:pid_model'),
                                    builder: _drawing?.builder ??
                                        (_) => PidModelPage(
                                            imagePath: widget.startupDrawing),
                                  ),
                                ]
                            : Navigator.defaultGenerateInitialRoutes,
                        onGenerateRoute: (_) =>
                            MaterialPageRoute<void>(builder: (_) => page(i))),
                  )),
                )),
      ]),
      bottomNavigationBar: DecoratedBox(
        decoration: BoxDecoration(
            border: Border(
                top: BorderSide(
                    color: Theme.of(context).colorScheme.outlineVariant))),
        child: MediaQuery.withClampedTextScaling(
          maxScaleFactor: maxLabelScale,
          child: NavigationBar(
            selectedIndex: tab,
            onDestinationSelected: select,
            destinations: [
              for (final d in destinations)
                NavigationDestination(icon: Icon(d.$1), label: d.$2)
            ],
          ),
        ),
      ),
    );
  }
}

class _CommunityHub extends StatefulWidget {
  const _CommunityHub({required this.access, required this.onAccess});
  final bool access;
  final VoidCallback onAccess;

  @override
  State<_CommunityHub> createState() => _CommunityHubState();
}

class _CommunityHubState extends State<_CommunityHub> {
  int index = 0;
  bool visitedSaved = false;

  @override
  Widget build(BuildContext context) {
    final tabs = Wrap(
      spacing: 8,
      children: [
        for (final (i, label) in [
          context.tr(pl: 'Ludzie', en: 'People'),
          context.tr(pl: 'Zapisane', en: 'Saved'),
        ].indexed)
          ChoiceChip(
            label: Text(label),
            selected: index == i,
            showCheckmark: false,
            onSelected: (_) {
              FocusManager.instance.primaryFocus?.unfocus();
              setState(() {
                index = i;
                if (i == 1) visitedSaved = true;
              });
            },
          ),
      ],
    );
    Widget section(BoardSection value) => widget.access
        ? CommunityBoardScreen(section: value, sectionTabs: tabs)
        : _BoardWelcome(section: value, onAccess: widget.onAccess, sectionTabs: tabs);

    return IndexedStack(index: index, children: [
      section(BoardSection.people),
      if (visitedSaved) section(BoardSection.saved),
    ]);
  }
}

class _BoardWelcome extends StatefulWidget {
  const _BoardWelcome({required this.section, required this.onAccess, this.sectionTabs});
  final Widget? sectionTabs;
  final BoardSection section;
  final VoidCallback onAccess;
  @override
  State<_BoardWelcome> createState() => _BoardWelcomeState();
}

class _BoardWelcomeState extends State<_BoardWelcome> {
  bool busy = false;
  Future<void> enter() async {
    setState(() => busy = true);
    try {
      if (await ensureCommunityAccess(context) && mounted) widget.onAccess();
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final tr = context.tr, theme = Theme.of(context);
    final (title, description) = switch (widget.section) {
      BoardSection.feed => (
          tr(pl: 'Tablica', en: 'Board'),
          tr(
              pl: 'Pokaż, nad czym pracujesz, lub zapytaj innych monterów i spawaczy.',
              en: 'Share your work or ask other pipefitters and welders a question.')
        ),
      BoardSection.people => (
          tr(pl: 'Ludzie', en: 'People'),
          tr(
              pl: 'Poznaj autorów wpisów i zajrzyj do ich profili zawodowych.',
              en: 'Meet the authors on the board and explore their trade profiles.')
        ),
      BoardSection.saved => (
          tr(pl: 'Zapisane wpisy', en: 'Saved posts'),
          tr(
              pl: 'Wróć do wpisów, które zapiszesz na tablicy.',
              en: 'Find the board posts you bookmarked.')
        ),
    };
    return Scaffold(
        appBar: AppBar(title: const Text('Fitter Welder Pro')),
        body: Align(
            alignment: Alignment.topCenter,
            child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 720),
                child: ListView(padding: const EdgeInsets.all(16), children: [
                  if (widget.sectionTabs != null) widget.sectionTabs!,
                  if (widget.sectionTabs == null || widget.section == BoardSection.saved)
                    Text(title, style: theme.textTheme.headlineMedium),
                  const SizedBox(height: 14),
                  Card(
                      clipBehavior: Clip.antiAlias,
                      child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            if (widget.section == BoardSection.feed)
                              Image.asset('assets/workshop/kolnierz.jpg',
                                  height: 172,
                                  fit: BoxFit.cover,
                                  semanticLabel: tr(
                                      pl: 'Kolano rury z kołnierzami',
                                      en: 'Pipe elbow with flanges')),
                            Padding(
                                padding: const EdgeInsets.all(18),
                                child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                          tr(
                                              pl: 'Społeczność fachowców',
                                              en: 'Trade community'),
                                          style: theme.textTheme.titleLarge),
                                      const SizedBox(height: 6),
                                      Text(description),
                                      const SizedBox(height: 14),
                                      FilledButton.icon(
                                          onPressed: busy ? null : enter,
                                          icon:
                                              const Icon(Icons.forum_outlined),
                                          label: Text(tr(
                                              pl: 'Otwórz społeczność',
                                              en: 'Open community'))),
                                    ])),
                          ])),
                  const ProductFeedbackTile(),
                ]))));
  }
}
