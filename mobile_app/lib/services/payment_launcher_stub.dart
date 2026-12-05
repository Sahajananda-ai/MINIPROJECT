import 'payment_launcher.dart';

/// Non-web builds have no Razorpay Checkout script to open.
Future<PaymentResult> launchPayment(Map<String, dynamic> options) async {
  return const PaymentResult(
    status: 'unsupported',
    error: 'Card and UPI payments open in the web build. Please complete this order in the browser.',
  );
}
