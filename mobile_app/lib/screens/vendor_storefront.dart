import 'dart:async';

import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';

import '../services/api_service.dart';
import '../theme/savebite_theme.dart';
import '../widgets/favourite_heart.dart';
import 'checkout.dart';

/// The shop page behind every listing.
///
/// One reservation is the whole point: what the shop is, how good it is, when
/// it can be collected and which boxes are live right now — then a sticky
/// reserve button so the customer never has to scroll back up.
class VendorStorefrontScreen extends StatefulWidget {
  const VendorStorefrontScreen({
    super.key,
    required this.vendorId,
    this.vendorName,
    this.lat,
    this.lng,
  });

  final int vendorId;
  final String? vendorName;
  final double? lat;
  final double? lng;

  @override
  State<VendorStorefrontScreen> createState() => _VendorStorefrontScreenState();
}

class _VendorStorefrontScreenState extends State<VendorStorefrontScreen> {
  Map<String, dynamic>? _data;
  bool _loading = true;
  String? _error;
  int? _reservingDealId;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    final data = await ApiService.getStorefront(
      vendorId: widget.vendorId,
      lat: widget.lat,
      lng: widget.lng,
    );
    if (!mounted) return;
    setState(() {
      _data = data;
      _loading = false;
      _error = data == null ? 'This shop page could not be loaded. Check your connection and try again.' : null;
    });
  }

  Map<String, dynamic> get _vendor => (_data?['vendor'] as Map<String, dynamic>?) ?? const {};
  Map<String, dynamic> get _stats => (_data?['stats'] as Map<String, dynamic>?) ?? const {};
  Map<String, dynamic> get _rating => (_data?['rating'] as Map<String, dynamic>?) ?? const {};
  Map<String, dynamic> get _about => (_data?['about'] as Map<String, dynamic>?) ?? const {};
  Map<String, dynamic> get _pickup => (_data?['pickup'] as Map<String, dynamic>?) ?? const {};
  List<dynamic> get _deals => (_data?['deals'] as List<dynamic>?) ?? const [];

  String get _name => (_vendor['name'] ?? widget.vendorName ?? 'Surplus partner').toString();
  String get _category => (_vendor['shop_category'] ?? 'Surplus').toString();

  /// "420 m away" / "1.4 km away" — or just the category when the customer's
  /// location is unknown, so the header never repeats itself.
  String _distanceLabel() {
    final metres = (_data?['distance_m'] as num?)?.toDouble();
    if (metres == null) return _category;
    if (metres < 950) return '${(metres / 10).round() * 10} m away';
    return '${(metres / 1000).toStringAsFixed(metres < 9500 ? 1 : 0)} km away';
  }

  String get _heroSubtitle {
    final metres = (_data?['distance_m'] as num?)?.toDouble();
    return metres == null ? _category : '$_category · ${_distanceLabel()}';
  }

  String _coverFor(String category) {
    final cat = category.toLowerCase();
    if (cat.contains('bakery') || cat.contains('sweet')) {
      return 'https://images.unsplash.com/photo-1509440159596-0249088772ff?q=80&w=1200&auto=format&fit=crop';
    }
    if (cat.contains('cafe') || cat.contains('coffee')) {
      return 'https://images.unsplash.com/photo-1554118811-1e0d58224f24?q=80&w=1200&auto=format&fit=crop';
    }
    if (cat.contains('grocery') || cat.contains('fruit')) {
      return 'https://images.unsplash.com/photo-1610832958506-aa56368176cf?q=80&w=1200&auto=format&fit=crop';
    }
    return 'https://images.unsplash.com/photo-1546069901-ba9599a7e63c?q=80&w=1200&auto=format&fit=crop';
  }

  Future<void> _reserve(Map<String, dynamic> deal) async {
    final dealId = (deal['id'] as num?)?.toInt() ?? 0;
    if ((deal['quantity'] as num?)?.toInt() == 0) {
      _snack('Every box in this batch has already been claimed.');
      return;
    }
    setState(() => _reservingDealId = dealId);
    final res = await ApiService.reserveDeal(dealId: dealId);
    if (!mounted) return;
    setState(() => _reservingDealId = null);

    if (res != null && res['success'] == true) {
      Navigator.of(context).push(
        MaterialPageRoute(builder: (_) => CheckoutScreen(deal: deal, reservation: res)),
      );
      return;
    }
    final message = res == null
        ? 'The shop could not be reached. Please try again.'
        : (res['detail'] ?? res['message'] ?? 'That box could not be reserved.');
    _snack(message.toString());
  }

  void _snack(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(message), backgroundColor: SaveBiteTheme.charcoalSoft),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: SaveBiteTheme.cream,
      body: _loading
          ? const Center(child: CircularProgressIndicator(color: SaveBiteTheme.tealPrimary))
          : _error != null
              ? _buildError()
              : RefreshIndicator(
                  onRefresh: _load,
                  color: SaveBiteTheme.tealPrimary,
                  child: CustomScrollView(
                    physics: const AlwaysScrollableScrollPhysics(parent: BouncingScrollPhysics()),
                    slivers: [
                      _buildHero(),
                      SliverToBoxAdapter(child: _buildBody()),
                    ],
                  ),
                ),
      bottomNavigationBar: _loading || _error != null || _deals.isEmpty ? null : _buildReserveBar(),
    );
  }

  Widget _buildError() {
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.all(28),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            const Icon(Icons.storefront_outlined, size: 46, color: SaveBiteTheme.textMuted),
            const SizedBox(height: 14),
            Text(_error!, textAlign: TextAlign.center, style: SaveBiteTheme.body()),
            const SizedBox(height: 18),
            FilledButton(
              onPressed: _load,
              style: FilledButton.styleFrom(backgroundColor: SaveBiteTheme.tealPrimary),
              child: const Text('Try again'),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildHero() {
    final cover = (_deals.isNotEmpty ? _deals.first['image_url'] : null)?.toString();
    return SliverAppBar(
      expandedHeight: 216,
      pinned: true,
      backgroundColor: SaveBiteTheme.tealPrimary,
      foregroundColor: Colors.white,
      leading: _circleButton(Icons.arrow_back_rounded, () => Navigator.of(context).pop()),
      actions: [
        Padding(
          padding: const EdgeInsets.only(right: 10),
          child: FavouriteHeart(vendorId: widget.vendorId, size: 18),
        ),
      ],
      flexibleSpace: FlexibleSpaceBar(
        background: Stack(
          fit: StackFit.expand,
          children: [
            Image.network(
              (cover != null && cover.isNotEmpty) ? cover : _coverFor(_category),
              fit: BoxFit.cover,
              errorBuilder: (_, __, ___) => Container(color: SaveBiteTheme.tealDark),
            ),
            const DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [Color(0x33000000), Color(0x00000000), Color(0xCC000000)],
                  stops: [0, 0.45, 1],
                ),
              ),
            ),
            Positioned(
              left: 20,
              right: 20,
              bottom: 16,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    _name,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: GoogleFonts.playfairDisplay(
                      fontSize: 24,
                      fontWeight: FontWeight.w800,
                      color: Colors.white,
                      height: 1.15,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Row(
                    children: [
                      const Icon(Icons.star_rounded, size: 15, color: Color(0xFFFFC64B)),
                      const SizedBox(width: 4),
                      Text(
                        '${_rating['average'] ?? _vendor['rating'] ?? '—'}',
                        style: GoogleFonts.inter(fontSize: 12, fontWeight: FontWeight.w700, color: Colors.white),
                      ),
                      if ((_rating['count'] as num?) != null && (_rating['count'] as num).toInt() > 0) ...[
                        const SizedBox(width: 4),
                        Text(
                          '(${_rating['count']} reviews)',
                          style: GoogleFonts.inter(
                            fontSize: 11.5,
                            color: Colors.white.withValues(alpha: 0.8),
                          ),
                        ),
                      ],
                      _heroDot(),
                      Flexible(
                        child: Text(
                          _heroSubtitle,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: GoogleFonts.inter(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w500,
                            color: Colors.white.withValues(alpha: 0.9),
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _heroDot() => Padding(
        padding: const EdgeInsets.symmetric(horizontal: 6),
        child: Text('·', style: TextStyle(color: Colors.white.withValues(alpha: 0.6), fontSize: 12)),
      );

  Widget _circleButton(IconData icon, VoidCallback onTap) {
    return Padding(
      padding: const EdgeInsets.all(6),
      child: Material(
        color: Colors.black.withValues(alpha: 0.35),
        shape: const CircleBorder(),
        child: InkWell(
          customBorder: const CircleBorder(),
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.all(8),
            child: Icon(icon, size: 18, color: Colors.white),
          ),
        ),
      ),
    );
  }

  Widget _buildBody() {
    final boxesLeft = (_stats['boxes_left'] as num?)?.toInt() ?? 0;
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 18, 20, 28),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _buildPickupStrip(),
          const SizedBox(height: 16),
          _buildImpactStrip(boxesLeft),
          const SizedBox(height: 22),
          _sectionTitle(_deals.isEmpty ? 'No boxes live right now' : 'Live boxes', icon: Icons.local_mall_outlined),
          const SizedBox(height: 10),
          if (_deals.isEmpty)
            _buildEmptyState()
          else
            ..._deals.map((deal) => _buildDealCard(deal as Map<String, dynamic>)),
          const SizedBox(height: 22),
          _sectionTitle('About this shop', icon: Icons.storefront_outlined),
          const SizedBox(height: 10),
          _buildAboutCard(),
          if (((_rating['count'] as num?) ?? 0) > 0) ...[
            const SizedBox(height: 22),
            _sectionTitle('What customers rate', icon: Icons.reviews_outlined),
            const SizedBox(height: 10),
            _buildRatingBreakdown(),
          ],
          if ((_rating['highlights'] as List?)?.isNotEmpty ?? false) ...[
            const SizedBox(height: 14),
            ...((_rating['highlights'] as List).map((h) => _buildReview(h as Map<String, dynamic>))),
          ],
          const SizedBox(height: 22),
          _sectionTitle('How collection works', icon: Icons.shopping_bag_outlined),
          const SizedBox(height: 10),
          _buildInstructions(),
          const SizedBox(height: 22),
          _sectionTitle('Packaging & allergens', icon: Icons.info_outline_rounded),
          const SizedBox(height: 10),
          _buildPackaging(),
        ],
      ),
    );
  }

  Widget _sectionTitle(String title, {required IconData icon}) {
    return Row(
      children: [
        Icon(icon, size: 17, color: SaveBiteTheme.tealPrimary),
        const SizedBox(width: 7),
        Text(title, style: SaveBiteTheme.title(size: 15)),
      ],
    );
  }

  Widget _card({required Widget child, Color? color}) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: color ?? SaveBiteTheme.surface,
        borderRadius: BorderRadius.circular(SaveBiteTheme.radiusM),
        border: Border.all(color: const Color(0xFFEDE8E1)),
        boxShadow: SaveBiteTheme.cardShadow(),
      ),
      child: child,
    );
  }

  Widget _buildPickupStrip() {
    final window = (_pickup['window_label'] ?? 'No boxes live right now').toString();
    return _card(
      child: Row(
        children: [
          Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: SaveBiteTheme.tealWash,
              borderRadius: BorderRadius.circular(12),
            ),
            child: const Icon(Icons.access_time_rounded, color: SaveBiteTheme.tealPrimary, size: 20),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('Pickup window', style: SaveBiteTheme.eyebrow(size: 10)),
                const SizedBox(height: 3),
                Text(window, style: SaveBiteTheme.title(size: 14)),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildImpactStrip(int boxesLeft) {
    final saved = (_stats['boxes_saved'] as num?)?.toInt() ?? 0;
    final days = (_stats['partner_days'] as num?)?.toInt();
    final live = (_stats['live_listings'] as num?)?.toInt() ?? 0;
    return Row(
      children: [
        _statTile('$saved', 'meals saved', Icons.eco_rounded),
        const SizedBox(width: 10),
        _statTile('$live', live == 1 ? 'live box' : 'live boxes', Icons.local_mall_rounded),
        const SizedBox(width: 10),
        _statTile('$boxesLeft', 'left to claim', Icons.inventory_2_outlined),
        if (days != null) ...[
          const SizedBox(width: 10),
          _statTile(_tenureLabel(days), 'on SaveBite', Icons.handshake_outlined),
        ],
      ],
    );
  }

  /// "1d" / "3mo" / "2yr" — how long the shop has actually been listing.
  String _tenureLabel(int days) {
    if (days < 1) return 'New';
    if (days < 30) return '${days}d';
    if (days < 365) return '${(days / 30).round()}mo';
    return '${(days / 365).floor()}yr';
  }

  Widget _statTile(String value, String label, IconData icon) {
    return Expanded(
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 10),
        decoration: BoxDecoration(
          color: SaveBiteTheme.surface,
          borderRadius: BorderRadius.circular(SaveBiteTheme.radiusS),
          border: Border.all(color: const Color(0xFFEDE8E1)),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(icon, size: 15, color: SaveBiteTheme.warmAmber),
            const SizedBox(height: 6),
            Text(value, style: SaveBiteTheme.title(size: 15)),
            Text(label, style: SaveBiteTheme.body(size: 10.5)),
          ],
        ),
      ),
    );
  }

  Widget _buildEmptyState() {
    return _card(
      child: Row(
        children: [
          const Icon(Icons.nights_stay_outlined, color: SaveBiteTheme.textMuted),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              'This shop has nothing left today. Fresh surplus usually goes live a few hours before closing.',
              style: SaveBiteTheme.body(size: 12.5),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildDealCard(Map<String, dynamic> deal) {
    final price = (deal['current_price'] as num?)?.toDouble() ?? 0;
    final original = (deal['original_value'] as num?)?.toDouble() ?? 0;
    final quantity = (deal['quantity'] as num?)?.toInt() ?? 0;
    final discount = (deal['discount_percent'] as num?)?.toInt() ?? 0;
    final title = (deal['title'] ?? 'Surprise box').toString();
    final dietary = (deal['dietary_tag'] ?? 'Vegetarian').toString();
    final image = (deal['image_url'] ?? '').toString();
    final closing = DateTime.tryParse((deal['closing_time'] ?? '').toString());
    final isClosingSoon = closing != null && closing.difference(DateTime.now()).inMinutes <= 90;
    final isReserving = _reservingDealId == (deal['id'] as num?)?.toInt();

    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: _card(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                ClipRRect(
                  borderRadius: BorderRadius.circular(12),
                  child: Image.network(
                    image.isNotEmpty ? image : _coverFor(_category),
                    width: 78,
                    height: 78,
                    fit: BoxFit.cover,
                    errorBuilder: (_, __, ___) => Container(
                      width: 78,
                      height: 78,
                      color: SaveBiteTheme.tealWash,
                      child: const Icon(Icons.fastfood_rounded, color: SaveBiteTheme.tealPrimary),
                    ),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        title,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: SaveBiteTheme.title(size: 14),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        dietary,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: SaveBiteTheme.body(size: 11),
                      ),
                      const SizedBox(height: 6),
                      Row(
                        children: [
                          Text('₹${price.toStringAsFixed(0)}', style: SaveBiteTheme.title(size: 17, color: SaveBiteTheme.tealPrimary)),
                          const SizedBox(width: 6),
                          Text(
                            '₹${original.toStringAsFixed(0)}',
                            style: const TextStyle(
                              decoration: TextDecoration.lineThrough,
                              fontSize: 11.5,
                              color: SaveBiteTheme.textMuted,
                            ),
                          ),
                          if (discount > 0) ...[
                            const SizedBox(width: 6),
                            Container(
                              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                              decoration: BoxDecoration(
                                color: SaveBiteTheme.warmAmber.withValues(alpha: 0.14),
                                borderRadius: BorderRadius.circular(6),
                              ),
                              child: Text(
                                '-$discount%',
                                style: SaveBiteTheme.title(size: 10, color: const Color(0xFFB85612)),
                              ),
                            ),
                          ],
                        ],
                      ),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                if (closing != null)
                  _ClosesInBadge(closing: closing, urgent: isClosingSoon)
                else
                  const SizedBox.shrink(),
                const Spacer(),
                Text(
                  quantity <= 0 ? 'Sold out' : 'Only $quantity left',
                  style: SaveBiteTheme.title(
                    size: 11.5,
                    color: quantity <= 3 ? const Color(0xFFD9601A) : SaveBiteTheme.textMuted,
                  ),
                ),
                const SizedBox(width: 10),
                SizedBox(
                  height: 34,
                  child: FilledButton(
                    onPressed: quantity <= 0 || isReserving ? null : () => _reserve(deal),
                    style: FilledButton.styleFrom(
                      backgroundColor: SaveBiteTheme.tealPrimary,
                      disabledBackgroundColor: SaveBiteTheme.border,
                      padding: const EdgeInsets.symmetric(horizontal: 14),
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                    ),
                    child: isReserving
                        ? const SizedBox(
                            width: 14,
                            height: 14,
                            child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                          )
                        : const Text('Reserve', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700)),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildAboutCard() {
    final good = (_about['good_to_know'] as List?) ?? const [];
    return _card(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            (_about['headline'] ?? 'Local surplus, rescued daily').toString(),
            style: SaveBiteTheme.title(size: 14.5, color: SaveBiteTheme.tealDark),
          ),
          const SizedBox(height: 8),
          Text((_about['body'] ?? '').toString(), style: SaveBiteTheme.body(size: 13)),
          if (good.isNotEmpty) ...[
            const SizedBox(height: 12),
            const Divider(height: 1),
            const SizedBox(height: 12),
            ...good.map(
              (line) => Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Icon(Icons.check_circle_rounded, size: 14, color: SaveBiteTheme.tealPrimary),
                    const SizedBox(width: 8),
                    Expanded(child: Text(line.toString(), style: SaveBiteTheme.body(size: 12.5))),
                  ],
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildRatingBreakdown() {
    final sub = (_rating['sub_scores'] as Map<String, dynamic>?) ?? const {};
    final labels = {
      'collection': 'Collection experience',
      'quality': 'Food quality',
      'variety': 'Variety',
      'quantity': 'Value for money',
    };
    return _card(
      child: Column(
        children: labels.entries.map((entry) {
          final value = (sub[entry.key] as num?)?.toDouble();
          if (value == null) return const SizedBox.shrink();
          return Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: Row(
              children: [
                SizedBox(
                  width: 128,
                  child: Text(entry.value, style: SaveBiteTheme.body(size: 12)),
                ),
                Expanded(
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(6),
                    child: LinearProgressIndicator(
                      value: (value / 5).clamp(0.0, 1.0),
                      minHeight: 7,
                      backgroundColor: SaveBiteTheme.creamWarm,
                      valueColor: const AlwaysStoppedAnimation(SaveBiteTheme.tealPrimary),
                    ),
                  ),
                ),
                const SizedBox(width: 10),
                Text(value.toStringAsFixed(1), style: SaveBiteTheme.title(size: 12)),
              ],
            ),
          );
        }).toList(),
      ),
    );
  }

  Widget _buildReview(Map<String, dynamic> review) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: _card(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Text(
                  (review['stars'] as num?)?.toStringAsFixed(1) ?? '5.0',
                  style: SaveBiteTheme.title(size: 13),
                ),
                const SizedBox(width: 4),
                const Icon(Icons.star_rounded, size: 14, color: Color(0xFFFFB300)),
                const Spacer(),
                Text((review['name'] ?? 'A customer').toString(), style: SaveBiteTheme.body(size: 11)),
              ],
            ),
            const SizedBox(height: 6),
            Text('“${review['comment']}”', style: SaveBiteTheme.body(size: 12.5, color: SaveBiteTheme.charcoal)),
          ],
        ),
      ),
    );
  }

  Widget _buildInstructions() {
    final steps = (_pickup['instructions'] as List?) ?? const [];
    return _card(
      child: Column(
        children: [
          for (var i = 0; i < steps.length; i++)
            Padding(
              padding: EdgeInsets.only(bottom: i == steps.length - 1 ? 0 : 12),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Container(
                    width: 22,
                    height: 22,
                    alignment: Alignment.center,
                    decoration: const BoxDecoration(color: SaveBiteTheme.tealWash, shape: BoxShape.circle),
                    child: Text('${i + 1}', style: SaveBiteTheme.title(size: 11, color: SaveBiteTheme.tealPrimary)),
                  ),
                  const SizedBox(width: 10),
                  Expanded(child: Text(steps[i].toString(), style: SaveBiteTheme.body(size: 12.5))),
                ],
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildPackaging() {
    final packaging = (_pickup['packaging'] as List?) ?? const [];
    final allergens = (_pickup['allergens'] as List?) ?? const [];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _card(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('Packaging', style: SaveBiteTheme.title(size: 12.5)),
              const SizedBox(height: 6),
              ...packaging.map(
                (line) => Padding(
                  padding: const EdgeInsets.only(bottom: 4),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Icon(Icons.inventory_2_outlined, size: 13, color: SaveBiteTheme.textMuted),
                      const SizedBox(width: 7),
                      Expanded(child: Text(line.toString(), style: SaveBiteTheme.body(size: 12))),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 10),
              Text('Allergens', style: SaveBiteTheme.title(size: 12.5)),
              const SizedBox(height: 8),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: allergens
                    .map(
                      (a) => Container(
                        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
                        decoration: BoxDecoration(
                          color: SaveBiteTheme.creamWarm,
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: Text(a.toString(), style: SaveBiteTheme.body(size: 11.5, color: SaveBiteTheme.charcoal)),
                      ),
                    )
                    .toList(),
              ),
              const SizedBox(height: 10),
              Text(
                'Contents are a surprise, so traces are possible. Ask the shop at the counter if you have a severe allergy.',
                style: SaveBiteTheme.body(size: 11),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildReserveBar() {
    final first = _deals.first as Map<String, dynamic>;
    final price = (first['current_price'] as num?)?.toDouble() ?? 0;
    final isReserving = _reservingDealId == (first['id'] as num?)?.toInt();

    return SafeArea(
      top: false,
      child: Container(
        padding: const EdgeInsets.fromLTRB(20, 12, 20, 12),
        decoration: BoxDecoration(
          color: SaveBiteTheme.surface,
          border: const Border(top: BorderSide(color: Color(0xFFEDE8E1))),
          boxShadow: SaveBiteTheme.cardShadow(alpha: 0.08, blur: 20),
        ),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text('From', style: SaveBiteTheme.body(size: 10.5)),
                  Text(
                    '₹${price.toStringAsFixed(0)}',
                    style: SaveBiteTheme.title(size: 20, color: SaveBiteTheme.tealPrimary),
                  ),
                ],
              ),
            ),
            FilledButton(
              onPressed: isReserving ? null : () => _reserve(first),
              style: FilledButton.styleFrom(
                backgroundColor: SaveBiteTheme.tealPrimary,
                padding: const EdgeInsets.symmetric(horizontal: 26, vertical: 14),
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
              ),
              child: isReserving
                  ? const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                    )
                  : Text(
                      _deals.length > 1 ? 'Reserve a box' : 'Reserve · ₹${price.toStringAsFixed(0)}',
                      style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13.5),
                    ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Live countdown to a shop's closing time, in the same red the feed uses when
/// a box is about to disappear.
class _ClosesInBadge extends StatefulWidget {
  const _ClosesInBadge({required this.closing, this.urgent = false});

  final DateTime closing;
  final bool urgent;

  @override
  State<_ClosesInBadge> createState() => _ClosesInBadgeState();
}

class _ClosesInBadgeState extends State<_ClosesInBadge> {
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _timer = Timer.periodic(const Duration(seconds: 30), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  String get _label {
    final left = widget.closing.difference(DateTime.now());
    if (left.isNegative) return 'Closed';
    if (left.inHours >= 1) return 'Closes in ${left.inHours}h ${left.inMinutes % 60}m';
    return 'Closes in ${left.inMinutes}m';
  }

  @override
  Widget build(BuildContext context) {
    final color = widget.urgent ? SaveBiteTheme.danger : SaveBiteTheme.tealPrimary;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(7),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.timer_outlined, size: 12, color: color),
          const SizedBox(width: 4),
          Text(_label, style: SaveBiteTheme.title(size: 10.5, color: color)),
        ],
      ),
    );
  }
}
