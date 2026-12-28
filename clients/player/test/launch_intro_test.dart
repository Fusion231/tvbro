import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:iptvs/widgets/app_logo.dart';
import 'package:iptvs/widgets/launch_intro.dart';

void main() {
  const ready = LaunchIntro(child: SizedBox.expand());

  testWidgets('remote cannot select an option behind the intro', (
    tester,
  ) async {
    var selected = false;
    await tester.pumpWidget(
      LaunchIntro(
        child: Focus(
          autofocus: true,
          onKeyEvent: (_, event) {
            if (event is KeyDownEvent) selected = true;
            return KeyEventResult.handled;
          },
          child: const SizedBox.expand(),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 300));
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    expect(selected, isFalse);
    await tester.pump(const Duration(seconds: 1));
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    expect(selected, isTrue);
  });

  testWidgets('a fast start mounts the app behind a single intro', (
    tester,
  ) async {
    await tester.pumpWidget(const LaunchIntro());
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pumpWidget(ready);
    final app = tester.element(find.byWidget(ready.child!));
    await tester.pump(const Duration(milliseconds: 700));
    expect(find.byType(AppLogo), findsOneWidget);
    await tester.pump(const Duration(milliseconds: 210));
    expect(find.byType(AppLogo), findsNothing);
    expect(tester.element(find.byWidget(ready.child!)), same(app));
    await tester.pumpWidget(const LaunchIntro(child: SizedBox.shrink()));
    expect(find.byType(AppLogo), findsNothing);
  });

  testWidgets('slow startup holds the logo and only fades on readiness', (
    tester,
  ) async {
    await tester.pumpWidget(const LaunchIntro());
    await tester.pump(const Duration(seconds: 3));
    expect(find.byType(AppLogo), findsOneWidget);
    await tester.pumpWidget(ready);
    expect(find.byType(AppLogo), findsOneWidget);
    await tester.pump(const Duration(milliseconds: 260));
    expect(find.byType(AppLogo), findsNothing);
  });

  testWidgets('reduced motion shows a static logo with no extra wait', (
    tester,
  ) async {
    Widget reduced(Widget child) => MediaQuery(
      data: const MediaQueryData(disableAnimations: true),
      child: child,
    );
    await tester.pumpWidget(reduced(const LaunchIntro()));
    expect(find.byType(AppLogo), findsOneWidget);
    await tester.pumpWidget(reduced(ready));
    expect(find.byType(AppLogo), findsNothing);
    expect(find.byWidget(ready.child!), findsOneWidget);
  });
}
