import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../ble/ble_command_request.dart';
import '../ble/ble_controller.dart';
import '../ble/pairing_pin.dart';

class BleSecuritySettings extends StatelessWidget {
  const BleSecuritySettings({super.key, required this.controller});

  final BleController controller;

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: const Text('Settings')),
        body: SafeArea(
          child: ListenableBuilder(
            listenable: controller,
            builder: (context, _) => Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 640),
                child: controller.needsPinReconnect
                    ? ListView(
                        padding: const EdgeInsets.all(16),
                        children: [
                          PinRestartNotice(
                              restarting: controller.isPinRestarting),
                        ],
                      )
                    : PairingPinForm(controller: controller),
              ),
            ),
          ),
        ),
      );
}

class PairingPinForm extends StatefulWidget {
  const PairingPinForm({
    super.key,
    required this.controller,
    this.requiredChange = false,
  });

  final BleController controller;
  final bool requiredChange;

  @override
  State<PairingPinForm> createState() => _PairingPinFormState();
}

class _PairingPinFormState extends State<PairingPinForm> {
  final _form = GlobalKey<FormState>();
  final _current = TextEditingController();
  final _new = TextEditingController();
  final _confirmation = TextEditingController();
  bool _visible = false;
  bool _submitting = false;
  String? _error;

  @override
  void dispose() {
    _current.dispose();
    _new.dispose();
    _confirmation.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_submitting ||
        !widget.controller.canChangePairingPin ||
        !_form.currentState!.validate()) {
      return;
    }
    FocusScope.of(context).unfocus();
    final currentPin = _current.text;
    final newPin = _new.text;
    setState(() {
      _submitting = true;
      _visible = false;
      _error = null;
      _current.clear();
      _new.clear();
      _confirmation.clear();
    });
    try {
      await widget.controller.changePairingPin(currentPin, newPin);
    } on BleCommandException catch (error) {
      if (mounted) setState(() => _error = error.message);
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  Widget _pinField(
    String label,
    TextEditingController controller,
    FormFieldValidator<String> validator,
  ) =>
      TextFormField(
        controller: controller,
        decoration: InputDecoration(
          labelText: label,
          errorMaxLines: 2,
          border: const OutlineInputBorder(),
        ),
        enabled: !_submitting,
        obscureText: !_visible,
        keyboardType: TextInputType.number,
        maxLength: 6,
        inputFormatters: [FilteringTextInputFormatter.digitsOnly],
        autocorrect: false,
        enableSuggestions: false,
        enableIMEPersonalizedLearning: false,
        enableInteractiveSelection: false,
        validator: validator,
      );

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Form(
      key: _form,
      child: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          if (!widget.requiredChange)
            Text('BLE Security', style: theme.textTheme.titleLarge),
          if (widget.requiredChange)
            const Text(
                'Smart Bell requires a new pairing PIN before you can use its controls.')
          else
            const Text('Change the Bluetooth pairing PIN for this Smart Bell.'),
          const SizedBox(height: 16),
          _pinField(
            'Current PIN',
            _current,
            (value) => PairingPin.isValid(value ?? '')
                ? null
                : 'Enter the six-digit current PIN.',
          ),
          _pinField(
            'New PIN',
            _new,
            (value) => PairingPin.validateNew(_current.text, value ?? ''),
          ),
          _pinField(
            'Confirm New PIN',
            _confirmation,
            (value) {
              if (!PairingPin.isValid(value ?? '')) {
                return 'Confirm the six-digit new PIN.';
              }
              return value == _new.text ? null : 'The new PINs must match.';
            },
          ),
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: TextButton.icon(
              onPressed: _submitting
                  ? null
                  : () => setState(() => _visible = !_visible),
              icon: Icon(_visible
                  ? Icons.visibility_off_outlined
                  : Icons.visibility_outlined),
              label: Text(_visible ? 'Hide PINs' : 'Show PINs'),
            ),
          ),
          FilledButton(
            onPressed: _submitting || !widget.controller.canChangePairingPin
                ? null
                : _submit,
            child: Text(_submitting ? 'Changing PIN…' : 'Change PIN'),
          ),
          if (_submitting) const LinearProgressIndicator(),
          if (_error != null)
            Semantics(
              liveRegion: true,
              child: Text(_error!,
                  style: TextStyle(color: theme.colorScheme.error)),
            ),
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: TextButton(
              onPressed: _submitting ? null : () => showPairingPinHelp(context),
              child: const Text('Forgot Pairing PIN?'),
            ),
          ),
          if (widget.requiredChange)
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: OutlinedButton(
                onPressed: _submitting ? null : widget.controller.disconnect,
                child: const Text('Disconnect'),
              ),
            ),
        ],
      ),
    );
  }
}

class PinRestartNotice extends StatelessWidget {
  const PinRestartNotice({super.key, required this.restarting});

  final bool restarting;

  @override
  Widget build(BuildContext context) => Card(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('Pairing PIN saved',
                  style: Theme.of(context).textTheme.titleMedium),
              const SizedBox(height: 8),
              if (restarting) ...[
                const Text('Smart Bell will restart in about six seconds.'),
                const SizedBox(height: 8),
                const LinearProgressIndicator(
                    semanticsLabel: 'Waiting for Smart Bell to restart'),
                const SizedBox(height: 8),
              ],
              const Text(
                  'After it restarts, reconnect and enter your new PIN in the Android pairing prompt.'),
              const SizedBox(height: 8),
              const Text(
                'If Android keeps the old pairing, open Settings → Bluetooth, '
                'select SmartBell-01, and tap Forget or Unpair. Then reconnect in Smart Bell.',
              ),
            ],
          ),
        ),
      );
}

void showPairingPinHelp(BuildContext context) {
  showDialog<void>(
    context: context,
    builder: (context) => AlertDialog(
      title: const Text('Forgot Pairing PIN?'),
      content: const Text(
        '1. Hold the physical reset button on the Smart Bell for 10 seconds.\n'
        '2. Wait for the ESP32 to restart.\n'
        '3. Forget the old pairing in Android Bluetooth settings if needed.\n'
        '4. Reconnect using the default PIN ${PairingPin.factoryDefault}.\n'
        '5. Set a new pairing PIN.',
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Close'),
        ),
      ],
    ),
  );
}
