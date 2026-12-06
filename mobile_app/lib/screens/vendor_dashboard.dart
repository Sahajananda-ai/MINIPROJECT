import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../services/api_service.dart';
import '../services/order_manager.dart';
import '../services/session_service.dart';
import '../theme/savebite_theme.dart';
import 'role_selection.dart';

class VendorDashboardScreen extends StatefulWidget {
  const VendorDashboardScreen({super.key});

  @override
  State<VendorDashboardScreen> createState() => _VendorDashboardScreenState();
}

class _VendorDashboardScreenState extends State<VendorDashboardScreen> {
  final _originalValueController = TextEditingController(text: "420");
  final _startPriceController = TextEditingController(text: "210");
  final _minPriceController = TextEditingController(text: "120");
  final _quantityController = TextEditingController(text: "3");
  final _titleController = TextEditingController(text: "🥐 Midnight Boulangerie Secret Vault");
  final _descriptionController = TextEditingController(
    text: "A decadent surprise assortment of today's oven-fresh French viennoiseries and artisan bakes. Expect golden, flaky butter layers, comforting warm aromas, and delicate sweet and savory finishes hand-crafted by our master baker. 100% vegetarian surplus rescued at peak freshness!",
  );
  final _dietaryTagController = TextEditingController(text: "100% Pure Vegetarian • Contains Dairy");
  final _itemsHintController = TextEditingController(text: "3 chocolate croissants, 2 pain au chocolat, 1 almond puff");

  int _selectedHours = 4;
  String _selectedCategory = "Bakery";
  String? _coverImageUrl = "https://images.unsplash.com/photo-1509440159596-0249088772ff?w=800&auto=format&fit=crop&q=80";
  bool _isLoading = false;
  bool _isAiCurating = false;

  // Live orders pulled from /deals/orders/vendor/me — the server is the truth.
  List<Map<String, dynamic>> _vendorOrders = [];
  bool _ordersLoading = false;

  // Revenue summary from /revenue/me: gross, commission, payout, tier.
  Map<String, dynamic>? _revenue;
  bool _revenueLoading = false;

  // This shop's own listings from /deals/mine, so a published box stays
  // manageable (pause / resume) instead of being create-only.
  List<Map<String, dynamic>> _myDeals = [];
  bool _dealsLoading = false;

  // Selected surplus item photos (Used by AI to analyze, but hidden from customers)
  final List<Map<String, String>> _surplusItemPhotos = [
    {
      "name": "Butter Croissants",
      "url": "https://images.unsplash.com/photo-1555507036-ab1f4038808a?w=400&auto=format&fit=crop&q=80"
    },
    {
      "name": "Artisan Baguettes",
      "url": "https://images.unsplash.com/photo-1509440159596-0249088772ff?w=400&auto=format&fit=crop&q=80"
    },
    {
      "name": "Chocolate Bakes",
      "url": "https://images.unsplash.com/photo-1607958996333-41aef7caef4b?w=400&auto=format&fit=crop&q=80"
    },
  ];

  // Quick Preset Sample Food Photos for easy 1-tap testing
  final List<Map<String, dynamic>> _sampleSurplusTrays = [
    {
      "category": "Bakery",
      "title": "🥐 Bakery & Pastry Surplus",
      "itemsText": "3 chocolate croissants, 2 blueberry muffins, 1 puff",
      "orig": 420.0,
      "start": 210.0,
      "min": 120.0,
      "photos": [
        {"name": "Croissant", "url": "https://images.unsplash.com/photo-1555507036-ab1f4038808a?w=400&auto=format&fit=crop&q=80"},
        {"name": "Muffin", "url": "https://images.unsplash.com/photo-1607958996333-41aef7caef4b?w=400&auto=format&fit=crop&q=80"},
      ]
    },
    {
      "category": "Cafe",
      "title": "🥪 Cafe Panini & Sandwiches",
      "itemsText": "2 grilled vegetable paninis, 1 pesto wrap, 1 cookie",
      "orig": 360.0,
      "start": 180.0,
      "min": 110.0,
      "photos": [
        {"name": "Panini", "url": "https://images.unsplash.com/photo-1528735602780-2552fd46c7af?w=400&auto=format&fit=crop&q=80"},
        {"name": "Wrap", "url": "https://images.unsplash.com/photo-1540420773420-3366772f4999?w=400&auto=format&fit=crop&q=80"},
      ]
    },
    {
      "category": "Restaurant",
      "title": "🍛 Shahi Feast & Curries",
      "itemsText": "Paneer makhani, dal tadka, jeera rice, tandoori rotis",
      "orig": 350.0,
      "start": 175.0,
      "min": 100.0,
      "photos": [
        {"name": "Curry", "url": "https://images.unsplash.com/photo-1589301760014-d929f3979dbc?w=400&auto=format&fit=crop&q=80"},
        {"name": "Breads", "url": "https://images.unsplash.com/photo-1546833999-b9f581a1996d?w=400&auto=format&fit=crop&q=80"},
      ]
    },
    {
      "category": "Pizza",
      "title": "🍕 Woodfired Pizza Bakes",
      "itemsText": "3 margherita slices, 2 garlic breads, 1 calzone",
      "orig": 380.0,
      "start": 190.0,
      "min": 110.0,
      "photos": [
        {"name": "Pizza", "url": "https://images.unsplash.com/photo-1513104890138-7c749659a591?w=400&auto=format&fit=crop&q=80"},
      ]
    },
  ];

  void _loadSurplusTray(Map<String, dynamic> tray) {
    setState(() {
      _selectedCategory = tray['category'];
      _itemsHintController.text = tray['itemsText'];
      _originalValueController.text = tray['orig'].toString();
      _startPriceController.text = tray['start'].toString();
      _minPriceController.text = tray['min'].toString();
      _surplusItemPhotos.clear();
      for (var p in tray['photos']) {
        _surplusItemPhotos.add({"name": p['name'], "url": p['url']});
      }
    });
    // Trigger AI Vision curation automatically
    _generateAiMysteryDescription();
  }

  void _addCustomPhotoPrompt() {
    final textCtrl = TextEditingController(
      text: "https://images.unsplash.com/photo-1555507036-ab1f4038808a?w=400&auto=format&fit=crop&q=80",
    );
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: const Row(
          children: [
            Icon(Icons.add_photo_alternate_rounded, color: Color(0xFF006C5B)),
            SizedBox(width: 8),
            Text("Add Item Photo URL", style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
          ],
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              "Add photo of surplus food items from kitchen. The AI analyzes item qualities to craft the mystery description while keeping exact items hidden from customers.",
              style: TextStyle(fontSize: 13, color: Colors.grey),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: textCtrl,
              decoration: InputDecoration(
                labelText: "Image URL",
                border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
              ),
            ),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text("Cancel")),
          ElevatedButton(
            style: ElevatedButton.styleFrom(backgroundColor: const Color(0xFF006C5B)),
            onPressed: () {
              final url = textCtrl.text.trim();
              if (url.isNotEmpty) {
                setState(() {
                  _surplusItemPhotos.add({"name": "Surplus Item #${_surplusItemPhotos.length + 1}", "url": url});
                });
              }
              Navigator.pop(ctx);
            },
            child: const Text("Add Photo", style: TextStyle(color: Colors.white)),
          ),
        ],
      ),
    );
  }

  void _generateAiMysteryDescription() async {
    setState(() {
      _isAiCurating = true;
    });

    final itemNames = _surplusItemPhotos.map((p) => p['name'] ?? '').where((n) => n.isNotEmpty).toList();
    final itemsText = _itemsHintController.text.trim();

    final result = await ApiService.generateMysteryBoxDescription(
      category: _selectedCategory,
      itemsText: itemsText.isNotEmpty ? itemsText : null,
      itemsDetected: itemNames.isNotEmpty ? itemNames : null,
      imageUrl: _surplusItemPhotos.isNotEmpty ? _surplusItemPhotos.first['url'] : null,
    );

    if (!mounted) return;

    setState(() {
      _isAiCurating = false;
    });

    if (result != null && result['success'] == true) {
      setState(() {
        _titleController.text = result['mystery_title'] ?? _titleController.text;
        _descriptionController.text = result['mystery_description'] ?? _descriptionController.text;
        _dietaryTagController.text = result['dietary_tag'] ?? _dietaryTagController.text;
        _coverImageUrl = result['cover_image_url'] ?? _coverImageUrl;

        if (result['suggested_original_value'] != null) {
          _originalValueController.text = result['suggested_original_value'].toString();
        }
        if (result['suggested_start_price'] != null) {
          _startPriceController.text = result['suggested_start_price'].toString();
        }
        if (result['suggested_min_price'] != null) {
          _minPriceController.text = result['suggested_min_price'].toString();
        }
      });

      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          backgroundColor: Color(0xFF006C5B),
          duration: Duration(seconds: 4),
          content: Row(
            children: [
              Icon(Icons.auto_awesome, color: Colors.amber),
              SizedBox(width: 8),
              Expanded(
                child: Text(
                  "✨ AI Curated Mystery Description! (Specific items kept secret from customers)",
                  style: TextStyle(fontWeight: FontWeight.bold),
                ),
              ),
            ],
          ),
        ),
      );
    } else {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text("AI curation unavailable. Using existing description.")),
      );
    }
  }

  void _createDeal() async {
    final originalValue = double.tryParse(_originalValueController.text) ?? 0;
    final startPrice = double.tryParse(_startPriceController.text) ?? 0;
    final minPrice = double.tryParse(_minPriceController.text) ?? 0;
    final quantity = int.tryParse(_quantityController.text) ?? 0;

    if (originalValue <= 0 || startPrice <= 0 || minPrice <= 0 || quantity <= 0) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text("Please enter valid positive numbers.")),
      );
      return;
    }

    if (minPrice > startPrice) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text("Minimum price cannot exceed start price.")),
      );
      return;
    }

    setState(() {
      _isLoading = true;
    });

    bool success = false;
    try {
      success = await ApiService.createMysteryBox(
        title: _titleController.text.trim(),
        description: _descriptionController.text.trim(),
        dietaryTag: _dietaryTagController.text.trim(),
        imageUrl: _coverImageUrl,
        originalValue: originalValue,
        startPrice: startPrice,
        minPrice: minPrice,
        quantity: quantity,
        closingTime: DateTime.now().add(Duration(hours: _selectedHours)),
      );
    } catch (e) {
      debugPrint("Error creating deal: $e");
    }

    if (!mounted) return;

    setState(() {
      _isLoading = false;
    });

    if (success) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          backgroundColor: const Color(0xFF006C5B),
          content: Text("🎉 Mystery Box '$quantity boxes' Listed! Customers within 2km are being alerted!"),
        ),
      );
      await _loadMyDeals();
    } else {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text("Failed to create deal. Ensure backend is running.")),
      );
    }
  }

  Future<void> _confirmSignOut() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: const Row(
          children: [
            Icon(Icons.logout_rounded, color: Color(0xFF006C5B)),
            SizedBox(width: 8),
            Text(
              "Sign Out",
              style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
            ),
          ],
        ),
        content: const Text(
          "End this vendor session on this device? You will need to sign in again to manage listings.",
          style: TextStyle(fontSize: 13, color: Colors.grey),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text("Cancel"),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: const Color(0xFF006C5B),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(12),
              ),
            ),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text(
              "Sign Out",
              style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold),
            ),
          ),
        ],
      ),
    );

    if (confirmed != true || !mounted) return;

    await ApiService.signOut();
    if (!mounted) return;
    Navigator.pushNamedAndRemoveUntil(context, '/', (r) => false);
  }

  void _openRedeemDialog() {
    final TextEditingController passCodeCtrl = TextEditingController();
    String? dialogError;
    bool isVerifying = false;

    showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) {
          return AlertDialog(
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
            title: const Row(
              children: [
                Icon(Icons.pin_outlined, color: Color(0xFF006C5B), size: 28),
                SizedBox(width: 10),
                Expanded(
                  child: Text(
                    "Verify Pickup",
                    style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
                  ),
                ),
              ],
            ),
            content: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    "Enter the 4-digit code shown in the customer's app.",
                    style: TextStyle(fontSize: 13, color: Colors.grey),
                  ),
                  const SizedBox(height: 16),
                  TextField(
                    controller: passCodeCtrl,
                    keyboardType: TextInputType.number,
                    autofocus: true,
                    maxLength: 4,
                    textAlign: TextAlign.center,
                    inputFormatters: [
                      FilteringTextInputFormatter.digitsOnly,
                      LengthLimitingTextInputFormatter(4),
                    ],
                    style: const TextStyle(
                      fontSize: 30,
                      fontWeight: FontWeight.w900,
                      letterSpacing: 10,
                      color: Color(0xFF2D2D2D),
                    ),
                    decoration: InputDecoration(
                      counterText: "",
                      hintText: "0000",
                      hintStyle: TextStyle(
                        fontSize: 30,
                        letterSpacing: 10,
                        color: Colors.grey.shade300,
                      ),
                      border: OutlineInputBorder(borderRadius: BorderRadius.circular(14)),
                      errorText: dialogError,
                    ),
                    onChanged: (_) {
                      if (dialogError != null) {
                        setDialogState(() {
                          dialogError = null;
                        });
                      }
                    },
                  ),
                  if (dialogError != null) ...[
                    const SizedBox(height: 10),
                    Container(
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: Colors.red.shade50,
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(color: Colors.red.shade200),
                      ),
                      child: Row(
                        children: [
                          const Icon(Icons.cancel_rounded, color: Colors.red, size: 18),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              dialogError!,
                              style: TextStyle(color: Colors.red.shade900, fontSize: 12, fontWeight: FontWeight.bold),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                  const SizedBox(height: 16),
                  Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: const Color(0xFFF5F0E8),
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: const Color(0xFFD4C9B8)),
                    ),
                    child: const Row(
                      children: [
                        Icon(Icons.info_outline_rounded, color: Color(0xFF006C5B), size: 18),
                        SizedBox(width: 10),
                        Expanded(
                          child: Text(
                            "Ask the customer for the 4-digit code in their SaveBite app. Each code works only once.",
                            style: TextStyle(fontSize: 12, color: Color(0xFF6B5D52)),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: const Text("Cancel"),
              ),
              ElevatedButton.icon(
                icon: isVerifying
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(color: Colors.white, strokeWidth: 2),
                      )
                    : const Icon(Icons.verified_user_rounded, color: Colors.white, size: 18),
                label: Text(
                  isVerifying ? "Verifying..." : "Verify & Handover",
                  style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold),
                ),
                style: ElevatedButton.styleFrom(
                  backgroundColor: const Color(0xFF006C5B),
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                  padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                ),
                onPressed: isVerifying
                    ? null
                    : () async {
                        final input = passCodeCtrl.text.trim();
                        if (input.length != 4) {
                          setDialogState(() {
                            dialogError = "Enter all 4 digits";
                          });
                          return;
                        }

                        setDialogState(() {
                          isVerifying = true;
                          dialogError = null;
                        });

                        // Call strict database verification API
                        final verifyRes = await ApiService.verifyPickupCode(
                          pickupCode: input,
                        );

                        if (!ctx.mounted) return;

                        if (verifyRes['success'] == true) {
                          final orderData = verifyRes['order'] ?? {};
                          final dealId = (orderData['deal_id'] as num?)?.toInt();

                          // The server is the authority on status; this keeps the
                          // customer's local view in sync if both run on one device.
                          if (dealId != null) {
                            OrderManager().markOrderCollected(dealId);
                          }

                          Navigator.pop(ctx); // Close dialog

                          if (mounted) {
                            // The commission is booked server-side at this
                            // moment, so refresh both the order list and money.
                            _loadVendorOrders();
                            _loadRevenue();
                            _showVerifiedSuccessDialog(orderData, input);
                          }
                        } else {
                          setDialogState(() {
                            isVerifying = false;
                            dialogError = verifyRes['message'] ?? "Invalid or already collected code";
                          });
                        }
                      },
              ),
            ],
          );
        },
      ),
    );
  }

  void _showVerifiedSuccessDialog(Map<String, dynamic> order, String code) {
    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 70,
              height: 70,
              decoration: BoxDecoration(
                color: Colors.green.shade50,
                shape: BoxShape.circle,
                border: Border.all(color: Colors.green.shade300, width: 2),
              ),
              child: const Icon(Icons.check_circle_rounded, color: Colors.green, size: 48),
            ),
            const SizedBox(height: 16),
            const Text(
              "Pickup Verified!",
              style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold),
            ),
            const SizedBox(height: 6),
            Text(
              "Release mystery box to customer now.",
              style: TextStyle(fontSize: 13, color: Colors.grey.shade600),
            ),
            const SizedBox(height: 16),
            Container(
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: Colors.grey.shade100,
                borderRadius: BorderRadius.circular(16),
              ),
              child: Column(
                children: [
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      const Text("Pass Code:", style: TextStyle(fontSize: 12, color: Colors.grey)),
                      Text(code, style: const TextStyle(fontWeight: FontWeight.bold, color: Color(0xFF006C5B))),
                    ],
                  ),
                  const Divider(height: 16),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      const Text("Customer:", style: TextStyle(fontSize: 12, color: Colors.grey)),
                      Text(order['student_name'] as String? ?? "Customer", style: const TextStyle(fontWeight: FontWeight.bold)),
                    ],
                  ),
                  const SizedBox(height: 6),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      const Text("Paid Value:", style: TextStyle(fontSize: 12, color: Colors.grey)),
                      Text("₹${order['paid_price'] ?? '180'}", style: const TextStyle(fontWeight: FontWeight.bold, color: Colors.green)),
                    ],
                  ),
                ],
              ),
            ),
            const SizedBox(height: 20),
            SizedBox(
              width: double.infinity,
              height: 48,
              child: ElevatedButton(
                style: ElevatedButton.styleFrom(
                  backgroundColor: const Color(0xFF006C5B),
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                ),
                onPressed: () => Navigator.pop(ctx),
                child: const Text("Handover Complete", style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold)),
              ),
            ),
          ],
        ),
      ),
    );
  }

  @override
  void initState() {
    super.initState();
    _loadVendorOrders();
    _loadMyDeals();
    _loadRevenue();
  }

  /// Loads the money view: what SaveBite keeps, what the shop is paid.
  Future<void> _loadRevenue() async {
    setState(() => _revenueLoading = true);
    final revenue = await ApiService.getMyRevenue();
    if (!mounted) return;
    setState(() {
      _revenue = revenue;
      _revenueLoading = false;
    });
  }

  /// Loads this store's listings (including paused and expired ones).
  Future<void> _loadMyDeals() async {
    setState(() => _dealsLoading = true);
    final deals = await ApiService.getMyDeals();
    if (!mounted) return;
    setState(() {
      _myDeals = deals.whereType<Map<String, dynamic>>().toList();
      _dealsLoading = false;
    });
  }

  /// Pause/resume one listing. Paused boxes leave the customer feed at once.
  Future<void> _toggleListing(Map<String, dynamic> deal, bool active) async {
    final id = (deal['id'] as num?)?.toInt();
    if (id == null) return;

    final result = await ApiService.setDealActive(dealId: id, active: active);
    if (!mounted) return;

    final ok = result['success'] == true;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        backgroundColor: ok ? const Color(0xFF006C5B) : Colors.red.shade700,
        content: Text((result['message'] ?? 'Listing updated.').toString()),
      ),
    );
    if (ok) await _loadMyDeals();
  }

  /// Loads this store's real orders (pending handovers first) from the API.
  Future<void> _loadVendorOrders() async {
    setState(() => _ordersLoading = true);
    final orders = await ApiService.getMyVendorOrders();
    if (!mounted) return;
    setState(() {
      _vendorOrders = orders.whereType<Map<String, dynamic>>().toList();
      _ordersLoading = false;
    });
  }

  @override
  void dispose() {
    _originalValueController.dispose();
    _startPriceController.dispose();
    _minPriceController.dispose();
    _quantityController.dispose();
    _titleController.dispose();
    _descriptionController.dispose();
    _dietaryTagController.dispose();
    _itemsHintController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.grey[50],
      appBar: AppBar(
        title: const Text('Vendor Partner Portal', style: TextStyle(fontWeight: FontWeight.bold)),
        backgroundColor: const Color(0xFF006C5B),
        foregroundColor: Colors.white,
        elevation: 0,
        actions: [
          IconButton(
            tooltip: 'Verify a pickup code',
            icon: const Icon(Icons.pin_outlined),
            onPressed: _openRedeemDialog,
          ),
          IconButton(
            tooltip: 'Switch to Customer Mode',
            icon: const Icon(Icons.swap_horiz_rounded),
            onPressed: () {
              Navigator.pushReplacement(
                context,
                MaterialPageRoute(builder: (context) => const RoleSelectionScreen()),
              );
            },
          ),
          IconButton(
            tooltip: 'Sign Out',
            icon: const Icon(Icons.logout_rounded),
            onPressed: _confirmSignOut,
          ),
        ],
      ),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(20.0),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // Store Info Card — identity comes from the signed-in session, so
            // it always matches the account actually creating the listings.
            Container(
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(20),
                border: Border.all(color: Colors.grey[200]!),
              ),
              child: Row(
                children: [
                  const CircleAvatar(
                    radius: 26,
                    backgroundColor: Color(0xFFE0F2F1),
                    child: Icon(Icons.storefront_rounded, color: Color(0xFF006C5B), size: 28),
                  ),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          SessionService().name ?? 'Your Shop',
                          style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 16),
                          overflow: TextOverflow.ellipsis,
                        ),
                        Text(
                          SessionService().email ?? '',
                          style: const TextStyle(color: Colors.grey, fontSize: 13),
                          overflow: TextOverflow.ellipsis,
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),

            const SizedBox(height: 16),

            _buildLiveOrdersCard(),

            const SizedBox(height: 16),

            _buildRevenueCard(),

            const SizedBox(height: 16),

            _buildMyListingsCard(),

            const SizedBox(height: 16),

            // The daily loop, spelled out once so a new partner always knows
            // what to do next without hunting through the page.
            Container(
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                color: SaveBiteTheme.cream.withValues(alpha: 0.55),
                borderRadius: BorderRadius.circular(20),
                border: Border.all(color: SaveBiteTheme.border),
              ),
              child: const Row(
                children: [
                  _VendorLoopStep(
                    index: '1',
                    icon: Icons.inventory_2_rounded,
                    title: 'List surplus',
                    subtitle: 'AI writes the mystery ',
                  ),
                  _VendorLoopDivider(),
                  _VendorLoopStep(
                    index: '2',
                    icon: Icons.trending_down_rounded,
                    title: 'Price & relax',
                    subtitle: 'Price drops till floor ',
                  ),
                  _VendorLoopDivider(),
                  _VendorLoopStep(
                    index: '3',
                    icon: Icons.verified_rounded,
                    title: 'Verify & hand over',
                    subtitle: 'Type their 4-digit ', 
                  ),
                ],
              ),
            ),

            const SizedBox(height: 24),

            // AI Mystery Vision & Curator Section Header
            Row(
              children: [
                Container(
                  padding: const EdgeInsets.all(8),
                  decoration: BoxDecoration(
                    color: const Color(0xFF006C5B).withValues(alpha: 0.1),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: const Icon(Icons.auto_awesome, color: Color(0xFF006C5B), size: 22),
                ),
                const SizedBox(width: 10),
                const Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        "AI Mystery Box Curator",
                        style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
                      ),
                      Text(
                        "Add surplus items/photos • AI generates description keeping contents secret",
                        style: TextStyle(fontSize: 12, color: Colors.grey),
                      ),
                    ],
                  ),
                ),
              ],
            ),

            const SizedBox(height: 14),

            // AI Vision Box Container
            Container(
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(20),
                border: Border.all(color: const Color(0xFF006C5B).withValues(alpha: 0.2)),
                boxShadow: [
                  BoxShadow(
                    color: Colors.black.withValues(alpha: 0.03),
                    blurRadius: 10,
                    offset: const Offset(0, 4),
                  ),
                ],
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  // Mystery Shield Banner
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                    decoration: BoxDecoration(
                      color: const Color(0xFFE8F5E9),
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: Colors.green.shade200),
                    ),
                    child: const Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Icon(Icons.shield_outlined, color: Colors.green, size: 20),
                        SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            "🔒 Customer Mystery Shield Active: Photos and itemized names are analyzed by AI to craft an enticing description, but are KEPT HIDDEN from customers to preserve the mystery!",
                            style: TextStyle(fontSize: 12, color: Color(0xFF1B5E20), height: 1.3),
                          ),
                        ),
                      ],
                    ),
                  ),

                  const SizedBox(height: 14),

                  // Quick Sample Surplus Trays
                  const Text(
                    "Quick Surplus Photo Presets:",
                    style: TextStyle(fontWeight: FontWeight.bold, fontSize: 13),
                  ),
                  const SizedBox(height: 8),
                  SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Row(
                      children: _sampleSurplusTrays.map((tray) {
                        return Padding(
                          padding: const EdgeInsets.only(right: 8),
                          child: ActionChip(
                            avatar: const Icon(Icons.camera_alt_outlined, size: 14, color: Color(0xFF006C5B)),
                            label: Text(tray['title'], style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600)),
                            backgroundColor: Colors.grey[100],
                            onPressed: () => _loadSurplusTray(tray),
                          ),
                        );
                      }).toList(),
                    ),
                  ),

                  const SizedBox(height: 14),

                  // Surplus Item Photos Gallery
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Text(
                        "Surplus Item Photos (${_surplusItemPhotos.length}):",
                        style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13),
                      ),
                      TextButton.icon(
                        icon: const Icon(Icons.add_photo_alternate_outlined, size: 16),
                        label: const Text("Add Photo URL", style: TextStyle(fontSize: 12)),
                        onPressed: _addCustomPhotoPrompt,
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),

                  SizedBox(
                    height: 90,
                    child: ListView.builder(
                      scrollDirection: Axis.horizontal,
                      itemCount: _surplusItemPhotos.length + 1,
                      itemBuilder: (ctx, index) {
                        if (index == _surplusItemPhotos.length) {
                          return InkWell(
                            onTap: _addCustomPhotoPrompt,
                            borderRadius: BorderRadius.circular(14),
                            child: Container(
                              width: 80,
                              margin: const EdgeInsets.only(right: 10),
                              decoration: BoxDecoration(
                                color: Colors.grey[100],
                                borderRadius: BorderRadius.circular(14),
                                border: Border.all(color: Colors.grey[300]!, style: BorderStyle.solid),
                              ),
                              child: const Column(
                                mainAxisAlignment: MainAxisAlignment.center,
                                children: [
                                  Icon(Icons.add_a_photo_outlined, color: Colors.grey, size: 24),
                                  SizedBox(height: 4),
                                  Text("Add Item", style: TextStyle(fontSize: 10, color: Colors.grey)),
                                ],
                              ),
                            ),
                          );
                        }

                        final photo = _surplusItemPhotos[index];
                        return Stack(
                          children: [
                            Container(
                              width: 85,
                              margin: const EdgeInsets.only(right: 10),
                              decoration: BoxDecoration(
                                borderRadius: BorderRadius.circular(14),
                                border: Border.all(color: const Color(0xFF006C5B).withValues(alpha: 0.3)),
                                image: DecorationImage(
                                  image: NetworkImage(photo['url']!),
                                  fit: BoxFit.cover,
                                ),
                              ),
                            ),
                            Positioned(
                              top: 4,
                              right: 14,
                              child: GestureDetector(
                                onTap: () {
                                  setState(() {
                                    _surplusItemPhotos.removeAt(index);
                                  });
                                },
                                child: Container(
                                  padding: const EdgeInsets.all(3),
                                  decoration: const BoxDecoration(
                                    color: Colors.black54,
                                    shape: BoxShape.circle,
                                  ),
                                  child: const Icon(Icons.close, color: Colors.white, size: 12),
                                ),
                              ),
                            ),
                            Positioned(
                              bottom: 4,
                              left: 4,
                              right: 14,
                              child: Container(
                                padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
                                decoration: BoxDecoration(
                                  color: Colors.black87,
                                  borderRadius: BorderRadius.circular(6),
                                ),
                                child: Text(
                                  photo['name'] ?? 'Item',
                                  style: const TextStyle(color: Colors.white, fontSize: 9, fontWeight: FontWeight.bold),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  textAlign: TextAlign.center,
                                ),
                              ),
                            ),
                          ],
                        );
                      },
                    ),
                  ),

                  const SizedBox(height: 12),

                  // Optional notes / surplus item names for AI
                  TextField(
                    controller: _itemsHintController,
                    decoration: InputDecoration(
                      labelText: "Surplus Items in Kitchen (For AI Vision only)",
                      hintText: "e.g., 3 chocolate croissants, 2 pain au chocolat, muffins",
                      prefixIcon: const Icon(Icons.inventory_2_outlined, size: 20),
                      border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
                      contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
                    ),
                  ),

                  const SizedBox(height: 14),

                  // AI Curate Button
                  SizedBox(
                    width: double.infinity,
                    height: 48,
                    child: ElevatedButton.icon(
                      onPressed: _isAiCurating ? null : _generateAiMysteryDescription,
                      icon: _isAiCurating
                          ? const SizedBox(
                              width: 18,
                              height: 18,
                              child: CircularProgressIndicator(color: Colors.white, strokeWidth: 2),
                            )
                          : const Icon(Icons.auto_awesome, color: Colors.amber),
                      label: Text(
                        _isAiCurating ? "AI Analyzing Photos & Curating..." : "✨ Generate AI Mystery Description",
                        style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 14),
                      ),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: const Color(0xFF006C5B),
                        foregroundColor: Colors.white,
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                      ),
                    ),
                  ),
                ],
              ),
            ),

            const SizedBox(height: 24),

            // Section Title
            const Text(
              "Review & Publish Mystery Box",
              style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold),
            ),
            const SizedBox(height: 4),
            Text(
              "Below is what customers will see in the app. Exact surplus items remain a thrilling surprise!",
              style: TextStyle(color: Colors.grey[600], fontSize: 13),
            ),

            const SizedBox(height: 16),

            // Form Card
            Container(
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(20),
                boxShadow: [
                  BoxShadow(
                    color: Colors.black.withValues(alpha: 0.04),
                    blurRadius: 15,
                    offset: const Offset(0, 5),
                  )
                ],
              ),
              padding: const EdgeInsets.all(20),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  // Mystery Box Title (Customer Facing)
                  TextField(
                    controller: _titleController,
                    decoration: InputDecoration(
                      labelText: "Mystery Box Public Title",
                      prefixIcon: const Icon(Icons.card_giftcard_rounded, color: Color(0xFF006C5B)),
                      border: OutlineInputBorder(borderRadius: BorderRadius.circular(14)),
                    ),
                  ),
                  const SizedBox(height: 16),

                  // Mystery Description (Customer Facing - No items revealed)
                  TextField(
                    controller: _descriptionController,
                    maxLines: 3,
                    decoration: InputDecoration(
                      labelText: "Customer Mystery Description (Keeps exact items secret)",
                      helperText: "Appetizing description emphasizing freshness, artisanal bake & value",
                      prefixIcon: const Icon(Icons.description_outlined, color: Color(0xFF006C5B)),
                      border: OutlineInputBorder(borderRadius: BorderRadius.circular(14)),
                    ),
                  ),
                  const SizedBox(height: 16),

                  // Dietary Tag
                  TextField(
                    controller: _dietaryTagController,
                    decoration: InputDecoration(
                      labelText: "Dietary & Freshness Badge",
                      prefixIcon: const Icon(Icons.eco_outlined, color: Colors.green),
                      border: OutlineInputBorder(borderRadius: BorderRadius.circular(14)),
                    ),
                  ),
                  const SizedBox(height: 16),

                  _buildInputField(
                    label: "Original Value (₹)",
                    icon: Icons.currency_rupee,
                    controller: _originalValueController,
                  ),
                  const SizedBox(height: 16),
                  Row(
                    children: [
                      Expanded(
                        child: _buildInputField(
                          label: "Start Price (₹)",
                          icon: Icons.trending_down,
                          controller: _startPriceController,
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: _buildInputField(
                          label: "Min Floor (₹)",
                          icon: Icons.price_change,
                          controller: _minPriceController,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Text(
                    "Boxes sell at Start Price when listed, then gently drop toward Min Floor as closing time approaches — automatic pricing, nothing to manage.",
                    style: TextStyle(fontSize: 12, color: Colors.grey[600], height: 1.3),
                  ),
                  const SizedBox(height: 16),
                  _buildInputField(
                    label: "Quantity of Boxes Available",
                    icon: Icons.inventory_2_outlined,
                    controller: _quantityController,
                  ),
                  const SizedBox(height: 16),
                  // Closing Hours Selector
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                    decoration: BoxDecoration(
                      border: Border.all(color: Colors.grey[300]!),
                      borderRadius: BorderRadius.circular(14),
                      color: Colors.grey[50],
                    ),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        const Row(
                          children: [
                            Icon(Icons.timer_outlined, color: Colors.grey, size: 20),
                            SizedBox(width: 8),
                            Text("Listing Duration:", style: TextStyle(fontWeight: FontWeight.w600, fontSize: 14)),
                          ],
                        ),
                        DropdownButton<int>(
                          value: _selectedHours,
                          underline: const SizedBox(),
                          items: const [
                            DropdownMenuItem(value: 2, child: Text("2 Hours")),
                            DropdownMenuItem(value: 4, child: Text("4 Hours")),
                            DropdownMenuItem(value: 6, child: Text("6 Hours")),
                            DropdownMenuItem(value: 8, child: Text("8 Hours")),
                          ],
                          onChanged: (val) {
                            if (val != null) setState(() => _selectedHours = val);
                          },
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),

            const SizedBox(height: 24),

            // Submit Button
            SizedBox(
              width: double.infinity,
              height: 52,
              child: ElevatedButton.icon(
                onPressed: _isLoading ? null : _createDeal,
                icon: const Icon(Icons.flash_on_rounded),
                label: _isLoading
                    ? const SizedBox(
                        width: 22,
                        height: 22,
                        child: CircularProgressIndicator(color: Colors.white, strokeWidth: 2.5),
                      )
                    : const Text(
                        "List Mystery Box Now",
                        style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
                      ),
                style: ElevatedButton.styleFrom(
                  backgroundColor: const Color(0xFF006C5B),
                  foregroundColor: Colors.white,
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
                  elevation: 2,
                ),
              ),
            ),

            const SizedBox(height: 20),

            // Secondary Quick Action
            Center(
              child: TextButton.icon(
                onPressed: _openRedeemDialog,
                icon: const Icon(Icons.pin_outlined, color: Color(0xFF006C5B)),
                label: const Text(
                  "Customer Arrived? Verify Pickup",
                  style: TextStyle(color: Color(0xFF006C5B), fontWeight: FontWeight.bold),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// The shop's own boxes. A listing used to be create-only, which left a
  /// vendor unable to pull a batch when the kitchen ran out or the counter got
  /// busy — pausing here hides it from customers in one tap.
  Widget _buildMyListingsCard() {
    final liveCount = _myDeals.where((d) {
      final quantity = (d['quantity'] as num?)?.toInt() ?? 0;
      return d['is_active'] == true && d['expired'] != true && quantity > 0;
    }).length;

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: Colors.grey[200]!),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(Icons.inventory_2_rounded, color: Color(0xFF006C5B), size: 22),
              const SizedBox(width: 8),
              const Expanded(
                child: Text(
                  "Your Listings",
                  style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16),
                ),
              ),
              IconButton(
                tooltip: 'Refresh listings',
                onPressed: _dealsLoading ? null : _loadMyDeals,
                icon: _dealsLoading
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(strokeWidth: 2, color: Color(0xFF006C5B)),
                      )
                    : const Icon(Icons.refresh_rounded, color: Color(0xFF006C5B), size: 20),
              ),
            ],
          ),
          Text(
            "$liveCount live • pause a batch to hide it from customers instantly",
            style: const TextStyle(fontSize: 12, color: Colors.grey),
          ),
          if (_myDeals.isEmpty) ...[
            const SizedBox(height: 12),
            Text(
              _dealsLoading
                  ? "Loading listings…"
                  : "No boxes published yet. Your first surplus box appears here the moment you publish it.",
              style: TextStyle(fontSize: 12.5, color: Colors.grey[700], height: 1.3),
            ),
          ] else ...[
            const SizedBox(height: 10),
            ..._myDeals.take(6).map(_buildListingRow),
          ],
        ],
      ),
    );
  }

  Widget _buildListingRow(Map<String, dynamic> deal) {
    final title = deal['title'] as String? ?? 'Surplus Box';
    final imageUrl = deal['image_url'] as String?;
    final isActive = deal['is_active'] == true;
    final expired = deal['expired'] == true;
    final quantity = (deal['quantity'] as num?)?.toInt() ?? 0;
    final price = (deal['current_price'] as num?)?.toDouble() ?? 0;
    final sold = (deal['orders_count'] as num?)?.toInt() ?? 0;

    // A closed or sold-out batch cannot be resumed — it needs a fresh listing.
    final effectiveLive = isActive && !expired && quantity > 0;
    final canResume = !expired && quantity > 0;

    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Row(
        children: [
          ClipRRect(
            borderRadius: BorderRadius.circular(10),
            child: SizedBox(
              width: 44,
              height: 44,
              child: (imageUrl != null && imageUrl.isNotEmpty)
                  ? Image.network(
                      imageUrl,
                      fit: BoxFit.cover,
                      errorBuilder: (_, __, ___) => _listingThumbFallback(),
                    )
                  : _listingThumbFallback(),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13),
                ),
                Text(
                  expired
                      ? "Window closed • $sold sold"
                      : "₹${price.toStringAsFixed(0)} · $quantity left · $sold sold",
                  style: const TextStyle(fontSize: 11, color: Colors.grey),
                  overflow: TextOverflow.ellipsis,
                ),
              ],
            ),
          ),
          SizedBox(
            width: 76,
            child: TextButton(
              onPressed: (effectiveLive || canResume)
                  ? () => _toggleListing(deal, !effectiveLive)
                  : null,
              style: TextButton.styleFrom(
                foregroundColor: effectiveLive ? Colors.red.shade700 : const Color(0xFF006C5B),
                padding: EdgeInsets.zero,
                visualDensity: VisualDensity.compact,
              ),
              child: Text(
                effectiveLive ? 'Pause' : (canResume ? 'Resume' : 'Ended'),
                style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _listingThumbFallback() {
    return Container(
      color: const Color(0xFFE0F2F1),
      child: const Icon(Icons.lunch_dining_rounded, color: Color(0xFF006C5B), size: 20),
    );
  }

  /// The money view. SaveBite books a commission when a box is actually
  /// collected, so this card answers the only question a partner asks:
  /// what did I earn, what did the platform keep, and when am I paid?
  Widget _buildRevenueCard() {
    final lifetime = (_revenue?['lifetime'] as Map?)?.cast<String, dynamic>();
    final month = (_revenue?['this_month'] as Map?)?.cast<String, dynamic>();
    final commission = (_revenue?['commission'] as Map?)?.cast<String, dynamic>();
    final boxes = (lifetime?['boxes_saved'] as num?)?.toInt() ?? 0;
    final payout = (month?['vendor_payout'] as num?)?.toDouble() ?? 0;
    final pending = (_revenue?['pending_payout'] as num?)?.toDouble() ?? 0;
    final platformShare = (month?['platform_share'] as num?)?.toDouble() ?? 0;
    final rate = (commission?['rate_percent'] as num?)?.toDouble() ?? 20;

    Widget row(String label, String value, {Color? colour, bool bold = false}) {
      return Padding(
        padding: const EdgeInsets.only(top: 6),
        child: Row(
          children: [
            Expanded(
              child: Text(label,
                  style: TextStyle(fontSize: 12, color: Colors.grey[700])),
            ),
            Text(
              value,
              style: TextStyle(
                fontSize: 12.5,
                fontWeight: bold ? FontWeight.bold : FontWeight.w600,
                color: colour ?? const Color(0xFF2B1D15),
              ),
            ),
          ],
        ),
      );
    }

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: Colors.grey[200]!),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(Icons.account_balance_wallet_rounded,
                  color: Color(0xFF006C5B), size: 22),
              const SizedBox(width: 8),
              const Expanded(
                child: Text('Earnings & payout',
                    style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16)),
              ),
              IconButton(
                tooltip: 'Refresh earnings',
                onPressed: _revenueLoading ? null : _loadRevenue,
                icon: _revenueLoading
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(
                            strokeWidth: 2, color: Color(0xFF006C5B)))
                    : const Icon(Icons.refresh_rounded,
                        color: Color(0xFF006C5B), size: 20),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Text(
                '₹${payout.toStringAsFixed(0)}',
                style: const TextStyle(
                    fontSize: 30,
                    fontWeight: FontWeight.w800,
                    color: Color(0xFF006C5B),
                    height: 1),
              ),
              const SizedBox(width: 8),
              Padding(
                padding: const EdgeInsets.only(bottom: 4),
                child: Text('paid out this month',
                    style: TextStyle(fontSize: 12, color: Colors.grey[600])),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            decoration: BoxDecoration(
              color: const Color(0xFFE0F2F1),
              borderRadius: BorderRadius.circular(20),
            ),
            child: Text(
              '${commission?['tier'] ?? 'New Partner'} · ${rate.toStringAsFixed(0)}% commission',
              style: const TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w700,
                  color: Color(0xFF005A4B)),
            ),
          ),
          const Divider(height: 22),
          row('Boxes rescued', '$boxes'),
          row('Gross this month', '₹${((month?['gmv'] as num?)?.toDouble() ?? 0).toStringAsFixed(0)}'),
          row('Platform share ($rate%)', '− ₹${platformShare.toStringAsFixed(0)}'),
          row('Vendor payout', '₹${(payout).toStringAsFixed(0)}'),
          row('Platform share this month', '₹${platformShare.toStringAsFixed(0)}'),
          row('Pending settlement', '₹${pending.toStringAsFixed(0)}', bold: true),
          const SizedBox(height: 10),
          Text(
            'Commission is booked only when a customer collects a box. Cancelled '
            'or uncollected orders are refunded in full and earn nothing. '
            '${_revenue?['payout_cycle'] ?? 'Weekly payout'} to your registered account.',
            style: TextStyle(fontSize: 11, color: Colors.grey[600], height: 1.35),
          ),
        ],
      ),
    );
  }

  /// Live orders for this store, straight from the server. Pending handovers
  /// come first so staff see exactly who is waiting at the counter.
  Widget _buildLiveOrdersCard() {
    final pending = _vendorOrders
        .where((o) =>
            o['is_collected'] != true &&
            (o['status'] as String? ?? '') != 'CANCELLED')
        .toList();
    final collected =
        _vendorOrders.where((o) => o['is_collected'] == true).toList();
    final revenue = collected.fold<double>(
      0,
      (sum, o) => sum + ((o['paid_price'] as num?)?.toDouble() ?? 0),
    );
    final visible = [...pending, ...collected].take(8).toList();

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: Colors.grey[200]!),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(Icons.receipt_long_rounded,
                  color: Color(0xFF006C5B), size: 22),
              const SizedBox(width: 8),
              const Expanded(
                child: Text(
                  "Live Orders",
                  style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16),
                ),
              ),
              IconButton(
                tooltip: 'Refresh orders',
                onPressed: _ordersLoading ? null : _loadVendorOrders,
                icon: _ordersLoading
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(
                            strokeWidth: 2, color: Color(0xFF006C5B)),
                      )
                    : const Icon(Icons.refresh_rounded,
                        color: Color(0xFF006C5B), size: 20),
              ),
            ],
          ),
          Text(
            "${pending.length} waiting for handover • ₹${revenue.toStringAsFixed(0)} collected",
            style: const TextStyle(fontSize: 12, color: Colors.grey),
          ),
          if (visible.isEmpty) ...[
            const SizedBox(height: 14),
            Text(
              _ordersLoading
                  ? "Loading orders…"
                  : "No customer orders yet. New reservations appear here automatically.",
              style:
                  TextStyle(fontSize: 12.5, color: Colors.grey[700], height: 1.3),
            ),
          ] else ...[
            const SizedBox(height: 12),
            ...visible.map(_buildVendorOrderRow),
          ],
        ],
      ),
    );
  }

  Widget _buildVendorOrderRow(Map<String, dynamic> order) {
    final collected = order['is_collected'] == true;
    final status = (order['status'] as String? ?? 'PAID').toUpperCase();
    final paid = (order['paid_price'] as num?)?.toDouble() ?? 0;
    final code = order['pickup_code'] as String? ?? '—';
    final customer = order['student_name'] as String? ?? 'Customer';
    final title = order['deal_title'] as String? ?? 'Surplus Box';

    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            padding: const EdgeInsets.all(8),
            decoration: BoxDecoration(
              color: collected
                  ? const Color(0xFFE8F5E9)
                  : const Color(0xFFFFF3E0),
              borderRadius: BorderRadius.circular(10),
            ),
            child: Icon(
              collected
                  ? Icons.check_circle_outline_rounded
                  : Icons.pending_actions_rounded,
              size: 18,
              color: collected
                  ? const Color(0xFF2E7D32)
                  : const Color(0xFFFF8C42),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  customer,
                  style: const TextStyle(
                      fontWeight: FontWeight.bold, fontSize: 13.5),
                  overflow: TextOverflow.ellipsis,
                ),
                Text(
                  "$title • ₹${paid.toStringAsFixed(0)}",
                  style: const TextStyle(fontSize: 11.5, color: Colors.grey),
                  overflow: TextOverflow.ellipsis,
                ),
                const SizedBox(height: 3),
                Text(
                  code,
                  style: const TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w700,
                    letterSpacing: 1.1,
                    color: Color(0xFF006C5B),
                  ),
                ),
              ],
            ),
          ),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
            decoration: BoxDecoration(
              color: collected
                  ? const Color(0xFFE8F5E9)
                  : const Color(0xFFFFF3E0),
              borderRadius: BorderRadius.circular(8),
            ),
            child: Text(
              status,
              style: TextStyle(
                fontSize: 9.5,
                fontWeight: FontWeight.w700,
                color: collected
                    ? const Color(0xFF2E7D32)
                    : const Color(0xFFE65100),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildInputField({
    required String label,
    required IconData icon,
    required TextEditingController controller,
  }) {
    return TextField(
      controller: controller,
      keyboardType: TextInputType.number,
      decoration: InputDecoration(
        labelText: label,
        prefixIcon: Icon(icon, color: Colors.grey[600], size: 20),
        border: OutlineInputBorder(borderRadius: BorderRadius.circular(14)),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(14),
          borderSide: BorderSide(color: Colors.grey[300]!),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(14),
          borderSide: const BorderSide(color: Color(0xFF006C5B), width: 2),
        ),
        filled: true,
        fillColor: Colors.grey[50],
      ),
    );
  }
}

/// One numbered step of the vendor's daily loop (List → Price → Verify).
/// Purely presentational, matching the [common_ui] design language.
class _VendorLoopStep extends StatelessWidget {
  final String index;
  final IconData icon;
  final String title;
  final String subtitle;

  const _VendorLoopStep({
    required this.index,
    required this.icon,
    required this.title,
    required this.subtitle,
  });

  @override
  Widget build(BuildContext context) {
    return Expanded(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
            decoration: BoxDecoration(
              color: const Color(0xFF006C5B),
              borderRadius: BorderRadius.circular(8),
            ),
            child: Text(
              index,
              style: const TextStyle(
                color: Colors.white,
                fontSize: 11,
                fontWeight: FontWeight.w800,
              ),
            ),
          ),
          const SizedBox(height: 6),
          Icon(icon, size: 20, color: const Color(0xFF006C5B)),
          const SizedBox(height: 4),
          Text(
            title,
            style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: 2),
          Text(
            subtitle,
            style: TextStyle(fontSize: 10, color: Colors.grey[600], height: 1.25),
            maxLines: 2,
          ),
        ],
      ),
    );
  }
}

/// The small arrow connecting two adjacent _VendorLoopStep widgets.
class _VendorLoopDivider extends StatelessWidget {
  const _VendorLoopDivider();

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8),
      child: Icon(
        Icons.arrow_forward_ios_rounded,
        size: 14,
        color: Colors.grey[400],
      ),
    );
  }
}
