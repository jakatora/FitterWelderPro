part of 'pid_saved_drawings.dart';

Future<String?> comparePidSources(
    BuildContext context, List<PidComparisonSheet> sheets, String selected) {
  FocusScope.of(context).unfocus();
  final start = sheets.indexWhere((s) => s.id == selected);
  if (start < 0 || sheets.length < 2) return Future.value();
  return Navigator.push(
      context,
      ownerBoundPageRoute<String>(
          builder: (_) => _SourceComparison(sheets: sheets, start: start)));
}

/// Compare only the printed sources. Personal arrows and notes belong to
/// one particular drawing and are shown only after explicitly opening it.
class _SourceComparison extends StatefulWidget {
  const _SourceComparison({required this.sheets, required this.start});
  final List<PidComparisonSheet> sheets;
  final int start;

  @override
  State<_SourceComparison> createState() => _SourceComparisonState();
}

class _SourceComparisonState extends State<_SourceComparison> {
  final _view = TransformationController();
  final _viewport = GlobalKey();
  late final _owner = LocalRecordOwner.capture();
  late int _index = widget.start;
  ui.Image? _image;
  (int, int, int)? _geometry;
  bool _failed = false;
  int _loadId = 0;

  @override
  void initState() {
    super.initState();
    _load(_index);
  }

  @override
  void dispose() {
    _view.dispose();
    _image?.dispose();
    super.dispose();
  }

  Future<void> _load(int index) async {
    if (index < 0 || index >= widget.sheets.length) return;
    if (_loadId != 0 && index == _index && !_failed) return;
    final token = ++_loadId;
    final sheet = widget.sheets[index];
    _image?.dispose();
    setState(() {
      _index = index;
      _image = null;
      _failed = false;
    });
    try {
      final owner = await _owner;
      if (!mounted || token != _loadId) return;
      final (bytes, turns) = await PidStore.comparisonImage(sheet.id, owner);
      if (!mounted || token != _loadId) return;
      owner.requireCurrent();
      final next = await _decode(await ui.ImmutableBuffer.fromUint8List(bytes));
      if (!mounted || token != _loadId || !owner.isCurrent) {
        next.dispose();
        return;
      }
      final geometry = (next.width, next.height, turns);
      if (geometry != _geometry) _view.value = Matrix4.identity();
      setState(() {
        _geometry = geometry;
        _image = next;
      });
    } catch (_) {
      if (mounted && token == _loadId) setState(() => _failed = true);
    }
  }

  Future<ui.Image> _decode(ui.ImmutableBuffer buffer) async {
    ui.ImageDescriptor? descriptor;
    ui.Codec? codec;
    try {
      descriptor = await ui.ImageDescriptor.encoded(buffer);
      if (descriptor.width * descriptor.height > 16000000) {
        throw const FormatException('resolution');
      }
      codec = await descriptor.instantiateCodec();
      return (await codec.getNextFrame()).image;
    } finally {
      codec?.dispose();
      descriptor?.dispose();
      buffer.dispose();
    }
  }

  void _zoom(double factor) {
    final size = _viewport.currentContext?.size;
    if (size == null || size.isEmpty) return;
    final center = size.center(Offset.zero);
    final point = _view.toScene(center);
    final scale = (_view.value.getMaxScaleOnAxis() * factor).clamp(1.0, 12.0);
    final dx =
        (center.dx - point.dx * scale).clamp(size.width * (1 - scale), 0.0);
    final dy =
        (center.dy - point.dy * scale).clamp(size.height * (1 - scale), 0.0);
    _view.value = Matrix4.identity()
      ..translateByDouble(dx, dy, 0, 1)
      ..scaleByDouble(scale, scale, 1, 1);
  }

  @override
  Widget build(BuildContext context) {
    // A second tap before rebuild still belongs to the displayed sheet.
    final displayed = _index;
    final sheet = widget.sheets[displayed];
    final total = widget.sheets.length;
    final image = _image;
    String tr(String pl, String en) => context.tr(pl: pl, en: en);
    return Scaffold(
      appBar: AppBar(title: Text(tr('Porównaj zdjęcia', 'Compare photos'))),
      body: SafeArea(
          child: Column(children: [
        Row(children: [
          IconButton(
              key: const Key('pid-comparison-prev'),
              tooltip: tr('Poprzednie zdjęcie', 'Previous photo'),
              onPressed: _index == 0 ? null : () => _load(displayed - 1),
              icon: const Icon(Icons.chevron_left)),
          Expanded(
              child: Column(children: [
            Semantics(
                liveRegion: true,
                child: Text('${_index + 1} / $total   ·   #${sheet.code}',
                    style: Theme.of(context).textTheme.titleSmall)),
            PidSourceName(sheet.file),
          ])),
          IconButton(
              key: const Key('pid-comparison-next'),
              tooltip: tr('Następne zdjęcie', 'Next photo'),
              onPressed:
                  _index + 1 == total ? null : () => _load(displayed + 1),
              icon: const Icon(Icons.chevron_right))
        ]),
        const SizedBox(height: 8),
        Expanded(child: Builder(builder: (context) {
          if (image == null) {
            return Center(
                child: _failed
                    ? TextButton.icon(
                        onPressed: () => _load(_index),
                        icon: const Icon(Icons.refresh),
                        label: Text(tr('Brak podglądu. Ponów',
                            'Preview unavailable. Retry')))
                    : const CircularProgressIndicator());
          }
          return Column(children: [
            Expanded(
                child: ColoredBox(
                    key: _viewport,
                    color: Colors.white,
                    child: InteractiveViewer(
                      maxScale: 12,
                      transformationController: _view,
                      child: SizedBox.expand(
                          child: RotatedBox(
                              quarterTurns: _geometry!.$3,
                              child: RawImage(
                                  key: const Key('pid-comparison-image'),
                                  image: image,
                                  fit: BoxFit.contain,
                                  filterQuality: FilterQuality.medium))),
                    ))),
            Padding(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                child: Row(children: [
                  IconButton(
                      key: const Key('pid-comparison-minus'),
                      tooltip: tr('Pomniejsz', 'Zoom out'),
                      onPressed: () => _zoom(.5),
                      icon: const Icon(Icons.zoom_out)),
                  IconButton(
                      key: const Key('pid-comparison-zoom'),
                      tooltip: tr('Powiększ', 'Zoom in'),
                      onPressed: () => _zoom(2),
                      icon: const Icon(Icons.zoom_in)),
                  IconButton(
                      key: const Key('pid-comparison-fit'),
                      tooltip: tr('Cały rysunek', 'Fit drawing'),
                      onPressed: () => _view.value = Matrix4.identity(),
                      icon: const Icon(Icons.fit_screen)),
                  Expanded(
                      child: Align(
                          alignment: Alignment.centerRight,
                          child: FilledButton(
                              key: const Key('pid-comparison-open'),
                              onPressed: () {
                                if (identical(_image, image)) {
                                  Navigator.pop(context, sheet.id);
                                }
                              },
                              child: Text(tr('Otwórz', 'Open'))))),
                ])),
          ]);
        })),
      ])),
    );
  }
}
