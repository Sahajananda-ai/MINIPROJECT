import 'dart:convert';
import 'package:http/http.dart' as http;
import 'dart:io' show Platform;
import 'package:flutter/foundation.dart' show kIsWeb, debugPrint;

import 'session_service.dart';

class ApiService {
  // Since we are running locally, we point to the FastAPI localhost server.
  /// Build-time override, e.g.
  ///   flutter build web --dart-define=API_BASE=http://127.0.0.1:8010
  static const String _apiBaseOverride = String.fromEnvironment('API_BASE');

  static String get baseUrl {
    if (_apiBaseOverride.isNotEmpty) return _apiBaseOverride;
    if (kIsWeb) {
      return 'http://127.0.0.1:8000';
    }
    if (Platform.isAndroid) {
      return 'http://10.0.2.2:8000';
    }
    return 'http://127.0.0.1:8000';
  }

  static Map<String, String> _headers({bool json = true}) {
    final headers = <String, String>{};
    if (json) headers['Content-Type'] = 'application/json';
    final token = SessionService().token;
    if (token != null && token.isNotEmpty) {
      headers['Authorization'] = 'Bearer $token';
    }
    return headers;
  }

  /// Reads the server's error message from a failed response, falling back to
  /// the status code so the UI never shows a blank error.
  static String _errorOf(http.Response response, {String fallback = 'Request failed'}) {
    try {
      final data = jsonDecode(response.body);
      if (data is Map && data['detail'] != null) {
        final detail = data['detail'];
        if (detail is List) {
          // Pydantic validation errors
          return detail
              .map((e) => '${e['msg'] ?? 'invalid input'}${e['loc'] != null ? ' (${e['loc'].skip(1).join('.')})' : ''}')
              .join('; ');
        }
        return detail.toString();
      }
    } catch (_) {}
    return fallback;
  }

  // ───────────────────────── AUTHENTICATION ─────────────────────────

  static Future<Map<String, dynamic>?> registerCustomer({
    required String name,
    required String email,
    required String password,
  }) async {
    // The backend's wire name for this account type is still "student";
    // renaming it would break every account already in the database.
    return _authCall('/auth/register/student', {
      'name': name,
      'email': email,
      'password': password,
    });
  }

  static Future<Map<String, dynamic>?> registerVendor({
    required String name,
    required String email,
    required String password,
    required String fssaiLicense,
    required String shopCategory,
    required double latitude,
    required double longitude,
  }) async {
    return _authCall('/auth/register/vendor', {
      'name': name,
      'email': email,
      'password': password,
      'fssai_license': fssaiLicense,
      'shop_category': shopCategory,
      'latitude': latitude,
      'longitude': longitude,
    });
  }

  static Future<Map<String, dynamic>?> login({
    required String email,
    required String password,
    required String role,
  }) async {
    return _authCall('/auth/login', {
      'email': email,
      'password': password,
      'role': role,
    });
  }

  static Future<Map<String, dynamic>?> _authCall(
      String path, Map<String, dynamic> body) async {
    try {
      final response = await http
          .post(
            Uri.parse('$baseUrl$path'),
            headers: {'Content-Type': 'application/json'},
            body: jsonEncode(body),
          )
          .timeout(const Duration(seconds: 10));

      if (response.statusCode == 200 || response.statusCode == 201) {
        final data = jsonDecode(response.body) as Map<String, dynamic>;
        SessionService().setSession(
          token: data['access_token'] as String,
          role: data['role'] as String,
          id: (data['id'] as num).toInt(),
          name: data['name'] as String?,
          email: data['email'] as String?,
        );
        return data;
      }
      return {'error': _errorOf(response, fallback: 'Sign in failed')};
    } catch (e) {
      debugPrint('Auth error: $e');
      return {'error': 'Backend unreachable. Please check your connection.'};
    }
  }

  /// Returns the signed-in user as the server sees them (validates the token).
  static Future<Map<String, dynamic>?> me() async {
    try {
      final response = await http.get(
        Uri.parse('$baseUrl/auth/me'),
        headers: _headers(json: false),
      );
      if (response.statusCode == 200) {
        return jsonDecode(response.body) as Map<String, dynamic>;
      }
    } catch (e) {
      debugPrint('me() error: $e');
    }
    return null;
  }

  static Future<void> signOut() => SessionService().clear();

  // ───────────────────────── VENDOR / DEALS ─────────────────────────

  /// Sends the Deal Data to the FastAPI Python server.
  /// The vendor identity comes from the session token, not from a parameter.
  static Future<bool> createMysteryBox({
    required double originalValue,
    required double startPrice,
    required double minPrice,
    required int quantity,
    required DateTime closingTime,
    String? title,
    String? description,
    String? dietaryTag,
    String? imageUrl,
  }) async {
    final response = await http.post(
      Uri.parse('$baseUrl/deals/create'),
      headers: _headers(),
      body: jsonEncode({
        "title": title ?? "Surplus Mystery Box",
        "description": description,
        "dietary_tag": dietaryTag ?? "Vegetarian",
        "image_url": imageUrl,
        "original_value": originalValue,
        "start_price": startPrice,
        "min_price": minPrice,
        "quantity": quantity,
        "closing_time": closingTime.toUtc().toIso8601String(),
      }),
    );

    if (response.statusCode == 201) {
      return true;
    } else {
      debugPrint("Create deal error: ${_errorOf(response)}");
      return false;
    }
  }

  /// The signed-in vendor's own listings, newest first, with live price,
  /// boxes left and how many boxes actually sold.
  static Future<List<dynamic>> getMyDeals() async {
    try {
      final response = await http
          .get(
            Uri.parse('$baseUrl/deals/mine'),
            headers: _headers(json: false),
          )
          .timeout(const Duration(seconds: 10));

      if (response.statusCode == 200) {
        return jsonDecode(response.body) as List<dynamic>;
      }
      debugPrint("getMyDeals HTTP ${response.statusCode}");
    } catch (e) {
      debugPrint("getMyDeals error: $e");
    }
    return [];
  }

  /// Pauses (active: false) or resumes (active: true) one of the vendor's
  /// listings. Paused boxes vanish from the customer feed immediately, while
  /// orders that are already paid stay valid for pickup.
  static Future<Map<String, dynamic>> setDealActive({
    required int dealId,
    required bool active,
  }) async {
    try {
      final response = await http
          .patch(
            Uri.parse('$baseUrl/deals/$dealId'),
            headers: _headers(),
            body: jsonEncode({"is_active": active}),
          )
          .timeout(const Duration(seconds: 10));

      final data = jsonDecode(response.body) as Map<String, dynamic>;
      if (response.statusCode == 200) return data;
      return {
        'success': false,
        'message': data['detail'] ?? 'Could not update this listing.',
      };
    } catch (e) {
      debugPrint("setDealActive error: $e");
      return {'success': false, 'message': 'Backend unreachable. Please try again.'};
    }
  }

  /// Fetches active deals, including the LIVE decayed `current_price`.
  ///
  /// Passing [lat]/[lng] turns this into a true hyperlocal feed: the server
  /// returns only shops inside [radiusMeters] (default 2 km), nearest first,
  /// each with a `distance_m`. Without coordinates every active box is
  /// returned, so the feed still works when location permission is denied.
  static Future<List<dynamic>> getActiveDeals({
    double? lat,
    double? lng,
    int radiusMeters = 2000,
  }) async {
    final params = <String, String>{};
    if (lat != null && lng != null) {
      params['lat'] = lat.toStringAsFixed(6);
      params['lng'] = lng.toStringAsFixed(6);
      params['radius'] = radiusMeters.toString();
    }
    final uri = params.isEmpty
        ? Uri.parse('$baseUrl/deals/active')
        : Uri.parse('$baseUrl/deals/active').replace(queryParameters: params);

    final response = await http.get(uri, headers: _headers(json: false));

    if (response.statusCode == 200) {
      return jsonDecode(response.body);
    } else {
      throw Exception('Failed to load deals');
    }
  }

  /// Reserves a deal for the signed-in customer (5 minute lock).
  static Future<Map<String, dynamic>?> reserveDeal({
    required int dealId,
  }) async {
    try {
      final response = await http
          .post(
            Uri.parse('$baseUrl/deals/reserve'),
            headers: _headers(),
            body: jsonEncode({"deal_id": dealId}),
          )
          .timeout(const Duration(seconds: 10));

      final data = jsonDecode(response.body) as Map<String, dynamic>;
      if (response.statusCode == 200) return data;
      return {'detail': data['detail'] ?? 'Reservation failed'};
    } catch (e) {
      debugPrint("Reserve error: $e");
      return null;
    }
  }

  /// Updates the signed-in customer's GPS location in PostGIS.
  static Future<bool> updateCustomerLocation({
    required int customerId,
    required double latitude,
    required double longitude,
  }) async {
    try {
      final response = await http.put(
        Uri.parse('$baseUrl/students/$customerId/location?latitude=$latitude&longitude=$longitude'),
        headers: _headers(json: false),
      );
      return response.statusCode == 200;
    } catch (e) {
      debugPrint("Location update error: $e");
      return false;
    }
  }

  /// Creates a finalized order in the database, permanently deducting stock and
  /// generating a verified pickup pass code.
  ///
  /// [clientRequestId] makes retries safe: the same key returns the same order.
  static Future<Map<String, dynamic>?> createOrder({
    required int dealId,
    required String clientRequestId,
    String paymentMethod = "UPI",
  }) async {
    try {
      final response = await http
          .post(
            Uri.parse('$baseUrl/deals/orders/create'),
            headers: _headers(),
            body: jsonEncode({
              "deal_id": dealId,
              "payment_method": paymentMethod,
              "client_request_id": clientRequestId,
            }),
          )
          .timeout(const Duration(seconds: 15));

      final data = jsonDecode(response.body) as Map<String, dynamic>;
      if (response.statusCode == 200) return data;
      return {'detail': data['detail'] ?? 'Order failed'};
    } catch (e) {
      debugPrint("Create order error: $e");
      return null;
    }
  }

  /// Cancels a not-yet-collected order and refunds the paid price.
  ///
  /// The server restores the stock and releases the pickup code in the same
  /// transaction, so the box genuinely goes back on sale for someone else.
  static Future<Map<String, dynamic>> cancelOrder({required int orderId}) async {
    try {
      final response = await http
          .post(
            Uri.parse('$baseUrl/deals/orders/$orderId/cancel'),
            headers: _headers(),
            body: jsonEncode({}),
          )
          .timeout(const Duration(seconds: 10));

      final data = jsonDecode(response.body) as Map<String, dynamic>;
      if (response.statusCode == 200) return data;
      return {
        'success': false,
        'message': data['detail'] ?? 'Could not cancel this order.',
      };
    } catch (e) {
      debugPrint("Cancel order error: $e");
      return {'success': false, 'message': 'Backend unreachable. Please try again.'};
    }
  }

  // ───────────────────────── PAYMENTS (RAZORPAY) ─────────────────────────

  /// Whether this server can take real card/UPI payments, and its public key.
  /// The secret never reaches the app.
  static Future<Map<String, dynamic>?> getPaymentConfig() async {
    try {
      final response = await http
          .get(
            Uri.parse('$baseUrl/payments/config'),
            headers: _headers(json: false),
          )
          .timeout(const Duration(seconds: 8));
      if (response.statusCode == 200) {
        return jsonDecode(response.body) as Map<String, dynamic>;
      }
    } catch (e) {
      debugPrint("Payment config error: $e");
    }
    return null;
  }

  /// Asks the server (never the browser) to create the gateway order for a box
  /// the customer is holding. The amount is fixed server-side, so a tampered
  /// client cannot pay ₹1 for a ₹200 box.
  static Future<Map<String, dynamic>?> createPaymentOrder({
    required int dealId,
    required String clientRequestId,
  }) async {
    try {
      final response = await http
          .post(
            Uri.parse('$baseUrl/payments/orders'),
            headers: _headers(),
            body: jsonEncode({
              "deal_id": dealId,
              "client_request_id": clientRequestId,
            }),
          )
          .timeout(const Duration(seconds: 20));

      final data = jsonDecode(response.body);
      if (response.statusCode == 200 && data is Map<String, dynamic>) return data;
      if (data is Map) {
        return {'detail': data['detail'] ?? 'Payment could not be started.'};
      }
    } catch (e) {
      debugPrint("Create payment order error: $e");
    }
    return null;
  }

  /// Sends the values Checkout returned for server-side signature verification.
  /// Only a verified payment produces an order and a pickup code.
  static Future<Map<String, dynamic>> verifyPayment({
    required int dealId,
    required String razorpayOrderId,
    required String razorpayPaymentId,
    required String razorpaySignature,
    required String clientRequestId,
  }) async {
    try {
      final response = await http
          .post(
            Uri.parse('$baseUrl/payments/verify'),
            headers: _headers(),
            body: jsonEncode({
              "deal_id": dealId,
              "razorpay_order_id": razorpayOrderId,
              "razorpay_payment_id": razorpayPaymentId,
              "razorpay_signature": razorpaySignature,
              "client_request_id": clientRequestId,
            }),
          )
          .timeout(const Duration(seconds: 20));

      final data = jsonDecode(response.body) as Map<String, dynamic>;
      if (response.statusCode == 200) return data;
      return {'detail': data['detail'] ?? 'That payment could not be verified.'};
    } catch (e) {
      debugPrint("Verify payment error: $e");
      return {'detail': 'We could not confirm the payment. Check My Pickups before paying again.'};
    }
  }

  /// Fetches the signed-in customer's real orders from the server.
  static Future<List<dynamic>> getMyOrders() async {
    try {
      final response = await http
          .get(
            Uri.parse('$baseUrl/deals/orders/me'),
            headers: _headers(json: false),
          )
          .timeout(const Duration(seconds: 10));

      if (response.statusCode == 200) {
        return jsonDecode(response.body) as List<dynamic>;
      }
      debugPrint("getMyOrders HTTP ${response.statusCode}");
    } catch (e) {
      debugPrint("getMyOrders error: $e");
    }
    return [];
  }

  /// Fetches live orders for the signed-in vendor's store.
  static Future<List<dynamic>> getMyVendorOrders() async {
    try {
      final response = await http
          .get(
            Uri.parse('$baseUrl/deals/orders/vendor/me'),
            headers: _headers(json: false),
          )
          .timeout(const Duration(seconds: 10));

      if (response.statusCode == 200) {
        return jsonDecode(response.body) as List<dynamic>;
      }
      debugPrint("getMyVendorOrders HTTP ${response.statusCode}");
    } catch (e) {
      debugPrint("getMyVendorOrders error: $e");
    }
    return [];
  }

  /// Verifies a customer pickup code. The redeeming store is taken from the
  /// vendor's token server-side, so only the right store can redeem a code.
  static Future<Map<String, dynamic>> verifyPickupCode({
    required String pickupCode,
  }) async {
    try {
      final response = await http
          .post(
            Uri.parse('$baseUrl/deals/orders/verify-pickup'),
            headers: _headers(),
            body: jsonEncode({"pickup_code": pickupCode.trim().toUpperCase()}),
          )
          .timeout(const Duration(seconds: 10));

      final data = jsonDecode(response.body) as Map<String, dynamic>;
      if (response.statusCode == 200) {
        return {
          "success": true,
          "message": data["message"],
          "order": data["order"]
        };
      }
      return {
        "success": false,
        "message": data["detail"] ?? "Invalid passcode",
        "status": response.statusCode,
      };
    } catch (e) {
      debugPrint("Verify code error: $e");
      return {"success": false, "message": "Backend unreachable or connection error"};
    }
  }

  // ───────────────────────── SAVED SHOPS ─────────────────────────

  /// The signed-in customer's saved shops, with what is live at each today.
  static Future<Map<String, dynamic>?> getFavourites({double? lat, double? lng}) async {
    try {
      final params = <String, String>{};
      if (lat != null && lng != null) {
        params['lat'] = lat.toStringAsFixed(6);
        params['lng'] = lng.toStringAsFixed(6);
      }
      final uri = params.isEmpty
          ? Uri.parse('$baseUrl/favourites')
          : Uri.parse('$baseUrl/favourites').replace(queryParameters: params);
      final response = await http.get(uri, headers: _headers(json: false)).timeout(const Duration(seconds: 10));
      if (response.statusCode == 200) {
        return jsonDecode(response.body) as Map<String, dynamic>;
      }
      debugPrint("getFavourites HTTP ${response.statusCode}");
    } catch (e) {
      debugPrint("getFavourites error: $e");
    }
    return null;
  }

  /// Saves or unsaves a shop. Returns the server's end state, or null on failure.
  static Future<Map<String, dynamic>?> toggleFavourite(int vendorId) async {
    try {
      final response = await http
          .post(Uri.parse('$baseUrl/favourites/$vendorId/toggle'), headers: _headers(), body: jsonEncode({}))
          .timeout(const Duration(seconds: 10));
      final data = jsonDecode(response.body);
      if (response.statusCode == 200 && data is Map<String, dynamic>) return data;
      if (data is Map) return {'detail': data['detail'] ?? 'Could not save this shop.'};
    } catch (e) {
      debugPrint("toggleFavourite error: $e");
    }
    return null;
  }

  /// One shop page: vendor, live boxes, rating breakdown and pickup details.
  ///
  /// Passing [lat]/[lng] adds the walking distance from the customer, exactly
  /// as the feed does, so the shop page agrees with the card they tapped.
  static Future<Map<String, dynamic>?> getStorefront({
    required int vendorId,
    double? lat,
    double? lng,
  }) async {
    try {
      final params = <String, String>{};
      if (lat != null && lng != null) {
        params['lat'] = lat.toStringAsFixed(6);
        params['lng'] = lng.toStringAsFixed(6);
      }
      final uri = params.isEmpty
          ? Uri.parse('$baseUrl/vendors/$vendorId/storefront')
          : Uri.parse('$baseUrl/vendors/$vendorId/storefront').replace(queryParameters: params);
      final response = await http.get(uri, headers: _headers(json: false)).timeout(const Duration(seconds: 10));
      if (response.statusCode == 200) {
        return jsonDecode(response.body) as Map<String, dynamic>;
      }
      debugPrint("getStorefront HTTP ${response.statusCode}");
    } catch (e) {
      debugPrint("getStorefront error: $e");
    }
    return null;
  }

  /// Submits a 1–5 star rating for a vendor. Returns the server's response
  /// (`new_rating`, `is_suspended`) or null when the call failed.
  static Future<Map<String, dynamic>?> rateVendor({
    required int vendorId,
    required double rating,
  }) async {
    if (vendorId <= 0) return null;
    try {
      final response = await http
          .post(
            Uri.parse('$baseUrl/vendors/$vendorId/rate'),
            headers: _headers(),
            body: jsonEncode({"rating": rating}),
          )
          .timeout(const Duration(seconds: 10));

      if (response.statusCode == 200) {
        return jsonDecode(response.body) as Map<String, dynamic>;
      }
      debugPrint("rateVendor HTTP ${response.statusCode}: ${response.body}");
    } catch (e) {
      debugPrint("rateVendor error: $e");
    }
    return null;
  }

  /// Fetches real walking street route coordinates from the free public OSRM Walking API.
  ///
  /// Besides the polyline, the result carries turn-by-turn `steps` — each with
  /// `instruction` (human text), `type`/`modifier` (for the icon) and
  /// `distanceMeters` — so the map can show actual directions instead of just a line.
  static Future<Map<String, dynamic>?> fetchWalkingRoute({
    required double startLng,
    required double startLat,
    required double endLng,
    required double endLat,
  }) async {
    try {
      final url = 'https://router.project-osrm.org/route/v1/walking/$startLng,$startLat;$endLng,$endLat?overview=full&geometries=geojson&steps=true';
      final response = await http.get(Uri.parse(url)).timeout(const Duration(seconds: 6));
      if (response.statusCode == 200) {
        final data = jsonDecode(response.body);
        if (data['routes'] != null && (data['routes'] as List).isNotEmpty) {
          final route = data['routes'][0];
          final coords = (route['geometry']['coordinates'] as List)
              .map((c) => [ (c[0] as num).toDouble(), (c[1] as num).toDouble() ])
              .toList();
          final distance = (route['distance'] as num).toDouble();
          final durationSec = (route['duration'] as num).toDouble();

          // Flatten every leg's steps into one readable instruction list.
          final List<Map<String, dynamic>> steps = [];
          for (final leg in (route['legs'] as List? ?? [])) {
            for (final step in (leg['steps'] as List? ?? [])) {
              final maneuver = step['maneuver'] ?? {};
              final type = maneuver['type']?.toString() ?? 'continue';
              final modifier = maneuver['modifier']?.toString();
              final street = (step['name']?.toString() ?? '').trim();
              steps.add({
                'instruction': _osrmInstruction(type, modifier, street),
                'type': type,
                'modifier': modifier,
                'street': street,
                'distanceMeters': ((step['distance'] as num?) ?? 0).round(),
              });
            }
          }

          return {
            'coordinates': coords,
            'distanceMeters': distance.round(),
            'durationMinutes': (durationSec / 60).round().clamp(1, 999),
            'steps': steps,
            'source': 'osrm',
          };
        }
      }
    } catch (e) {
      debugPrint("OSRM walking route error: $e");
    }
    return null;
  }

  /// Turns one OSRM maneuver into a human instruction like
  /// "Turn right onto 12th Main".
  static String _osrmInstruction(String type, String? modifier, String street) {
    final onto = street.isEmpty ? '' : ' onto $street';
    final on = street.isEmpty ? 'the path ahead' : street;
    switch (type) {
      case 'depart':
        return modifier == null ? 'Head $on' : 'Head ${_dirWord(modifier)} on $on';
      case 'arrive':
        return 'Arrive at your destination — show your pickup pass';
      case 'turn':
        if (modifier == 'uturn') return 'Make a U-turn$onto';
        return 'Turn ${_dirWord(modifier)}$onto';
      case 'end of road':
        return 'At the end of the road, turn ${_dirWord(modifier)}$onto';
      case 'new name':
        return 'Continue$onto';
      case 'merge':
        return 'Merge$onto';
      case 'roundabout':
      case 'rotary':
        return 'At the roundabout, take the exit$onto';
      case 'on ramp':
        return 'Take the ramp$onto';
      case 'off ramp':
        return 'Take the exit$onto';
      case 'fork':
        return 'Keep ${_dirWord(modifier)} at the fork$onto';
      case 'continue':
      default:
        if (modifier == 'uturn') return 'Make a U-turn and continue on $on';
        if (modifier != null && modifier != 'straight') {
          return 'Keep ${_dirWord(modifier)} on $on';
        }
        return street.isEmpty ? 'Continue straight ahead' : 'Continue on $on';
    }
  }

  static String _dirWord(String? modifier) {
    switch (modifier) {
      case 'slight left':
        return 'slightly left';
      case 'slight right':
        return 'slightly right';
      case 'sharp left':
        return 'sharp left';
      case 'sharp right':
        return 'sharp right';
      case 'uturn':
        return 'for a U-turn';
      case 'left':
        return 'left';
      case 'right':
        return 'right';
      default:
        return 'ahead';
    }
  }

  /// Asks SaveBite AI for personalized surplus recommendations
  static Future<Map<String, dynamic>?> getAiRecommendation({
    String query = "best value",
    double? maxBudget,
    String? category,
  }) async {
    try {
      final response = await http.post(
        Uri.parse('$baseUrl/ai/recommend'),
        headers: _headers(),
        body: jsonEncode({
          "query": query,
          "max_budget": maxBudget,
          "preferred_category": category,
        }),
      );
      if (response.statusCode == 200) {
        return jsonDecode(response.body);
      }
    } catch (e) {
      debugPrint("AI recommendation error: $e");
    }
    return null;
  }

  /// Sends a question to the SaveBite AI concierge and returns its reply.
  /// The answer is grounded in live deal data on the server, so it's real,
  /// not hallucinated. Returns {reply, source, active_deals} or null.
  static Future<Map<String, dynamic>?> askConcierge(String message) async {
    try {
      final response = await http.post(
        Uri.parse('$baseUrl/ai/chat'),
        headers: _headers(),
        body: jsonEncode({"message": message}),
      );
      if (response.statusCode == 200) {
        return jsonDecode(response.body);
      }
      debugPrint("Concierge error: ${response.body}");
    } catch (e) {
      debugPrint("Concierge request failed: $e");
    }
    return null;
  }

  /// Converts a pickup point's coordinates into a short human address
  /// (e.g. "Amarjyothi Nagara, Hebbal, Bengaluru") via the free
  /// Nominatim / OpenStreetMap reverse geocoder — no API key needed.
  ///
  /// Honours Nominatim's usage policy: identifying User-Agent and at most
  /// one request per second, with an in-memory cache so repeat renders
  /// never hit the network.
  static final Map<String, String?> _geocodeCache = {};
  static DateTime _lastGeocode = DateTime.fromMillisecondsSinceEpoch(0);

  static Future<String?> reverseGeocode(double latitude, double longitude) async {
    final key = '${latitude.toStringAsFixed(3)},${longitude.toStringAsFixed(3)}';
    if (_geocodeCache.containsKey(key)) return _geocodeCache[key];

    try {
      // Stay within 1 request/second as required by the Nominatim policy.
      final sinceLast = DateTime.now().difference(_lastGeocode);
      if (sinceLast.inMilliseconds < 1100) {
        await Future.delayed(Duration(milliseconds: 1100 - sinceLast.inMilliseconds));
      }
      _lastGeocode = DateTime.now();

      final url = Uri.parse(
        'https://nominatim.openstreetmap.org/reverse'
        '?format=jsonv2&zoom=16&lat=$latitude&lon=$longitude',
      );
      final response = await http.get(url, headers: {
        'User-Agent': 'SaveBiteApp/1.0 (food-rescue app)',
      }).timeout(const Duration(seconds: 6));

      String? result;
      if (response.statusCode == 200) {
        final data = jsonDecode(response.body) as Map<String, dynamic>;
        final full = (data['display_name'] as String?) ?? '';
        if (full.isNotEmpty) {
          // Keep only the locally meaningful part (street/area/city).
          final parts = full.split(', ').where((p) => p.trim().isNotEmpty).toList();
          result = parts.take(3).join(', ');
        }
      }
      _geocodeCache[key] = result;
      return result;
    } catch (e) {
      debugPrint("reverseGeocode error: $e");
      return null;
    }
  }

  /// Curates an enticing mystery description from surplus food photos/items without revealing contents
  static Future<Map<String, dynamic>?> generateMysteryBoxDescription({
    String? category,
    String? itemsText,
    List<String>? itemsDetected,
    String? imageBase64,
    String? imageUrl,
  }) async {
    try {
      final response = await http.post(
        Uri.parse('$baseUrl/ai/generate-box-description'),
        headers: _headers(),
        body: jsonEncode({
          "category": category ?? "Bakery",
          "items_text": itemsText,
          "items_detected": itemsDetected,
          "image_base64": imageBase64,
          "image_url": imageUrl,
        }),
      );
      if (response.statusCode == 200) {
        return jsonDecode(response.body);
      } else {
        debugPrint("AI Vision error: ${response.body}");
      }
    } catch (e) {
      debugPrint("AI Vision request failed: $e");
    }
    return null;
  }

  // ─────────────────── REVENUE, BUSINESS MODEL ───────────────────

  /// Public price list: commission tiers, impact-fund rate and a worked example.
  static Future<Map<String, dynamic>?> getRevenueConfig() async {
    try {
      final response = await http.get(Uri.parse('$baseUrl/revenue/config'));
      if (response.statusCode == 200) return jsonDecode(response.body);
    } catch (e) {
      debugPrint("Revenue config error: $e");
    }
    return null;
  }

  /// Marketplace-wide economics for the transparency card.
  static Future<Map<String, dynamic>?> getPlatformRevenue() async {
    try {
      final response = await http.get(Uri.parse('$baseUrl/revenue/platform'));
      if (response.statusCode == 200) return jsonDecode(response.body);
    } catch (e) {
      debugPrint("Platform revenue error: $e");
    }
    return null;
  }

  /// Vendor earnings: gross, fee, payout, tier.
  static Future<Map<String, dynamic>?> getMyRevenue() async {
    try {
      final response = await http.get(Uri.parse('$baseUrl/revenue/me'), headers: _headers(json: false));
      if (response.statusCode == 200) return jsonDecode(response.body);
    } catch (e) {
      debugPrint("Vendor revenue error: $e");
    }
    return null;
  }

  /// The split for one of the signed-in student's orders.
  static Future<Map<String, dynamic>?> getOrderQuote(int orderId) async {
    try {
      final response = await http.get(
        Uri.parse('$baseUrl/revenue/orders/$orderId/quote'),
        headers: _headers(json: false),
      );
      if (response.statusCode == 200) return jsonDecode(response.body);
    } catch (e) {
      debugPrint("Order quote error: $e");
    }
    return null;
  }

  // ──────────────────────── RESCUE AGENT ────────────────────────

  /// Runs the tool-using rescue agent and returns its decision plus full trace.
  static Future<Map<String, dynamic>?> runAgent({
    required String goal,
    double? budget,
    String? dietary,
    int maxWalkMinutes = 15,
    double? latitude,
    double? longitude,
    bool autoReserve = false,
  }) async {
    try {
      final response = await http
          .post(
            Uri.parse('$baseUrl/agent/plan'),
            headers: _headers(),
            body: jsonEncode({
              "goal": goal,
              "budget": budget,
              "dietary": dietary,
              "max_walk_minutes": maxWalkMinutes,
              "latitude": latitude,
              "longitude": longitude,
              "auto_reserve": autoReserve,
            }),
          )
          .timeout(const Duration(seconds: 25));
      if (response.statusCode == 200) return jsonDecode(response.body);
      return {'error': _errorOf(response, fallback: 'Agent could not run')};
    } catch (e) {
      debugPrint("Agent error: $e");
      return {'error': 'The agent is unreachable right now.'};
    }
  }

  static Future<List<dynamic>> getAgentRuns() async {
    try {
      final response = await http.get(Uri.parse('$baseUrl/agent/runs'), headers: _headers(json: false));
      if (response.statusCode == 200) {
        return (jsonDecode(response.body)['runs'] as List<dynamic>?) ?? [];
      }
    } catch (e) {
      debugPrint("Agent runs error: $e");
    }
    return [];
  }

  static Future<Map<String, dynamic>?> addAgentWatch({
    required String label,
    double? maxBudget,
    String? dietary,
    int maxWalkMinutes = 15,
    bool autoReserve = false,
  }) async {
    try {
      final response = await http.post(
        Uri.parse('$baseUrl/agent/watch'),
        headers: _headers(),
        body: jsonEncode({
          "label": label,
          "max_budget": maxBudget,
          "dietary": dietary,
          "max_walk_minutes": maxWalkMinutes,
          "auto_reserve": autoReserve,
        }),
      );
      if (response.statusCode == 200) return jsonDecode(response.body);
    } catch (e) {
      debugPrint("Agent watch error: $e");
    }
    return null;
  }

  static Future<List<dynamic>> getAgentWatchlist() async {
    try {
      final response = await http.get(Uri.parse('$baseUrl/agent/watchlist'), headers: _headers(json: false));
      if (response.statusCode == 200) {
        return (jsonDecode(response.body)['watchlist'] as List<dynamic>?) ?? [];
      }
    } catch (e) {
      debugPrint("Agent watchlist error: $e");
    }
    return [];
  }

  static Future<Map<String, dynamic>?> runAgentWatch(int watchId) async {
    try {
      final response = await http.post(
        Uri.parse('$baseUrl/agent/watch/$watchId/run'),
        headers: _headers(),
      );
      if (response.statusCode == 200) return jsonDecode(response.body);
    } catch (e) {
      debugPrint("Agent watch run error: $e");
    }
    return null;
  }

  static Future<void> deleteAgentWatch(int watchId) async {
    try {
      await http.delete(Uri.parse('$baseUrl/agent/watch/$watchId'), headers: _headers(json: false));
    } catch (e) {
      debugPrint("Agent watch delete error: $e");
    }
  }
}
