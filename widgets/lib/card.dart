// 提供带按压反馈的交互卡片。 / Provide interactive cards with press feedback.

import 'package:flutter/material.dart';

// 提供带按压反馈的交互卡片。

/// A wrapper that applies a subtle scale-down animation on press (0.97 scale).
///
/// 提供[onTap]时，由组件处理完整点击手势（缩放和回调）。 [onTap]为空时，只提供缩放动画，并让点击透传到子组件（例如InkWell）。
/// When [onTap] is provided, it handles the full tap gesture (scale + callback).
/// When [onTap] is null, it only provides the scale animation and lets taps
/// pass through to child widgets (e.g. InkWell).
class PressableCard extends StatefulWidget {
  const PressableCard({super.key, required this.child, this.onTap});

  final Widget child;
  final VoidCallback? onTap;

  @override
  State<PressableCard> createState() => _PressableCardState();
}

class _PressableCardState extends State<PressableCard>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;
  late final Animation<double> _scaleAnimation;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 100),
      reverseDuration: const Duration(milliseconds: 150),
    );
    _scaleAnimation = Tween<double>(
      begin: 1.0,
      end: 0.97,
    ).animate(CurvedAnimation(parent: _controller, curve: Curves.easeInOut));
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _onTapDown(TapDownDetails _) {
    _controller.forward();
  }

  void _onTapUp(TapUpDetails _) {
    _controller.reverse();
    widget.onTap?.call();
  }

  void _onTapCancel() {
    _controller.reverse();
  }

  void _onPointerDown(PointerDownEvent _) {
    _controller.forward();
  }

  void _onPointerUp(PointerUpEvent _) {
    _controller.reverse();
  }

  void _onPointerCancel(PointerCancelEvent _) {
    _controller.reverse();
  }

  @override
  Widget build(BuildContext context) {
    final animated = AnimatedBuilder(
      animation: _scaleAnimation,
      builder: (context, child) {
        return Transform.scale(scale: _scaleAnimation.value, child: child);
      },
      child: widget.child,
    );

    // 提供onTap时，使用GestureDetector处理完整点击手势。 / When onTap is provided, use GestureDetector for the full tap gesture.
    if (widget.onTap != null) {
      return GestureDetector(
        onTapDown: _onTapDown,
        onTapUp: _onTapUp,
        onTapCancel: _onTapCancel,
        child: animated,
      );
    }

    // onTap为空时，使用Listener，使点击可以透传到子组件。 / When onTap is null, use Listener so taps pass through to children.
    return Listener(
      onPointerDown: _onPointerDown,
      onPointerUp: _onPointerUp,
      onPointerCancel: _onPointerCancel,
      child: animated,
    );
  }
}
