import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';

import '../services/favourites_service.dart';
import '../services/location_service.dart';
import '../theme/savebite_theme.dart';
import '../widgets/favourite_heart.dart';
import 'vendor_storefront.dart';

/// The Saved tab: every shop the customer kept, with what is live right now.
///
/// The list itself comes from the server, so closing the tab, reloading the
/// page or opening the app on another device shows the same shops.
class SavedShopsScreen extends StatefulWidget {
  const SavedShopsScreen({super.key});

  @override
  State<SavedShopsScreen> createState() => _SavedShopsScreenState();
}

class _SavedShopsScreenState extends State<SavedShopsScreen> {
  final LocationService _locationService = LocationService();
  double? _lat;
  double? _lng;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final position = await _locationService
          .determinePosition()
          .timeout(const Duration(seconds: 5));
      _lat = position.latitude;
      _lng = position.longitude;
    } catch (_) {
      // No location is fine: the list simply omits distances.
    }
    await FavouritesService().refresh(lat: _lat, lng: _lng);
  }

  String _distanceLabel(dynamic metres) {
    if (metres is! num) return '';
    final value = metres.toDouble();
    if (value < 950) return '${(value / 10).round() * 10} m';
    return '${(value / 1000).toStringAsFixed(value < 9500 ? 1 : 0)} km';
  }

  void _openShop(Map<String, dynamic> shop) {
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => VendorStorefrontScreen(
          vendorId: (shop['id'] as num?)?.toInt() ?? 0,
          vendorName: shop['name']?.toString(),
          lat: _lat,
          lng: _lng,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: SaveBiteTheme.cream,
      body: SafeArea(
        bottom: false,
        child: ListenableBuilder(
          listenable: FavouritesService(),
          builder: (context, _) {
            final service = FavouritesService();
            final shops = service.shops;

            return RefreshIndicator(
              color: SaveBiteTheme.tealPrimary,
              onRefresh: _load,
              child: CustomScrollView(
                physics: const AlwaysScrollableScrollPhysics(parent: BouncingScrollPhysics()),
                slivers: [
                  SliverToBoxAdapter(
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(20, 18, 20, 8),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.end,
                        children: [
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text('Saved shops', style: SaveBiteTheme.display(size: 26)),
                                const SizedBox(height: 4),
                                Text(
                                  service.count == 0
                                      ? 'Keep the places you love coming back to'
                                      : '${service.count} saved · tap to see today\'s boxes',
                                  style: SaveBiteTheme.body(size: 12.5),
                                ),
                              ],
                            ),
                          ),
                          const Icon(Icons.favorite_rounded, color: Color(0xFFE2453C), size: 22),
                        ],
                      ),
                    ),
                  ),
                  if (service.isLoading && shops.isEmpty)
                    const SliverToBoxAdapter(
                      child: Padding(
                        padding: EdgeInsets.only(top: 60),
                        child: Center(child: CircularProgressIndicator(color: SaveBiteTheme.tealPrimary)),
                      ),
                    )
                  else if (shops.isEmpty)
                    SliverToBoxAdapter(child: _buildEmptyState())
                  else
                    SliverList(
                      delegate: SliverChildBuilderDelegate(
                        (context, index) => _buildShopCard(shops[index] as Map<String, dynamic>),
                        childCount: shops.length,
                      ),
                    ),
                  const SliverToBoxAdapter(child: SizedBox(height: 120)),
                ],
              ),
            );
          },
        ),
      ),
    );
  }

  Widget _buildEmptyState() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 40, 20, 20),
      child: Column(
        children: [
          Container(
            width: 84,
            height: 84,
            decoration: const BoxDecoration(
              color: SaveBiteTheme.tealWash,
              shape: BoxShape.circle,
            ),
            child: const Icon(Icons.favorite_border_rounded, size: 38, color: SaveBiteTheme.tealPrimary),
          ),
          const SizedBox(height: 18),
          Text('No saved shops yet', style: SaveBiteTheme.title(size: 17)),
          const SizedBox(height: 8),
          Text(
            'Tap the heart on any box or shop page and it will stay here — '
            'even after you close the app.',
            textAlign: TextAlign.center,
            style: SaveBiteTheme.body(size: 13),
          ),
        ],
      ),
    );
  }

  Widget _buildShopCard(Map<String, dynamic> shop) {
    final id = (shop['id'] as num?)?.toInt() ?? 0;
    final name = (shop['name'] ?? 'Saved shop').toString();
    final category = (shop['shop_category'] ?? 'Surplus').toString();
    final rating = shop['rating'];
    final live = (shop['live_listings'] as num?)?.toInt() ?? 0;
    final boxes = (shop['boxes_left'] as num?)?.toInt() ?? 0;
    final lowest = (shop['lowest_price'] as num?)?.toDouble();
    final distance = _distanceLabel(shop['distance_m']);
    final image = (shop['image_url'] ?? '').toString();

    final meta = <String>[
      category,
      if (distance.isNotEmpty) distance,
      if (rating is num) '★ ${rating.toStringAsFixed(1)}',
    ].join(' · ');

    return GestureDetector(
      onTap: () => _openShop(shop),
      child: Container(
        margin: const EdgeInsets.symmetric(horizontal: 20, vertical: 7),
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: SaveBiteTheme.surface,
          borderRadius: BorderRadius.circular(SaveBiteTheme.radiusM),
          border: Border.all(color: const Color(0xFFEDE8E1)),
          boxShadow: SaveBiteTheme.cardShadow(),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            ClipRRect(
              borderRadius: BorderRadius.circular(12),
              child: Image.network(
                image.isNotEmpty ? image : _coverFor(category),
                width: 74,
                height: 74,
                fit: BoxFit.cover,
                errorBuilder: (_, __, ___) => Container(
                  width: 74,
                  height: 74,
                  color: SaveBiteTheme.tealWash,
                  child: const Icon(Icons.storefront_rounded, color: SaveBiteTheme.tealPrimary),
                ),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: GoogleFonts.playfairDisplay(
                      fontSize: 16,
                      fontWeight: FontWeight.w700,
                      color: SaveBiteTheme.charcoal,
                    ),
                  ),
                  const SizedBox(height: 3),
                  Text(meta, maxLines: 1, overflow: TextOverflow.ellipsis, style: SaveBiteTheme.body(size: 11.5)),
                  const SizedBox(height: 8),
                  if (live > 0)
                    Row(
                      children: [
                        Container(
                          width: 7,
                          height: 7,
                          decoration: const BoxDecoration(color: SaveBiteTheme.tealPrimary, shape: BoxShape.circle),
                        ),
                        const SizedBox(width: 6),
                        Expanded(
                          child: Text(
                            '$live box${live == 1 ? '' : 'es'} live · $boxes left'
                            '${lowest != null ? ' · from ₹${lowest.toStringAsFixed(0)}' : ''}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: SaveBiteTheme.title(size: 11, color: SaveBiteTheme.tealPrimary),
                          ),
                        ),
                      ],
                    )
                  else
                    Text(
                      'Nothing live right now — check back before closing',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: SaveBiteTheme.body(size: 11, color: SaveBiteTheme.warmAmber),
                    ),
                ],
              ),
            ),
            const SizedBox(width: 6),
            FavouriteHeart(vendorId: id, overlay: false, size: 18),
          ],
        ),
      ),
    );
  }

  String _coverFor(String category) {
    final cat = category.toLowerCase();
    if (cat.contains('bakery') || cat.contains('sweet')) {
      return 'https://images.unsplash.com/photo-1509440159596-0249088772ff?q=80&w=400&auto=format&fit=crop';
    }
    if (cat.contains('cafe') || cat.contains('coffee')) {
      return 'https://images.unsplash.com/photo-1554118811-1e0d58224f24?q=80&w=400&auto=format&fit=crop';
    }
    return 'https://images.unsplash.com/photo-1546069901-ba9599a7e63c?q=80&w=400&auto=format&fit=crop';
  }
}
