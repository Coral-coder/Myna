// Myna's notification service: local notifications only. There is no push
// service (no Firebase Cloud Messaging).

import 'package:omi/services/notifications/notification_interface.dart';
import 'package:omi/services/notifications/notification_service_local.dart' as local;

/// Singleton notification service instance.
class NotificationService {
  static NotificationInterface? _instance;

  static NotificationInterface get instance {
    _instance ??= local.createNotificationService();
    return _instance!;
  }

  /// Clear the instance (useful for testing)
  static void reset() {
    _instance = null;
  }
}
