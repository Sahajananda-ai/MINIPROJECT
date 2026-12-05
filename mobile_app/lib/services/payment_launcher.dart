import 'payment_launcher_stub.dart'
    if (dart.library.js_interop) 'payment_launcher_web.dart' as platform;

/// What Razorpay Checkout reported back, before the server verifies it.
///
/// Nothing here is trusted: the payment id and signature are handed to
/// `/payments/verify`, which rebuilds the HMAC with the key secret.
class PaymentResult {
  final String status; // success | cancelled | failed | unsupported
  final String? paymentId;
  final String? orderId;
  final String? signature;
  final String? error;

  const PaymentResult({
    required this.status,
    this.paymentId,
    this.orderId,
    this.signature,
    this.error,
  });

  bool get isSuccess => status == 'success';
  bool get isCancelled => status == 'cancelled';
}

/// Opens the gateway's checkout sheet. On the web build this is Razorpay's
/// Checkout.js; elsewhere it reports that the platform has no checkout yet,
/// so the caller can say so instead of pretending a payment happened.
Future<PaymentResult> launchPayment(Map<String, dynamic> options) =>
    platform.launchPayment(options);
