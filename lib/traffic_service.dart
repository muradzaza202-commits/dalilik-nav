import 'dart:convert';

import 'package:geolocator/geolocator.dart';
import 'package:http/http.dart' as http;
import 'package:supabase_flutter/supabase_flutter.dart';

class TrafficObservation {
  final String roadSegmentKey;
  final int directionBin;
  final double averageSpeedKmh;
  final int contributingVehicles;
  final DateTime lastSeenAt;
  final String observedFlow;
  final double centerLat;
  final double centerLon;

  const TrafficObservation({
    required this.roadSegmentKey,
    required this.directionBin,
    required this.averageSpeedKmh,
    required this.contributingVehicles,
    required this.lastSeenAt,
    required this.observedFlow,
    required this.centerLat,
    required this.centerLon,
  });

  static TrafficObservation? fromJson(Map<String, dynamic> json) {
    final speed = json['average_speed_kmh'];
    final count = json['contributing_vehicles'];
    final lat = json['center_lat'];
    final lon = json['center_lon'];
    final seen = json['last_seen_at'];
    if (json['road_segment_key'] is! String ||
        json['direction_bin'] is! num ||
        speed is! num ||
        count is! num ||
        lat is! num ||
        lon is! num ||
        seen is! String) {
      return null;
    }
    final time = DateTime.tryParse(seen);
    if (time == null) return null;
    return TrafficObservation(
      roadSegmentKey: json['road_segment_key'] as String,
      directionBin: (json['direction_bin'] as num).toInt(),
      averageSpeedKmh: speed.toDouble(),
      contributingVehicles: count.toInt(),
      lastSeenAt: time,
      observedFlow: (json['observed_flow'] ?? 'moving').toString(),
      centerLat: lat.toDouble(),
      centerLon: lon.toDouble(),
    );
  }
}

class CrowdsourcedTrafficService {
  final SupabaseClient _client = Supabase.instance.client;

  Future<bool> ensureAnonymousSession() async {
    try {
      if (_client.auth.currentSession == null) {
        final response = await _client.auth.signInAnonymously();
        return response.session != null;
      }
      return true;
    } catch (_) {
      return false;
    }
  }

  Future<bool> submitPosition(Position position, double heading) async {
    if (position.accuracy > 25 ||
        !position.speed.isFinite ||
        position.speed < 0 ||
        !heading.isFinite ||
        heading < 0 ||
        heading > 360) {
      return false;
    }

    final uri = Uri.https(
      'router.project-osrm.org',
      '/nearest/v1/driving/${position.longitude},${position.latitude}.json',
      {'number': '1'},
    );
    final response = await http.get(
      uri,
      headers: {'User-Agent': 'Dalilik/0.2 (crowdsourced traffic pilot)'},
    ).timeout(const Duration(seconds: 8));
    if (response.statusCode != 200) return false;

    final decoded = jsonDecode(utf8.decode(response.bodyBytes));
    if (decoded is! Map<String, dynamic> || decoded['code'] != 'Ok') {
      return false;
    }
    final waypoints = decoded['waypoints'];
    if (waypoints is! List || waypoints.isEmpty ||
        waypoints.first is! Map<String, dynamic>) {
      return false;
    }

    final waypoint = waypoints.first as Map<String, dynamic>;
    final nodes = waypoint['nodes'];
    final location = waypoint['location'];
    if (nodes is! List || nodes.length < 2 ||
        location is! List || location.length < 2 ||
        nodes[0] is! num || nodes[1] is! num ||
        location[0] is! num || location[1] is! num) {
      return false;
    }

    final nodeA = (nodes[0] as num).toInt();
    final nodeB = (nodes[1] as num).toInt();
    if (nodeA == 0 && nodeB == 0) return false;
    final ordered = [nodeA, nodeB]..sort();
    final directionBin = (((heading + 22.5) / 45).floor()) % 8;
    final speedKmh = (position.speed * 3.6).clamp(0.0, 180.0);
    final snapLon = (location[0] as num).toDouble();
    final snapLat = (location[1] as num).toDouble();

    final result = await _client.rpc(
      'submit_traffic_sample',
      params: {
        'p_road_segment_key': 'osm:${ordered[0]}:${ordered[1]}',
        'p_direction_bin': directionBin,
        'p_speed_kmh': speedKmh,
        'p_accuracy_m': position.accuracy,
        'p_snap_lat': snapLat,
        'p_snap_lon': snapLon,
      },
    );
    return result == true;
  }

  Future<List<TrafficObservation>> fetchLiveTraffic({
    required double south,
    required double west,
    required double north,
    required double east,
  }) async {
    final result = await _client.rpc(
      'get_live_traffic',
      params: {
        'p_south': south,
        'p_west': west,
        'p_north': north,
        'p_east': east,
      },
    );
    if (result is! List) return [];
    final items = <TrafficObservation>[];
    for (final row in result) {
      if (row is Map<String, dynamic>) {
        final item = TrafficObservation.fromJson(row);
        if (item != null) items.add(item);
      }
    }
    return items;
  }
}
