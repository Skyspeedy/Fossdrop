// SPDX-License-Identifier: Apache-2.0
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:qr_flutter/qr_flutter.dart';

import 'discovery.dart';
import 'files.dart';
import 'session.dart';

String groupCode(String code) =>
    '${code.substring(0, 4)} ${code.substring(4)}'.toUpperCase();

Future<Endpoint?> addressDialog(
  BuildContext context, [
  Peer? peer,
]) => showDialog<Endpoint>(
  context: context,
  builder: (context) {
    final form = GlobalKey<FormState>();
    var input = '';
    Endpoint parse() =>
        Endpoint.manual(input, pin: peer?.pin ?? 'manual', name: peer?.name);
    void submit() {
      if (form.currentState!.validate()) Navigator.pop(context, parse());
    }

    return AlertDialog(
      scrollable: true,
      title: const Text('Connect by IP address'),
      content: Form(
        key: form,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Enter the address and port shown on ${peer?.name ?? 'the other device'}. Both devices must be on the same network.',
            ),
            const SizedBox(height: 16),
            TextFormField(
              autofocus: true,
              autocorrect: false,
              keyboardType: TextInputType.url,
              decoration: const InputDecoration(
                labelText: 'IP address:port',
                hintText: '192.168.1.42:43123',
                errorMaxLines: 3,
              ),
              onChanged: (text) => input = text,
              validator: (_) {
                try {
                  parse();
                  return null;
                } on FormatException catch (error) {
                  return error.message;
                }
              },
              onFieldSubmitted: (_) => submit(),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: submit,
          child: Text(peer == null ? 'Next' : 'Use address'),
        ),
      ],
    );
  },
);

class Pairing extends StatefulWidget {
  const Pairing(this.model, {super.key});
  final Session model;

  @override
  State<Pairing> createState() => _PairingState();
}

class _PairingState extends State<Pairing> {
  Session get model => widget.model;
  bool scanning = false;

  Future<void> scan() async {
    setState(() => scanning = true);
    try {
      final text = await scanCode();
      if (text == null || !mounted) return;
      final invite = Invite.parse(text);
      if (model.discovery.nearby.containsKey(invite.pin)) {
        model.join(invite);
      } else {
        // Keep the pin from the QR even if mDNS cannot resolve it.
        final endpoint = await addressDialog(context);
        if (mounted && endpoint != null) model.join(invite, manual: endpoint);
      }
    } on FormatException catch (error) {
      if (mounted) model.notice(error.message);
    } catch (_) {
      if (mounted)
        model.notice('Could not read the QR. Try the eight-digit code.');
    } finally {
      if (mounted) setState(() => scanning = false);
    }
  }

  Future<void> enterCode(Endpoint endpoint) async {
    final code = await showDialog<String>(
      context: context,
      builder: (context) {
        final form = GlobalKey<FormState>();
        var input = '';
        void submit() {
          if (form.currentState!.validate()) Navigator.pop(context, input);
        }

        return AlertDialog(
          scrollable: true,
          title: Text('Pair with ${endpoint.name}'),
          content: Form(
            key: form,
            child: TextFormField(
              autofocus: true,
              autocorrect: false,
              keyboardType: TextInputType.number,
              inputFormatters: [
                FilteringTextInputFormatter.digitsOnly,
                LengthLimitingTextInputFormatter(8),
              ],
              decoration: const InputDecoration(labelText: 'Eight-digit code'),
              onChanged: (text) => input = text,
              validator: (code) => codePattern.hasMatch(code ?? '')
                  ? null
                  : 'Enter all eight digits.',
              onFieldSubmitted: (_) => submit(),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Cancel'),
            ),
            FilledButton(onPressed: submit, child: const Text('Pair')),
          ],
        );
      },
    );
    if (mounted && code != null) {
      model.join(Invite(endpoint.pin, code), manual: endpoint);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final code = model.code;
    final discovery = model.discovery;
    final nearby = discovery.nearby.values.where(
      (e) => !model.peers.containsKey(e.pin),
    );
    if (model.pairingJobs.isNotEmpty) {
      return Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const SizedBox(height: 20),
          const CircularProgressIndicator(),
          const SizedBox(height: 16),
          Text(model.pairingJobs.values.first, textAlign: TextAlign.center),
          TextButton(
            onPressed: () => model.showPairing(false),
            child: const Text('Cancel'),
          ),
        ],
      );
    }
    if (code != null) {
      final seconds = (model.remaining % 60).toString().padLeft(2, '0');
      return Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            'Scan or enter this code',
            style: theme.textTheme.titleLarge,
            textAlign: TextAlign.center,
          ),
          QrImageView(
            data: Invite(model.pin, code).payload,
            size: 244,
            backgroundColor: Colors.white,
            padding: const EdgeInsets.all(24),
            semanticsLabel: 'Single-use pairing QR',
          ),
          FittedBox(
            child: Text(
              groupCode(code),
              style: const TextStyle(
                fontSize: 32,
                letterSpacing: 2,
                fontFamily: 'monospace',
                fontWeight: FontWeight.bold,
              ),
            ),
          ),
          const SizedBox(height: 8),
          Text(
            'One use · Expires in ${model.remaining ~/ 60}:$seconds',
            style: TextStyle(color: theme.colorScheme.primary),
          ),
          const SizedBox(height: 16),
          Text(
            'On the other device, select Pair device, then scan the QR or choose ${model.name} and enter the code.',
            textAlign: TextAlign.center,
          ),
          const SizedBox(height: 8),
          TextButton(
            onPressed: model.withdraw,
            child: const Text('Cancel invitation'),
          ),
        ],
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text('Pair device', style: theme.textTheme.titleLarge),
        const SizedBox(height: 8),
        const Text('Show an invitation on one device and join from the other.'),
        const SizedBox(height: 16),
        FilledButton.icon(
          onPressed: scanning ? null : model.invite,
          icon: const Icon(Icons.qr_code),
          label: const Text('Show QR and code'),
        ),
        const SizedBox(height: 8),
        OutlinedButton.icon(
          onPressed: scanning ? null : scan,
          icon: const Icon(Icons.qr_code_scanner),
          label: Text(Platform.isAndroid ? 'Scan QR' : 'Open QR image'),
        ),
        const Divider(height: 36),
        Row(
          children: [
            Expanded(
              child: Text(
                'Join with a code',
                style: theme.textTheme.titleMedium,
              ),
            ),
            IconButton(
              tooltip: 'Refresh discovery',
              icon: const Icon(Icons.refresh),
              onPressed: discovery.refreshing ? null : discovery.refresh,
            ),
          ],
        ),
        if (nearby.isEmpty)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 12),
            child: Text('No new devices nearby. Refresh or enter an address.'),
          ),
        for (final endpoint in nearby)
          ListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(endpoint.name),
            subtitle: Text('${endpoint.ip}:${endpoint.port}'),
            trailing: const Icon(Icons.chevron_right),
            onTap: scanning ? null : () => enterCode(endpoint),
          ),
        TextButton.icon(
          onPressed: scanning
              ? null
              : () async {
                  final endpoint = await addressDialog(context);
                  if (mounted && endpoint != null) await enterCode(endpoint);
                },
          icon: const Icon(Icons.lan_outlined),
          label: const Text('Connect by IP address'),
        ),
      ],
    );
  }
}
