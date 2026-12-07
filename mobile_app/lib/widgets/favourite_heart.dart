import 'package:flutter/material.dart';

import '../services/favourites_service.dart';
import '../theme/savebite_theme.dart';

/// The save-a-shop heart, shared by the feed cards, the shop page and the
/// saved list so it can never disagree with itself.
///
/// It listens to [FavouritesService] directly, so the heart repaints wherever
/// it appears the moment a shop is saved — no parent rebuild needed.
class FavouriteHeart extends StatelessWidget {
  const FavouriteHeart({
    super.key,
    required this.vendorId,
    this.overlay = true,
    this.size = 20,
    this.onChanged,
  });

  /// The shop the heart saves. A heart with no shop is not drawn at all.
  final int vendorId;

  /// Overlay style: a frosted circle that sits on top of a photo.
  final bool overlay;
  final double size;
  final ValueChanged<bool>? onChanged;

  Future<void> _toggle(BuildContext context) async {
    final messenger = ScaffoldMessenger.of(context);
    final result = await FavouritesService().toggle(vendorId);
    if (result['error'] != null) {
      messenger.showSnackBar(
        SnackBar(
          content: Text(result['error'].toString()),
          backgroundColor: SaveBiteTheme.charcoalSoft,
        ),
      );
      return;
    }
    if (onChanged != null) onChanged!(result['favourited'] == true);
    if (result['message'] != null) {
      messenger.showSnackBar(
        SnackBar(
          content: Text(result['message'].toString()),
          backgroundColor: SaveBiteTheme.tealPrimary,
          duration: const Duration(seconds: 2),
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    if (vendorId <= 0) return const SizedBox.shrink();

    return ListenableBuilder(
      listenable: FavouritesService(),
      builder: (context, _) {
        final saved = FavouritesService().isSaved(vendorId);
        final icon = Icon(
          saved ? Icons.favorite_rounded : Icons.favorite_border_rounded,
          size: size,
          color: saved
              ? const Color(0xFFE2453C)
              : (overlay ? Colors.white : SaveBiteTheme.textMuted),
        );

        return Semantics(
          button: true,
          label: saved ? 'Remove shop from favourites' : 'Save shop to favourites',
          child: Material(
            color: overlay ? Colors.black.withValues(alpha: 0.32) : Colors.transparent,
            shape: const CircleBorder(),
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              customBorder: const CircleBorder(),
              onTap: () => _toggle(context),
              child: Padding(
                padding: EdgeInsets.all(overlay ? 7 : 6),
                child: icon,
              ),
            ),
          ),
        );
      },
    );
  }
}
