/// Server-issued supporter state. It never gates basic playback.
class SupporterStatus {
  final String status;
  final bool supported;
  final int deviceLimit;
  final DateTime? validUntil;
  final bool stripeTrialAvailable;
  final int? stripeTrialAnnualNetMinor;
  final String? stripeTrialCurrency;

  const SupporterStatus({
    this.status = 'free',
    this.supported = false,
    this.deviceLimit = 0,
    this.validUntil,
    this.stripeTrialAvailable = false,
    this.stripeTrialAnnualNetMinor,
    this.stripeTrialCurrency,
  });

  static const free = SupporterStatus();

  factory SupporterStatus.fromJson(Map<String, dynamic> json) {
    final limit = json['device_limit'];
    final net = json['stripe_trial_annual_net_minor'];
    final currency = json['stripe_trial_currency'];
    return SupporterStatus(
      status: json['status'] is String ? json['status'] as String : 'free',
      supported: json['supported'] == true,
      deviceLimit: limit is int && limit >= 0 && limit <= 100 ? limit : 0,
      validUntil: DateTime.tryParse('${json['valid_until'] ?? ''}'),
      stripeTrialAvailable: json['stripe_trial_available'] == true,
      stripeTrialAnnualNetMinor: net is int && net > 0 ? net : null,
      stripeTrialCurrency: currency is String ? currency : null,
    );
  }

  bool isActiveAt(DateTime time) =>
      supported && validUntil != null && time.isBefore(validUntil!);
}
