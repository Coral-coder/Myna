import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'package:app_links/app_links.dart';

import 'package:omi/myna/myna_pairing.dart';
import 'package:omi/ui/omi_tokens.dart';

/// True for the link the Myna Server window shows: myna://pair?url=...&token=...
bool isMynaPairingLink(Uri uri) => uri.scheme == 'myna' && uri.host == 'pair';

/// Pair with a Myna Server: scan its code with the iPhone Camera (the link
/// opens Myna, which lands here), or paste the link.
class MynaPairingForm extends StatefulWidget {
  const MynaPairingForm({
    super.key,
    required this.onPair,
    this.busy = false,
    this.error,
    this.onReconnect,
    this.listenForLinks = true,
  });

  /// Called with a link that parses as a pairing link.
  final Future<void> Function(MynaPairing pairing) onPair;
  final bool busy;
  final String? error;

  /// Shown when a pairing is already saved but the session ended.
  final VoidCallback? onReconnect;

  /// Off in widget tests, which have no app_links plugin.
  final bool listenForLinks;

  @override
  State<MynaPairingForm> createState() => _MynaPairingFormState();
}

class _MynaPairingFormState extends State<MynaPairingForm> {
  final _controller = TextEditingController();
  StreamSubscription<Uri>? _links;
  String? _parseError;

  @override
  void initState() {
    super.initState();
    if (widget.listenForLinks) unawaited(_listen());
  }

  Future<void> _listen() async {
    try {
      final links = AppLinks();
      final initial = await links.getInitialLink();
      if (initial != null && isMynaPairingLink(initial)) _submit(initial.toString());
      if (!mounted) return;
      _links = links.uriLinkStream.where(isMynaPairingLink).listen((uri) => _submit(uri.toString()));
    } catch (_) {
      // No link plugin (tests): pasting still works.
    }
  }

  @override
  void dispose() {
    _links?.cancel();
    _controller.dispose();
    super.dispose();
  }

  void _submit(String text) {
    if (widget.busy) return;
    final pairing = MynaPairing.parseLink(text.trim());
    if (pairing == null) {
      setState(() => _parseError = "That isn't a Myna pairing link.");
      return;
    }
    setState(() => _parseError = null);
    unawaited(widget.onPair(pairing));
  }

  Future<void> _paste() async {
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    final text = data?.text;
    if (text == null || text.isEmpty || !mounted) return;
    _controller.text = text.trim();
    _submit(_controller.text);
  }

  @override
  Widget build(BuildContext context) {
    final error = _parseError ?? widget.error;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text('Connect to your Myna Server', style: OmiType.title2, textAlign: TextAlign.center),
        const SizedBox(height: OmiSpacing.xs),
        Text(
          'On your Mac, open Myna Server and point the iPhone Camera at its pairing code. '
          'Or copy the pairing link and paste it here.',
          textAlign: TextAlign.center,
          style: OmiType.subhead.copyWith(color: OmiColors.textSecondary, height: 1.4),
        ),
        const SizedBox(height: OmiSpacing.xl),
        if (widget.onReconnect != null) ...[
          FilledButton(
            key: const Key('myna_pairing_reconnect'),
            onPressed: widget.busy ? null : widget.onReconnect,
            child: const Text('Reconnect to my server'),
          ),
          const SizedBox(height: OmiSpacing.lg),
        ],
        TextField(
          key: const Key('myna_pairing_link'),
          controller: _controller,
          enabled: !widget.busy,
          autocorrect: false,
          enableSuggestions: false,
          keyboardType: TextInputType.url,
          textInputAction: TextInputAction.done,
          onSubmitted: _submit,
          decoration: InputDecoration(
            labelText: 'Pairing link',
            hintText: 'myna://pair?...',
            errorText: error,
            errorMaxLines: 3,
            border: const OutlineInputBorder(),
            suffixIcon: IconButton(
              tooltip: 'Paste',
              icon: const Icon(Icons.content_paste),
              onPressed: widget.busy ? null : _paste,
            ),
          ),
        ),
        const SizedBox(height: OmiSpacing.lg),
        FilledButton(
          key: const Key('myna_pairing_connect'),
          onPressed: widget.busy ? null : () => _submit(_controller.text),
          child: Text(widget.busy ? 'Connecting' : 'Connect'),
        ),
      ],
    );
  }
}
