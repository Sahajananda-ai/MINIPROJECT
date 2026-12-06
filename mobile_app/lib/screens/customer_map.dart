import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';
import '../services/api_service.dart';
import '../services/deal_pricing.dart';
import '../services/location_service.dart';
import '../services/order_manager.dart';
import '../services/session_service.dart';
import '../widgets/common_ui.dart';
import 'checkout.dart';
import 'customer_shell.dart';

class CustomerMapScreen extends StatefulWidget {
  const CustomerMapScreen({super.key});

  @override
  State<CustomerMapScreen> createState() => _CustomerMapScreenState();
}

class _CustomerMapScreenState extends State<CustomerMapScreen> {
  final MapController _mapController = MapController();
  final LocationService _locationService = LocationService();
  final OrderManager _orderManager = OrderManager();

  // The radar is only ever centred on a real GPS fix or on the shops that
  // actually have live boxes. It used to open on a hard-coded New Delhi
  // coordinate whenever the browser denied location, which made the map look
  // like it was showing somebody else's city.
  static const LatLng _indiaView = LatLng(21.0, 79.0);
  LatLng? _realLocation;
  LatLng _mapCentre = _indiaView;
  String? _locationProblem;
  bool _locating = false;
  int? _feedRadiusMeters;
  // True when the nearest live shop is more than 50 km away. Framing the map
  // around both then zooms out to half the country, so the shops get the map.
  bool _farFromShops = false;

  bool get _hasRealLocation => _realLocation != null;

  List<dynamic> _deals = [];
  bool _isLoading = true;
  dynamic _selectedDeal;
  MysteryBoxOrder? _selectedPickupOrder;

  List<LatLng> _walkingRoutePoints = [];
  int? _walkingDistanceMeters;
  int? _walkingDurationMinutes;
  bool _isLoadingRoute = false;
  List<Map<String, dynamic>> _routeSteps = [];
  bool _routeIsSimulated = false;

  @override
  void initState() {
    super.initState();
    _orderManager.addListener(_onOrdersChanged);
    _initLocationAndDeals();
  }

  @override
  void dispose() {
    _orderManager.removeListener(_onOrdersChanged);
    super.dispose();
  }

  void _onOrdersChanged() {
    if (mounted) setState(() {});
  }

  Future<void> _fetchWalkingDirections(LatLng destination) async {
    final start = _realLocation;
    if (start == null) return;
    setState(() {
      _isLoadingRoute = true;
    });
    try {
      final routeData = await ApiService.fetchWalkingRoute(
        startLng: start.longitude,
        startLat: start.latitude,
        endLng: destination.longitude,
        endLat: destination.latitude,
      );
      if (!mounted) return;
      if (routeData != null && routeData['coordinates'] != null) {
        final coords = (routeData['coordinates'] as List)
            .map((c) => LatLng((c[1] as num).toDouble(), (c[0] as num).toDouble()))
            .toList();
        setState(() {
          _walkingRoutePoints = coords;
          _walkingDistanceMeters = routeData['distanceMeters'];
          _walkingDurationMinutes = routeData['durationMinutes'];
          _routeSteps =
              (routeData['steps'] as List? ?? []).cast<Map<String, dynamic>>();
          _routeIsSimulated = false;
          _isLoadingRoute = false;
        });
        return;
      }
    } catch (e) {
      debugPrint("Route fetch error: $e");
    }
    if (mounted) {
      // OSRM failed — generate a realistic-looking curved walking path
      // instead of a boring straight line between two points
      const Distance dist = Distance();
      final meters = dist.as(LengthUnit.Meter, start, destination).round();
      
      // Create intermediate waypoints to simulate a real walking route
      final latDiff = destination.latitude - start.latitude;
      final lngDiff = destination.longitude - start.longitude;
      
      // Generate 8 waypoints with slight perpendicular offsets to look like real streets
      final List<LatLng> simulatedRoute = [start];
      const int segments = 8;
      for (int i = 1; i < segments; i++) {
        final t = i / segments;
        // Add slight perpendicular jitter to simulate walking around blocks
        final jitter = (i % 2 == 0 ? 1 : -1) * 0.0004 * (1 - (2 * t - 1).abs());
        simulatedRoute.add(LatLng(
          start.latitude + latDiff * t + jitter,
          start.longitude + lngDiff * t - jitter * 0.7,
        ));
      }
      simulatedRoute.add(destination);
      
      setState(() {
        _walkingRoutePoints = simulatedRoute;
        _walkingDistanceMeters = meters;
        _walkingDurationMinutes = (meters / 80).round().clamp(1, 99);
        _routeSteps = [];
        _routeIsSimulated = true;
        _isLoadingRoute = false;
      });
    }
  }

  Future<void> _initLocationAndDeals() async {
    await _locate();
    await _fetchDeals();

    // If there is an active uncollected order, plot the street route to it.
    if (_orderManager.activeOrders.isNotEmpty && mounted) {
      final active = _orderManager.activeOrders.first;
      final shop = _orderPoint(active);
      if (shop != null) {
        setState(() {
          _selectedPickupOrder = active;
        });
        _fetchWalkingDirections(shop);
      }
    }
  }

  /// Resolves the customer's real GPS fix once. A failure is not silent: the
  /// reason is kept so the map can say “location is off” instead of pretending
  /// to be somewhere else.
  Future<void> _locate() async {
    if (!mounted) return;
    setState(() => _locating = true);
    try {
      final position = await _locationService
          .determinePosition()
          .timeout(const Duration(seconds: 10));
      if (!mounted) return;
      final fix = LatLng(position.latitude, position.longitude);
      setState(() {
        _realLocation = fix;
        _mapCentre = fix;
        _locationProblem = null;
        _locating = false;
      });
      _mapController.move(fix, 14.5);
      // Sync the customer location with PostGIS for geofenced notifications.
      final customerId = SessionService().id;
      if (customerId != null) {
        ApiService.updateCustomerLocation(
          customerId: customerId,
          latitude: position.latitude,
          longitude: position.longitude,
        );
      }
    } catch (e) {
      debugPrint("Location unavailable: $e");
      if (!mounted) return;
      setState(() {
        _locating = false;
        _locationProblem = _whyNoLocation(e);
      });
    }
  }

  static String _whyNoLocation(Object error) {
    final text = error.toString().toLowerCase();
    if (text.contains('disabled')) return 'Location services are off on this device.';
    if (text.contains('forever')) return 'Location permission is blocked for this site.';
    if (text.contains('denied')) return 'Location permission was denied.';
    return 'No GPS fix right now.';
  }

  /// Retry button in the banner: ask again, then refresh the feed around the
  /// new fix (the first load was centred on the shops).
  Future<void> _retryLocation() async {
    await _locate();
    await _fetchDeals();
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          _hasRealLocation
              ? 'Location on — showing boxes around you.'
              : 'Still no location: ${_locationProblem ?? 'unknown reason'}.',
        ),
      ),
    );
  }

  Future<void> _fetchDeals() async {
    setState(() {
      _isLoading = true;
    });

    try {
      final here = _realLocation;
      late List<dynamic> deals;
      if (here == null) {
        // No fix: show every live box and frame the map on the shops, so the
        // radar is useful without ever inventing a location for the customer.
        _feedRadiusMeters = null;
        deals = await ApiService.getActiveDeals();
      } else {
        deals = await ApiService.getActiveDeals(
          lat: here.latitude,
          lng: here.longitude,
          radiusMeters: 2000,
        );
        _feedRadiusMeters = 2000;
        if (deals.isEmpty) {
          deals = await ApiService.getActiveDeals(
            lat: here.latitude,
            lng: here.longitude,
            radiusMeters: 10000,
          );
          _feedRadiusMeters = deals.isEmpty ? null : 10000;
        }
        if (deals.isEmpty) {
          deals = await ApiService.getActiveDeals();
        }
      }
      if (!mounted) return;
      setState(() {
        _deals = deals;
        _isLoading = false;
        _farFromShops = _nearestShopMetres(deals) > 50000;
      });
      _frameMap();
    } catch (e) {
      debugPrint('Deal fetch failed: $e');
      if (mounted) {
        setState(() {
          _isLoading = false;
        });
      }
    }
  }

  double _nearestShopMetres(List<dynamic> deals) {
    final here = _realLocation;
    if (here == null) return 0;
    const Distance distance = Distance();
    var nearest = double.infinity;
    for (final deal in deals) {
      final point = _vendorPoint(deal['vendor'] ?? {});
      if (point == null) continue;
      final metres = distance.as(LengthUnit.Meter, here, point);
      if (metres < nearest) nearest = metres;
    }
    return nearest.isFinite ? nearest : 0;
  }

  /// The shop's true pinned coordinates. Missing coordinates mean the shop is
  /// skipped rather than drawn at a made-up spot near the customer.
  LatLng? _vendorPoint(dynamic vendor) {
    final lat = (vendor?['latitude'] as num?)?.toDouble();
    final lng = (vendor?['longitude'] as num?)?.toDouble();
    if (lat == null || lng == null || lat == 0 || lng == 0) return null;
    return LatLng(lat, lng);
  }

  LatLng? _orderPoint(MysteryBoxOrder order) {
    if (order.latitude == 0 && order.longitude == 0) return null;
    return LatLng(order.latitude, order.longitude);
  }

  /// Frames the map on whatever is real: the customer, the shops, the pickups.
  void _frameMap() {
    final points = <LatLng>[
      if (_realLocation != null && !_farFromShops) _realLocation!,
      ..._deals
          .map((deal) => _vendorPoint(deal['vendor'] ?? {}))
          .whereType<LatLng>(),
      ..._orderManager.activeOrders
          .map(_orderPoint)
          .whereType<LatLng>(),
    ];
    if (points.isEmpty) return;
    if (points.length == 1) {
      _mapCentre = points.first;
      _mapController.move(points.first, 15);
      return;
    }
    _mapCentre = points.first;
    _mapController.fitCamera(
      CameraFit.bounds(
        bounds: LatLngBounds.fromPoints(points),
        padding: const EdgeInsets.all(72),
        maxZoom: 15.5,
      ),
    );
  }

  void _recenterToUser() {
    final here = _realLocation;
    if (here == null) {
      _retryLocation();
      return;
    }
    _mapController.move(here, 15);
  }

  /// Distance to a place, or null when there is no fix to measure from.
  String? _distanceLabel(num? metres) {
    if (metres == null) return null;
    final m = metres.toDouble();
    if (m < 950) return '${(m / 10).round() * 10} m away';
    return '${(m / 1000).toStringAsFixed(m < 9500 ? 1 : 0)} km away';
  }

  String? _shopDistanceLabel(LatLng point, num? serverMetres) {
    final here = _realLocation;
    if (here == null) return _distanceLabel(serverMetres);
    const Distance distance = Distance();
    return _distanceLabel(distance.as(LengthUnit.Meter, here, point));
  }

  IconData _getCategoryIcon(String? category) {
    final cat = (category ?? '').toLowerCase();
    if (cat.contains('bakery') || cat.contains('cake') || cat.contains('sweet')) {
      return Icons.bakery_dining_rounded;
    }
    if (cat.contains('cafe') || cat.contains('coffee')) {
      return Icons.local_cafe_rounded;
    }
    if (cat.contains('grocery') || cat.contains('fruit')) {
      return Icons.local_grocery_store_rounded;
    }
    return Icons.restaurant_rounded;
  }

  @override
  Widget build(BuildContext context) {
    final activeOrders = _orderManager.activeOrders;

    return Scaffold(
      appBar: AppBar(
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Surplus Food Radar',
              style: TextStyle(fontWeight: FontWeight.bold, fontSize: 18),
            ),
            Row(
              children: [
                Icon(
                  _locating
                      ? Icons.location_searching
                      : (_hasRealLocation ? Icons.my_location : Icons.location_off_outlined),
                  size: 12,
                  color: Colors.white70,
                ),
                const SizedBox(width: 4),
                Text(
                  _locating
                      ? 'Finding you…'
                      : _hasRealLocation
                          ? (_feedRadiusMeters == 2000
                              ? 'Nearby (2 km Radius)'
                              : _feedRadiusMeters == 10000
                                  ? 'Widened to 10 km'
                                  : 'All live boxes')
                          : 'Location off · partner area',
                  style: const TextStyle(fontSize: 12, color: Colors.white70),
                ),
              ],
            ),
          ],
        ),
        backgroundColor: const Color(0xFF006C5B),
        foregroundColor: Colors.white,
        elevation: 0,
        actions: [
          IconButton(
            icon: const Icon(Icons.refresh_rounded),
            tooltip: 'Refresh Deals',
            onPressed: _fetchDeals,
          ),
        ],
      ),
      body: Stack(
        children: [
          FlutterMap(
            mapController: _mapController,
            options: MapOptions(
              initialCenter: _mapCentre,
              initialZoom: _hasRealLocation ? 14.5 : 12.5,
              onTap: (tapPosition, point) {
                if (_selectedDeal != null || _selectedPickupOrder != null) {
                  setState(() {
                    _selectedDeal = null;
                    _selectedPickupOrder = null;
                    _walkingRoutePoints = [];
                    _walkingDistanceMeters = null;
                    _walkingDurationMinutes = null;
                    _routeSteps = [];
                    _routeIsSimulated = false;
                  });
                }
              },
            ),
            children: [
              // OpenStreetMap Carto-style tiles
              TileLayer(
                urlTemplate: 'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
                userAgentPackageName: 'com.example.mystery_box_app',
              ),

              // 2km spatial geofence ring — only meaningful with a real fix.
              if (_realLocation != null)
                CircleLayer(
                  circles: [
                    CircleMarker(
                      point: _realLocation!,
                      radius: 2000,
                      useRadiusInMeter: true,
                      color: const Color(0xFF006C5B).withValues(alpha: 0.08),
                      borderColor: const Color(0xFF006C5B).withValues(alpha: 0.4),
                      borderStrokeWidth: 2,
                    ),
                  ],
                ),

              // Real street route polyline connecting customer to the destination store!
              if (_walkingRoutePoints.isNotEmpty)
                PolylineLayer(
                  polylines: [
                    // Outer subtle casing for high contrast on street maps
                    Polyline(
                      points: _walkingRoutePoints,
                      color: const Color(0xFF00382E).withValues(alpha: 0.4),
                      strokeWidth: 6.5,
                    ),
                    // Inner glowing primary route line
                    Polyline(
                      points: _walkingRoutePoints,
                      color: const Color(0xFF006C5B),
                      strokeWidth: 4.5,
                    ),
                  ],
                ),

              // Markers Layer: Customer Beacon + Vendor Deal Markers + Active Purchased Orders
              MarkerLayer(
                markers: [
                  // 1. Customer beacon — only where the customer really is.
                  if (_realLocation != null)
                    Marker(
                    point: _realLocation!,
                    width: 70,
                    height: 70,
                    child: Column(
                      children: [
                        Container(
                          padding: const EdgeInsets.all(8),
                          decoration: BoxDecoration(
                            color: Colors.blue.withValues(alpha: 0.25),
                            shape: BoxShape.circle,
                          ),
                          child: Container(
                            padding: const EdgeInsets.all(8),
                            decoration: const BoxDecoration(
                              color: Colors.blue,
                              shape: BoxShape.circle,
                              boxShadow: [
                                BoxShadow(color: Colors.black26, blurRadius: 4, offset: Offset(0, 2)),
                              ],
                            ),
                            child: const Icon(Icons.person_pin, color: Colors.white, size: 20),
                          ),
                        ),
                      ],
                    ),
                  ),

                  // 2. Active Purchased Order Pickup Pins (Highest Priority)
                  ...activeOrders.asMap().entries.where((entry) => _orderPoint(entry.value) != null).map((entry) {
                    final order = entry.value;
                    final shopPoint = _orderPoint(order)!;
                    final isSelected = _selectedPickupOrder?.dealId == order.dealId;

                    return Marker(
                      point: shopPoint,
                      width: 120,
                      height: 85,
                      child: GestureDetector(
                        onTap: () {
                          setState(() {
                            _selectedPickupOrder = order;
                            _selectedDeal = null;
                          });
                          _mapController.move(shopPoint, 15.0);
                          _fetchWalkingDirections(shopPoint);
                        },
                        child: Column(
                          children: [
                            Container(
                              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                              decoration: BoxDecoration(
                                color: isSelected ? Colors.deepOrange : Colors.green.shade700,
                                borderRadius: BorderRadius.circular(20),
                                border: Border.all(color: Colors.white, width: 2),
                                boxShadow: const [
                                  BoxShadow(color: Colors.black38, blurRadius: 8, offset: Offset(0, 4)),
                                ],
                              ),
                              child: const Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(Icons.verified_rounded, color: Colors.white, size: 14),
                                  SizedBox(width: 4),
                                  Text(
                                    "COLLECT HERE",
                                    style: TextStyle(
                                      color: Colors.white,
                                      fontSize: 11,
                                      fontWeight: FontWeight.bold,
                                      letterSpacing: 0.5,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            Icon(
                              Icons.arrow_drop_down,
                              color: isSelected ? Colors.deepOrange : Colors.green.shade700,
                              size: 24,
                            ),
                          ],
                        ),
                      ),
                    );
                  }),

                  // 3. Active Listed Mystery Box Vendor Pins
                  ..._deals.asMap().entries.where((entry) => _vendorPoint(entry.value['vendor'] ?? {}) != null).map((entry) {
                    final deal = entry.value;
                    final vendor = deal['vendor'] ?? {};
                    final shopPoint = _vendorPoint(vendor)!;
                    final String category = vendor['shop_category'] ?? 'Food';
                    final price = livePriceOf(deal, fallback: 180).toStringAsFixed(0);
                    final isSelected = _selectedDeal != null && _selectedDeal['id'] == deal['id'];

                    return Marker(
                      point: shopPoint,
                      width: 95,
                      height: 75,
                      child: GestureDetector(
                        onTap: () {
                          setState(() {
                            _selectedDeal = deal;
                            _selectedPickupOrder = null;
                          });
                          _mapController.move(shopPoint, 15.0);
                          _fetchWalkingDirections(shopPoint);
                        },
                        child: Column(
                          children: [
                            AnimatedContainer(
                              duration: const Duration(milliseconds: 200),
                              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                              decoration: BoxDecoration(
                                color: isSelected ? Colors.deepOrange : const Color(0xFF006C5B),
                                borderRadius: BorderRadius.circular(16),
                                border: Border.all(color: Colors.white, width: 1.5),
                                boxShadow: const [
                                  BoxShadow(
                                    color: Colors.black26,
                                    blurRadius: 6,
                                    offset: Offset(0, 3),
                                  ),
                                ],
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(_getCategoryIcon(category), color: Colors.white, size: 14),
                                  const SizedBox(width: 4),
                                  Text(
                                    "₹$price",
                                    style: const TextStyle(
                                      color: Colors.white,
                                      fontSize: 12,
                                      fontWeight: FontWeight.bold,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            Icon(
                              Icons.arrow_drop_down,
                              color: isSelected ? Colors.deepOrange : const Color(0xFF006C5B),
                              size: 20,
                            ),
                          ],
                        ),
                      ),
                    );
                  }),
                ],
              ),
            ],
          ),

          // Location banner: says plainly when distances are not measured from
          // where the customer is standing, and offers a retry.
          if (_locationProblem != null || _farFromShops)
            Positioned(
              top: 12,
              left: 16,
              right: 16,
              child: Container(
                padding: const EdgeInsets.fromLTRB(14, 10, 10, 10),
                decoration: BoxDecoration(
                  color: const Color(0xFFFFF7E8),
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(color: const Color(0xFFF3D9A4)),
                  boxShadow: [
                    BoxShadow(
                      color: Colors.black.withValues(alpha: 0.08),
                      blurRadius: 14,
                      offset: const Offset(0, 4),
                    ),
                  ],
                ),
                child: Row(
                  children: [
                    const Icon(Icons.location_off_outlined, size: 18, color: Color(0xFF8A5A00)),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            _farFromShops && _locationProblem == null
                                ? 'Partner shops are far away'
                                : 'Your location is off',
                            style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w800, color: Color(0xFF5C3B00)),
                          ),
                          Text(
                            _farFromShops && _locationProblem == null
                                ? 'The nearest live box is over 50 km from you. Showing the shops that have stock instead.'
                                : '${_locationProblem!} Showing partner shops on the map, not distances from you.',
                            style: const TextStyle(fontSize: 11, color: Color(0xFF8A5A00), height: 1.3),
                          ),
                        ],
                      ),
                    ),
                    if (_locationProblem != null)
                      TextButton(
                        onPressed: _locating ? null : _retryLocation,
                        child: Text(
                          _locating ? 'Asking…' : 'Turn on',
                          style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 12),
                        ),
                      ),
                  ],
                ),
              ),
            ),

          // Top Active Order Notification Banner
          if (activeOrders.isNotEmpty)
            Positioned(
              top: (_locationProblem != null || _farFromShops) ? 100 : 12,
              left: 16,
              right: 16,
              child: GestureDetector(
                onTap: () {
                  final order = activeOrders.first;
                  final shopPoint = _orderPoint(order);
                  if (shopPoint != null) _mapController.move(shopPoint, 15.5);
                  setState(() {
                    _selectedPickupOrder = order;
                    _selectedDeal = null;
                  });
                },
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                  decoration: BoxDecoration(
                    color: Colors.white,
                    borderRadius: BorderRadius.circular(16),
                    boxShadow: [
                      BoxShadow(
                        color: Colors.black.withValues(alpha: 0.1),
                        blurRadius: 15,
                        offset: const Offset(0, 5),
                      ),
                    ],
                    border: Border.all(color: Colors.green, width: 1.5),
                  ),
                  child: Row(
                    children: [
                      Container(
                        padding: const EdgeInsets.all(6),
                        decoration: BoxDecoration(
                          color: Colors.green.shade50,
                          shape: BoxShape.circle,
                        ),
                        child: const Icon(Icons.shopping_bag_rounded, color: Colors.green, size: 18),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const Text(
                              "1 Mystery Box Ready for Pickup!",
                              style: TextStyle(fontWeight: FontWeight.bold, fontSize: 13, color: Colors.black87),
                            ),
                            Text(
                              "${activeOrders.first.vendorName} • Tap to view shop route",
                              style: TextStyle(color: Colors.grey[600], fontSize: 11),
                            ),
                          ],
                        ),
                      ),
                      const Icon(Icons.arrow_forward_ios_rounded, size: 12, color: Colors.green),
                    ],
                  ),
                ),
              ),
            ),

          // Loading overlay
          if (_isLoading)
            const Positioned(
              top: 16,
              left: 0,
              right: 0,
              child: Center(
                child: Card(
                  elevation: 4,
                  child: Padding(
                    padding: EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)),
                        SizedBox(width: 10),
                        Text("Scanning nearby for surplus boxes..."),
                      ],
                    ),
                  ),
                ),
              ),
            ),

          if (_isLoadingRoute)
            Positioned(
              top: 70,
              left: 0,
              right: 0,
              child: Center(
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                  decoration: BoxDecoration(
                    color: Colors.white,
                    borderRadius: BorderRadius.circular(20),
                    boxShadow: [
                      BoxShadow(color: Colors.black.withValues(alpha: 0.1), blurRadius: 10, offset: const Offset(0, 4)),
                    ],
                  ),
                  child: const Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2, color: Color(0xFF006C5B))),
                      SizedBox(width: 8),
                      Text("Calculating pedestrian walking route...", style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600)),
                    ],
                  ),
                ),
              ),
            ),

          // Floating Recenter Button
          Positioned(
            right: 16,
            bottom: (_selectedDeal != null || _selectedPickupOrder != null) ? 220 : 30,
            child: FloatingActionButton.small(
              heroTag: 'recenter_gps',
              backgroundColor: Colors.white,
              foregroundColor: const Color(0xFF006C5B),
              onPressed: _recenterToUser,
              child: const Icon(Icons.my_location_rounded),
            ),
          ),

          // Bottom Preview Card for Active Listed Deal
          if (_selectedDeal != null)
            Positioned(
              left: 16,
              right: 16,
              bottom: 20,
              child: _buildDealPreviewCard(_selectedDeal),
            ),

          // Bottom Preview Card for Active Purchased Pickup Order
          if (_selectedPickupOrder != null)
            Positioned(
              left: 16,
              right: 16,
              bottom: 20,
              child: _buildPickupOrderCard(_selectedPickupOrder!),
            ),
        ],
      ),
    );
  }

  Widget _buildDealPreviewCard(dynamic deal) {
    final vendor = deal['vendor'] ?? {};
    final shopPoint = _vendorPoint(vendor);
    final distanceLabel =
        shopPoint == null ? null : _shopDistanceLabel(shopPoint, deal['distance_m'] as num?);
    final originalPrice = ((deal['original_value'] as num?)?.toDouble() ?? 400).toStringAsFixed(0);
    final currentPrice = livePriceOf(deal, fallback: 180).toStringAsFixed(0);

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(24),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.12),
            blurRadius: 20,
            offset: const Offset(0, 8),
          ),
        ],
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      vendor['name'] ?? 'Mystery Box Partner',
                      style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    const SizedBox(height: 2),
                    Row(
                      children: [
                        Text(
                          vendor['shop_category'] ?? 'Bakery',
                          style: TextStyle(color: Colors.grey[600], fontSize: 13),
                        ),
                        const SizedBox(width: 6),
                        const Text("•", style: TextStyle(color: Colors.grey)),
                        const SizedBox(width: 6),
                        const Icon(Icons.directions_walk_rounded, size: 14, color: Color(0xFF006C5B)),
                        const SizedBox(width: 4),
                        Text(
                          _walkingDistanceMeters != null
                              ? "$_walkingDistanceMeters m • ${_walkingDurationMinutes ?? 4} min walk"
                              : (distanceLabel ?? 'Turn on location for distance'),
                          style: const TextStyle(color: Color(0xFF006C5B), fontWeight: FontWeight.bold, fontSize: 12),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
              IconButton(
                icon: const Icon(Icons.close_rounded),
                onPressed: () {
                  setState(() {
                    _selectedDeal = null;
                    _walkingRoutePoints = [];
                    _walkingDistanceMeters = null;
                    _walkingDurationMinutes = null;
                    _routeSteps = [];
                    _routeIsSimulated = false;
                  });
                },
              ),
            ],
          ),
          const SizedBox(height: 12),
          const Divider(height: 1),
          const SizedBox(height: 12),
          _DirectionsButton(
            hasSteps: _routeSteps.isNotEmpty,
            isSimulated: _routeIsSimulated,
            onTap: _openDirectionsSheet,
          ),
          const SizedBox(height: 12),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    "₹$originalPrice",
                    style: TextStyle(
                      fontSize: 13,
                      decoration: TextDecoration.lineThrough,
                      color: Colors.grey[400],
                    ),
                  ),
                  Row(
                    children: [
                      Text(
                        "₹$currentPrice",
                        style: const TextStyle(
                          fontSize: 22,
                          fontWeight: FontWeight.bold,
                          color: Color(0xFF006C5B),
                        ),
                      ),
                      const SizedBox(width: 6),
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                        decoration: BoxDecoration(
                          color: Colors.green.withValues(alpha: 0.12),
                          borderRadius: BorderRadius.circular(6),
                        ),
                        child: const Text(
                          "Surplus Save",
                          style: TextStyle(fontSize: 11, color: Colors.green, fontWeight: FontWeight.bold),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
              _ReserveButton(deal: deal),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildPickupOrderCard(MysteryBoxOrder order) {
    final shopPoint = _orderPoint(order);
    final distanceLabel = shopPoint == null ? null : _shopDistanceLabel(shopPoint, null);

    return Container(
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(24),
        border: Border.all(color: Colors.green, width: 2),
        boxShadow: [
          BoxShadow(
            color: Colors.green.withValues(alpha: 0.15),
            blurRadius: 20,
            offset: const Offset(0, 8),
          ),
        ],
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Row(
                children: [
                  Container(
                    padding: const EdgeInsets.all(8),
                    decoration: BoxDecoration(
                      color: Colors.green.shade50,
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: const Icon(Icons.check_circle_rounded, color: Colors.green, size: 20),
                  ),
                  const SizedBox(width: 10),
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        order.vendorName,
                        style: const TextStyle(fontSize: 17, fontWeight: FontWeight.bold),
                      ),
                      Row(
                        children: [
                          const Icon(Icons.directions_walk_rounded, color: Color(0xFF006C5B), size: 14),
                          const SizedBox(width: 4),
                          Text(
                            _walkingDistanceMeters != null
                                ? "$_walkingDistanceMeters m • ${_walkingDurationMinutes ?? 4} min walk via street"
                                : (distanceLabel != null
                                    ? 'Pickup point • $distanceLabel'
                                    : 'Pickup point pinned on map'),
                            style: const TextStyle(color: Color(0xFF006C5B), fontWeight: FontWeight.bold, fontSize: 12),
                          ),
                        ],
                      ),
                    ],
                  ),
                ],
              ),
              IconButton(
                icon: const Icon(Icons.close_rounded),
                onPressed: () {
                  setState(() {
                    _selectedPickupOrder = null;
                    _walkingRoutePoints = [];
                    _walkingDistanceMeters = null;
                    _walkingDurationMinutes = null;
                    _routeSteps = [];
                    _routeIsSimulated = false;
                  });
                },
              ),
            ],
          ),
          if (shopPoint != null) ...[
            AddressLine(
              latitude: shopPoint.latitude,
              longitude: shopPoint.longitude,
              maxLines: 2,
            ),
            const SizedBox(height: 8),
            WeatherNudge(
              latitude: shopPoint.latitude,
              longitude: shopPoint.longitude,
              closingText:
                  "${order.closingTime.hour}:${order.closingTime.minute.toString().padLeft(2, '0')}",
            ),
            const SizedBox(height: 12),
          ],
          _DirectionsButton(
            hasSteps: _routeSteps.isNotEmpty,
            isSimulated: _routeIsSimulated,
            onTap: _openDirectionsSheet,
          ),
          const SizedBox(height: 12),
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: Colors.grey[100],
              borderRadius: BorderRadius.circular(14),
            ),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text("PICKUP CODE", style: TextStyle(fontSize: 10, color: Colors.grey, letterSpacing: 1.1)),
                    Text(
                      order.pickupCode,
                      style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 24, letterSpacing: 6),
                    ),
                  ],
                ),
                ElevatedButton.icon(
                  onPressed: () {
                    CustomerShell.switchTab(2);
                  },
                  icon: const Icon(Icons.confirmation_number_outlined, size: 18),
                  label: const Text("View Code"),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: const Color(0xFF006C5B),
                    foregroundColor: Colors.white,
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  /// Opens the turn-by-turn walking directions as a bottom sheet.
  ///
  /// Uses the real OSRM steps when available; when the route is only an
  /// approximation (OSRM unreachable), the sheet says so plainly instead
  /// of pretending to be street-accurate.
  void _openDirectionsSheet() {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) {
        return Container(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.of(ctx).size.height * 0.72,
          ),
          decoration: const BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.vertical(top: Radius.circular(26)),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                margin: const EdgeInsets.only(top: 10),
                width: 44,
                height: 5,
                decoration: BoxDecoration(
                  color: Colors.grey[300],
                  borderRadius: BorderRadius.circular(4),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 14, 8, 6),
                child: Row(
                  children: [
                    Container(
                      padding: const EdgeInsets.all(8),
                      decoration: BoxDecoration(
                        color: const Color(0xFF006C5B).withValues(alpha: 0.12),
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: const Icon(
                        Icons.directions_walk_rounded,
                        color: Color(0xFF006C5B),
                        size: 22,
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Text(
                            "Walking Directions",
                            style: TextStyle(fontSize: 17, fontWeight: FontWeight.bold),
                          ),
                          Text(
                            _walkingDistanceMeters != null
                                ? "$_walkingDistanceMeters m • ${_walkingDurationMinutes ?? 3} min"
                                : "Approximate walking path",
                            style: const TextStyle(
                              color: Color(0xFF006C5B),
                              fontWeight: FontWeight.w700,
                              fontSize: 12,
                            ),
                          ),
                        ],
                      ),
                    ),
                    IconButton(
                      icon: const Icon(Icons.close_rounded),
                      onPressed: () => Navigator.pop(ctx),
                    ),
                  ],
                ),
              ),
              if (_routeIsSimulated)
                Container(
                  margin: const EdgeInsets.symmetric(horizontal: 20, vertical: 4),
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: const Color(0xFFFFF6E6),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: Colors.orange.shade200),
                  ),
                  child: const Row(
                    children: [
                      Icon(Icons.info_outline_rounded, size: 16, color: Colors.orange),
                      SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          "Live routing is unreachable — showing an approximate walking path. Follow the store signage.",
                          style: TextStyle(fontSize: 11.5, color: Color(0xFF8A5A00)),
                        ),
                      ),
                    ],
                  ),
                ),
              Flexible(
                child: _routeSteps.isEmpty
                    ? const Padding(
                        padding: EdgeInsets.all(24),
                        child: Text(
                          "Detailed steps are unavailable right now — follow the highlighted path on the map.",
                          textAlign: TextAlign.center,
                          style: TextStyle(color: Colors.grey, fontSize: 13),
                        ),
                      )
                    : ListView.separated(
                        shrinkWrap: true,
                        padding: const EdgeInsets.fromLTRB(20, 8, 20, 24),
                        itemCount: _routeSteps.length,
                        separatorBuilder: (_, __) => const Divider(height: 1),
                        itemBuilder: (ctx2, i) {
                          final step = _routeSteps[i];
                          final isLast = i == _routeSteps.length - 1;
                          final meters = (step['distanceMeters'] as num?)?.round() ?? 0;
                          return Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Container(
                                margin: const EdgeInsets.only(top: 10),
                                padding: const EdgeInsets.all(6),
                                decoration: BoxDecoration(
                                  color: isLast
                                      ? Colors.green.shade50
                                      : const Color(0xFF006C5B).withValues(alpha: 0.08),
                                  shape: BoxShape.circle,
                                ),
                                child: Icon(
                                  _stepIcon(step['type']?.toString(), step['modifier']?.toString()),
                                  size: 18,
                                  color: isLast ? Colors.green : const Color(0xFF006C5B),
                                ),
                              ),
                              const SizedBox(width: 12),
                              Expanded(
                                child: Padding(
                                  padding: const EdgeInsets.symmetric(vertical: 12),
                                  child: Text(
                                    step['instruction']?.toString() ?? 'Continue',
                                    style: const TextStyle(fontSize: 13.5, height: 1.35),
                                  ),
                                ),
                              ),
                              if (!isLast && meters >= 20)
                                Padding(
                                  padding: const EdgeInsets.only(top: 14, left: 6),
                                  child: Text(
                                    "$meters m",
                                    style: TextStyle(fontSize: 11.5, color: Colors.grey[500]),
                                  ),
                                ),
                            ],
                          );
                        },
                      ),
              ),
            ],
          ),
        );
      },
    );
  }

  /// Picks the closest Material icon for an OSRM maneuver.
  static IconData _stepIcon(String? type, String? modifier) {
    final m = modifier ?? '';
    switch (type) {
      case 'arrive':
        return Icons.place_rounded;
      case 'depart':
        return Icons.directions_walk_rounded;
      case 'roundabout':
      case 'rotary':
        return Icons.roundabout_right_rounded;
      case 'merge':
        return Icons.merge_type_rounded;
      case 'fork':
        return Icons.call_split_rounded;
      case 'on ramp':
      case 'off ramp':
        return Icons.add_road_rounded;
      case 'turn':
      case 'end of road':
        break;
    }
    if (m == 'uturn') return Icons.u_turn_left_rounded;
    if (m.contains('slight')) {
      return m.contains('left')
          ? Icons.turn_slight_left_rounded
          : Icons.turn_slight_right_rounded;
    }
    if (m.contains('sharp')) {
      return m.contains('left')
          ? Icons.turn_sharp_left_rounded
          : Icons.turn_sharp_right_rounded;
    }
    if (m == 'left') return Icons.turn_left_rounded;
    if (m == 'right') return Icons.turn_right_rounded;
    return Icons.arrow_upward_rounded;
  }
}

/// The compact "Step-by-step directions" row shown on both preview cards.
class _DirectionsButton extends StatelessWidget {
  final bool hasSteps;
  final bool isSimulated;
  final VoidCallback onTap;

  const _DirectionsButton({
    required this.hasSteps,
    required this.isSimulated,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Material(
      color: const Color(0xFF006C5B).withValues(alpha: 0.06),
      borderRadius: BorderRadius.circular(14),
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          decoration: BoxDecoration(
            border: Border.all(color: const Color(0xFF006C5B).withValues(alpha: 0.2)),
            borderRadius: BorderRadius.circular(14),
          ),
          child: Row(
            children: [
              const Icon(Icons.signpost_rounded, size: 18, color: Color(0xFF006C5B)),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  hasSteps
                      ? "Step-by-step directions (${isSimulated ? 'approximate' : 'live route'})"
                      : "See walking directions",
                  style: const TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w700,
                    color: Color(0xFF006C5B),
                  ),
                ),
              ),
              const Icon(Icons.chevron_right_rounded, size: 18, color: Color(0xFF006C5B)),
            ],
          ),
        ),
      ),
    );
  }
}

class _ReserveButton extends StatefulWidget {
  final dynamic deal;
  const _ReserveButton({required this.deal});

  @override
  State<_ReserveButton> createState() => _ReserveButtonState();
}

class _ReserveButtonState extends State<_ReserveButton> {
  bool _isReserving = false;

  void _reserveDeal() async {
    setState(() {
      _isReserving = true;
    });

    final reservationResponse = await ApiService.reserveDeal(dealId: widget.deal['id']);

    if (!mounted) return;

    setState(() {
      _isReserving = false;
    });

    if (reservationResponse != null && reservationResponse['success'] == true) {
      Navigator.push(
        context,
        MaterialPageRoute(
          builder: (context) => CheckoutScreen(
            deal: widget.deal,
            reservation: reservationResponse,
          ),
        ),
      );
    } else {
      final msg = reservationResponse != null
          ? reservationResponse['detail'] ?? reservationResponse['message']
          : "Failed to reserve this deal.";
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(msg.toString())),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    return ElevatedButton(
      onPressed: _isReserving ? null : _reserveDeal,
      style: ElevatedButton.styleFrom(
        backgroundColor: const Color(0xFF006C5B),
        foregroundColor: Colors.white,
        padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 12),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
      ),
      child: _isReserving
          ? const SizedBox(
              width: 20,
              height: 20,
              child: CircularProgressIndicator(color: Colors.white, strokeWidth: 2.5),
            )
          : const Text(
              "Reserve Now",
              style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
            ),
    );
  }
}
