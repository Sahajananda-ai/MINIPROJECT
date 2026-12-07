import 'package:flutter/foundation.dart';

import 'api_service.dart';
import 'session_service.dart';

/// Saved shops, kept on the server so the list survives a reload.
///
/// The heart is drawn from this one set of ids, so a shop is never filled in on
/// the feed and empty on its own page. Toggling is optimistic: the heart flips
/// immediately and rolls back if the server refuses.
class FavouritesService extends ChangeNotifier {
  static final FavouritesService _instance = FavouritesService._internal();
  factory FavouritesService() => _instance;
  FavouritesService._internal();

  final Set<int> _ids = <int>{};
  List<dynamic> _shops = const [];
  bool _loading = false;
  bool _loaded = false;

  /// The feed and the Saved tab both ask for the list as the app opens; sharing
  /// one request keeps that to a single round trip.
  Future<void>? _inFlight;

  Set<int> get ids => Set.unmodifiable(_ids);
  List<dynamic> get shops => List.unmodifiable(_shops);
  bool get isLoading => _loading;
  bool get isLoaded => _loaded;
  int get count => _ids.length;

  bool isSaved(int vendorId) => _ids.contains(vendorId);

  /// Loads once per session. A reload starts from the server's truth, which is
  /// what makes the list outlive the app.
  Future<void> ensureLoaded({double? lat, double? lng}) async {
    if (_loaded) return;
    await refresh(lat: lat, lng: lng);
  }

  Future<void> refresh({double? lat, double? lng}) {
    if (_inFlight != null) return _inFlight!;
    final future = _refresh(lat: lat, lng: lng);
    _inFlight = future;
    return future.whenComplete(() => _inFlight = null);
  }

  Future<void> _refresh({double? lat, double? lng}) async {
    if (!SessionService().isAuthenticated) {
      _ids.clear();
      _shops = const [];
      _loaded = true;
      notifyListeners();
      return;
    }
    _loading = true;
    notifyListeners();

    final data = await ApiService.getFavourites(lat: lat, lng: lng);
    _loading = false;
    if (data != null) {
      final rawIds = (data['vendor_ids'] as List?) ?? const [];
      _ids
        ..clear()
        ..addAll(rawIds.whereType<num>().map((n) => n.toInt()));
      _shops = (data['vendors'] as List?) ?? const [];
      _loaded = true;
    }
    notifyListeners();
  }

  /// Saves or unsaves a shop. Returns the server response, or a map with
  /// `'error'` when the customer is signed out or the call failed.
  Future<Map<String, dynamic>> toggle(int vendorId) async {
    if (vendorId <= 0) return {'error': 'This shop cannot be saved.'};
    if (!SessionService().isAuthenticated) {
      return {'error': 'Sign in to save shops to your favourites.'};
    }

    final wasSaved = _ids.contains(vendorId);
    // Optimistic flip so the heart responds on the same frame as the tap.
    if (wasSaved) {
      _ids.remove(vendorId);
    } else {
      _ids.add(vendorId);
    }
    notifyListeners();

    final result = await ApiService.toggleFavourite(vendorId);
    if (result == null || result['favourited'] == null) {
      // Roll back: the server never confirmed the change.
      if (wasSaved) {
        _ids.add(vendorId);
      } else {
        _ids.remove(vendorId);
      }
      notifyListeners();
      return {'error': (result?['detail'] ?? 'Could not save this shop. Check your connection.').toString()};
    }

    final favourited = result['favourited'] == true;
    if (favourited) {
      _ids.add(vendorId);
    } else {
      _ids.remove(vendorId);
      _shops = _shops.where((shop) => (shop['id'] as num?)?.toInt() != vendorId).toList();
    }
    notifyListeners();
    return result;
  }

  /// Called on sign-out so one customer's hearts never leak into the next session.
  void clear() {
    _ids.clear();
    _shops = const [];
    _loaded = false;
    notifyListeners();
  }
}
