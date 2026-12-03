import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:iptvs/data/provider_stream_gate.dart';
import 'package:iptvs/data/device_class.dart';
import 'package:iptvs/player/multiview_controller.dart';
import 'package:iptvs/screens/multiview_screen.dart';
import 'package:iptvs/sources/source.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';

const _deviceChannel = MethodChannel('iptvs/device');
const _videoChannel = MethodChannel('com.alexmercerind/media_kit_video');
const _windowFullscreenKey = ValueKey('multiview-window-fullscreen');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  tearDown(() => debugIsTelevision = false);

  test(
    'MultiViewController applies the requested fit to its video widget',
    () async {
      final controller = MultiViewController(
        resolve: (_) async => const StreamInfo(
          url: 'https://provider.test/live.m3u8',
          headers: {},
        ),
        hasAccess: () async => true,
        providerStreamGate: ProviderStreamGate(),
        createPlayer: () => Player(platformPlayer: _FitFakePlayer()),
        createVideoController: (_) => _FitVideoController(),
      );
      addTearDown(() async {
        await controller.close();
        controller.dispose();
      });
      expect(
        (await controller.open(
          0,
          const Channel(id: '1', name: 'Sport 1'),
        )).opened,
        isTrue,
      );
      final dynamic getVideo = controller.videoAt;
      Widget? video;
      Object? error;
      try {
        video = getVideo(0, fit: BoxFit.cover) as Widget?;
      } catch (caught) {
        error = caught;
      }

      expect(error, isNull);
      expect(video, isA<Video>());
      expect((video! as Video).fit, BoxFit.cover);
    },
  );

  testWidgets('Windows stays windowed until fullscreen is requested', (
    tester,
  ) async {
    final calls = <String>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_videoChannel, (call) async {
          calls.add(call.method);
          return null;
        });
    addTearDown(
      () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(_videoChannel, null),
    );
    final controller = _Controller();

    await _showScreen(tester, controller);
    expect(controller.videoFits[0].last, BoxFit.contain);
    expect(controller.videoFits[1].last, BoxFit.contain);

    expect(calls, isEmpty);
    final control = find.byKey(_windowFullscreenKey);
    final button = tester.widget<IconButton>(control);
    button.focusNode!.requestFocus();
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter, platform: 'windows');
    await tester.pumpAndSettle();
    expect(calls, ['Utils.EnterNativeFullscreen']);

    await tester.sendKeyEvent(LogicalKeyboardKey.escape, platform: 'windows');
    await tester.pumpAndSettle();
    expect(calls, [
      'Utils.EnterNativeFullscreen',
      'Utils.ExitNativeFullscreen',
    ]);
    expect(find.byType(MultiViewScreen), findsOneWidget);
    expect(controller.closedSlots, isEmpty);

    await tester.tap(control);
    await tester.pumpAndSettle();
    await tester.pumpWidget(const MaterialApp(home: SizedBox.shrink()));
    await tester.pump();

    expect(calls, [
      'Utils.EnterNativeFullscreen',
      'Utils.ExitNativeFullscreen',
      'Utils.EnterNativeFullscreen',
      'Utils.ExitNativeFullscreen',
    ]);
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  testWidgets('the remote can adjust one pane directly without cropping by default', (
    tester,
  ) async {
    final controller = _Controller();
    await _showScreen(tester, controller);
    final aspect = find.byKey(const ValueKey('multiview-aspect-0'));
    final audio = find.byKey(const ValueKey('multiview-audio-0'));
    tester.widget<IconButton>(audio).focusNode!.requestFocus();
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pump();

    expect(tester.widget<IconButton>(aspect).focusNode!.hasPrimaryFocus, isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await tester.pumpAndSettle();
    expect(controller.videoFits[0].last, BoxFit.cover);
    expect(controller.videoFits[1].last, BoxFit.contain);
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  testWidgets('Android hides system bars only when fullscreen is requested', (
    tester,
  ) async {
    final calls = <bool>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_deviceChannel, (call) async {
          expect(call.method, 'setMultiViewFullscreen');
          calls.add(call.arguments as bool);
          return true;
        });
    addTearDown(
      () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(_deviceChannel, null),
    );
    final controller = _Controller();

    await _showScreen(tester, controller);
    expect(calls, isEmpty);
    final control = find.byKey(_windowFullscreenKey);
    await tester.tap(control);
    await tester.pumpAndSettle();
    expect(calls, [true]);

    await tester.tap(control);
    await tester.pumpAndSettle();
    expect(calls, [true, false]);

    await tester.pumpWidget(const MaterialApp(home: SizedBox.shrink()));
    await tester.pump();

    expect(calls, [true, false]);
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  testWidgets('missing Android fullscreen plugin leaves MultiView usable', (
    tester,
  ) async {
    final controller = _Controller();

    await _showScreen(tester, controller);
    await tester.tap(find.byKey(_windowFullscreenKey));
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('multiview-panel-0')), findsOneWidget);
    expect(find.byKey(const ValueKey('multiview-panel-1')), findsOneWidget);
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  testWidgets('Windows defaults to equal tiles and can toggle the inset', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1280, 720);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final controller = _Controller();

    await _showScreen(tester, controller);

    final initialMain = tester.getRect(
      find.byKey(const ValueKey('multiview-panel-0')),
    );
    final initialSecond = tester.getRect(
      find.byKey(const ValueKey('multiview-panel-1')),
    );
    expect(
      initialMain.width * initialMain.height,
      closeTo(initialSecond.width * initialSecond.height, 1),
    );
    expect(find.byType(AppBar), findsNothing);
    final topBar = tester.getRect(
      find.byKey(const ValueKey('multiview-top-bar')),
    );
    expect(topBar.overlaps(initialMain), isTrue);
    expect(topBar.overlaps(initialSecond), isFalse);
    expect(topBar.top, initialMain.top + 10);

    await tester.tap(find.byKey(const ValueKey('multiview-layout-toggle')));
    await tester.pumpAndSettle();
    final insetMain = tester.getRect(
      find.byKey(const ValueKey('multiview-panel-0')),
    );
    final insetSecond = tester.getRect(
      find.byKey(const ValueKey('multiview-panel-1')),
    );
    expect(
      insetMain.width * insetMain.height,
      greaterThan(insetSecond.width * insetSecond.height * 3),
    );

    await tester.tap(find.byKey(const ValueKey('multiview-audio-1')));
    await tester.pump();
    expect(controller.audioSlot, 1);
    final afterAudio = tester.getRect(
      find.byKey(const ValueKey('multiview-panel-0')),
    );
    expect(
      afterAudio.width * afterAudio.height,
      closeTo(insetMain.width * insetMain.height, 1),
    );
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  testWidgets('Android portrait stacks both video panels edge to edge', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final controller = _Controller();

    await _showScreen(tester, controller);

    final first = tester.getRect(
      find.byKey(const ValueKey('multiview-panel-0')),
    );
    final second = tester.getRect(
      find.byKey(const ValueKey('multiview-panel-1')),
    );
    expect(first.center.dy, lessThan(second.center.dy));
    expect(first.width, greaterThan(350));
    expect(second.width, greaterThan(350));
    final topBar = tester.getRect(
      find.byKey(const ValueKey('multiview-top-bar')),
    );
    expect(topBar.overlaps(first), isTrue);
    expect(topBar.overlaps(second), isFalse);
    expect(
      topBar.overlaps(
        tester.getRect(find.byKey(const ValueKey('multiview-pane-change-0'))),
      ),
      isFalse,
    );
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  testWidgets('fullscreen and Back preserve both keyed sessions and audio', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1280, 720);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final lifecycle = _SurfaceLifecycle();
    final controller = _Controller(lifecycle: lifecycle);

    await _showScreen(tester, controller);
    await tester.tap(find.byKey(const ValueKey('multiview-layout-toggle')));
    await tester.pumpAndSettle();
    final before = tester.getRect(
      find.byKey(const ValueKey('multiview-panel-1')),
    );

    await tester.tap(find.byKey(const ValueKey('multiview-audio-1')));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('multiview-fullscreen-1')));
    await tester.pumpAndSettle();

    expect(controller.channelAt(0), same(controller.channels[0]));
    expect(controller.channelAt(1), same(controller.channels[1]));
    expect(controller.openCalls, isEmpty);
    expect(controller.closedSlots, isEmpty);
    expect(controller.audioSlot, 1);
    expect(controller.videoFits[1].last, BoxFit.contain);
    expect(lifecycle.mounted, [1, 1]);
    expect(lifecycle.disposed, [0, 0]);

    await tester.tap(find.byKey(const ValueKey('multiview-back')));
    await tester.pumpAndSettle();

    expect(controller.channelAt(0), same(controller.channels[0]));
    expect(controller.channelAt(1), same(controller.channels[1]));
    expect(controller.openCalls, isEmpty);
    expect(controller.closedSlots, isEmpty);
    expect(controller.audioSlot, 1);
    expect(lifecycle.mounted, [1, 1]);
    expect(lifecycle.disposed, [0, 0]);
    final after = tester.getRect(
      find.byKey(const ValueKey('multiview-panel-1')),
    );
    expect(after, before);
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  testWidgets('Supporter access is rechecked while one pane is fullscreen', (
    tester,
  ) async {
    final controller = _Controller()..accessAllowed = false;

    await _showScreen(tester, controller);
    await tester.tap(find.byKey(const ValueKey('multiview-fullscreen-1')));
    await tester.pumpAndSettle();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();

    expect(controller.accessChecks, 1);
    expect(controller.closedSlots, [1]);
    expect(controller.channelAt(0), same(controller.channels[0]));
    expect(controller.channelAt(1), isNull);
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  testWidgets('IME hide reapply is canceled when the route is disposed', (
    tester,
  ) async {
    final calls = <bool>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_deviceChannel, (call) async {
          calls.add(call.arguments as bool);
          return true;
        });
    addTearDown(
      () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(_deviceChannel, null),
    );
    final controller = _Controller();

    await _showScreen(tester, controller);
    await tester.tap(find.byKey(_windowFullscreenKey));
    await tester.pumpAndSettle();
    tester.view.viewInsets = const FakeViewPadding(bottom: 320);
    await tester.pump();
    tester.view.viewInsets = FakeViewPadding.zero;
    await tester.pump();
    await tester.pumpWidget(const MaterialApp(home: SizedBox.shrink()));
    await tester.pump(const Duration(milliseconds: 400));

    expect(calls, [true, false]);
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));
}

Future<void> _showScreen(WidgetTester tester, _Controller controller) async {
  await tester.pumpWidget(
    MaterialApp(
      home: MultiViewScreen(
        controller: controller,
        channels: controller.channels,
      ),
    ),
  );
  await tester.pump();
}

class _Controller extends MultiViewController {
  _Controller({this.lifecycle})
    : channels = [
        Channel(id: '1', name: 'Sport 1'),
        Channel(id: '2', name: 'Tennis Live'),
      ],
      super(
        resolve: (_) => Future.error(
          StateError('The UI must not resolve channels during layout changes.'),
        ),
        hasAccess: () async => true,
      );

  final List<Channel> channels;
  final _SurfaceLifecycle? lifecycle;
  final List<(int, Channel)> openCalls = [];
  final List<int> closedSlots = [];
  final List<MultiViewOpenStatus?> _errors = [null, null];
  late final List<Channel?> _activeChannels = List<Channel?>.of(channels);
  final videoFits = [<BoxFit>[], <BoxFit>[]];
  bool accessAllowed = true;
  int accessChecks = 0;
  int? _audioSlot = 0;

  @override
  Channel? channelAt(int slot) => _activeChannels[slot];

  @override
  Widget? videoAt(int slot, {BoxFit fit = BoxFit.contain}) {
    videoFits[slot].add(fit);
    return lifecycle == null
        ? ColoredBox(color: slot == 0 ? Colors.red : Colors.blue)
        : _SurfaceProbe(slot: slot, lifecycle: lifecycle!);
  }

  @override
  MultiViewOpenStatus? errorAt(int slot) => _errors[slot];

  @override
  bool get opening => false;

  @override
  int? get audioSlot => _audioSlot;

  @override
  Future<MultiViewOpenResult> open(int slot, Channel channel) async {
    openCalls.add((slot, channel));
    _activeChannels[slot] = channel;
    return const MultiViewOpenResult(MultiViewOpenStatus.failed);
  }

  @override
  Future<bool> hasActiveAccess() async {
    accessChecks++;
    return accessAllowed;
  }

  @override
  Future<void> selectAudio(int slot) async {
    _audioSlot = slot;
    notifyListeners();
  }

  @override
  Future<void> closeSlot(int slot) async {
    closedSlots.add(slot);
    _activeChannels[slot] = null;
    notifyListeners();
  }

  @override
  Future<void> close() async {}
}

class _SurfaceLifecycle {
  final mounted = [0, 0];
  final disposed = [0, 0];
}

class _SurfaceProbe extends StatefulWidget {
  const _SurfaceProbe({required this.slot, required this.lifecycle});

  final int slot;
  final _SurfaceLifecycle lifecycle;

  @override
  State<_SurfaceProbe> createState() => _SurfaceProbeState();
}

class _SurfaceProbeState extends State<_SurfaceProbe> {
  @override
  void initState() {
    super.initState();
    widget.lifecycle.mounted[widget.slot]++;
  }

  @override
  void dispose() {
    widget.lifecycle.disposed[widget.slot]++;
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ColoredBox(
    key: ValueKey('multiview-test-surface-${widget.slot}'),
    color: widget.slot == 0 ? Colors.red : Colors.blue,
  );
}

class _FitVideoController implements VideoController {
  @override
  final platform = Completer<PlatformVideoController>();

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FitFakePlayer extends PlatformPlayer {
  _FitFakePlayer() : super(configuration: const PlayerConfiguration());

  @override
  Future<void> open(Playable playable, {bool play = true}) async {}

  @override
  Future<void> setVolume(double volume) async {}

  @override
  Future<void> stop() async {}

  @override
  Future<void> dispose() async => super.dispose();
}
