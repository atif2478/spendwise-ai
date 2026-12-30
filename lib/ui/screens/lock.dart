import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/pin.dart';
import '../theme.dart';
import '../widgets/common.dart';

/// Four-digit entry used both to unlock and to choose a new PIN.
class PinPad extends StatefulWidget {
  const PinPad({super.key, required this.title, required this.onDone, this.subtitle});
  final String title;
  final String? subtitle;

  /// Returns an error to show, or null when accepted.
  final Future<String?> Function(String pin) onDone;
  @override
  State<PinPad> createState() => _PinPadState();
}

class _PinPadState extends State<PinPad> {
  String _pin = '';
  String? _error;
  bool _busy = false;

  Future<void> _press(String d) async {
    if (_busy) return;
    HapticFeedback.selectionClick();
    if (d == '<') return setState(() => _pin = _pin.isEmpty ? '' : _pin.substring(0, _pin.length - 1));
    if (_pin.length == 4) return;
    setState(() { _pin += d; _error = null; });
    if (_pin.length < 4) return;
    setState(() => _busy = true);
    final error = await widget.onDone(_pin);
    if (!mounted) return;
    if (error != null) HapticFeedback.heavyImpact();
    setState(() { _busy = false; _error = error; _pin = ''; });
  }

  @override
  Widget build(BuildContext context) => SafeArea(
        child: Center(child: SingleChildScrollView(child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 320),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            IconBadge(Icons.lock_rounded, context.scheme.primary, size: 60),
            const SizedBox(height: 18),
            Text(widget.title, style: context.text.titleLarge, textAlign: TextAlign.center),
            const SizedBox(height: 6),
            SizedBox(height: 38, child: Text(_error ?? widget.subtitle ?? '', textAlign: TextAlign.center, style: context.text.bodySmall!.copyWith(color: _error == null ? null : context.scheme.error))),
            Semantics(
              label: '${_pin.length} of 4 digits entered', liveRegion: true,
              child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                for (var i = 0; i < 4; i++)
                  AnimatedContainer(
                    duration: const Duration(milliseconds: 120), width: 14, height: 14, margin: const EdgeInsets.all(8),
                    decoration: BoxDecoration(shape: BoxShape.circle, color: i < _pin.length ? context.scheme.primary : null, border: Border.all(color: i < _pin.length ? context.scheme.primary : context.colors.muted, width: 1.6)),
                  ),
              ]),
            ),
            const SizedBox(height: 22),
            for (final row in const [['1', '2', '3'], ['4', '5', '6'], ['7', '8', '9'], ['', '0', '<']])
              Row(children: [
                for (final d in row)
                  Expanded(child: SizedBox(height: 70, child: d.isEmpty ? null : TextButton(
                    style: TextButton.styleFrom(shape: const CircleBorder(), foregroundColor: context.scheme.onSurface), onPressed: () => _press(d),
                    child: d == '<' ? const Icon(Icons.backspace_outlined, semanticLabel: 'Delete digit') : Text(d, style: context.text.headlineSmall),
                  ))),
              ]),
          ]),
        ))),
      );
}

class LockScreen extends ConsumerStatefulWidget {
  const LockScreen({super.key});
  @override
  ConsumerState<LockScreen> createState() => _LockScreenState();
}

class _LockScreenState extends ConsumerState<LockScreen> {
  int _wrong = 0;
  DateTime? _until;

  @override
  Widget build(BuildContext context) => PopScope(
        canPop: false,
        child: Scaffold(body: PinPad(
          title: 'Enter your PIN',
          onDone: (pin) async {
            final wait = _until?.difference(DateTime.now()).inSeconds ?? 0;
            if (wait > 0) return 'Too many tries. Wait $wait seconds.';
            if (await ref.read(pinServiceProvider).check(pin)) {
              ref.read(lockProvider.notifier).unlock();
              return null;
            }
            // Waits grow with every wrong try after the fourth.
            if (++_wrong >= 5) {
              final seconds = 30 * (_wrong - 4);
              _until = DateTime.now().add(Duration(seconds: seconds));
              return 'Too many tries. Wait $seconds seconds.';
            }
            return 'That PIN isn\'t right.';
          },
        )),
      );
}

class SetPinScreen extends ConsumerStatefulWidget {
  const SetPinScreen({super.key});
  @override
  ConsumerState<SetPinScreen> createState() => _SetPinScreenState();
}

class _SetPinScreenState extends ConsumerState<SetPinScreen> {
  String? _first;
  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(),
        body: PinPad(
          title: _first == null ? 'Choose a 4-digit PIN' : 'Enter it once more',
          subtitle: 'There is no way to recover a forgotten PIN, so keep a backup.',
          onDone: (pin) async {
            if (_first == null) {
              setState(() => _first = pin);
              return null;
            }
            if (_first != pin) {
              setState(() => _first = null);
              return 'Those didn\'t match. Start again.';
            }
            await ref.read(pinServiceProvider).set(pin);
            if (context.mounted) {
              toast(context, 'App lock is on');
              Navigator.pop(context, true);
            }
            return null;
          },
        ),
      );
}
