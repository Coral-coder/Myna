import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'package:provider/provider.dart';

import 'package:omi/myna/myna_pairing.dart';
import 'package:omi/myna/pairing_form.dart';
import 'package:omi/pages/onboarding/widgets/onboarding_card.dart';
import 'package:omi/providers/auth_provider.dart';
import 'package:omi/ui/ui.dart';

class AuthComponent extends StatefulWidget {
  final VoidCallback onSignIn;

  /// Off in widget tests, which have no app_links plugin.
  final bool listenForLinks;

  const AuthComponent({super.key, required this.onSignIn, this.listenForLinks = true});

  @override
  State<AuthComponent> createState() => _AuthComponentState();
}

class _AuthComponentState extends State<AuthComponent> {
  final _buttonsTop = GlobalKey();
  late final VoidCallback _releaseFeedbackClearance;

  @override
  void initState() {
    super.initState();
    // Errors from elsewhere are shown on the global navigator, so they float above the
    // pairing controls through the root clearance rather than a page OmiFeedbackClearance.
    _releaseFeedbackClearance = OmiFeedback.claimBottomClearance(_clearSignInButtons);
  }

  @override
  void dispose() {
    _releaseFeedbackClearance();
    super.dispose();
  }

  /// Lifts toasts above the sign-in buttons, measured when the toast is shown: text size and
  /// scrolling move them.
  double _clearSignInButtons(BuildContext context) {
    final marker = _buttonsTop.currentContext?.findRenderObject();
    if (marker is! RenderBox || !marker.attached) return 0;
    final media = MediaQuery.of(context);
    final bottom = media.size.height - media.viewPadding.bottom;
    return math.max(0, bottom - marker.localToGlobal(Offset.zero).dy);
  }

  @override
  Widget build(BuildContext context) {
    return Consumer<AuthenticationProvider>(
      builder: (context, provider, child) {
        return OnboardingStep(
          card: OnboardingCard(
            padding: const EdgeInsets.fromLTRB(OmiSpacing.xxl, 26, OmiSpacing.xxl, OmiSpacing.xs),
            content: [
              // Loading indicator or spacing
              SizedBox(
                height: 20,
                child: provider.loading ? const Center(child: OmiSpinner(size: OmiSpinnerSize.small)) : null,
              ),

              MynaPairingForm(
                busy: provider.loading,
                error: provider.pairingError,
                listenForLinks: widget.listenForLinks,
                onPair: (pairing) => provider.pair(pairing, widget.onSignIn),
                onReconnect: MynaServer.instance.isPaired ? () => provider.reconnect(widget.onSignIn) : null,
              ),
              const SizedBox(height: 32),
            ],
            footer: [
              MediaQuery.withClampedTextScaling(
                maxScaleFactor: 2,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    // Where the pairing controls end; toasts float above it.
                    SizedBox(key: _buttonsTop, width: double.infinity),
                  ],
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}
