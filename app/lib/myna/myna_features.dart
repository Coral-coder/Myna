/// What the Myna Server answers. The Omi app has many features whose routes
/// the Myna Server doesn't have (server/myna_server/omi_api.py); their screens
/// are hidden so nothing fails in front of you. Turn one on here once the
/// server grows the routes it needs.
abstract final class MynaFeatures {
  /// Apps store, app creation, integrations and creator payouts.
  static const bool apps = false;

  /// People (speaker identities) and "identifying others".
  static const bool people = false;

  /// Conversation folders.
  static const bool folders = false;

  /// Goals.
  static const bool goals = false;

  /// Daily summaries (recaps).
  static const bool dailySummaries = false;

  /// Plans, paywall, referrals and usage limits. The server has one account
  /// with no plan.
  static const bool billing = false;

  /// Account deletion and data export or import.
  static const bool accountData = false;

  /// Developer API keys, MCP keys, webhooks and agent setup.
  static const bool developerApi = false;

  /// Omi's own help center, feedback and what's new pages.
  static const bool omiSupport = false;

  /// Speech profile (teaching Myna your voice).
  static const bool speechProfile = false;

  /// Settings Omi keeps on its server: custom vocabulary and the data
  /// protection level.
  static const bool serverSettings = false;
}
