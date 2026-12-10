import 'package:flutter/material.dart';

import 'package:omi/myna/myna_pairing.dart';
import 'package:omi/myna/pairing_form.dart';
import 'package:omi/ui/omi_tokens.dart';

/// Thrown by start-up when this phone isn't paired with a Myna Server yet.
class MynaServerPairingRequired implements Exception {
  const MynaServerPairingRequired();

  @override
  String toString() => 'This phone is not paired with a Myna Server.';
}

/// First-launch screen: pair with the Myna Server. Self-contained like the
/// start-up failure screen, because the rest of the app has not started.
/// Only shown when the old Myna app's pairing wasn't found on this phone.
class MynaPairingApp extends StatelessWidget {
  const MynaPairingApp({super.key, required this.onPaired, this.listenForLinks = true});

  final Future<void> Function() onPaired;
  final bool listenForLinks;

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Myna',
      debugShowCheckedModeBanner: false,
      theme: ThemeData.dark(useMaterial3: true),
      home: MynaPairingPage(onPaired: onPaired, listenForLinks: listenForLinks),
    );
  }
}

class MynaPairingPage extends StatefulWidget {
  const MynaPairingPage({super.key, required this.onPaired, this.listenForLinks = true});

  final Future<void> Function() onPaired;
  final bool listenForLinks;

  @override
  State<MynaPairingPage> createState() => _MynaPairingPageState();
}

class _MynaPairingPageState extends State<MynaPairingPage> {
  bool _busy = false;
  String? _error;

  Future<void> _pair(MynaPairing pairing) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    final server = MynaServer.instance;
    final answering = await findAnsweringAddress(pairing.addresses, token: pairing.token, probe: server.probe);
    if (!mounted) return;
    if (answering == null) {
      setState(() {
        _busy = false;
        _error = "Your Myna Server didn't answer. Check that it's on, and that this phone can reach it.";
      });
      return;
    }
    try {
      await server.pair(pairing);
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = "Myna couldn't save the pairing. Try again.";
      });
      return;
    }
    await widget.onPaired();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: OmiColors.surface0,
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(OmiSpacing.xl),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 400),
              child: MynaPairingForm(
                busy: _busy,
                error: _error,
                listenForLinks: widget.listenForLinks,
                onPair: _pair,
              ),
            ),
          ),
        ),
      ),
    );
  }
}
