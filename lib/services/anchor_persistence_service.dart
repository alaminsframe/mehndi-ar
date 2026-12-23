import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import '../core/models/hand_anchor_state.dart';

/// Persists the user's Hand-Local UV Anchors (both Palm & Back of Hand)
/// so designs remain locked in their exact calibrated spot not only when the
/// hand leaves and re-enters the camera frame, but even across app restarts.
class AnchorPersistenceService {
  static const _sessionKey = 'mehndi_ar_hand_anchor_session_v1';

  Future<HandAnchorSession> loadSession() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_sessionKey);
      if (raw == null || raw.isEmpty) {
        return HandAnchorSession.initial;
      }
      final decoded = jsonDecode(raw) as Map<String, dynamic>;
      return HandAnchorSession.fromJson(decoded);
    } catch (_) {
      return HandAnchorSession.initial;
    }
  }

  Future<void> saveSession(HandAnchorSession session) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_sessionKey, jsonEncode(session.toJson()));
    } catch (_) {
      // Non-fatal persistence failure should never disrupt live AR rendering.
    }
  }
}
