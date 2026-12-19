/// Who you are connected to, how good the link is, and the way out.
library;

import 'package:flutter/material.dart';

import '../../l10n/app_strings.dart';
import 'session_policy.dart';

class SessionBar extends StatelessWidget {
  const SessionBar({
    super.key,
    required this.title,
    required this.quality,
    required this.rttMs,
    required this.interrupted,
    required this.onFullScreen,
    required this.onDisconnect,
    this.toolbar,
  });
  final String title;
  final LinkQuality quality;
  final int rttMs;
  final bool interrupted;
  final VoidCallback? onFullScreen;
  final VoidCallback onDisconnect;

  /// Beside the status when there is room, else below it.
  final Widget? toolbar;

  Widget _quality() {
    final (icon, color, label) = interrupted
        ? (
            Icons.signal_cellular_connected_no_internet_0_bar,
            Colors.redAccent,
            'remote.interrupted',
          )
        : switch (quality) {
            LinkQuality.good => (
                Icons.signal_cellular_alt,
                Colors.greenAccent,
                'remote.linkGood',
              ),
            LinkQuality.fair => (
                Icons.signal_cellular_alt_2_bar,
                Colors.amberAccent,
                'remote.linkFair',
              ),
            LinkQuality.poor => (
                Icons.signal_cellular_alt_1_bar,
                Colors.redAccent,
                'remote.linkPoor',
              ),
            LinkQuality.unknown => (
                Icons.signal_cellular_0_bar,
                Colors.white54,
                'remote.linkUnknown',
              ),
          };
    final text = interrupted || quality == LinkQuality.unknown
        ? L10n.t(label)
        : '${L10n.t(label)} · $rttMs ms';
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon, size: 16, color: color),
        const SizedBox(width: 4),
        Flexible(
          child: Text(
            text,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(color: Colors.white70, fontSize: 12),
          ),
        ),
      ],
    );
  }

  Widget _status() => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(color: Colors.white, fontSize: 13),
          ),
          _quality(),
        ],
      );

  Widget _buttons() => Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          IconButton(
            icon: const Icon(Icons.fullscreen, color: Colors.white),
            tooltip: L10n.t('remote.fullScreen'),
            onPressed: onFullScreen,
          ),
          IconButton.filled(
            style: IconButton.styleFrom(backgroundColor: Colors.red.shade700),
            icon: const Icon(Icons.call_end, color: Colors.white),
            tooltip: L10n.t('remote.disconnect'),
            onPressed: onDisconnect,
          ),
        ],
      );

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        child: LayoutBuilder(
          builder: (context, constraints) {
            final status = Expanded(child: _status());
            if (constraints.maxWidth >= 600) {
              return Row(
                children: [
                  status,
                  if (toolbar != null) toolbar!,
                  const SizedBox(width: 12),
                  _buttons(),
                ],
              );
            }
            return Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(children: [status, _buttons()]),
                if (toolbar != null) ...[const SizedBox(height: 4), toolbar!],
              ],
            );
          },
        ),
      );
}

/// The only control left in full screen. It can be dragged out of the way.
class ExitFullScreenButton extends StatefulWidget {
  const ExitFullScreenButton({super.key, required this.onPressed});
  final VoidCallback onPressed;

  @override
  State<ExitFullScreenButton> createState() => _ExitFullScreenButtonState();
}

class _ExitFullScreenButtonState extends State<ExitFullScreenButton> {
  static const _size = 44.0;
  Offset? _position;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
        builder: (context, constraints) {
          final maxX = (constraints.maxWidth - _size).clamp(0.0, 1e6);
          final maxY = (constraints.maxHeight - _size).clamp(0.0, 1e6);
          final position = _position ?? Offset(maxX - 8, 8);
          return Stack(
            children: [
              Positioned(
                left: position.dx.clamp(0, maxX),
                top: position.dy.clamp(0, maxY),
                child: GestureDetector(
                  onPanUpdate: (details) => setState(
                    () => _position = Offset(
                      (position.dx + details.delta.dx).clamp(0, maxX),
                      (position.dy + details.delta.dy).clamp(0, maxY),
                    ),
                  ),
                  child: IconButton(
                    style: IconButton.styleFrom(
                      backgroundColor: Colors.black54,
                      fixedSize: const Size.square(_size),
                    ),
                    icon:
                        const Icon(Icons.fullscreen_exit, color: Colors.white),
                    tooltip: L10n.t('remote.exitFullScreen'),
                    onPressed: widget.onPressed,
                  ),
                ),
              ),
            ],
          );
        },
      );
}
