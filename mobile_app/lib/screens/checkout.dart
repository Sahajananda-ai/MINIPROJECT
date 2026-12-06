import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'dart:async';
import '../services/order_manager.dart';
import '../services/api_service.dart';
import '../services/payment_launcher.dart';
import '../widgets/common_ui.dart';
import 'customer_shell.dart';

class CheckoutScreen extends StatefulWidget {
  final dynamic deal;
  final Map<String, dynamic> reservation;

  const CheckoutScreen({
    super.key,
    required this.deal,
    required this.reservation,
  });

  @override
  State<CheckoutScreen> createState() => _CheckoutScreenState();
}

class _CheckoutScreenState extends State<CheckoutScreen> {
  late int _timeLeft;
  final int _initialTotalTime = 300; // 5 minute standard Redis TTL
  Timer? _timer;
  bool _isProcessingPayment = false;

  /// Whether this server can take real card/UPI payments. Null while the app is
  /// still asking; until then the button does not claim anything.
  bool? _gatewayConfigured;
  String _gatewayMode = 'demo';

  /// Set when `/payments/config` could not be read at all. That is different
  /// from the server saying "no keys": an unreadable config means we do not
  /// know whether this server takes real money, so checkout must stop instead
  /// of quietly inventing a simulated order.
  String? _paymentConfigError;

  /// Idempotency key: one per checkout attempt, reused on retry so a flaky
  /// connection can never create a second order for the same payment.
  late final String _requestId =
      'ck-${DateTime.now().microsecondsSinceEpoch}-${widget.deal['id']}';

  // SaveBite matte palette
  static const Color _cream = Color(0xFFF5F0E8);
  static const Color _tealPrimary = Color(0xFF006C5B);

  @override
  void initState() {
    super.initState();
    _timeLeft = widget.reservation['expires_in_seconds'] ?? _initialTotalTime;
    _startTimer();
    _loadPaymentConfig();
  }

  void _startTimer() {
    _timer = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (_timeLeft > 0) {
        setState(() {
          _timeLeft--;
        });
      } else {
        _timer?.cancel();
        _showTimeExpiredDialog();
      }
    });
  }

  void _showTimeExpiredDialog() {
    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (context) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: const Row(
          children: [
            Icon(Icons.timer_off_rounded, color: Colors.red),
            SizedBox(width: 8),
            Text("Reservation Expired"),
          ],
        ),
        content: const Text(
          "Your 5-minute reservation hold has expired. The mystery box has been safely returned to live surplus inventory.",
        ),
        actions: [
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: const Color(0xFF006C5B),
              foregroundColor: Colors.white,
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
            ),
            onPressed: () {
              Navigator.of(context).pop();
              Navigator.of(context).pop();
            },
            child: const Text("Back to Discover"),
          ),
        ],
      ),
    );
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  String _formatTime(int seconds) {
    int m = seconds ~/ 60;
    int s = seconds % 60;
    return '${m.toString().padLeft(2, '0')}:${s.toString().padLeft(2, '0')}';
  }

  void _processPayment() async {
    setState(() => _isProcessingPayment = true);

    // Never guess. If the server's payment state is unknown, ask again and stop
    // when the answer still does not arrive.
    if (_gatewayConfigured == null && !await _loadPaymentConfig()) {
      if (!mounted) return;
      setState(() => _isProcessingPayment = false);
      _showPaymentProblem(
        _paymentConfigError ??
            'We could not check the payment options, so no order was placed. Please try again.',
      );
      return;
    }
    if (!mounted) return;

    if (_gatewayConfigured == true) {
      await _payWithRazorpay();
    } else if (_gatewayConfigured == false) {
      await _completeWithoutGateway();
    } else {
      setState(() => _isProcessingPayment = false);
    }
  }

  /// Reads the server's payment capability. Returns false only when the answer
  /// is genuinely unknown; a reply of `configured: false` is a valid answer.
  Future<bool> _loadPaymentConfig() async {
    if (mounted) {
      setState(() => _paymentConfigError = null);
    }
    final config = await ApiService.getPaymentConfig();
    if (!mounted) return false;

    if (config == null) {
      setState(() {
        _gatewayConfigured = null;
        _paymentConfigError =
            'We could not reach the payment server, so no order was placed and nothing was charged. Check your connection and try again.';
      });
      return false;
    }

    setState(() {
      _gatewayConfigured = config['configured'] == true;
      _gatewayMode = config['mode']?.toString() ?? 'demo';
      _paymentConfigError = null;
    });
    return true;
  }

  String get _paymentTitle {
    if (_paymentConfigError != null) return "Payment unavailable";
    if (_gatewayConfigured == true) return "Secure UPI / card payment";
    if (_gatewayConfigured == false) return "Demo checkout";
    return "Checking payment options…";
  }

  String get _paymentExplain {
    if (_paymentConfigError != null) return _paymentConfigError!;
    if (_gatewayConfigured == true) {
      return "Razorpay handles the payment and we check its signature on our server before the box leaves the shelf. If the box cannot be issued, the same payment is refunded automatically.";
    }
    if (_gatewayConfigured == false) {
      return "This server has no Razorpay keys, so the order is simulated and no money is charged. Add test keys to backend/.env for a real checkout.";
    }
    return "Asking the server which payment methods are available.";
  }

  String _payLabel(double price) {
    if (_paymentConfigError != null) return "Payment options unavailable";
    if (_gatewayConfigured == true) return "Pay ₹${price.toStringAsFixed(0)} securely";
    if (_gatewayConfigured == false) {
      return "Confirm demo order · ₹${price.toStringAsFixed(0)}";
    }
    return "Checking payment options…";
  }

  /// Real money. The server fixes the amount, Razorpay collects the payment, and
  /// only a signature the server can rebuild turns the hold into a pickup pass.
  Future<void> _payWithRazorpay() async {
    final dealId = widget.deal['id'];
    final intent = await ApiService.createPaymentOrder(
      dealId: dealId,
      clientRequestId: _requestId,
    );

    if (!mounted) return;

    final gatewayOrderId = intent?['gateway_order_id'];
    if (gatewayOrderId == null) {
      setState(() => _isProcessingPayment = false);
      _showPaymentProblem(
        intent?['detail']?.toString() ??
            'The payment could not be started. No money has left your account.',
      );
      return;
    }

    final result = await launchPayment({
      'key_id': intent?['key_id'],
      'order_id': gatewayOrderId,
      'amount': intent?['amount_paise'],
      'currency': intent?['currency'] ?? 'INR',
      'name': 'SaveBite',
      'description': intent?['deal_title'] ?? 'Surplus Mystery Box',
      'prefill': intent?['prefill'] ?? const {},
      'theme_color': '#006C5B',
    });

    if (!mounted) return;

    if (result.isCancelled) {
      // The hold is still running, so nothing is lost: the customer can retry.
      setState(() => _isProcessingPayment = false);
      return;
    }

    if (!result.isSuccess || result.paymentId == null || result.signature == null) {
      setState(() => _isProcessingPayment = false);
      _showPaymentProblem(
        result.error ?? 'That payment did not go through, so no box was reserved.',
      );
      return;
    }

    final verified = await ApiService.verifyPayment(
      dealId: dealId,
      razorpayOrderId: result.orderId ?? gatewayOrderId.toString(),
      razorpayPaymentId: result.paymentId!,
      razorpaySignature: result.signature!,
      clientRequestId: _requestId,
    );

    if (!mounted) return;
    setState(() => _isProcessingPayment = false);
    _handleOrderResponse(verified);
  }

  /// Shared end of both checkout paths: a confirmed order shows the pass, a
  /// failure explains what happened without blaming the customer's money.
  void _handleOrderResponse(Map<String, dynamic>? orderRes) {
    if (orderRes != null && orderRes['order_id'] != null) {
      _timer?.cancel();
      final code = orderRes['pickup_code']?.toString() ?? '----';
      final vendor = widget.deal['vendor'] ?? {};
      final name = (orderRes['vendor_name'] ?? vendor['name'] ?? 'Surplus Partner').toString();
      final paid = (orderRes['paid_price'] as num?)?.toDouble() ??
          (widget.reservation['reserved_price'] as num?)?.toDouble() ??
          0.0;

      final payload = orderRes['order'];
      if (payload is Map) {
        OrderManager().addFromCreateResponse(Map<String, dynamic>.from(payload));
      }
      _showSuccessBottomSheet(code, name, paid);
      return;
    }

    _showPaymentProblem(
      orderRes?['detail']?.toString() ??
          'This box was just claimed by someone else. No payment was deducted.',
    );
  }

  void _showPaymentProblem(String message) {
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: const Row(
          children: [
            Icon(Icons.info_outline_rounded, color: Color(0xFFFF8C42)),
            SizedBox(width: 8),
            Text("Couldn't complete this order"),
          ],
        ),
        content: Text(message),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text("Try again"),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: const Color(0xFF006C5B),
              foregroundColor: Colors.white,
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
            ),
            onPressed: () {
              Navigator.of(ctx).pop();
              Navigator.of(context).pop();
            },
            child: const Text("Back to Discover"),
          ),
        ],
      ),
    );
  }

  /// This server has no gateway keys, so the order is simulated. The screen says
  /// so plainly instead of dressing it up as a real payment.
  Future<void> _completeWithoutGateway() async {
    final orderRes = await ApiService.createOrder(
      dealId: widget.deal['id'],
      clientRequestId: _requestId,
      paymentMethod: 'DEMO',
    );

    if (!mounted) return;
    setState(() => _isProcessingPayment = false);
    _handleOrderResponse(orderRes);
  }

  void _showSuccessBottomSheet(String pickupCode, String vendorName, double paidPrice) {
    showModalBottomSheet(
      context: context,
      isDismissible: false,
      enableDrag: false,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) => Container(
        padding: const EdgeInsets.all(24),
        decoration: const BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.vertical(top: Radius.circular(32)),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 48,
              height: 5,
              decoration: BoxDecoration(
                color: Colors.grey[300],
                borderRadius: BorderRadius.circular(10),
              ),
            ),
            const SizedBox(height: 20),

            // Animated Success Badge
            Container(
              width: 72,
              height: 72,
              decoration: BoxDecoration(
                color: const Color(0xFFE0F2F1),
                shape: BoxShape.circle,
                border: Border.all(color: const Color(0xFF006C5B).withValues(alpha: 0.2), width: 3),
              ),
              child: const Icon(
                Icons.check_circle_rounded,
                color: Color(0xFF006C5B),
                size: 46,
              ),
            ),
            const SizedBox(height: 14),

            const Text(
              "Mystery Box Reserved! 🎉",
              style: TextStyle(fontSize: 22, fontWeight: FontWeight.bold),
            ),
            const SizedBox(height: 6),
            Text(
              "Your order is locked and ready for pickup at $vendorName.",
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 13, color: Colors.grey[700]),
            ),
            const SizedBox(height: 18),

            // Pickup pass — four digits, large enough to read across a counter
            PickupCodePanel(code: pickupCode),
            const SizedBox(height: 10),
            const Text(
              "Read these 4 digits to the staff when you arrive.",
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 11.5, color: Colors.grey),
            ),
            const SizedBox(height: 22),

            // Two Architectural Flow Buttons
            Row(
              children: [
                Expanded(
                  child: OutlinedButton.icon(
                    icon: const Icon(Icons.confirmation_number_outlined, size: 18),
                    label: const Text("My Passes", style: TextStyle(fontWeight: FontWeight.bold)),
                    style: OutlinedButton.styleFrom(
                      padding: const EdgeInsets.symmetric(vertical: 14),
                      side: const BorderSide(color: Color(0xFF006C5B)),
                      foregroundColor: const Color(0xFF006C5B),
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                    ),
                    onPressed: () {
                      Navigator.pop(ctx); // Close modal
                      Navigator.pop(context); // Close checkout
                      CustomerShell.switchTab(2); // Jump to My Pickups
                    },
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: ElevatedButton.icon(
                    icon: const Icon(Icons.directions_walk_rounded, size: 18),
                    label: const Text("View Route", style: TextStyle(fontWeight: FontWeight.bold)),
                    style: ElevatedButton.styleFrom(
                      padding: const EdgeInsets.symmetric(vertical: 14),
                      backgroundColor: const Color(0xFF006C5B),
                      foregroundColor: Colors.white,
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                    ),
                    onPressed: () {
                      Navigator.pop(ctx); // Close modal
                      Navigator.pop(context); // Close checkout
                      CustomerShell.switchTab(1); // Jump to Radar Map
                    },
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final vendor = widget.deal['vendor'] ?? {};
    final vendorName = vendor['name'] ?? 'Mystery Box Partner';
    final category = vendor['shop_category'] ?? 'Surplus Treats';
    final boxTitle = widget.deal['title'] ?? '$vendorName Mystery Box';
    final dietaryTag = widget.deal['dietary_tag'] ?? '100% Pure Vegetarian';

    final reservedPrice = (widget.reservation['reserved_price'] as num?)?.toDouble() ??
        (widget.deal['start_price'] as num?)?.toDouble() ??
        180.0;
    final origValue = (widget.deal['original_value'] as num?)?.toDouble() ?? 420.0;
    final savings = (origValue - reservedPrice).clamp(0.0, 9999.0);
    final discountPct = origValue > 0 ? ((savings / origValue) * 100).round() : 50;

    // Progress percentage for 5 minute countdown
    final double progress = (_timeLeft / _initialTotalTime).clamp(0.0, 1.0);
    final isUrgent = _timeLeft < 60;

    return Scaffold(
      backgroundColor: _cream,
      appBar: AppBar(
        title: Text(
          "Reserve Mystery Box",
          style: GoogleFonts.playfairDisplay(fontWeight: FontWeight.bold, fontSize: 20),
        ),
        backgroundColor: _tealPrimary,
        foregroundColor: Colors.white,
        elevation: 0,
      ),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
          // Where am I in the rescue journey — always visible above the fold.
          const FlowStepper(
            steps: ['Reserve', 'Pay', 'Collect'],
            currentStep: 1,
          ),

          const SizedBox(height: 16),

            // Ephemeral Lock Countdown Banner — spoken in customer language;
            // backing-store details stay out of the UI copy.
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                color: isUrgent ? const Color(0xFFFFEBEE) : const Color(0xFFE0F2F1),
                borderRadius: BorderRadius.circular(20),
                border: Border.all(
                  color: isUrgent ? Colors.red.shade300 : const Color(0xFF006C5B).withValues(alpha: 0.3),
                ),
              ),
              child: Column(
                children: [
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Row(
                        children: [
                          Icon(
                            Icons.lock_clock_rounded,
                            color: isUrgent ? Colors.red : const Color(0xFF006C5B),
                            size: 20,
                          ),
                          const SizedBox(width: 8),
                          Text(
                            "Box held only for you",
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.bold,
                              color: isUrgent ? Colors.red.shade900 : const Color(0xFF006C5B),
                            ),
                          ),
                        ],
                      ),
                      Text(
                        _formatTime(_timeLeft),
                        style: TextStyle(
                          fontSize: 22,
                          fontWeight: FontWeight.w800,
                          letterSpacing: 1.5,
                          color: isUrgent ? Colors.red : const Color(0xFF006C5B),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  ClipRRect(
                    borderRadius: BorderRadius.circular(6),
                    child: LinearProgressIndicator(
                      value: progress,
                      minHeight: 6,
                      backgroundColor: Colors.grey[300],
                      valueColor: AlwaysStoppedAnimation<Color>(
                        isUrgent ? Colors.red : const Color(0xFF006C5B),
                      ),
                    ),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    "Your price is locked until the timer ends. Finish payment to guarantee today's remaining boxes.",
                    style: TextStyle(fontSize: 11, color: Colors.grey[700]),
                    textAlign: TextAlign.center,
                  ),
                ],
              ),
            ),

            const SizedBox(height: 20),

            // Order Summary Card
            Container(
              padding: const EdgeInsets.all(18),
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(20),
                border: Border.all(color: Colors.grey[200]!),
                boxShadow: [
                  BoxShadow(
                    color: Colors.black.withValues(alpha: 0.03),
                    blurRadius: 10,
                    offset: const Offset(0, 4),
                  )
                ],
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Container(
                        padding: const EdgeInsets.all(10),
                        decoration: BoxDecoration(
                          color: const Color(0xFF006C5B).withValues(alpha: 0.1),
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: const Icon(Icons.storefront_rounded, color: Color(0xFF006C5B), size: 24),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              vendorName,
                              style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 16),
                            ),
                            Text(
                              "$category • $dietaryTag",
                              style: TextStyle(color: Colors.grey[600], fontSize: 12),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 14),
                  const Divider(),
                  const SizedBox(height: 8),

                  // Mystery Box Line Item
                  Text(
                    boxTitle,
                    style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 15),
                  ),
                  const SizedBox(height: 4),
                  const Text(
                    "Surplus assortment saved at closing • 100% freshly prepared today",
                    style: TextStyle(fontSize: 12, color: Colors.grey),
                  ),
                  const SizedBox(height: 16),

                  // Bill Breakdown
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      const Text("Original Value", style: TextStyle(color: Colors.grey, fontSize: 13)),
                      Text(
                        "₹$origValue",
                        style: const TextStyle(decoration: TextDecoration.lineThrough, color: Colors.grey),
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Text(
                        "Surplus Decay Discount ($discountPct% OFF)",
                        style: const TextStyle(color: Colors.green, fontSize: 13, fontWeight: FontWeight.w600),
                      ),
                      Text(
                        "-₹${savings.toStringAsFixed(0)}",
                        style: const TextStyle(color: Colors.green, fontWeight: FontWeight.bold),
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  const Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Text("Green Packaging Fee", style: TextStyle(color: Colors.grey, fontSize: 13)),
                      Text("FREE", style: TextStyle(color: Colors.green, fontWeight: FontWeight.bold)),
                    ],
                  ),
                  const SizedBox(height: 12),
                  const Divider(),
                  const SizedBox(height: 6),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      const Text(
                        "Total Amount",
                        style: TextStyle(fontSize: 17, fontWeight: FontWeight.bold),
                      ),
                      Text(
                        "₹$reservedPrice",
                        style: const TextStyle(
                          fontSize: 24,
                          fontWeight: FontWeight.w800,
                          color: Color(0xFF006C5B),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),

            const SizedBox(height: 20),

            // Payment. The gateway collects the method, so the app only shows
            // what will happen and who is holding the money.
            const Text(
              "Payment",
              style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
            ),
            const SizedBox(height: 10),
            Container(
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(16),
                border: Border.all(color: Colors.grey[200]!),
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Container(
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: const Color(0xFF006C5B).withValues(alpha: 0.08),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Icon(
                      _paymentConfigError != null
                          ? Icons.cloud_off_rounded
                          : (_gatewayConfigured == true
                              ? Icons.lock_rounded
                              : Icons.science_outlined),
                      color: _paymentConfigError != null
                          ? const Color(0xFFC62828)
                          : const Color(0xFF006C5B),
                      size: 20,
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Expanded(
                              child: Text(
                                _paymentTitle,
                                style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 14),
                              ),
                            ),
                            if (_gatewayConfigured == true && _gatewayMode == 'test')
                              Container(
                                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                                decoration: BoxDecoration(
                                  color: const Color(0xFFFFF3E0),
                                  borderRadius: BorderRadius.circular(20),
                                ),
                                child: const Text(
                                  "TEST MODE",
                                  style: TextStyle(fontSize: 9, fontWeight: FontWeight.w800, color: Color(0xFFB26A00), letterSpacing: 0.6),
                                ),
                              ),
                          ],
                        ),
                        const SizedBox(height: 4),
                        Text(
                          _paymentExplain,
                          style: TextStyle(fontSize: 11.5, height: 1.4, color: Colors.grey[700]),
                        ),
                        if (_paymentConfigError != null) ...[
                          const SizedBox(height: 8),
                          Align(
                            alignment: Alignment.centerLeft,
                            child: TextButton.icon(
                              onPressed: _isProcessingPayment
                                  ? null
                                  : () async {
                                      setState(() => _isProcessingPayment = false);
                                      await _loadPaymentConfig();
                                    },
                              icon: const Icon(Icons.refresh_rounded, size: 16),
                              label: const Text("Retry payment check"),
                              style: TextButton.styleFrom(
                                foregroundColor: const Color(0xFF006C5B),
                                padding: EdgeInsets.zero,
                                visualDensity: VisualDensity.compact,
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ],
              ),
            ),

            const SizedBox(height: 28),

            // Pay Button
            SizedBox(
              width: double.infinity,
              height: 54,
              child: ElevatedButton(
                onPressed: (_timeLeft > 0 &&
                        !_isProcessingPayment &&
                        _paymentConfigError == null)
                    ? _processPayment
                    : null,
                style: ElevatedButton.styleFrom(
                  backgroundColor: const Color(0xFF006C5B),
                  foregroundColor: Colors.white,
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
                  elevation: 2,
                ),
                child: _isProcessingPayment
                    ? Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          const SizedBox(
                            width: 20,
                            height: 20,
                            child: CircularProgressIndicator(color: Colors.white, strokeWidth: 2.5),
                          ),
                          const SizedBox(width: 12),
                          Text(
                            _gatewayConfigured == true ? "Confirming payment…" : "Confirming order…",
                            style: const TextStyle(fontSize: 15, fontWeight: FontWeight.bold),
                          ),
                        ],
                      )
                    : Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Icon(
                            _paymentConfigError != null
                                ? Icons.cloud_off_rounded
                                : (_gatewayConfigured == true
                                    ? Icons.lock_outline_rounded
                                    : Icons.play_arrow_rounded),
                            size: 18,
                          ),
                          const SizedBox(width: 8),
                          Text(
                            _payLabel(reservedPrice),
                            style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
                          ),
                        ],
                      ),
              ),
            ),
            const SizedBox(height: 16),
          ],
        ),
      ),
    );
  }
}
