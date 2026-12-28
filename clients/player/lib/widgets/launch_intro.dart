import 'package:flutter/material.dart';

import '../theme.dart';
import 'app_logo.dart';

/// Both runApp calls use this root so startup can finish during the reveal.
class LaunchIntro extends StatefulWidget {
  const LaunchIntro({super.key, this.child});

  final Widget? child;

  @override
  State<LaunchIntro> createState() => _LaunchIntroState();
}

class _LaunchIntroState extends State<LaunchIntro>
    with SingleTickerProviderStateMixin {
  static const _hold = 0.8;
  static const _duration = Duration(milliseconds: 1200);
  late final _motion = AnimationController(vsync: this);

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final duration = appMotion(context, _duration);
    if (_motion.duration != duration) {
      _motion.duration = duration;
      _advance();
    }
  }

  @override
  void didUpdateWidget(LaunchIntro oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.child == null && widget.child != null) _advance();
  }

  void _advance() {
    if (_motion.duration == Duration.zero) {
      _motion.value = widget.child == null ? _hold : 1;
    } else if (widget.child == null) {
      _motion.animateTo(_hold);
    } else {
      // Preserve autofocus, but don't let OK activate a hidden control.
      final focus = FocusManager.instance;
      KeyEventResult block(KeyEvent _) => KeyEventResult.handled;
      focus.addEarlyKeyEventHandler(block);
      _motion
          .animateTo(1)
          .whenCompleteOrCancel(() => focus.removeEarlyKeyEventHandler(block));
    }
  }

  @override
  void dispose() {
    _motion.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Stack(
    textDirection: TextDirection.ltr,
    fit: StackFit.expand,
    children: [
      widget.child ?? const SizedBox.shrink(),
      AnimatedBuilder(
        animation: _motion,
        builder: (context, _) {
          final t = _motion.value;
          if (t == 1) return const SizedBox.shrink();
          final exit = const Interval(_hold, 1).transform(t);
          return BlockSemantics(
            child: ColoredBox(
              color: AppColors.ink.withValues(alpha: 1 - exit * exit),
              child: Directionality(
                textDirection: TextDirection.ltr,
                child: Center(child: _logo(t, exit)),
              ),
            ),
          );
        },
      ),
    ],
  );

  Widget _logo(double t, double exit) {
    final size = MediaQuery.sizeOf(context);
    final width = (size.width * 0.36)
        .clamp(240.0, 560.0)
        .clamp(0.0, size.width * 0.78);
    final light = const Interval(0, 0.28, curve: Curves.easeOut).transform(t);
    final reveal = const Interval(
      0.18,
      0.69,
      curve: Curves.easeInOut,
    ).transform(t);
    // The TV sits at 18.4% of the artwork, just before the wordmark at 32%.
    final offset = 0.316 * (1 - reveal);
    final edge = 0.32 + 0.84 * reveal;
    final flare = (1 - reveal) * light;
    return Opacity(
      opacity: light * (1 - Curves.easeOut.transform(exit)),
      child: Transform.scale(
        scale: 0.84 + 0.16 * light + 0.08 * exit,
        child: Stack(
          alignment: Alignment.center,
          children: [
            if (flare > 0)
              Transform.translate(
                offset: Offset(width * (edge + offset - 0.5), 0),
                child: Container(
                  width: width,
                  height: width,
                  decoration: BoxDecoration(
                    gradient: RadialGradient(
                      colors: [
                        AppColors.accent.withValues(alpha: 0.66 * flare),
                        AppColors.accent.withValues(alpha: 0.23 * flare),
                        Colors.transparent,
                      ],
                      stops: const [0, 0.24, 1],
                    ),
                  ),
                ),
              ),
            FractionalTranslation(
              translation: Offset(offset, 0),
              child: ShaderMask(
                blendMode: BlendMode.modulate,
                shaderCallback: (bounds) => LinearGradient(
                  begin: Alignment(edge * 2 - 1 - 0.4 * reveal, 0),
                  end: Alignment(edge * 2 - 1 + 0.01, 0),
                  colors: const [
                    Colors.white,
                    AppColors.accent,
                    Colors.transparent,
                  ],
                  stops: const [0, 0.68, 1],
                ).createShader(bounds),
                child: AppLogo(height: width / 4),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
