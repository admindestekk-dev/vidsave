class AdFrequencyPolicy {
  static const interstitialCooldown = Duration(seconds: 90);
  static const appOpenCooldown = Duration(hours: 4);

  static bool canShowInterstitial({
    required int startedOperations,
    required bool hasRewardExemption,
    required DateTime now,
    required DateTime? lastShown,
  }) {
    return !hasRewardExemption &&
        startedOperations > 0 &&
        startedOperations % 2 == 0 &&
        (lastShown == null ||
            now.difference(lastShown) >= interstitialCooldown);
  }

  static bool canShowAppOpen(DateTime now, DateTime? lastShown) =>
      lastShown == null || now.difference(lastShown) >= appOpenCooldown;
}
