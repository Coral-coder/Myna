import 'package:flutter/material.dart';

import 'package:font_awesome_flutter/font_awesome_flutter.dart';
import 'package:url_launcher/url_launcher.dart';

import 'package:omi/backend/preferences.dart';
import 'package:omi/myna/myna_pairing.dart';
import 'package:omi/myna/myna_server_status.dart';
import 'package:omi/myna/myna_server_status_button.dart';
import 'package:omi/pages/settings/change_name_widget.dart';
import 'package:omi/pages/settings/settings_destinations.dart';
import 'package:omi/pages/settings/settings_groups.dart';
import 'package:omi/pages/settings/settings_search_index.dart';
import 'package:omi/ui/ui.dart';
import 'package:omi/utils/l10n_extensions.dart';
import 'package:omi/utils/platform/platform_manager.dart';

/// Account details and the Myna Server this phone is paired with. The
/// Settings sheet's first row opens it.
///
/// The recording, voice and memory rows that used to live here are on the Settings group pages
/// (settings_groups.dart).
class ProfilePage extends StatefulWidget {
  const ProfilePage({super.key});

  @override
  State<ProfilePage> createState() => _ProfilePageState();
}

class _ProfilePageState extends State<ProfilePage> {
  final _prefs = SharedPreferencesUtil();

  Future<void> _open(SettingsDestination destination) async {
    await openSettingsDestination(context, destination);
    if (mounted) setState(() {});
  }

  Future<void> _editName() async {
    PlatformManager.instance.analytics.pageOpened('Profile Change Name');
    await showDialog(context: context, builder: (_) => const ChangeNameWidget());
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final uid = _prefs.uid;
    final truncatedUid = uid.length > 6 ? '${uid.substring(0, 3)}•••••${uid.substring(uid.length - 3)}' : uid;
    final address = MynaServer.instance.activeAddress;

    return Scaffold(
      key: const ValueKey('settings_page_account'),
      appBar: AppBar(leading: const OmiBackButton(), title: Text(l10n.account)),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(OmiSpacing.lg, OmiSpacing.lg, OmiSpacing.lg, OmiSpacing.xxl),
        children: [
          OmiSettingsGroup(
            children: [
              OmiSettingsRow(
                key: const ValueKey('settings_row_name'),
                leading: const FaIcon(FontAwesomeIcons.solidUser),
                title: l10n.name,
                value: _prefs.givenName.isEmpty ? l10n.notSet : _prefs.givenName,
                onTap: _editName,
              ),
              OmiSettingsRow(
                key: const ValueKey('settings_row_userId'),
                leading: const FaIcon(FontAwesomeIcons.solidClipboard),
                title: l10n.userId,
                value: truncatedUid,
                showChevron: false,
                onTap: () => OmiClipboard.copy(context, uid, what: l10n.userId),
              ),
            ],
          ),
          const SizedBox(height: OmiSpacing.xl),
          OmiSettingsGroup(
            header: 'Myna Server',
            children: [
              ListenableBuilder(
                listenable: MynaServerStatus.instance,
                builder: (context, _) {
                  final status = MynaServerStatus.instance;
                  return Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      OmiSettingsRow(
                        key: const ValueKey('settings_row_myna_server'),
                        leading: const FaIcon(FontAwesomeIcons.server),
                        title: switch (status.link) {
                          MynaServerLink.connected => 'Connected',
                          MynaServerLink.checking => 'Checking',
                          MynaServerLink.unreachable => 'Not reachable',
                          MynaServerLink.notPaired => 'Not paired',
                        },
                        value: status.isConnected
                            ? status.address!.authority
                            : (address == null ? l10n.notSet : address.authority),
                        onTap: () => showMynaServerStatusSheet(context),
                      ),
                      if (status.tailscaleNeedsSignIn) ...[
                        Divider(height: 1, thickness: 1, color: OmiColors.border),
                        OmiSettingsRow(
                          key: const ValueKey('settings_row_myna_tailscale'),
                          leading: const FaIcon(FontAwesomeIcons.lock),
                          title: 'Away from home',
                          value: 'Sign in to Tailscale',
                          onTap: () => launchUrl(
                            Uri.parse(status.tailscaleSignInUrl!),
                            mode: LaunchMode.externalApplication,
                          ),
                        ),
                      ],
                    ],
                  );
                },
              ),
            ],
          ),
          const SizedBox(height: OmiSpacing.xl),
          OmiSettingsGroup(
            children: [
              OmiSettingsRow(
                key: settingsRowKey(SettingsDestination.signOut),
                leading: const FaIcon(FontAwesomeIcons.rightFromBracket),
                title: l10n.signOut,
                isDestructive: true,
                showChevron: false,
                onTap: () => _open(SettingsDestination.signOut),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
