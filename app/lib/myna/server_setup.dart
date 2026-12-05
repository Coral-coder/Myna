import 'package:flutter/material.dart';

import 'package:shared_preferences/shared_preferences.dart';

import 'package:omi/env/backend_url_override.dart';
import 'package:omi/env/env.dart';
import 'package:omi/env/environment_profile.dart';
import 'package:omi/ui/omi_tokens.dart';

/// Thrown by start-up when this Myna build has no server address yet.
class MynaServerAddressRequired implements Exception {
  const MynaServerAddressRequired();

  @override
  String toString() => 'No Myna server address is set.';
}

/// Myna ships without a built-in server. The address of your self-hosted Omi
/// backend is a setting: asked for here on first launch, and editable later in
/// Settings > Developer > Backend URL. Stored in the same preference the
/// Developer setting uses ([prefsKey]).
class MynaServerSetup {
  static const String prefsKey = 'customBackendUrl';

  /// Call after [Env.init]. True when the release profile has no address from
  /// the build or from a saved setting.
  static Future<bool> needsServerAddress() async {
    if (Env.profile != AppEnvironmentProfile.production) return false;
    if (Env.hasBuildTimeApiBaseUrl) return false;
    final prefs = await SharedPreferences.getInstance();
    final saved = prefs.get(prefsKey);
    return saved is! String || saved.trim().isEmpty;
  }

  static Future<void> save(String normalizedUrl) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(prefsKey, normalizedUrl);
  }
}

/// First-launch screen: one field for the server address. Self-contained like
/// the start-up failure screen, because the rest of the app has not started.
class MynaServerSetupApp extends StatelessWidget {
  const MynaServerSetupApp({super.key, required this.onSaved});

  final Future<void> Function() onSaved;

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: ThemeData.dark(useMaterial3: true),
      home: _ServerSetupPage(onSaved: onSaved),
    );
  }
}

class _ServerSetupPage extends StatefulWidget {
  const _ServerSetupPage({required this.onSaved});

  final Future<void> Function() onSaved;

  @override
  State<_ServerSetupPage> createState() => _ServerSetupPageState();
}

class _ServerSetupPageState extends State<_ServerSetupPage> {
  final _controller = TextEditingController();
  String? _error;
  bool _saving = false;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final String url;
    try {
      url = BackendUrlOverride.parse(_controller.text).url;
    } on FormatException catch (e) {
      setState(() => _error = e.message);
      return;
    }
    setState(() {
      _error = null;
      _saving = true;
    });
    await MynaServerSetup.save(url);
    await widget.onSaved();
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
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text('Connect Myna to your server', style: OmiType.title2, textAlign: TextAlign.center),
                  const SizedBox(height: OmiSpacing.xs),
                  Text(
                    'Enter the address of your Myna backend. You can change it later in Settings, Developer, '
                    'Backend URL.',
                    textAlign: TextAlign.center,
                    style: OmiType.subhead.copyWith(color: OmiColors.textSecondary, height: 1.4),
                  ),
                  const SizedBox(height: OmiSpacing.xl),
                  TextField(
                    controller: _controller,
                    enabled: !_saving,
                    autocorrect: false,
                    enableSuggestions: false,
                    keyboardType: TextInputType.url,
                    textInputAction: TextInputAction.done,
                    onSubmitted: (_) => _save(),
                    decoration: InputDecoration(
                      labelText: 'Server address',
                      errorText: _error,
                      border: const OutlineInputBorder(),
                    ),
                  ),
                  const SizedBox(height: OmiSpacing.lg),
                  FilledButton(
                    onPressed: _saving ? null : _save,
                    child: Text(_saving ? 'Connecting' : 'Continue'),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
