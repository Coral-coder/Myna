import 'dart:async';

import 'package:flutter/material.dart';

import 'package:awesome_notifications/awesome_notifications.dart';
import 'package:flutter_timezone/flutter_timezone.dart';

import 'package:omi/backend/schema/message.dart';
import 'package:omi/env/physical_qualification.dart';
import 'package:omi/services/notifications/notification_interface.dart';
import 'package:omi/utils/logger.dart';
import 'package:omi/utils/notification_channel_strings.dart';

/// Myna has no push service (no Firebase Cloud Messaging): notifications are
/// the ones the app itself shows on the phone.
class _LocalNotificationService implements NotificationInterface {
  _LocalNotificationService._();

  // Resolved in initialize() after NotificationChannelStrings.loadAppLocale().
  late NotificationChannel channel;

  final AwesomeNotifications _awesomeNotifications = AwesomeNotifications();
  bool _initialized = false;
  ActionHandler? _actionListener;

  @override
  Future<void> initialize() async {
    if (_initialized) return;
    await NotificationChannelStrings.loadAppLocale();
    channel = NotificationChannel(
      channelGroupKey: 'channel_group_key',
      channelKey: 'channel',
      channelName: NotificationChannelStrings.omiChannelName,
      channelDescription: NotificationChannelStrings.omiChannelDescription,
      defaultColor: const Color(0xFF9D50DD),
      ledColor: Colors.white,
    );
    final initialized = await _awesomeNotifications.initialize(
      // null uses the default app icon
      'resource://drawable/icon',
      [channel],
      channelGroups: [
        NotificationChannelGroup(channelGroupKey: 'channel_group_key', channelGroupName: channel.channelName!),
      ],
      debug: false,
    );
    _initialized = true;
    Logger.debug('initializeNotifications: $initialized');
    final listener = _actionListener;
    if (listener != null) await _awesomeNotifications.setListeners(onActionReceivedMethod: listener);
    if (PhysicalQualification.enabled) return;
    final badgeCount = await _awesomeNotifications.getGlobalBadgeCounter();
    if (badgeCount > 0) await _awesomeNotifications.resetGlobalBadge();
  }

  /// Kept until [initialize] has run, as Omi's push service does: setting
  /// listeners before the plugin is initialized is refused.
  @override
  Future<void> setActionListener(ActionHandler listener) async {
    _actionListener = listener;
    if (_initialized) await _awesomeNotifications.setListeners(onActionReceivedMethod: listener);
  }

  @override
  Future<void> showNotification({
    required int id,
    required String title,
    required String body,
    Map<String, String?>? payload,
    bool wakeUpScreen = false,
    NotificationSchedule? schedule,
    NotificationLayout layout = NotificationLayout.Default,
  }) async {
    if (!await _awesomeNotifications.isNotificationAllowed()) return;
    try {
      await _awesomeNotifications.createNotification(
        content: NotificationContent(
          id: id,
          channelKey: channel.channelKey!,
          actionType: ActionType.Default,
          title: title,
          body: body,
          payload: payload,
          notificationLayout: layout,
          wakeUpScreen: wakeUpScreen,
        ),
        schedule: schedule,
      );
    } catch (e) {
      Logger.debug('Failed to create notification (channel may be disabled): $e');
    }
  }

  @override
  Future<bool> requestNotificationPermissions() async {
    var isAllowed = await _awesomeNotifications.isNotificationAllowed();
    if (!isAllowed) isAllowed = await _awesomeNotifications.requestPermissionToSendNotifications();
    return isAllowed;
  }

  /// No push token to register: there is no push service.
  @override
  Future<void> register() async {}

  @override
  Future<String> getTimeZone() async {
    final timezone = await FlutterTimezone.getLocalTimezone();
    return timezone.identifier;
  }

  @override
  Future<void> saveFcmToken(String? token) async {}

  @override
  void saveNotificationToken() {}

  @override
  Future<bool> hasNotificationPermissions() => _awesomeNotifications.isNotificationAllowed();

  @override
  Future<bool> createNotification({
    String title = '',
    String body = '',
    int notificationId = 1,
    Map<String, String?>? payload,
  }) async {
    if (!await _awesomeNotifications.isNotificationAllowed()) return false;
    unawaited(showNotification(id: notificationId, title: title, body: body, wakeUpScreen: true, payload: payload));
    return true;
  }

  @override
  void clearNotification(int id) => _awesomeNotifications.cancel(id);

  /// Nothing to listen to without a push service.
  @override
  Future<void> listenForMessages() async {}

  final _serverMessageStreamController = StreamController<ServerMessage>.broadcast();

  @override
  Stream<ServerMessage> get listenForServerMessages => _serverMessageStreamController.stream;
}

NotificationInterface createNotificationService() => _LocalNotificationService._();
