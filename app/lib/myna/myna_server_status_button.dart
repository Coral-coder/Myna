import 'dart:async';

import 'package:flutter/material.dart';
import 'package:font_awesome_flutter/font_awesome_flutter.dart';
import 'package:url_launcher/url_launcher.dart';

import 'package:omi/myna/myna_pairing.dart';
import 'package:omi/myna/myna_server_link.dart';
import 'package:omi/myna/myna_server_status.dart';
import 'package:omi/ui/ui.dart';
import 'package:omi/widgets/header_circle_button.dart';

Color mynaServerLinkColor(MynaServerLink link) => switch (link) {
      MynaServerLink.connected => OmiColors.success,
      MynaServerLink.checking => OmiColors.warning,
      MynaServerLink.unreachable || MynaServerLink.notPaired => OmiColors.danger,
    };

/// Home's server button: a server glyph with a dot (green connected, amber
/// looking, red can't reach). A tap shows what is going on and what to do.
class MynaServerStatusButton extends StatelessWidget {
  const MynaServerStatusButton({super.key, this.fillColor});

  final Color? fillColor;

  @override
  Widget build(BuildContext context) {
    final status = MynaServerStatus.instance;
    return ListenableBuilder(
      listenable: status,
      builder: (context, _) => HeaderCircleButton(
        key: const ValueKey('home_myna_server_button'),
        color: fillColor,
        semanticLabel: status.headline,
        icon: Stack(
          clipBehavior: Clip.none,
          children: [
            FaIcon(FontAwesomeIcons.server, size: 15, color: OmiColors.textSecondary),
            Positioned(
              right: -4,
              bottom: -3,
              child: Container(
                width: 9,
                height: 9,
                decoration: BoxDecoration(
                  color: mynaServerLinkColor(status.link),
                  shape: BoxShape.circle,
                  border: Border.all(color: fillColor ?? OmiColors.surface1, width: 1.5),
                ),
              ),
            ),
          ],
        ),
        onTap: () {
          OmiHaptics.selection();
          unawaited(showMynaServerStatusSheet(context));
        },
      ),
    );
  }
}

Future<void> showMynaServerStatusSheet(BuildContext context) {
  // A fresh answer every time the sheet opens.
  unawaited(refreshMynaServerAddress());
  return showOmiSheet<void>(
    context: context,
    title: 'Myna Server',
    builder: (context) => const MynaServerStatusPanel(),
  );
}

class MynaServerStatusPanel extends StatelessWidget {
  const MynaServerStatusPanel({super.key});

  @override
  Widget build(BuildContext context) {
    final status = MynaServerStatus.instance;
    return ListenableBuilder(
      listenable: status,
      builder: (context, _) {
        final pairing = MynaServer.instance.pairing;
        final checked = status.lastChecked;
        return Padding(
          padding: const EdgeInsets.only(bottom: OmiSpacing.lg),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Container(
                    width: 10,
                    height: 10,
                    decoration: BoxDecoration(color: mynaServerLinkColor(status.link), shape: BoxShape.circle),
                  ),
                  const SizedBox(width: OmiSpacing.sm),
                  Expanded(child: Text(status.headline, style: OmiType.headline)),
                ],
              ),
              const SizedBox(height: OmiSpacing.sm),
              Text(status.detail, style: OmiType.subhead.copyWith(color: OmiColors.textSecondary)),
              if (status.isConnected && status.writerTest.isNotEmpty) ...[
                const SizedBox(height: OmiSpacing.xs),
                Text(status.writerTest, style: OmiType.footnote.copyWith(color: OmiColors.textTertiary)),
              ],
              if (status.isConnected && status.tailnetState != 'connected') ...[
                const SizedBox(height: OmiSpacing.xs),
                Text(status.tailnetLine, style: OmiType.footnote.copyWith(color: OmiColors.textTertiary)),
              ],
              if (pairing != null) ...[
                const SizedBox(height: OmiSpacing.md),
                Text(
                  'Addresses tried: ${pairing.addresses.map((a) => a.authority).join(', ')}',
                  style: OmiType.footnote.copyWith(color: OmiColors.textTertiary),
                ),
              ],
              if (checked != null) ...[
                const SizedBox(height: OmiSpacing.xs),
                Text(
                  'Last checked ${TimeOfDay.fromDateTime(checked).format(context)}',
                  style: OmiType.footnote.copyWith(color: OmiColors.textTertiary),
                ),
              ],
              const SizedBox(height: OmiSpacing.lg),
              if (status.tailscaleNeedsSignIn) ...[
                OmiButton(
                  key: const ValueKey('myna_server_tailscale_sign_in'),
                  label: 'Sign in to Tailscale',
                  expand: true,
                  onPressed: () => unawaited(launchUrl(
                    Uri.parse(status.tailscaleSignInUrl!),
                    mode: LaunchMode.externalApplication,
                  )),
                ),
                const SizedBox(height: OmiSpacing.sm),
              ],
              OmiButton.secondary(
                key: const ValueKey('myna_server_check_again'),
                label: status.link == MynaServerLink.checking ? 'Checking' : 'Check again',
                isLoading: status.link == MynaServerLink.checking,
                expand: true,
                onPressed: () => unawaited(refreshMynaServerAddress()),
              ),
            ],
          ),
        );
      },
    );
  }
}
