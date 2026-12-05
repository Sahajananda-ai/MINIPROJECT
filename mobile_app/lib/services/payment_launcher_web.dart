import 'dart:convert';
import 'dart:js_interop';

import 'payment_launcher.dart';

/// `savebitePay` lives in web/razorpay_checkout.js. It takes the options as a
/// JSON string so no JS object has to be built from Dart, and resolves with a
/// JSON string in the same shape.
@JS('savebitePay')
external JSPromise<JSString> _savebitePay(JSString optionsJson);

Future<PaymentResult> launchPayment(Map<String, dynamic> options) async {
  try {
    final reply = (await _savebitePay(jsonEncode(options).toJS).toDart).toDart;
    final data = jsonDecode(reply) as Map<String, dynamic>;
    return PaymentResult(
      status: data['status']?.toString() ?? 'failed',
      paymentId: data['razorpay_payment_id']?.toString(),
      orderId: data['razorpay_order_id']?.toString(),
      signature: data['razorpay_signature']?.toString(),
      error: data['error']?.toString(),
    );
  } catch (e) {
    return const PaymentResult(
      status: 'failed',
      error: 'The secure payment window could not open. Please try again.',
    );
  }
}
