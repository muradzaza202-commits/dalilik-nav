import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:flutter_tts/flutter_tts.dart';
import 'package:geolocator/geolocator.dart';
import 'package:http/http.dart' as http;
import 'package:latlong2/latlong.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'traffic_service.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await Supabase.initialize(
    url: 'https://glcknlfjoogkkkrtdila.supabase.co',
    publishableKey: 'sb_publishable_hTX2PsnDVs4UbVoSD-d71A_lxgDWSw_',
  );
  runApp(const DalilikApp());
}

class DalilikApp extends StatelessWidget {
  const DalilikApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'دليلك',
      debugShowCheckedModeBanner: false,
      locale: const Locale('ar'),
      supportedLocales: const [Locale('ar')],
      localizationsDelegates: const [
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
      ],
      theme: ThemeData(
        useMaterial3: true,
        colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xFF0B7A75)),
      ),
      home: const MapScreen(),
    );
  }
}

class PlaceResult {
  final String name;
  final LatLng point;

  const PlaceResult({required this.name, required this.point});

  Map<String, dynamic> toJson() => {
        'name': name,
        'lat': point.latitude,
        'lon': point.longitude,
      };

  static PlaceResult? fromJson(Map<String, dynamic> j) {
    final name = j['name'];
    final lat = j['lat'];
    final lon = j['lon'];
    if (name is! String || lat is! num || lon is! num) return null;
    return PlaceResult(
      name: name,
      point: LatLng(lat.toDouble(), lon.toDouble()),
    );
  }
}

class NavStep {
  final String instruction;
  final String type;
  final String? modifier;
  final LatLng point;
  final double distance;
  final double duration;

  const NavStep({
    required this.instruction,
    required this.type,
    required this.modifier,
    required this.point,
    required this.distance,
    required this.duration,
  });
}

class RouteOption {
  final List<LatLng> points;
  final List<NavStep> steps;
  final double distance;
  final double duration;
  final List<int?> limits;
  final List<String> congestion;

  const RouteOption({
    required this.points,
    required this.steps,
    required this.distance,
    required this.duration,
    this.limits = const [],
    this.congestion = const [],
  });
}

// مفتاح Mapbox العام (يبدأ بـ pk.). إن كان فارغاً يعمل التطبيق بخادم OSRM كالسابق.
const String kMapboxToken = String.fromEnvironment(
  'MAPBOX_TOKEN',
  defaultValue:
      'pk.eyJ1Ijoic2FkZGFtODEiLCJhIjoiY212Z2oyZjFuMDIwdzJ4czhxeHR2MHlobCJ9.C_DJGo_u8zYu1ENbiUQ3jA',
);

Future<String?> reverseArea(LatLng p) async {
  try {
    final response = await http.get(
      Uri.https('nominatim.openstreetmap.org', '/reverse', {
        'lat': '${p.latitude}',
        'lon': '${p.longitude}',
        'zoom': '15',
        'format': 'jsonv2',
        'accept-language': 'ar',
      }),
      headers: {'User-Agent': 'Dalilik/0.1 (Flutter navigation app)'},
    ).timeout(const Duration(seconds: 10));
    if (response.statusCode != 200) return null;
    final data = jsonDecode(utf8.decode(response.bodyBytes));
    if (data is! Map<String, dynamic>) return null;
    final addr = data['address'];
    if (addr is! Map<String, dynamic>) return null;
    for (final k in [
      'neighbourhood',
      'suburb',
      'quarter',
      'city_district',
      'town',
      'village',
      'city',
    ]) {
      final v = addr[k];
      if (v is String && v.isNotEmpty) return v;
    }
    return null;
  } catch (_) {
    return null;
  }
}

String _arabicInstruction(
  String type,
  String? modifier,
  String name,
  int? exit,
) {
  final onName = name.isNotEmpty ? ' على $name' : '';
  final toName = name.isNotEmpty ? ' إلى $name' : '';

  switch (type) {
    case 'depart':
      return 'ابدأ السير$onName';
    case 'arrive':
      return 'وصلت إلى وجهتك';
    case 'roundabout':
    case 'rotary':
    case 'roundabout turn':
      if (exit != null) {
        return 'ادخل الدوّار وخذ المخرج رقم $exit$toName';
      }
      return 'ادخل الدوّار$toName';
    case 'exit roundabout':
    case 'exit rotary':
      return 'اخرج من الدوّار$toName';
  }

  switch (modifier) {
    case 'uturn':
      return 'استدر للخلف$toName';
    case 'sharp right':
      return 'انعطف يميناً بحدّة$toName';
    case 'right':
      return 'انعطف يميناً$toName';
    case 'slight right':
      return 'انعطف قليلاً يميناً$toName';
    case 'straight':
      return 'تابع مستقيماً$onName';
    case 'slight left':
      return 'انعطف قليلاً يساراً$toName';
    case 'left':
      return 'انعطف يساراً$toName';
    case 'sharp left':
      return 'انعطف يساراً بحدّة$toName';
  }
  return 'تابع السير$onName';
}

IconData _maneuverIcon(String type, String? modifier) {
  if (type == 'arrive') return Icons.flag;
  if (type == 'roundabout' || type == 'rotary' || type == 'roundabout turn') {
    return Icons.roundabout_left;
  }
  switch (modifier) {
    case 'uturn':
      return Icons.u_turn_left;
    case 'sharp right':
      return Icons.turn_sharp_right;
    case 'right':
      return Icons.turn_right;
    case 'slight right':
      return Icons.turn_slight_right;
    case 'straight':
      return Icons.straight;
    case 'slight left':
      return Icons.turn_slight_left;
    case 'left':
      return Icons.turn_left;
    case 'sharp left':
      return Icons.turn_sharp_left;
  }
  return Icons.navigation;
}

Color _maneuverColor(String type, String? modifier) {
  if (type == 'arrive') return const Color(0xFF2E7D32);
  if (type == 'roundabout' || type == 'rotary' || type == 'roundabout turn') {
    return const Color(0xFF8E24AA);
  }
  switch (modifier) {
    case 'right':
    case 'slight right':
    case 'sharp right':
      return const Color(0xFF00897B);
    case 'left':
    case 'slight left':
    case 'sharp left':
      return const Color(0xFFEF6C00);
    case 'uturn':
      return const Color(0xFFC62828);
    case 'straight':
      return const Color(0xFF1565C0);
    default:
      return const Color(0xFF455A64);
  }
}

class PoiCategory {
  final String key;
  final String label;
  final IconData icon;
  final Color color;
  final List<String> filters;

  const PoiCategory(this.key, this.label, this.icon, this.color, this.filters);
}

class Poi {
  final String name;
  final LatLng point;
  final String key;
  final Map<String, dynamic> tags;
  const Poi({required this.name, required this.point, required this.key, this.tags = const {}});
}

const List<PoiCategory> kPoiCategories = [
  PoiCategory('fuel', 'وقود', Icons.local_gas_station, Color(0xFFE65100),
      ['["amenity"="fuel"]']),
  PoiCategory('charging', 'شحن كهربائي', Icons.ev_station, Color(0xFF00897B), ['["amenity"="charging_station"]']),
  PoiCategory('repair', 'صيانة وإطارات', Icons.car_repair, Color(0xFF6D4C41), ['["shop"~"^(car_repair|tyres|car_parts)\$"]']),
  PoiCategory('carwash', 'غسيل سيارات', Icons.local_car_wash, Color(0xFF0277BD), ['["amenity"="car_wash"]']),
  PoiCategory('food', 'مطاعم', Icons.restaurant, Color(0xFFC62828),
      ['["amenity"~"^(restaurant|fast_food|cafe)\$"]']),
  PoiCategory('hotel', 'فنادق', Icons.hotel, Color(0xFF6A1B9A),
      ['["tourism"~"^(hotel|motel|guest_house|hostel)\$"]']),
  PoiCategory('parking', 'مواقف', Icons.local_parking, Color(0xFF1565C0),
      ['["amenity"="parking"]']),
  PoiCategory('market', 'أسواق', Icons.storefront, Color(0xFF2E7D32), [
    '["shop"~"^(supermarket|mall|department_store|convenience)\$"]',
    '["amenity"="marketplace"]',
  ]),
  PoiCategory('health', 'مستشفيات وصيدليات', Icons.local_hospital,
      Color(0xFFAD1457), ['["amenity"~"^(hospital|clinic|pharmacy)\$"]']),
  PoiCategory('tourism', 'سياحة', Icons.attractions, Color(0xFF00838F),
      ['["tourism"~"^(attraction|museum|viewpoint|gallery)\$"]']),
];

const List<Color> kStopColors = [
  Color(0xFFEF6C00),
  Color(0xFF8E24AA),
  Color(0xFF00897B),
  Color(0xFFD81B60),
  Color(0xFF3949AB),
  Color(0xFF6D4C41),
];

const List<String> kOverpassMirrors = [
  'https://overpass-api.de/api/interpreter',
  'https://overpass.kumi.systems/api/interpreter',
];

class OverpassException implements Exception {
  final String reason;

  const OverpassException(this.reason);
}

Future<List<dynamic>> overpassElements(String query) async {
  var lastReason = 'سبب غير معروف';
  for (final url in kOverpassMirrors) {
    try {
      final response = await http.post(
        Uri.parse(url),
        headers: {'User-Agent': 'Dalilik/0.1 (Flutter navigation app)'},
        body: {'data': query},
      ).timeout(const Duration(seconds: 10));
      if (response.statusCode != 200) {
        lastReason = response.statusCode == 429 || response.statusCode == 504
            ? 'الخادم مشغول (${response.statusCode})'
            : 'رمز ${response.statusCode}';
        continue;
      }
      final data = jsonDecode(utf8.decode(response.bodyBytes));
      if (data is Map<String, dynamic> && data['elements'] is List) {
        final list = data['elements'] as List<dynamic>;
        final remark = (data['remark'] ?? '').toString();
        if (list.isEmpty && remark.contains('runtime error')) {
          lastReason = 'الخادم مشغول';
          continue;
        }
        return list;
      }
      lastReason = 'ردّ غير مفهوم من الخادم';
    } on TimeoutException {
      lastReason = 'انتهت مهلة الخادم';
    } catch (e) {
      final t = e.toString();
      lastReason = (t.contains('SocketException') || t.contains('host lookup'))
          ? 'تعذّر الوصول إلى الخادم'
          : 'خطأ في قراءة الردّ';
    }
  }
  throw OverpassException(lastReason);
}

class RawPlace {
  final String name;
  final LatLng point;
  final Map<String, dynamic> tags;
  const RawPlace(this.name, this.point, [this.tags = const {}]);
}

List<RawPlace> parseOverpassPlaces(List<dynamic> elements, PoiCategory cat) {
  final out = <RawPlace>[];
  for (final e in elements) {
    final m = e as Map<String, dynamic>;
    double? lat = (m['lat'] as num?)?.toDouble();
    double? lon = (m['lon'] as num?)?.toDouble();
    final center = m['center'] as Map<String, dynamic>?;
    if (lat == null && center != null) {
      lat = (center['lat'] as num?)?.toDouble();
      lon = (center['lon'] as num?)?.toDouble();
    }
    if (lat == null || lon == null) continue;
    final tags = (m['tags'] as Map<String, dynamic>?) ?? {};
    final rawName = (tags['name:ar'] ?? tags['name'] ?? '').toString();
    out.add(RawPlace(rawName.isNotEmpty ? rawName : cat.label, LatLng(lat, lon), Map<String, dynamic>.from(tags)));
  }
  return out;
}

const Map<String, List<String>> kNominatimTerms = {
  'fuel': ['fuel'],
  'charging': ['charging station'],
  'repair': ['car repair', 'tyre shop'],
  'carwash': ['car wash'],
  'food': ['restaurant', 'cafe'],
  'hotel': ['hotel'],
  'parking': ['parking'],
  'market': ['supermarket', 'marketplace'],
  'health': ['hospital', 'pharmacy'],
  'tourism': ['attraction', 'museum'],
};

Future<List<RawPlace>> nominatimPlaces(
  PoiCategory cat,
  double south,
  double west,
  double north,
  double east,
) async {
  final terms = kNominatimTerms[cat.key] ?? [cat.label];
  final out = <RawPlace>[];
  var reached = false;
  for (var t = 0; t < terms.length; t++) {
    if (t > 0) await Future.delayed(const Duration(milliseconds: 1100));
    try {
      final response = await http.get(
        Uri.https('nominatim.openstreetmap.org', '/search', {
          'q': terms[t],
          'format': 'jsonv2',
          'limit': '40',
          'bounded': '1',
          'viewbox': '$west,$north,$east,$south',
          'accept-language': 'ar',
        }),
        headers: {'User-Agent': 'Dalilik/0.1 (Flutter navigation app)'},
      ).timeout(const Duration(seconds: 15));
      if (response.statusCode != 200) continue;
      final data = jsonDecode(utf8.decode(response.bodyBytes));
      if (data is! List) continue;
      reached = true;
      for (final e in data) {
        final m = e as Map<String, dynamic>;
        final lat = double.tryParse((m['lat'] ?? '').toString());
        final lon = double.tryParse((m['lon'] ?? '').toString());
        if (lat == null || lon == null) continue;
        final n = (m['name'] ?? '').toString();
        out.add(RawPlace(n.isNotEmpty ? n : cat.label, LatLng(lat, lon)));
      }
    } catch (_) {}
  }
  if (!reached) {
    throw const OverpassException('تعذّر الوصول إلى خوادم الأماكن');
  }
  return out;
}

Future<List<RawPlace>> fetchPlaces(
  PoiCategory cat,
  String overpassQuery,
  double south,
  double west,
  double north,
  double east,
) async {
  try {
    return parseOverpassPlaces(await overpassElements(overpassQuery), cat);
  } on OverpassException {
    return nominatimPlaces(cat, south, west, north, east);
  }
}

class ReportType {
  final String key;
  final String label;
  final String spoken;
  final IconData icon;
  final Color color;
  final int ttlMinutes;

  const ReportType(
    this.key,
    this.label,
    this.spoken,
    this.icon,
    this.color,
    this.ttlMinutes,
  );
}

const List<ReportType> kReportTypes = [
  ReportType('cam_fixed', 'كاميرا سرعة ثابتة', 'كاميرا سرعة ثابتة',
      Icons.photo_camera, Color(0xFFD81B60), 0),
  ReportType('cam_mobile', 'كاميرا سرعة متنقلة', 'كاميرا سرعة متنقلة',
      Icons.videocam, Color(0xFF8E24AA), 360),
  ReportType('police', 'نقطة تفتيش أو شرطة', 'نقطة تفتيش أو شرطة',
      Icons.local_police, Color(0xFF3949AB), 240),
  ReportType('accident', 'حادث', 'حادث', Icons.report_problem,
      Color(0xFFE53935), 180),
  ReportType('closure', 'إغلاق طريق', 'إغلاق في الطريق', Icons.block,
      Color(0xFF424242), 360),
  ReportType('hazard', 'خطر على الطريق', 'خطر على الطريق', Icons.warning_amber,
      Color(0xFFEF6C00), 240),
  ReportType('jam', 'ازدحام', 'ازدحام', Icons.traffic, Color(0xFFFFA000), 90),
];

class RoadReport {
  final String id;
  final String type;
  final LatLng point;
  final int createdMs;

  const RoadReport({
    required this.id,
    required this.type,
    required this.point,
    required this.createdMs,
  });

  Map<String, dynamic> toJson() => {
        'id': id,
        'type': type,
        'lat': point.latitude,
        'lon': point.longitude,
        'ts': createdMs,
      };

  static RoadReport? fromJson(Map<String, dynamic> j) {
    final id = j['id'];
    final type = j['type'];
    final lat = j['lat'];
    final lon = j['lon'];
    final ts = j['ts'];
    if (id is! String || type is! String) return null;
    if (lat is! num || lon is! num || ts is! num) return null;
    return RoadReport(
      id: id,
      type: type,
      point: LatLng(lat.toDouble(), lon.toDouble()),
      createdMs: ts.toInt(),
    );
  }
}

String _fuelDetails(Map<String, dynamic> tags) {
  const names = <String, String>{
    'fuel:octane_80': 'بنزين أوكتان 80', 'fuel:octane_90': 'بنزين أوكتان 90',
    'fuel:octane_91': 'بنزين أوكتان 91', 'fuel:octane_92': 'بنزين أوكتان 92',
    'fuel:octane_95': 'بنزين أوكتان 95', 'fuel:octane_98': 'بنزين أوكتان 98',
    'fuel:diesel': 'ديزل / زيت الغاز', 'fuel:kerosene': 'نفط أبيض / كاز',
    'fuel:lpg': 'غاز سيارات LPG', 'fuel:cng': 'غاز CNG',
  };
  final available = names.entries.where((e) => tags[e.key]?.toString() == 'yes').map((e) => e.value).toList();
  if (available.isEmpty) return 'أنواع الوقود والأسعار والتوفر غير محددة في بيانات المحطة؛ يرجى التأكد قبل التوجه.';
  return 'أنواع الوقود المسجلة: ${available.join('، ')}. الأسعار والتوفر الحالي غير مؤكدين.';
}

String _chargingDetails(Map<String, dynamic> tags) {
  final sockets = tags.entries.where((e) => e.key.startsWith('socket:') && e.value?.toString() == 'yes').map((e) => e.key.replaceFirst('socket:', '').toUpperCase()).toList();
  final outputs = tags.entries.where((e) => e.key.startsWith('socket:') && e.key.endsWith(':output')).map((e) => e.value.toString()).toList();
  if (sockets.isEmpty && outputs.isEmpty) return 'نوع القابس وقدرة الشحن والتوفر الحالي غير محددة في البيانات.';
  final parts = <String>[];
  if (sockets.isNotEmpty) parts.add('المقابس: ${sockets.join('، ')}');
  if (outputs.isNotEmpty) parts.add('قدرة الشحن المسجلة: ${outputs.join('، ')}');
  return '${parts.join(' • ')}. تحقق من توافق سيارتك قبل الذهاب.';
}

class _StopItem {
  final String name;
  final LatLng point;
  final String key;
  final String sub;

  const _StopItem(this.name, this.point, this.key, this.sub);
}

PoiCategory? poiCategoryByKey(String key) {
  for (final c in kPoiCategories) {
    if (c.key == key) return c;
  }
  return null;
}

class StopSheet extends StatefulWidget {
  final List<LatLng> route;
  final LatLng? me;
  final void Function(PlaceResult place) onPick;
  final VoidCallback onClose;

  const StopSheet({
    super.key,
    required this.route,
    required this.me,
    required this.onPick,
    required this.onClose,
  });

  @override
  State<StopSheet> createState() => _StopSheetState();
}

class _StopSheetState extends State<StopSheet> {
  final TextEditingController _q = TextEditingController();
  String? _catKey;
  bool _loading = false;
  String? _note;
  List<_StopItem> _items = [];

  @override
  void dispose() {
    _q.dispose();
    super.dispose();
  }

  List<LatLng> _samples() {
    final r = widget.route;
    if (r.length < 2) return [];
    var start = 0;
    final me = widget.me;
    if (me != null) {
      var best = double.infinity;
      for (var i = 0; i < r.length; i++) {
        final dx = r[i].latitude - me.latitude;
        final dy = r[i].longitude - me.longitude;
        final d = dx * dx + dy * dy;
        if (d < best) {
          best = d;
          start = i;
        }
      }
    }
    const dist = Distance();
    final pts = <LatLng>[r[start]];
    var acc = 0.0;
    var total = 0.0;
    for (var i = start + 1; i < r.length; i++) {
      final d = dist.as(LengthUnit.Meter, r[i - 1], r[i]);
      acc += d;
      total += d;
      if (acc >= 1000) {
        pts.add(r[i]);
        acc = 0;
      }
      if (total > 25000) break;
    }
    if (total <= 25000 && pts.last != r.last) pts.add(r.last);
    return pts;
  }

  bool _nearRoute(LatLng p) {
    for (final r in widget.route) {
      final dx = r.latitude - p.latitude;
      final dy = (r.longitude - p.longitude) * 0.84;
      if (dx * dx + dy * dy <= 0.0065 * 0.0065) return true;
    }
    return false;
  }

  Future<void> _loadAlongRoute(PoiCategory cat) async {
    if (_loading) return;
    final pts = _samples();
    if (pts.isEmpty) {
      setState(() => _note = 'لا يوجد مسار لعرض الأماكن عليه.');
      return;
    }
    var south = pts.first.latitude;
    var north = south;
    var west = pts.first.longitude;
    var east = west;
    for (final p in pts) {
      if (p.latitude < south) south = p.latitude;
      if (p.latitude > north) north = p.latitude;
      if (p.longitude < west) west = p.longitude;
      if (p.longitude > east) east = p.longitude;
    }
    south -= 0.01;
    north += 0.01;
    west -= 0.01;
    east += 0.01;
    final coords = pts.map((p) => '${p.latitude},${p.longitude}').join(',');
    final parts = cat.filters.map((f) => 'nwr$f(around:500,$coords);').join();
    final query = '[out:json][timeout:18];($parts);out center 60;';
    setState(() {
      _catKey = cat.key;
      _loading = true;
      _note = null;
      _items = [];
    });
    try {
      List<RawPlace> raw;
      try {
        raw = parseOverpassPlaces(await overpassElements(query), cat);
      } on OverpassException {
        raw = await nominatimPlaces(cat, south, west, north, east);
        raw = raw.where((r) => _nearRoute(r.point)).toList();
      }
      const dist = Distance();
      final me = widget.me;
      final scored = <MapEntry<int, _StopItem>>[];
      for (final r in raw) {
        final pt = r.point;
        var idx = 0;
        var best = double.infinity;
        for (var i = 0; i < pts.length; i++) {
          final dx = pts[i].latitude - pt.latitude;
          final dy = pts[i].longitude - pt.longitude;
          final d = dx * dx + dy * dy;
          if (d < best) {
            best = d;
            idx = i;
          }
        }
        final sub = me == null
            ? cat.label
            : '${cat.label} • ${(dist.as(LengthUnit.Meter, me, pt) / 1000).toStringAsFixed(1)} كم';
        scored.add(MapEntry(idx, _StopItem(r.name, pt, cat.key, sub)));
      }
      scored.sort((a, b) => a.key.compareTo(b.key));
      if (!mounted) return;
      setState(() {
        _items = scored.map((e) => e.value).toList();
        if (_items.isEmpty) {
          _note = 'لا توجد أماكن من هذا النوع مسجّلة قرب مسارك.';
        }
      });
    } on OverpassException catch (e) {
      if (mounted) {
        setState(() => _note = 'تعذّر تحميل الأماكن (${e.reason}). حاول مرة أخرى بعد قليل.');
      }
    } catch (_) {
      if (mounted) {
        setState(() => _note = 'حدث خطأ غير متوقع أثناء تحميل الأماكن.');
      }
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _searchByName() async {
    final text = _q.text.trim();
    if (text.isEmpty || _loading) return;
    FocusScope.of(context).unfocus();
    setState(() {
      _catKey = null;
      _loading = true;
      _note = null;
      _items = [];
    });
    try {
      final me = widget.me;
      final params = <String, String>{
        'q': text,
        'format': 'jsonv2',
        'limit': '8',
        'accept-language': 'ar',
      };
      if (me != null) {
        params['viewbox'] =
            '${me.longitude - 0.4},${me.latitude + 0.4},${me.longitude + 0.4},${me.latitude - 0.4}';
      }
      final response = await http.get(
        Uri.https('nominatim.openstreetmap.org', '/search', params),
        headers: {'User-Agent': 'Dalilik/0.1 (Flutter navigation app)'},
      ).timeout(const Duration(seconds: 15));
      if (response.statusCode != 200) {
        if (mounted) {
          setState(
              () => _note = 'تعذّر البحث الآن (رمز ${response.statusCode}).');
        }
        return;
      }
      final data = jsonDecode(utf8.decode(response.bodyBytes)) as List<dynamic>;
      const dist = Distance();
      final items = <_StopItem>[];
      for (final e in data) {
        final pt = LatLng(
          double.parse(e['lat'] as String),
          double.parse(e['lon'] as String),
        );
        final sub = me == null
            ? 'نتيجة بحث'
            : 'نتيجة بحث • ${(dist.as(LengthUnit.Meter, me, pt) / 1000).toStringAsFixed(1)} كم';
        items.add(_StopItem(e['display_name'] as String, pt, '', sub));
      }
      if (!mounted) return;
      setState(() {
        _items = items;
        if (items.isEmpty) _note = 'لا توجد نتائج لهذا البحث.';
      });
    } catch (_) {
      if (mounted) {
        setState(() => _note = 'تعذّر البحث. تأكد من الاتصال بالإنترنت.');
      }
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final small = Theme.of(context).textTheme.bodySmall?.copyWith(fontSize: 11);
    return Material(
      elevation: 3,
      color: scheme.surface.withOpacity(0.95),
      borderRadius: BorderRadius.circular(10),
      child: Padding(
        padding: const EdgeInsets.all(6),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(
                  child: SizedBox(
                    height: 36,
                    child: TextField(
                      controller: _q,
                      style: const TextStyle(fontSize: 13),
                      textInputAction: TextInputAction.search,
                      onSubmitted: (_) => _searchByName(),
                      decoration: InputDecoration(
                        hintText: 'ابحث عن محطة بالاسم',
                        hintStyle: const TextStyle(fontSize: 13),
                        prefixIcon: const Icon(Icons.search, size: 18),
                        prefixIconConstraints:
                            const BoxConstraints(minWidth: 32, minHeight: 32),
                        isDense: true,
                        contentPadding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 6,
                        ),
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(8),
                        ),
                      ),
                    ),
                  ),
                ),
                IconButton(
                  icon: const Icon(Icons.close, size: 18),
                  tooltip: 'إغلاق',
                  visualDensity: VisualDensity.compact,
                  padding: EdgeInsets.zero,
                  constraints:
                      const BoxConstraints(minWidth: 32, minHeight: 32),
                  onPressed: widget.onClose,
                ),
              ],
            ),
            const SizedBox(height: 4),
            SizedBox(
              height: 32,
              child: ListView(
                scrollDirection: Axis.horizontal,
                children: [
                  for (final c in kPoiCategories)
                    Padding(
                      padding: const EdgeInsetsDirectional.only(end: 4),
                      child: ChoiceChip(
                        avatar: Icon(c.icon, size: 16, color: c.color),
                        label: Text(c.label),
                        labelStyle: const TextStyle(fontSize: 12),
                        labelPadding: const EdgeInsets.symmetric(horizontal: 2),
                        padding: const EdgeInsets.symmetric(horizontal: 2),
                        visualDensity: VisualDensity.compact,
                        materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        showCheckmark: false,
                        selected: _catKey == c.key,
                        selectedColor: scheme.primaryContainer,
                        onSelected: (_) => _loadAlongRoute(c),
                      ),
                    ),
                ],
              ),
            ),
            if (_loading)
              const Padding(
                padding: EdgeInsets.only(top: 4),
                child: LinearProgressIndicator(),
              ),
            if (_note != null)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text(_note!, style: small),
              ),
            if (_items.isNotEmpty) ...[
              const SizedBox(height: 4),
              SizedBox(
                height: 50,
                child: ListView.builder(
                  scrollDirection: Axis.horizontal,
                  itemCount: _items.length,
                  itemBuilder: (ctx, i) {
                    final it = _items[i];
                    final cat = poiCategoryByKey(it.key);
                    return Padding(
                      padding: const EdgeInsetsDirectional.only(end: 6),
                      child: SizedBox(
                        width: 190,
                        child: Card(
                          margin: EdgeInsets.zero,
                          child: InkWell(
                            borderRadius: BorderRadius.circular(10),
                            onTap: () => widget.onPick(
                              PlaceResult(name: it.name, point: it.point),
                            ),
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 6,
                                vertical: 4,
                              ),
                              child: Row(
                                children: [
                                  Icon(cat?.icon ?? Icons.place,
                                      size: 20, color: cat?.color),
                                  const SizedBox(width: 6),
                                  Expanded(
                                    child: Column(
                                      mainAxisAlignment:
                                          MainAxisAlignment.center,
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Text(
                                          it.name,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: small?.copyWith(
                                            fontWeight: FontWeight.bold,
                                            fontSize: 12,
                                          ),
                                        ),
                                        Text(
                                          it.sub,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: small,
                                        ),
                                      ],
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                    );
                  },
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class MapScreen extends StatefulWidget {
  const MapScreen({super.key});

  @override
  State<MapScreen> createState() => _MapScreenState();
}

class _MapScreenState extends State<MapScreen> with WidgetsBindingObserver {
  final MapController _controller = MapController();
  final TextEditingController _searchController = TextEditingController();
  final FocusNode _searchFocus = FocusNode();
  // مركز افتراضي لبغداد عند تعذّر الحصول على GPS؛ يُستبدل بموقع المستخدم تلقائياً.
  static const LatLng _start = LatLng(33.3152, 44.3661);

  static const String _historyKey = 'dalilik_search_history';
  static const int _historyMax = 10;

  static const String _kDestLat = 'dalilik_dest_lat';
  static const String _kDestLon = 'dalilik_dest_lon';
  static const String _kDestName = 'dalilik_dest_name';
  static const String _kNav = 'dalilik_nav_active';
  static const String _kStops = 'dalilik_stops';
  static const String _kSavedAt = 'dalilik_saved_at';
  static const String _kCamLat = 'dalilik_cam_lat';
  static const String _kCamLon = 'dalilik_cam_lon';
  static const String _kCamZoom = 'dalilik_cam_zoom';
  static const String _kParkLat = 'dalilik_park_lat';
  static const String _kParkLon = 'dalilik_park_lon';
  static const String _kParkSavedAt = 'dalilik_park_saved_at';
  static const String _kParkAccuracy = 'dalilik_park_accuracy';
  static const int _stateMaxAgeMs = 2 * 60 * 60 * 1000;
  List<PlaceResult> _history = [];

  LatLng? _myLocation;
  bool _locating = false;
  LatLng? _parkedCar;
  DateTime? _parkedCarSavedAt;
  double? _parkedCarAccuracy;
  List<LatLng> _parkedCarRoutePoints = [];
  double? _parkedCarRouteDistance;
  double? _parkedCarRouteDuration;
  bool _parkingSaving = false;
  bool _parkingRouteLoading = false;

  bool _searching = false;
  List<PlaceResult> _stops = [];
  bool _stopPanelOpen = false;
  List<RoadReport> _reports = [];
  final Set<String> _warnedReports = {};
  List<int?> _limits = [];
  List<String> _congestion = [];
  int? _speedLimit;
  DateTime? _lastSpeedAlertAt;
  List<String> _routeAreas = [];
  int _areasToken = 0;
  String? _currentArea;
  DateTime? _lastAreaTime;
  LatLng? _lastAreaPos;
  bool _areaBusy = false;
  final Map<String, int> _stopColorMap = {};
  int _stopSeed = 0;
  String? _poiKey;
  List<Poi> _pois = [];
  bool _poiLoading = false;
  List<PlaceResult> _results = [];
  LatLng? _destination;
  String? _destinationName;

  bool _routing = false;
  List<LatLng> _routePoints = [];
  double? _distanceMeters;
  double? _durationSeconds;
  List<NavStep> _steps = [];
  List<RouteOption> _options = [];
  int _selected = 0;

  bool _navigating = false;
  StreamSubscription<Position>? _positionSub;
  StreamSubscription<Position>? _sharingPositionSub;
  double? _speedKmh;
  int _nextStep = 0;
  double _distToNext = 0;
  double _heading = 0;
  bool _hasHeading = false;

  final FlutterTts _tts = FlutterTts();
  final CrowdsourcedTrafficService _trafficService = CrowdsourcedTrafficService();
  bool _trafficSharingEnabled = false;
  bool _trafficSubmitting = false;
  bool _sharingStreamStarting = false;
  DateTime? _lastTrafficSubmission;
  Timer? _trafficRefreshTimer;
  bool _trafficFetchInFlight = false;
  bool _appInForeground = true;
  List<TrafficObservation> _liveTraffic = [];
  bool _ttsReady = false;
  bool _voiceOn = true;
  int _spokenStep = -1;
  int _spokenStage = 0;

  int _offRouteCount = 0;
  bool _rerouting = false;
  DateTime? _lastReroute;

  @override
  void initState() {
    super.initState();
    _searchFocus.addListener(() {
      if (mounted) setState(() {});
    });
    WidgetsBinding.instance.addObserver(this);
    _loadHistory();
    _loadReports();
    _loadParkedCar();
    _loadTrafficPreference();
    _initializeApp();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _startTrafficRefresh();
    });
  }

  Future<void> _initializeApp() async {
    await _restoreState();
    if (!mounted) return;
    // إذا لم توجد وجهة محفوظة، ابدأ من موقع المستخدم بدلاً من الرياض.
    if (_destination == null && !_navigating) {
      await _locateMe();
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.inactive ||
        state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached) {
      _appInForeground = false;
      _trafficRefreshTimer?.cancel();
      _sharingPositionSub?.cancel();
      _sharingPositionSub = null;
      _saveState();
    } else if (state == AppLifecycleState.resumed) {
      _appInForeground = true;
      _startTrafficRefresh();
      if (_trafficSharingEnabled && !_navigating) {
        _startSharingPositionStream();
      }
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _positionSub?.cancel();
    _sharingPositionSub?.cancel();
    _trafficRefreshTimer?.cancel();
    _tts.stop();
    _searchController.dispose();
    _searchFocus.dispose();
    super.dispose();
  }

  Future<void> _loadHistory() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getStringList(_historyKey) ?? [];
      final list = <PlaceResult>[];
      for (final s in raw) {
        try {
          final item =
              PlaceResult.fromJson(jsonDecode(s) as Map<String, dynamic>);
          if (item != null) list.add(item);
        } catch (_) {}
      }
      if (!mounted) return;
      setState(() => _history = list);
    } catch (_) {}
  }

  Future<void> _saveHistory() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setStringList(
        _historyKey,
        _history.map((p) => jsonEncode(p.toJson())).toList(),
      );
    } catch (_) {}
  }

  void _addToHistory(PlaceResult place) {
    final list = <PlaceResult>[place];
    for (final p in _history) {
      if (p.name != place.name) list.add(p);
    }
    _history = list.take(_historyMax).toList();
    _saveHistory();
  }

  void _clearHistory() {
    setState(() => _history = []);
    _saveHistory();
  }

  Future<void> _saveState() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final dest = _destination;
      if (dest == null) {
        await prefs.remove(_kDestLat);
        await prefs.remove(_kDestLon);
        await prefs.remove(_kDestName);
        await prefs.remove(_kNav);
        await prefs.remove(_kStops);
      } else {
        await prefs.setDouble(_kDestLat, dest.latitude);
        await prefs.setDouble(_kDestLon, dest.longitude);
        final name = _destinationName;
        if (name != null) {
          await prefs.setString(_kDestName, name);
        } else {
          await prefs.remove(_kDestName);
        }
        await prefs.setBool(_kNav, _navigating);
        await prefs.setString(
          _kStops,
          jsonEncode(_stops.map((st) => st.toJson()).toList()),
        );
      }
      await prefs.setInt(_kSavedAt, DateTime.now().millisecondsSinceEpoch);
      try {
        final cam = _controller.camera;
        await prefs.setDouble(_kCamLat, cam.center.latitude);
        await prefs.setDouble(_kCamLon, cam.center.longitude);
        await prefs.setDouble(_kCamZoom, cam.zoom);
      } catch (_) {}
    } catch (_) {}
  }

  Future<void> _restoreState() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final savedAt = prefs.getInt(_kSavedAt) ?? 0;
      final age = DateTime.now().millisecondsSinceEpoch - savedAt;
      if (savedAt == 0 || age > _stateMaxAgeMs) {
        await prefs.remove(_kDestLat);
        await prefs.remove(_kDestLon);
        await prefs.remove(_kDestName);
        await prefs.remove(_kNav);
        await prefs.remove(_kStops);
        return;
      }
      final lat = prefs.getDouble(_kDestLat);
      final lon = prefs.getDouble(_kDestLon);
      final name = prefs.getString(_kDestName);
      final wasNavigating = prefs.getBool(_kNav) ?? false;
      final restoredStops = <PlaceResult>[];
      final stopsJson = prefs.getString(_kStops);
      if (stopsJson != null) {
        try {
          for (final e in jsonDecode(stopsJson) as List<dynamic>) {
            final st = PlaceResult.fromJson(e as Map<String, dynamic>);
            if (st != null) restoredStops.add(st);
          }
        } catch (_) {}
      }
      final camLat = prefs.getDouble(_kCamLat);
      final camLon = prefs.getDouble(_kCamLon);
      final camZoom = prefs.getDouble(_kCamZoom);
      if (!mounted) return;
      if (_destination != null || _navigating) return;

      if (camLat != null && camLon != null && camZoom != null) {
        try {
          _controller.move(LatLng(camLat, camLon), camZoom);
        } catch (_) {}
      }
      if (lat == null || lon == null) return;

      setState(() {
        _destination = LatLng(lat, lon);
        _destinationName = name;
        _stops = restoredStops;
      });
      await _computeRoute(silent: wasNavigating);
      if (!mounted) return;
      if (wasNavigating && _routePoints.length > 1) {
        _msg('تم استئناف الملاحة بعد عودتك إلى التطبيق.');
        await _startNavigation();
      }
    } catch (_) {}
  }

  void _zoom(double delta) {
    final cam = _controller.camera;
    _controller.move(cam.center, cam.zoom + delta);
  }

  void _msg(String text, {bool settings = false}) {
    if (!mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    messenger.hideCurrentSnackBar();
    messenger.showSnackBar(
      SnackBar(
        content: Text(text),
        action: settings
            ? SnackBarAction(
                label: 'الإعدادات',
                onPressed: () {
                  Geolocator.openAppSettings();
                },
              )
            : null,
      ),
    );
  }

  void _resetRoute() {
    _trafficRefreshTimer?.cancel();
    _liveTraffic = [];
    _routePoints = [];
    _distanceMeters = null;
    _durationSeconds = null;
    _steps = [];
    _options = [];
    _selected = 0;
    _nextStep = 0;
    _distToNext = 0;
    _spokenStep = -1;
    _spokenStage = 0;
    _offRouteCount = 0;
  }

  void _applyOption(RouteOption o) {
    _routePoints = o.points;
    _limits = o.limits;
    _congestion = o.congestion;
    _speedLimit = null;
    _steps = o.steps;
    _distanceMeters = o.distance;
    _durationSeconds = o.duration;
    _nextStep = 0;
    _distToNext = 0;
    _spokenStep = -1;
    _spokenStage = 0;
    _offRouteCount = 0;
  }

  void _selectOption(int i) {
    if (_navigating || i == _selected) return;
    if (i < 0 || i >= _options.length) return;
    setState(() {
      _selected = i;
      _applyOption(_options[i]);
    });
    // Reframe the map around the newly selected alternative so the full
    // route remains visible after switching between routes.
    if (_routePoints.length > 1) {
      _controller.fitCamera(
        CameraFit.bounds(
          bounds: LatLngBounds.fromPoints(_routePoints),
          padding: const EdgeInsets.fromLTRB(40, 200, 40, 120),
        ),
      );
    }
    _loadRouteAreas();
    _startTrafficRefresh();
  }

  Future<void> _selectNavigationOption(int i) async {
    if (!_navigating ||
        _routing ||
        i == _selected ||
        i < 0 ||
        i >= _options.length) {
      return;
    }

    // Recalculate alternatives from the vehicle's current GPS position.
    // The previously previewed alternatives start at the trip origin and
    // must never be applied directly halfway through a journey.
    final previousRoute = _routePoints;
    await _computeRoute(silent: true, preferredOptionIndex: i);
    if (!mounted) return;
    if (identical(previousRoute, _routePoints) || _steps.isEmpty) {
      _msg('تعذّر تحديث المسار البديل من موقعك الحالي. بقي المسار السابق فعالاً.');
      return;
    }

    final here = _myLocation;
    if (here != null) {
      final camera = _controller.camera;
      _controller.moveAndRotate(here, camera.zoom, camera.rotation);
    }
    _offRouteCount = 0;
    _speak(_steps.isEmpty
        ? 'تم تحديث المسار'
        : 'تم تحديث المسار. ${_steps[_nextStep].instruction}');
  }
  bool _hasNearbyCrowdObservation(RouteOption option) {
    if (option.points.length < 2 || _liveTraffic.isEmpty) return false;
    const distance = Distance();
    final now = DateTime.now().toUtc();

    for (final observation in _liveTraffic) {
      final age = now.difference(observation.lastSeenAt.toUtc());
      if (observation.contributingVehicles < 3 ||
          age.isNegative ||
          age > const Duration(seconds: 120)) {
        continue;
      }

      final trafficPoint = LatLng(observation.centerLat, observation.centerLon);
      var nearestIndex = -1;
      var nearestMeters = double.infinity;
      for (var i = 0; i < option.points.length; i++) {
        final meters = distance.as(
          LengthUnit.Meter,
          option.points[i],
          trafficPoint,
        );
        if (meters < nearestMeters) {
          nearestMeters = meters;
          nearestIndex = i;
        }
      }
      // A nearby observation is advisory only; never treat it as proof that
      // the exact road lane is congested.
      if (nearestIndex < 0 || nearestMeters > 80) continue;

      final fromIndex = nearestIndex > 0 ? nearestIndex - 1 : 0;
      final toIndex = nearestIndex < option.points.length - 1
          ? nearestIndex + 1
          : option.points.length - 1;
      final from = option.points[fromIndex];
      final to = option.points[toIndex];
      final lat1 = from.latitude * math.pi / 180;
      final lat2 = to.latitude * math.pi / 180;
      final deltaLon = (to.longitude - from.longitude) * math.pi / 180;
      final y = math.sin(deltaLon) * math.cos(lat2);
      final x = math.cos(lat1) * math.sin(lat2) -
          math.sin(lat1) * math.cos(lat2) * math.cos(deltaLon);
      final bearing = (math.atan2(y, x) * 180 / math.pi + 360) % 360;
      final routeDirection = ((bearing + 22.5) / 45).floor() % 8;
      final difference = (routeDirection - observation.directionBin).abs();
      if (math.min(difference, 8 - difference) <= 1) return true;
    }
    return false;
  }

  int _fastestOptionIndex() {
    if (_options.isEmpty) return 0;
    var fastest = 0;
    for (var i = 1; i < _options.length; i++) {
      if (_options[i].duration < _options[fastest].duration) fastest = i;
    }
    return fastest;
  }
  String _optionLabel(int i, int fastest) {
    final o = _options[i];
    final prefix = i == fastest ? 'الأسرع • ' : '';
    final crowdHint = _hasNearbyCrowdObservation(o) ? ' • رصد مرور قريب' : '';
    return '$prefix${_formatDistance(o.distance)} • ${_formatDuration(o.duration)}$crowdHint';
  }

  String _formatDistance(double meters) {
    if (meters < 1000) {
      return '${meters.round()} م';
    }
    return '${(meters / 1000).toStringAsFixed(1)} كم';
  }

  String _formatDuration(double seconds) {
    final minutes = (seconds / 60).round();
    if (minutes < 1) return 'أقل من دقيقة';
    if (minutes < 60) return '$minutes دقيقة';
    final hours = minutes ~/ 60;
    final rest = minutes % 60;
    if (rest == 0) return '$hours ساعة';
    return '$hours ساعة و$rest دقيقة';
  }

  String _spokenDistance(double meters) {
    if (meters >= 1000) {
      return '${(meters / 1000).toStringAsFixed(1)} كيلومتر';
    }
    var rounded = (meters / 10).round() * 10;
    if (rounded < 10) rounded = 10;
    return '$rounded متر';
  }

  int _stageFor(double d) {
    if (d <= 30) return 3;
    if (d <= 150) return 2;
    if (d <= 500) return 1;
    return 0;
  }

  Future<void> _loadTrafficPreference() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      if (mounted) {
        setState(() {
          _trafficSharingEnabled =
              prefs.getBool('dalilik_traffic_sharing') ?? false;
        });
        if (_trafficSharingEnabled && !_navigating) {
          _startSharingPositionStream();
        }
      }
    } catch (_) {}
  }


  Future<void> _loadParkedCar() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final lat = prefs.getDouble(_kParkLat);
      final lon = prefs.getDouble(_kParkLon);
      final savedAt = prefs.getInt(_kParkSavedAt);
      final accuracy = prefs.getDouble(_kParkAccuracy);
      if (lat == null || lon == null || savedAt == null ||
          lat < -90 || lat > 90 || lon < -180 || lon > 180) {
        return;
      }
      if (!mounted) return;
      setState(() {
        _parkedCar = LatLng(lat, lon);
        _parkedCarSavedAt = DateTime.fromMillisecondsSinceEpoch(savedAt);
        _parkedCarAccuracy = accuracy;
      });
    } catch (_) {
      // A damaged parking preference must not prevent map startup.
    }
  }

  Future<bool> _confirmParkingAction(String title, String message) async {
    final result = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: Text(message),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('إلغاء'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('تأكيد'),
          ),
        ],
      ),
    );
    return result == true;
  }

  Future<void> _saveCarLocation() async {
    if (_parkingSaving) return;
    if (_parkedCar != null) {
      final confirmed = await _confirmParkingAction(
        'تحديث مكان السيارة؟',
        'سيُستبدل الموقع المحفوظ حالياً بموقعك الحالي. هل تريد المتابعة؟',
      );
      if (!confirmed) return;
    }
    if (!mounted) return;
    setState(() => _parkingSaving = true);
    try {
      final enabled = await Geolocator.isLocationServiceEnabled();
      if (!enabled) {
        _msg('فعّل GPS أولاً حتى نحفظ مكان السيارة بدقة.');
        return;
      }
      var permission = await Geolocator.checkPermission();
      if (permission == LocationPermission.denied) {
        permission = await Geolocator.requestPermission();
      }
      if (permission == LocationPermission.denied ||
          permission == LocationPermission.deniedForever) {
        _msg('نحتاج إذن الموقع لحفظ مكان السيارة.', settings: true);
        return;
      }
      final position = await Geolocator.getCurrentPosition(
        locationSettings: const LocationSettings(
          accuracy: LocationAccuracy.best,
          timeLimit: Duration(seconds: 20),
        ),
      );
      if (!mounted) return;
      if (position.accuracy > 30) {
        final keep = await _confirmParkingAction(
          'دقة GPS ضعيفة (${position.accuracy.round()} متر)',
          'قد لا يظهر مكان السيارة في موضعه الصحيح. هل تريد حفظ الموقع رغم ضعف الدقة؟',
        );
        if (!keep) return;
      }
      final savedAt = DateTime.now();
      final point = LatLng(position.latitude, position.longitude);
      final prefs = await SharedPreferences.getInstance();
      await prefs.setDouble(_kParkLat, point.latitude);
      await prefs.setDouble(_kParkLon, point.longitude);
      await prefs.setInt(_kParkSavedAt, savedAt.millisecondsSinceEpoch);
      await prefs.setDouble(_kParkAccuracy, position.accuracy);
      if (!mounted) return;
      setState(() {
        _myLocation = point;
        _parkedCar = point;
        _parkedCarSavedAt = savedAt;
        _parkedCarAccuracy = position.accuracy;
        _parkedCarRoutePoints = [];
        _parkedCarRouteDistance = null;
        _parkedCarRouteDuration = null;
      });
      _controller.move(point, 17);
      _msg('تم حفظ مكان سيارتك بدقة تقارب ${position.accuracy.round()} متر.');
    } catch (_) {
      _msg('تعذّر حفظ مكان السيارة. تحقق من GPS وخدمات الموقع.');
    } finally {
      if (mounted) setState(() => _parkingSaving = false);
    }
  }

  Future<void> _returnToCar() async {
    final parked = _parkedCar;
    if (parked == null || _parkingRouteLoading) {
      if (parked == null) _msg('لم تحفظ مكان سيارتك بعد.');
      return;
    }
    final consent = await _confirmParkingAction(
      'حساب طريق العودة',
      'سيُرسل موقعك الحالي وموقع السيارة المحفوظ إلى خدمة توجيه خارجية لحساب المسار. هل توافق على المتابعة؟',
    );
    if (!consent || !mounted) return;
    setState(() => _parkingRouteLoading = true);
    try {
      final enabled = await Geolocator.isLocationServiceEnabled();
      if (!enabled) {
        _msg('فعّل GPS لتحديد موقعك الحالي والعودة إلى السيارة.');
        return;
      }
      var permission = await Geolocator.checkPermission();
      if (permission == LocationPermission.denied) {
        permission = await Geolocator.requestPermission();
      }
      if (permission == LocationPermission.denied ||
          permission == LocationPermission.deniedForever) {
        _msg('نحتاج إذن الموقع لتحديد طريق العودة إلى سيارتك.', settings: true);
        return;
      }
      if (!mounted) return;
      final position = await Geolocator.getCurrentPosition(
        locationSettings: const LocationSettings(
          accuracy: LocationAccuracy.high,
          timeLimit: Duration(seconds: 20),
        ),
      );
      final here = LatLng(position.latitude, position.longitude);
      if (position.accuracy > 50) {
        _msg('دقة موقعك الحالي ضعيفة (${position.accuracy.round()} متر). تحرك إلى مكان مفتوح ثم حاول مجدداً.');
        return;
      }
      final useCar = _navigating ||
          (position.speed.isFinite && position.speed * 3.6 > 8);
      final prefix = useCar ? '/routed-car/route/v1/driving/' : '/routed-foot/route/v1/driving/';
      final coordinates = '${here.longitude},${here.latitude};${parked.longitude},${parked.latitude}';
      final uri = Uri.https(
        'routing.openstreetmap.de',
        '$prefix$coordinates',
        {'overview': 'full', 'geometries': 'geojson', 'steps': 'false'},
      );
      final response = await http.get(
        uri,
        headers: {'User-Agent': 'Dalilik/0.3 (saved-car-location)'},
      ).timeout(const Duration(seconds: 20));
      if (response.statusCode != 200) {
        _msg('خدمة مسار العودة غير متاحة حالياً. حاول بعد قليل.');
        return;
      }
      final data = jsonDecode(utf8.decode(response.bodyBytes));
      if (data is! Map<String, dynamic> || data['code'] != 'Ok') {
        _msg('لم نجد مساراً صالحاً إلى مكان السيارة المحفوظ.');
        return;
      }
      final routes = data['routes'];
      if (routes is! List || routes.isEmpty ||
          routes.first is! Map<String, dynamic>) {
        _msg('لم نجد مساراً صالحاً إلى مكان السيارة المحفوظ.');
        return;
      }
      final route = routes.first as Map<String, dynamic>;
      final geometry = route['geometry'];
      if (geometry is! Map<String, dynamic> ||
          geometry['coordinates'] is! List) {
        _msg('وصل رد غير مكتمل من خدمة الملاحة.');
        return;
      }
      final points = (geometry['coordinates'] as List)
          .whereType<List>()
          .where((p) => p.length >= 2 && p[0] is num && p[1] is num)
          .map((p) => LatLng((p[1] as num).toDouble(), (p[0] as num).toDouble()))
          .toList();
      if (points.length < 2) {
        _msg('مسار العودة غير مكتمل.');
        return;
      }
      if (!mounted) return;
      setState(() {
        _myLocation = here;
        _parkedCarRoutePoints = points;
        _parkedCarRouteDistance = (route['distance'] as num?)?.toDouble();
        _parkedCarRouteDuration = (route['duration'] as num?)?.toDouble();
      });
      _controller.fitCamera(
        CameraFit.bounds(
          bounds: LatLngBounds.fromPoints(points),
          padding: const EdgeInsets.fromLTRB(56, 100, 56, 120),
        ),
      );
      final mode = useCar ? 'بالسيارة' : 'مشياً';
      final distance = _parkedCarRouteDistance;
      final duration = _parkedCarRouteDuration;
      _msg('تم تحديد طريق العودة $mode'
          '${distance == null ? '' : ' • ${_formatDistance(distance)}'}'
          '${duration == null ? '' : ' • ${_formatDuration(duration)}'}');
    } catch (_) {
      _msg('تعذّر حساب طريق العودة. تحقق من الإنترنت وحاول مجدداً.');
    } finally {
      if (mounted) setState(() => _parkingRouteLoading = false);
    }
  }

  Future<void> _deleteParkedCar() async {
    if (_parkedCar == null) return;
    final confirmed = await _confirmParkingAction(
      'حذف مكان السيارة؟',
      'سيُحذف الموقع المحفوظ ومسار العودة من هذا الهاتف.',
    );
    if (!confirmed) return;
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_kParkLat);
    await prefs.remove(_kParkLon);
    await prefs.remove(_kParkSavedAt);
    await prefs.remove(_kParkAccuracy);
    if (!mounted) return;
    setState(() {
      _parkedCar = null;
      _parkedCarSavedAt = null;
      _parkedCarAccuracy = null;
      _parkedCarRoutePoints = [];
      _parkedCarRouteDistance = null;
      _parkedCarRouteDuration = null;
    });
    _msg('تم حذف مكان السيارة المحفوظ.');
  }

  void _showParkedCarDetails() {
    final savedAt = _parkedCarSavedAt;
    final accuracy = _parkedCarAccuracy;
    final timeText = savedAt == null
        ? 'وقت الحفظ غير متوفر'
        : savedAt.toLocal().toString().substring(0, 16);
    showModalBottomSheet<void>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const ListTile(
                contentPadding: EdgeInsets.zero,
                leading: Icon(Icons.directions_car, color: Colors.teal),
                title: Text('مكان سيارتك المحفوظ'),
              ),
              Text('وقت الحفظ: $timeText'),
              Text(accuracy == null
                  ? 'دقة GPS: غير معروفة'
                  : 'دقة GPS عند الحفظ: ${accuracy.round()} متر'),
              const SizedBox(height: 12),
              FilledButton.icon(
                onPressed: () {
                  Navigator.pop(ctx);
                  _returnToCar();
                },
                icon: const Icon(Icons.directions_walk),
                label: const Text('العودة إلى سيارتي'),
              ),
              OutlinedButton.icon(
                onPressed: () {
                  Navigator.pop(ctx);
                  _saveCarLocation();
                },
                icon: const Icon(Icons.refresh),
                label: const Text('تحديث مكان السيارة'),
              ),
              TextButton.icon(
                onPressed: () {
                  Navigator.pop(ctx);
                  _deleteParkedCar();
                },
                icon: const Icon(Icons.delete_outline),
                label: const Text('حذف الموقع المحفوظ'),
              ),
              if (_parkedCarRoutePoints.isNotEmpty)
                TextButton(
                  onPressed: () {
                    Navigator.pop(ctx);
                    setState(() {
                      _parkedCarRoutePoints = [];
                      _parkedCarRouteDistance = null;
                      _parkedCarRouteDuration = null;
                    });
                  },
                  child: const Text('إخفاء مسار العودة'),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _openTrafficSettings() async {
    var enabled = _trafficSharingEnabled;
    final selected = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          title: const Text('مشاركة بيانات حركة المرور'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Text(
                'عند تفعيل المشاركة، يرسل دليلك أثناء الملاحة سرعة الهاتف واتجاهه ومقطع الطريق المطابق. لا نخزّن مسار رحلتك الخام، وتُستخدم مساهمات عدة هواتف لإظهار حالة الطريق.',
              ),
              const SizedBox(height: 12),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                value: enabled,
                onChanged: (value) =>
                    setDialogState(() => enabled = value),
                title: const Text('ساهم في كشف الازدحام'),
                subtitle: const Text('يمكنك إيقاف المشاركة في أي وقت.'),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('إلغاء'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, enabled),
              child: const Text('حفظ'),
            ),
          ],
        ),
      ),
    );
    if (selected == null) return;

    if (selected) {
      final ready = await _trafficService.ensureAnonymousSession();
      if (!ready) {
        _msg(
          'تعذّر تفعيل المشاركة المجهولة حالياً. ستبقى الملاحة متاحة دون إرسال بيانات المرور.',
        );
        return;
      }
    }

    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool('dalilik_traffic_sharing', selected);
    } catch (_) {}
    if (!mounted) return;
    setState(() => _trafficSharingEnabled = selected);
    if (!selected) {
      _lastTrafficSubmission = null;
      await _sharingPositionSub?.cancel();
      _sharingPositionSub = null;
    } else if (!_navigating) {
      _startSharingPositionStream();
    }
    _startTrafficRefresh();
    _msg(selected
        ? 'تم تفعيل المساهمة المجهولة أثناء تصفح الخريطة والملاحة. يمكنك إيقافها من إعدادات المرور.'
        : 'تم إيقاف إرسال بيانات هذا الهاتف. ستبقى مشاهدة بيانات المرور المتاحة مفعّلة.');
  }

  void _startTrafficRefresh() {
    _trafficRefreshTimer?.cancel();
    if (!_appInForeground || !mounted) return;
    // تعرض الخريطة بيانات المرور في التصفح العادي ومعاينة المسار والملاحة.
    _refreshLiveTraffic();
    _trafficRefreshTimer = Timer.periodic(
      const Duration(seconds: 30),
      (_) => _refreshLiveTraffic(),
    );
  }

  Future<void> _refreshLiveTraffic() async {
    if (!mounted || !_appInForeground || _trafficFetchInFlight) return;
    _trafficFetchInFlight = true;
    try {
      final bounds = _controller.camera.visibleBounds;
      final traffic = await _trafficService.fetchLiveTraffic(
        south: bounds.south,
        west: bounds.west,
        north: bounds.north,
        east: bounds.east,
      );
      final now = DateTime.now().toUtc();
      final fresh = traffic.where((item) {
        final age = now.difference(item.lastSeenAt.toUtc());
        return item.contributingVehicles >= 3 &&
            item.centerLat >= -90 && item.centerLat <= 90 &&
            item.centerLon >= -180 && item.centerLon <= 180 &&
            item.averageSpeedKmh >= 0 && item.averageSpeedKmh <= 180 &&
            !age.isNegative && age <= const Duration(seconds: 120);
      }).toList();
      if (mounted) setState(() => _liveTraffic = fresh);
    } catch (_) {
      // أخفِ العلامات التي انتهت صلاحيتها حتى عند تعذر الاتصال.
      if (mounted) {
        final now = DateTime.now().toUtc();
        setState(() => _liveTraffic = _liveTraffic.where((item) {
          final age = now.difference(item.lastSeenAt.toUtc());
          return !age.isNegative && age <= const Duration(seconds: 120);
        }).toList());
      }
    } finally {
      _trafficFetchInFlight = false;
    }
  }

  Future<void> _startSharingPositionStream() async {
    if (!_trafficSharingEnabled ||
        _navigating ||
        _sharingPositionSub != null ||
        _sharingStreamStarting ||
        !_appInForeground ||
        !mounted) {
      return;
    }

    // Multiple lifecycle/preference callbacks can arrive while permissions or
    // anonymous-session setup are awaiting. Only allow one startup at a time.
    _sharingStreamStarting = true;
    try {
      if (!await Geolocator.isLocationServiceEnabled()) {
        if (mounted && _appInForeground && _trafficSharingEnabled) {
          _msg('مشاركة المرور مفعّلة، لكن GPS مغلق. فعّله لبدء المساهمة.');
        }
        return;
      }

      var permission = await Geolocator.checkPermission();
      if (permission == LocationPermission.denied) {
        permission = await Geolocator.requestPermission();
      }
      if (permission == LocationPermission.denied ||
          permission == LocationPermission.deniedForever) {
        if (mounted && _appInForeground && _trafficSharingEnabled) {
          _msg('اسمح بالوصول إلى الموقع أثناء استخدام التطبيق للمساهمة في بيانات المرور.');
        }
        return;
      }

      if (!mounted ||
          !_appInForeground ||
          !_trafficSharingEnabled ||
          _navigating) {
        return;
      }

      final ready = await _trafficService.ensureAnonymousSession();
      if (!ready ||
          !mounted ||
          !_appInForeground ||
          !_trafficSharingEnabled ||
          _navigating) {
        return;
      }

      // The position stream itself supplies the first fix. Avoid starting a
      // second one-shot location request while this stream is being created.
      _sharingPositionSub = Geolocator.getPositionStream(
        locationSettings: const LocationSettings(
          accuracy: LocationAccuracy.high,
          distanceFilter: 0,
        ),
      ).listen((position) {
        if (!mounted || !_trafficSharingEnabled || _navigating) return;
        final heading = position.heading;
        if (position.speed >= 1.5 &&
            heading.isFinite &&
            heading >= 0 &&
            heading <= 360) {
          if (!_hasHeading) {
            _heading = heading;
            _hasHeading = true;
          } else {
            final diff = ((heading - _heading + 540) % 360) - 180;
            _heading = (_heading + diff * 0.4 + 360) % 360;
          }
        }
        if (position.accuracy <= 25) _submitTrafficPosition(position);
      }, onError: (_) {
        final subscription = _sharingPositionSub;
        _sharingPositionSub = null;
        subscription?.cancel();
        if (mounted && _trafficSharingEnabled) {
          _msg('توقفت قراءة GPS؛ ما زالت مشاهدة المرور متاحة.');
        }
      });
    } finally {
      _sharingStreamStarting = false;
    }
  }

  Future<void> _submitTrafficPosition(Position position) async {
    if (!_trafficSharingEnabled ||
        _trafficSubmitting ||
        position.accuracy > 25) {
      return;
    }
    final now = DateTime.now();
    final last = _lastTrafficSubmission;
    if (last != null && now.difference(last).inSeconds < 20) return;

    final heading = position.speed >= 1.0 &&
            position.heading.isFinite &&
            position.heading >= 0 &&
            position.heading <= 360
        ? position.heading
        : (_hasHeading ? _heading : -1);
    if (heading < 0) return;

    _lastTrafficSubmission = now;
    _trafficSubmitting = true;
    try {
      await _trafficService.submitPosition(position, heading.toDouble());
    } catch (_) {
      // A failed contribution must never interrupt navigation.
    } finally {
      _trafficSubmitting = false;
    }
  }

  Color _trafficColor(String flow) {
    switch (flow) {
      case 'stopped':
        return const Color(0xFF8E0000);
      case 'very_slow':
        return const Color(0xFFE53935);
      case 'slow':
        return const Color(0xFFFFA000);
      default:
        return const Color(0xFF2E7D32);
    }
  }

  Future<void> _initTts() async {
    if (_ttsReady) return;
    try {
      final available = await _tts.isLanguageAvailable('ar');
      if (available == true || available == 1) {
        await _tts.setLanguage('ar');
        await _tts.setSpeechRate(0.45);
        await _tts.setVolume(1.0);
        await _tts.setPitch(1.0);
        await _applySavedVoice();
        _ttsReady = true;
      } else {
        _msg('الصوت العربي غير متوفر في هاتفك. فعّل بيانات اللغة العربية في إعدادات تحويل النص إلى كلام.');
      }
    } catch (_) {
      _msg('تعذّر تشغيل النطق الصوتي على هذا الهاتف.');
    }
  }

  Future<void> _speak(String text) async {
    if (!_voiceOn || !_ttsReady) return;
    try {
      await _tts.stop();
      await _tts.speak(text);
    } catch (_) {}
  }

  void _announceStart() {
    if (!_voiceOn || _steps.isEmpty) return;
    if (_myLocation == null) {
      _speak('بدأت الملاحة');
      return;
    }
    final step = _steps[_nextStep];
    _spokenStep = _nextStep;
    _spokenStage = _stageFor(_distToNext);
    if (step.type == 'arrive') {
      _speak('بدأت الملاحة. ${step.instruction}');
      return;
    }
    _speak(
      'بدأت الملاحة. بعد ${_spokenDistance(_distToNext)} ${step.instruction}',
    );
  }

  void _maybeSpeak() {
    if (!_voiceOn || !_navigating || _steps.isEmpty) return;
    if (_nextStep != _spokenStep) {
      _spokenStep = _nextStep;
      _spokenStage = 0;
    }
    final step = _steps[_nextStep];
    final stage = _stageFor(_distToNext);
    if (stage > _spokenStage) {
      _spokenStage = stage;
      if (stage == 3 || step.type == 'arrive') {
        _speak(step.instruction);
      } else {
        _speak('بعد ${_spokenDistance(_distToNext)} ${step.instruction}');
      }
    }
  }

  Future<void> _applySavedVoice() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final name = prefs.getString('dalilik_voice_name');
      final locale = prefs.getString('dalilik_voice_locale');
      final rate = prefs.getDouble('dalilik_voice_rate');
      if (name != null && locale != null) {
        await _tts.setVoice({'name': name, 'locale': locale});
      }
      if (rate != null) await _tts.setSpeechRate(rate);
    } catch (_) {}
  }

  Future<void> _openVoiceSettings() async {
    await _initTts();
    final voices = <Map<String, String>>[];
    try {
      final raw = await _tts.getVoices;
      if (raw is List) {
        for (final v in raw) {
          if (v is! Map) continue;
          final name = (v['name'] ?? '').toString();
          final locale = (v['locale'] ?? '').toString();
          if (name.isEmpty) continue;
          final isArabic = locale.toLowerCase().startsWith('ar') ||
              name.toLowerCase().startsWith('ar');
          if (!isArabic) continue;
          voices.add({'name': name, 'locale': locale});
        }
      }
    } catch (_) {}
    voices.sort((a, b) => a['name']!.compareTo(b['name']!));
    final prefs = await SharedPreferences.getInstance();
    String? selectedName = prefs.getString('dalilik_voice_name');
    var rate = prefs.getDouble('dalilik_voice_rate') ?? 0.45;
    if (!mounted) return;
    const labels = ['بطيء', 'عادي', 'سريع'];
    const rates = [0.35, 0.45, 0.55];
    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) => AlertDialog(
          title: const Text('إعدادات الصوت'),
          content: SizedBox(
            width: double.maxFinite,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('سرعة النطق'),
                const SizedBox(height: 6),
                Wrap(
                  spacing: 8,
                  children: [
                    for (var i = 0; i < 3; i++)
                      ChoiceChip(
                        label: Text(labels[i]),
                        selected: (rate - rates[i]).abs() < 0.01,
                        onSelected: (_) async {
                          setLocal(() => rate = rates[i]);
                          try {
                            await _tts.setSpeechRate(rates[i]);
                            await prefs.setDouble(
                                'dalilik_voice_rate', rates[i]);
                          } catch (_) {}
                        },
                      ),
                  ],
                ),
                const SizedBox(height: 12),
                const Text('الصوت (اضغط على صوت لتجربته واعتماده)'),
                const SizedBox(height: 6),
                if (voices.isEmpty)
                  const Text(
                    'لا توجد أصوات عربية ظاهرة. ثبّت بيانات الصوت العربي من إعدادات الهاتف (تحويل النص إلى كلام).',
                  )
                else
                  SizedBox(
                    height: 240,
                    child: ListView(
                      children: [
                        for (final v in voices)
                          ListTile(
                            dense: true,
                            title: Text(
                              v['name']!,
                              style: const TextStyle(fontSize: 13),
                            ),
                            subtitle: Text(v['locale']!),
                            trailing: selectedName == v['name']
                                ? const Icon(Icons.check)
                                : null,
                            onTap: () async {
                              setLocal(() => selectedName = v['name']);
                              try {
                                await _tts.setVoice({
                                  'name': v['name']!,
                                  'locale': v['locale']!,
                                });
                                await prefs.setString(
                                    'dalilik_voice_name', v['name']!);
                                await prefs.setString(
                                    'dalilik_voice_locale', v['locale']!);
                                await _tts.stop();
                                await _tts.speak(
                                    'بعد مئتي متر، انعطف يمينا إلى شارع الجمهورية');
                              } catch (_) {}
                            },
                          ),
                      ],
                    ),
                  ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () async {
                try {
                  await _tts.stop();
                  await _tts.speak(
                      'بعد خمسمئة متر، ادخل الدوار واخرج من المخرج الثاني');
                } catch (_) {}
              },
              child: const Text('تجربة'),
            ),
            TextButton(
              onPressed: () {
                _tts.stop();
                Navigator.pop(ctx);
              },
              child: const Text('تم'),
            ),
          ],
        ),
      ),
    );
  }

  void _toggleVoice() {
    setState(() => _voiceOn = !_voiceOn);
    if (!_voiceOn) {
      _tts.stop();
    }
  }

  void _updateProgress(LatLng here) {
    if (_steps.isEmpty) return;
    const distance = Distance();
    var d = distance.as(LengthUnit.Meter, here, _steps[_nextStep].point);
    while (_nextStep < _steps.length - 1 && d < 25) {
      _nextStep++;
      d = distance.as(LengthUnit.Meter, here, _steps[_nextStep].point);
    }
    _distToNext = d;
  }

  double _routeDistanceSq(LatLng p) {
    if (_routePoints.length < 2) return 0;
    const dist = Distance();
    final mLat = dist.as(
          LengthUnit.Meter,
          p,
          LatLng(p.latitude + 0.001, p.longitude),
        ) /
        0.001;
    final mLon = dist.as(
          LengthUnit.Meter,
          p,
          LatLng(p.latitude, p.longitude + 0.001),
        ) /
        0.001;
    var best = double.infinity;
    for (var i = 0; i < _routePoints.length - 1; i++) {
      final a = _routePoints[i];
      final b = _routePoints[i + 1];
      final ax = (a.longitude - p.longitude) * mLon;
      final ay = (a.latitude - p.latitude) * mLat;
      final bx = (b.longitude - p.longitude) * mLon;
      final by = (b.latitude - p.latitude) * mLat;
      final dx = bx - ax;
      final dy = by - ay;
      final len2 = dx * dx + dy * dy;
      final t = (len2 == 0 ? 0.0 : -(ax * dx + ay * dy) / len2)
          .clamp(0.0, 1.0)
          .toDouble();
      final cx = ax + t * dx;
      final cy = ay + t * dy;
      final d2 = cx * cx + cy * cy;
      if (d2 < best) best = d2;
    }
    return best;
  }

  void _checkOffRoute(LatLng here, double accuracy) {
    if (!_navigating || _rerouting || _routing) return;
    if (_routePoints.length < 2 || accuracy > 40) return;
    if (_routeDistanceSq(here) > 40 * 40) {
      _offRouteCount++;
    } else {
      _offRouteCount = 0;
      return;
    }
    if (_offRouteCount < 3) return;
    final last = _lastReroute;
    if (last != null && DateTime.now().difference(last).inSeconds < 10) {
      return;
    }
    _reroute();
  }

  Future<void> _reroute({bool announce = true, String? prefix}) async {
    _rerouting = true;
    _lastReroute = DateTime.now();
    _offRouteCount = 0;
    if (announce) _speak('جارٍ إعادة حساب المسار');
    final before = _routePoints;
    await _computeRoute(silent: true);
    _rerouting = false;
    if (!mounted || !_navigating) return;
    if (identical(before, _routePoints) || _steps.isEmpty) return;
    setState(() {
      _nextStep = _steps.length > 1 ? 1 : 0;
      _spokenStep = _nextStep;
      final here = _myLocation;
      if (here != null) _updateProgress(here);
      _spokenStage = _stageFor(_distToNext);
    });
    final step = _steps[_nextStep];
    final lead = prefix == null ? '' : '$prefix. ';
    if (step.type == 'arrive') {
      _speak('$lead${step.instruction}');
    } else {
      _speak('$lead' 'بعد ${_spokenDistance(_distToNext)} ${step.instruction}');
    }
  }

  Future<void> _checkStopReached(LatLng here) async {
    if (!_navigating || _stops.isEmpty || _rerouting || _routing) return;
    const dist = Distance();
    final stop = _stops.first;
    if (dist.as(LengthUnit.Meter, here, stop.point) > 100) return;
    setState(() => _stops = _stops.sublist(1));
    _saveState();
    final lead = _stops.isEmpty
        ? 'وصلت إلى المحطة. نكمل إلى وجهتك'
        : 'وصلت إلى المحطة. نكمل إلى المحطة التالية';
    await _reroute(announce: false, prefix: lead);
  }

  Future<void> _addStop(PlaceResult place) async {
    if (!mounted) return;
    setState(() {
      _stops = [place, ..._stops];
      _stopPanelOpen = false;
    });
    _saveState();
    _msg('أُضيفت المحطة: ${place.name}');
    if (_navigating) {
      await _reroute(announce: false);
    } else {
      await _computeRoute();
    }
  }

  Future<void> _cancelStop() async {
    if (_stops.isEmpty) return;
    setState(() => _stops = _stops.sublist(1));
    _saveState();
    if (_navigating) {
      await _reroute(announce: false);
    } else {
      await _computeRoute(silent: true);
    }
  }

  ReportType? _reportType(String key) {
    for (final t in kReportTypes) {
      if (t.key == key) return t;
    }
    return null;
  }

  bool _reportActive(RoadReport r) {
    final t = _reportType(r.type);
    if (t == null) return false;
    if (t.ttlMinutes == 0) return true;
    final age = DateTime.now().millisecondsSinceEpoch - r.createdMs;
    return age < t.ttlMinutes * 60000;
  }

  Future<void> _loadReports() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString('dalilik_reports');
      if (raw == null) return;
      final list = <RoadReport>[];
      for (final e in jsonDecode(raw) as List<dynamic>) {
        final r = RoadReport.fromJson(e as Map<String, dynamic>);
        if (r != null && _reportActive(r)) list.add(r);
      }
      if (mounted) setState(() => _reports = list);
    } catch (_) {}
  }

  Future<void> _saveReports() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        'dalilik_reports',
        jsonEncode(_reports.map((r) => r.toJson()).toList()),
      );
    } catch (_) {}
  }

  void _addReport(String type) {
    final here = _myLocation;
    if (here == null) {
      _msg('لم يتحدد موقعك بعد.');
      return;
    }
    final now = DateTime.now().millisecondsSinceEpoch;
    final r = RoadReport(id: '$now', type: type, point: here, createdMs: now);
    setState(() => _reports = [..._reports, r]);
    _saveReports();
    _msg('تم حفظ البلاغ في موقعك (يظهر على هاتفك فقط).');
  }

  void _removeReport(RoadReport r) {
    setState(() => _reports = _reports.where((x) => x.id != r.id).toList());
    _warnedReports.remove(r.id);
    _saveReports();
  }

  void _openReportSheet() {
    if (_myLocation == null) {
      _msg('لم يتحدد موقعك بعد.');
      return;
    }
    showModalBottomSheet<void>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                'إبلاغ عن الطريق في موقعك الحالي',
                style: Theme.of(ctx).textTheme.titleSmall,
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final t in kReportTypes)
                    ActionChip(
                      avatar: Icon(t.icon, size: 18, color: t.color),
                      label: Text(t.label),
                      onPressed: () {
                        Navigator.pop(ctx);
                        _addReport(t.key);
                      },
                    ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  void _showReport(RoadReport r) {
    final t = _reportType(r.type);
    final mins =
        (DateTime.now().millisecondsSinceEpoch - r.createdMs) ~/ 60000;
    final ageText = mins < 1
        ? 'الآن'
        : mins < 60
            ? 'قبل $mins دقيقة'
            : 'قبل ${mins ~/ 60} ساعة';
    showModalBottomSheet<void>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Icon(t?.icon ?? Icons.report, color: t?.color),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      t?.label ?? 'بلاغ',
                      style: Theme.of(ctx).textTheme.titleMedium,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 4),
              Text(t != null && t.ttlMinutes == 0
                  ? 'بلاغ دائم • $ageText'
                  : 'بلاغ مؤقت • $ageText'),
              const SizedBox(height: 12),
              OutlinedButton.icon(
                onPressed: () {
                  Navigator.pop(ctx);
                  _removeReport(r);
                },
                icon: const Icon(Icons.delete_outline),
                label: const Text('حذف البلاغ (لم يعد موجوداً)'),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _reportMarker(RoadReport r) {
    final t = _reportType(r.type);
    return Container(
      decoration: BoxDecoration(
        color: t?.color ?? Colors.grey,
        shape: BoxShape.circle,
        border: Border.all(color: Colors.white, width: 2),
        boxShadow: const [BoxShadow(blurRadius: 3, color: Colors.black38)],
      ),
      child: Icon(t?.icon ?? Icons.report, color: Colors.white, size: 18),
    );
  }

  void _checkReportWarnings(LatLng here) {
    if (_reports.isEmpty) return;
    const dist = Distance();
    for (final r in _reports) {
      if (!_reportActive(r)) continue;
      final d = dist.as(LengthUnit.Meter, here, r.point);
      if (d > 700) {
        _warnedReports.remove(r.id);
        continue;
      }
      if (d > 400 || _warnedReports.contains(r.id)) continue;
      if (_hasHeading) {
        final b = dist.bearing(here, r.point);
        final diff = ((b - _heading + 540) % 360) - 180;
        if (diff.abs() > 60) continue;
      }
      _warnedReports.add(r.id);
      final t = _reportType(r.type);
      final what = t == null ? 'بلاغ' : t.spoken;
      _speak('تنبيه، $what أمامك بعد ${_spokenDistance(d)}');
    }
  }

  void _openStopSheet() {
    if (_routePoints.length < 2) {
      _msg('حدّد وجهة ومساراً أولاً، ثم أضف المحطة.');
      return;
    }
    setState(() => _stopPanelOpen = !_stopPanelOpen);
  }

  Color _stopColor(PlaceResult st) {
    final key = '${st.point.latitude},${st.point.longitude}';
    final idx = _stopColorMap.putIfAbsent(
      key,
      () => _stopSeed++ % kStopColors.length,
    );
    return kStopColors[idx];
  }

  Widget _stopBanner() {
    final st = _stops.first;
    return Material(
      elevation: 3,
      color: _stopColor(st),
      borderRadius: BorderRadius.circular(10),
      child: Padding(
        padding: const EdgeInsetsDirectional.only(start: 8, end: 2),
        child: Row(
          children: [
            const Icon(Icons.flag_circle, size: 18, color: Colors.white),
            const SizedBox(width: 6),
            Expanded(
              child: Text(
                'المحطة التالية: ${st.name}',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(color: Colors.white, fontSize: 12),
              ),
            ),
            IconButton(
              icon: const Icon(Icons.close, size: 18, color: Colors.white),
              visualDensity: VisualDensity.compact,
              padding: EdgeInsets.zero,
              constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
              tooltip: 'إلغاء المحطة',
              onPressed: _cancelStop,
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _locateMe() async {
    if (_locating) return;
    setState(() => _locating = true);
    try {
      final enabled = await Geolocator.isLocationServiceEnabled();
      if (!enabled) {
        _msg('خدمة الموقع (GPS) مغلقة. فعّلها من إعدادات الهاتف ثم حاول مرة أخرى.');
        return;
      }

      var permission = await Geolocator.checkPermission();
      if (permission == LocationPermission.denied) {
        permission = await Geolocator.requestPermission();
      }
      if (permission == LocationPermission.denied) {
        _msg('لم يتم السماح بالوصول إلى الموقع، لذلك لا يمكن تحديد موقعك.');
        return;
      }
      if (permission == LocationPermission.deniedForever) {
        _msg(
          'تم رفض إذن الموقع بشكل دائم. فعّله من إعدادات التطبيق.',
          settings: true,
        );
        return;
      }

      final position = await Geolocator.getCurrentPosition(
        locationSettings: LocationSettings(
          accuracy: LocationAccuracy.high,
          timeLimit: const Duration(seconds: 20),
        ),
      );
      final here = LatLng(position.latitude, position.longitude);
      if (!mounted) return;
      setState(() => _myLocation = here);
      // Recenter without changing the user's zoom or map bearing.
      final camera = _controller.camera;
      _controller.moveAndRotate(here, camera.zoom, camera.rotation);
    } catch (_) {
      _msg('تعذّر تحديد موقعك. تأكد من تفعيل GPS وحاول مرة أخرى.');
    } finally {
      if (mounted) setState(() => _locating = false);
    }
  }

  Future<void> _search() async {
    final query = _searchController.text.trim();
    if (query.isEmpty || _searching) return;
    FocusScope.of(context).unfocus();
    setState(() {
      _searching = true;
      _results = [];
    });
    try {
      final params = <String, String>{
        'q': query,
        'format': 'jsonv2',
        'limit': '8',
        'accept-language': 'ar',
      };
      // قرّب النتائج من موقع السائق دون حصر البحث في منطقته فقط.
      final here = _myLocation;
      if (here != null) {
        params['viewbox'] =
            '${here.longitude - 0.35},${here.latitude + 0.35},${here.longitude + 0.35},${here.latitude - 0.35}';
        params['bounded'] = '0';
      }
      final uri = Uri.https(
        'nominatim.openstreetmap.org',
        '/search',
        params,
      );
      final response = await http.get(
        uri,
        headers: {'User-Agent': 'Dalilik/0.1 (Flutter navigation app)'},
      ).timeout(const Duration(seconds: 15));

      if (response.statusCode != 200) {
        _msg('تعذّر البحث الآن (رمز ${response.statusCode}). حاول لاحقاً.');
        return;
      }

      final data = jsonDecode(utf8.decode(response.bodyBytes)) as List<dynamic>;
      final results = data.map((e) {
        return PlaceResult(
          name: e['display_name'] as String,
          point: LatLng(
            double.parse(e['lat'] as String),
            double.parse(e['lon'] as String),
          ),
        );
      }).toList();

      if (!mounted) return;
      setState(() => _results = results);
      if (results.isEmpty) {
        _msg('لا توجد نتائج لهذا البحث.');
      }
    } catch (_) {
      _msg('تعذّر البحث. تأكد من الاتصال بالإنترنت وحاول مرة أخرى.');
    } finally {
      if (mounted) setState(() => _searching = false);
    }
  }

  PoiCategory? _poiCategory(String key) {
    for (final c in kPoiCategories) {
      if (c.key == key) return c;
    }
    return null;
  }

  void _clearPois() {
    setState(() {
      _poiKey = null;
      _pois = [];
    });
  }

  Future<void> _loadPois(String key) async {
    final cat = _poiCategory(key);
    if (cat == null || _poiLoading) return;
    final cam = _controller.camera;
    if (cam.zoom < 14) {
      _msg('قرّب الخريطة أكثر (مستوى 14 فما فوق) لعرض الأماكن.');
      return;
    }
    final b = cam.visibleBounds;
    final box = '${b.south},${b.west},${b.north},${b.east}';
    final parts = cat.filters.map((f) => 'nwr$f($box);').join();
    final query = '[out:json][timeout:18];($parts);out center 80;';
    setState(() {
      _poiKey = key;
      _pois = [];
      _poiLoading = true;
    });
    try {
      final raw = await fetchPlaces(
        cat,
        query,
        b.south,
        b.west,
        b.north,
        b.east,
      );
      final list = raw
          .map((r) => Poi(name: r.name, point: r.point, key: key, tags: r.tags))
          .toList();
      if (!mounted) return;
      setState(() => _pois = list);
      if (list.isEmpty) {
        _msg('لا توجد أماكن من هذا النوع مسجّلة في هذه المنطقة.');
      }
    } on OverpassException catch (e) {
      _msg('تعذّر تحميل الأماكن (${e.reason}). حاول مرة أخرى بعد قليل.');
    } catch (_) {
      _msg('حدث خطأ غير متوقع أثناء تحميل الأماكن.');
    } finally {
      if (mounted) setState(() => _poiLoading = false);
    }
  }

  void _showPoi(Poi p) {
    final cat = _poiCategory(p.key);
    showModalBottomSheet<void>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(cat?.icon ?? Icons.place, color: cat?.color),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      p.name,
                      style: Theme.of(ctx).textTheme.titleMedium,
                    ),
                  ),
                ],
              ),
              if (cat != null)
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Text(cat.label),
                ),
              if (p.key == 'fuel' || p.key == 'charging')
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Text(p.key == 'fuel' ? _fuelDetails(p.tags) : _chargingDetails(p.tags)),
                ),
              const SizedBox(height: 12),
              SizedBox(
                width: double.infinity,
                child: FilledButton.icon(
                  onPressed: _navigating
                      ? null
                      : () {
                          Navigator.pop(ctx);
                          _selectPlace(
                              PlaceResult(name: p.name, point: p.point));
                        },
                  icon: const Icon(Icons.directions),
                  label: const Text('اجعله وجهتي'),
                ),
              ),
              if (_destination != null && _routePoints.length > 1) ...[
                const SizedBox(height: 8),
                SizedBox(
                  width: double.infinity,
                  child: OutlinedButton.icon(
                    onPressed: () {
                      Navigator.pop(ctx);
                      _addStop(PlaceResult(name: p.name, point: p.point));
                    },
                    icon: const Icon(Icons.add_location_alt),
                    label: const Text('أضفه كمحطة على الطريق'),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _poiMarker(Poi p) {
    final c = _poiCategory(p.key);
    return Container(
      decoration: BoxDecoration(
        color: Colors.white,
        shape: BoxShape.circle,
        border: Border.all(color: c?.color ?? Colors.grey, width: 2),
        boxShadow: const [BoxShadow(blurRadius: 3, color: Colors.black38)],
      ),
      child: Icon(c?.icon ?? Icons.place, color: c?.color, size: 22),
    );
  }

  Widget _poiChips() {
    final scheme = Theme.of(context).colorScheme;
    return SizedBox(
      height: 42,
      child: ListView(
        scrollDirection: Axis.horizontal,
        children: [
          if (_poiKey != null)
            Padding(
              padding: const EdgeInsetsDirectional.only(end: 6),
              child: ActionChip(
                avatar: const Icon(Icons.close, size: 18),
                label: const Text('إخفاء'),
                backgroundColor: scheme.surface,
                onPressed: _clearPois,
              ),
            ),
          for (final c in kPoiCategories)
            Padding(
              padding: const EdgeInsetsDirectional.only(end: 6),
              child: ChoiceChip(
                avatar: Icon(c.icon, size: 18, color: c.color),
                label: Text(c.label),
                showCheckmark: false,
                selected: _poiKey == c.key,
                backgroundColor: scheme.surface,
                selectedColor: scheme.primaryContainer,
                onSelected: (_) => _loadPois(c.key),
              ),
            ),
          if (_poiLoading)
            const Padding(
              padding: EdgeInsets.symmetric(horizontal: 8, vertical: 8),
              child: SizedBox(
                width: 24,
                height: 24,
                child: CircularProgressIndicator(strokeWidth: 3),
              ),
            ),
        ],
      ),
    );
  }

  void _selectPlace(PlaceResult place) {
    FocusScope.of(context).unfocus();
    setState(() {
      _destination = place.point;
      _destinationName = place.name;
      _stops = [];
      _results = [];
      _resetRoute();
      _addToHistory(place);
    });
    _controller.move(place.point, 17);
    _saveState();
  }

  void _setDestinationFromMap(LatLng point) {
    if (_navigating) return;
    setState(() {
      _destination = point;
      _destinationName = null;
      _stops = [];
      _results = [];
      _resetRoute();
    });
    FocusScope.of(context).unfocus();
    _saveState();
  }

  void _clearDestination() {
    setState(() {
      _destination = null;
      _destinationName = null;
      _stops = [];
      _stopPanelOpen = false;
      _resetRoute();
    });
    _saveState();
  }

  RouteOption _parseRoute(Map<String, dynamic> route) {
    final geometry = route['geometry'] as Map<String, dynamic>;
    final coordinates = geometry['coordinates'] as List<dynamic>;
    final points = coordinates.map((c) {
      final p = c as List<dynamic>;
      return LatLng((p[1] as num).toDouble(), (p[0] as num).toDouble());
    }).toList();

    final steps = <NavStep>[];
    final limits = <int?>[];
    final congestion = <String>[];
    final legs = (route['legs'] as List<dynamic>?) ?? [];
    for (var li = 0; li < legs.length; li++) {
      final leg = legs[li];
      final ann = (leg as Map<String, dynamic>)['annotation'];
      if (ann is Map<String, dynamic>) {
        final ms = ann['maxspeed'];
        if (ms is List) {
          for (final m in ms) {
            int? v;
            if (m is Map && m['speed'] is num) {
              var sp = (m['speed'] as num).toDouble();
              if (m['unit'] == 'mph') sp *= 1.60934;
              v = sp.round();
            }
            limits.add(v);
          }
        }
        final cg = ann['congestion'];
        if (cg is List) {
          for (final c in cg) {
            congestion.add(c.toString());
          }
        }
      }
      final legSteps = (leg['steps'] as List<dynamic>?) ?? [];
      for (final s in legSteps) {
        final step = s as Map<String, dynamic>;
        final maneuver = step['maneuver'] as Map<String, dynamic>;
        final loc = maneuver['location'] as List<dynamic>;
        final type = (maneuver['type'] as String?) ?? '';
        final modifier = maneuver['modifier'] as String?;
        final name = (step['name'] as String?) ?? '';
        final exit = (maneuver['exit'] as num?)?.toInt();
        steps.add(
          NavStep(
            instruction: (type == 'arrive' && li < legs.length - 1)
                ? 'وصلت إلى المحطة'
                : _arabicInstruction(type, modifier, name, exit),
            type: type,
            modifier: modifier,
            point: LatLng(
              (loc[1] as num).toDouble(),
              (loc[0] as num).toDouble(),
            ),
            distance: (step['distance'] as num).toDouble(),
            duration: (step['duration'] as num).toDouble(),
          ),
        );
      }
    }

    final segs = points.length - 1;
    return RouteOption(
      points: points,
      steps: steps,
      distance: (route['distance'] as num).toDouble(),
      duration: (route['duration'] as num).toDouble(),
      limits: limits.length == segs ? limits : const [],
      congestion: congestion.length == segs ? congestion : const [],
    );
  }

  Future<List<RouteOption>> _requestMapbox(List<LatLng> allPoints) async {
    if (kMapboxToken.isEmpty) return [];
    try {
      final coordPath =
          allPoints.map((pt) => '${pt.longitude},${pt.latitude}').join(';');
      final profile = allPoints.length <= 3 ? 'driving-traffic' : 'driving';
      final uri = Uri.https(
        'api.mapbox.com',
        '/directions/v5/mapbox/$profile/$coordPath',
        {
          'alternatives': _stops.isEmpty ? 'true' : 'false',
          'geometries': 'geojson',
          'overview': 'full',
          'steps': 'true',
          'annotations': 'maxspeed,congestion',
          'language': 'ar',
          'access_token': kMapboxToken,
        },
      );
      final response = await http.get(uri).timeout(const Duration(seconds: 15));
      if (response.statusCode != 200) return [];
      final data =
          jsonDecode(utf8.decode(response.bodyBytes)) as Map<String, dynamic>;
      final routes = data['routes'] as List<dynamic>?;
      if (routes == null || routes.isEmpty) return [];
      return routes
          .map((r) => _parseRoute(r as Map<String, dynamic>))
          .toList();
    } catch (_) {
      return [];
    }
  }

  Future<void> _loadRouteAreas() async {
    final pts = _routePoints;
    if (pts.length < 2) return;
    final token = ++_areasToken;
    setState(() => _routeAreas = []);
    const dist = Distance();
    var total = 0.0;
    for (var i = 1; i < pts.length; i++) {
      total += dist.as(LengthUnit.Meter, pts[i - 1], pts[i]);
    }
    final spacing = total / 6 < 2500 ? 2500.0 : total / 6;
    final samples = <LatLng>[pts.first];
    var acc = 0.0;
    for (var i = 1; i < pts.length && samples.length < 7; i++) {
      acc += dist.as(LengthUnit.Meter, pts[i - 1], pts[i]);
      if (acc >= spacing) {
        samples.add(pts[i]);
        acc = 0;
      }
    }
    if (samples.length < 8 && samples.last != pts.last) samples.add(pts.last);
    final names = <String>[];
    for (var i = 0; i < samples.length; i++) {
      if (i > 0) await Future.delayed(const Duration(milliseconds: 1100));
      if (!mounted || token != _areasToken) return;
      final n = await reverseArea(samples[i]);
      if (!mounted || token != _areasToken) return;
      if (n != null && (names.isEmpty || names.last != n)) {
        names.add(n);
        setState(() => _routeAreas = List<String>.of(names));
      }
    }
  }

  Future<void> _maybeUpdateArea(LatLng here) async {
    if (_areaBusy) return;
    final now = DateTime.now();
    final lastT = _lastAreaTime;
    final lastP = _lastAreaPos;
    if (lastT != null && lastP != null) {
      final moved = const Distance().as(LengthUnit.Meter, lastP, here);
      if (now.difference(lastT).inSeconds < 20 || moved < 400) return;
    }
    _areaBusy = true;
    _lastAreaTime = now;
    _lastAreaPos = here;
    final n = await reverseArea(here);
    _areaBusy = false;
    if (n != null && mounted && _navigating) {
      setState(() => _currentArea = n);
    }
  }

  void _updateSpeedLimit(LatLng here) {
    if (_limits.isEmpty || _routePoints.length < 2) {
      _speedLimit = null;
      return;
    }
    var best = double.infinity;
    var idx = 0;
    for (var i = 0; i < _routePoints.length; i++) {
      final dx = _routePoints[i].latitude - here.latitude;
      final dy = _routePoints[i].longitude - here.longitude;
      final d = dx * dx + dy * dy;
      if (d < best) {
        best = d;
        idx = i;
      }
    }
    final seg = idx < _limits.length ? idx : _limits.length - 1;
    _speedLimit = _limits[seg];
  }

  void _checkSpeedLimitWarning() {
    final speed = _speedKmh;
    final limit = _speedLimit;
    if (speed == null || limit == null || speed <= limit + 5) return;
    final now = DateTime.now();
    final last = _lastSpeedAlertAt;
    if (last != null && now.difference(last).inSeconds < 45) return;
    _lastSpeedAlertAt = now;
    _speak('تنبيه، سرعتك ${speed.round()} كيلومتر في الساعة، والحد المعلن لهذا الطريق ${limit} كيلومتر في الساعة.');
  }

  List<Polyline> _congestionPolylines() {
    final c = _congestion;
    final pts = _routePoints;
    if (c.isEmpty || c.length != pts.length - 1) return <Polyline>[];
    Color? colorFor(String level) {
      switch (level) {
        case 'moderate':
          return const Color(0xFFFFA000);
        case 'heavy':
          return const Color(0xFFE53935);
        case 'severe':
          return const Color(0xFF8E0000);
        default:
          return null;
      }
    }

    final out = <Polyline>[];
    var i = 0;
    while (i < c.length) {
      final col = colorFor(c[i]);
      if (col == null) {
        i++;
        continue;
      }
      var j = i;
      while (j + 1 < c.length && c[j + 1] == c[i]) {
        j++;
      }
      out.add(Polyline(
        points: pts.sublist(i, j + 2),
        strokeWidth: 6,
        color: col,
      ));
      i = j + 1;
    }
    return out;
  }

  Future<void> _computeRoute({bool silent = false, int preferredOptionIndex = 0}) async {
    if (_destination == null || _routing) return;

    if (_myLocation == null) {
      await _locateMe();
    }
    if (!mounted) return;

    final from = _myLocation;
    final to = _destination;
    if (from == null || to == null) {
      _msg('نحتاج موقعك الحالي لحساب المسار. فعّل GPS واسمح بالإذن ثم حاول مرة أخرى.');
      return;
    }

    setState(() => _routing = true);
    try {
      final allPoints = <LatLng>[from, ..._stops.map((st) => st.point), to];
      final coordPath =
          allPoints.map((pt) => '${pt.longitude},${pt.latitude}').join(';');
      var options = await _requestMapbox(allPoints);
      if (options.isEmpty) {
      if (kMapboxToken.isNotEmpty && !_navigating) {
        _msg('تعذّر Mapbox حالياً، حُسب المسار بالطريقة العادية (بدون حركة المرور).');
      }
      final uri = Uri.https(
        'router.project-osrm.org',
        '/route/v1/driving/$coordPath',
        {
          'overview': 'full',
          'geometries': 'geojson',
          'steps': 'true',
          'alternatives': _stops.isEmpty ? '3' : 'false',
        },
      );
      final response = await http.get(
        uri,
        headers: {'User-Agent': 'Dalilik/0.1 (Flutter navigation app)'},
      ).timeout(const Duration(seconds: 20));

      if (response.statusCode != 200) {
        _msg('تعذّر حساب المسار الآن (رمز ${response.statusCode}). حاول لاحقاً.');
        return;
      }

      final data = jsonDecode(response.body) as Map<String, dynamic>;
      final routes = data['routes'] as List<dynamic>?;
      if (data['code'] != 'Ok' || routes == null || routes.isEmpty) {
        _msg('لم يتم العثور على مسار بري بين موقعك وهذه الوجهة.');
        return;
      }

      options = <RouteOption>[];
      for (final r in routes) {
        options.add(_parseRoute(r as Map<String, dynamic>));
      }
      }

      if (!mounted) return;

      // Present alternatives in a predictable order: shortest estimated
      // duration first, then shortest distance when durations are equal.
      // Keep the complete RouteOption objects intact so geometry, steps,
      // speed limits, and congestion metadata stay paired.
      options.sort((a, b) {
        final byDuration = a.duration.compareTo(b.duration);
        if (byDuration != 0) return byDuration;
        return a.distance.compareTo(b.distance);
      });

      final selectedIndex =
          preferredOptionIndex.clamp(0, options.length - 1).toInt();
      setState(() {
        _options = options;
        _selected = selectedIndex;
        _applyOption(options[selectedIndex]);
        if (_navigating) {
          _nextStep = _steps.length > 1 ? 1 : 0;
          final here = _myLocation;
          if (here != null) _updateProgress(here);
          _spokenStep = _nextStep;
          _spokenStage = _stageFor(_distToNext);
          _offRouteCount = 0;
        }
      });
      if (!_navigating) _loadRouteAreas();

      if (!silent && _routePoints.length > 1) {
        _controller.fitCamera(
          CameraFit.bounds(
            bounds: LatLngBounds.fromPoints(_routePoints),
            padding: const EdgeInsets.fromLTRB(40, 200, 40, 120),
          ),
        );
        // حدّث بيانات المرور طوال فترة معاينة المسار أيضاً.
        _startTrafficRefresh();
      }
    } catch (_) {
      _msg('تعذّر حساب المسار. تأكد من الاتصال بالإنترنت وحاول مرة أخرى.');
    } finally {
      if (mounted) setState(() => _routing = false);
    }
  }

  Future<void> _startNavigation() async {
    if (_routePoints.length < 2 || _navigating) return;

    final enabled = await Geolocator.isLocationServiceEnabled();
    if (!enabled) {
      _msg('خدمة الموقع (GPS) مغلقة. فعّلها من إعدادات الهاتف ثم حاول مرة أخرى.');
      return;
    }
    var permission = await Geolocator.checkPermission();
    if (permission == LocationPermission.denied) {
      permission = await Geolocator.requestPermission();
    }
    if (permission == LocationPermission.denied ||
        permission == LocationPermission.deniedForever) {
      _msg('نحتاج إذن الموقع لبدء الملاحة.', settings: true);
      return;
    }
    if (!mounted) return;

    setState(() {
      _navigating = true;
      _results = [];
      _speedKmh = null;
      _nextStep = _steps.length > 1 ? 1 : 0;
      _distToNext = 0;
      _spokenStep = -1;
      _spokenStage = 0;
      _offRouteCount = 0;
      _heading = 0;
      _hasHeading = false;
      _currentArea = null;
      _lastAreaTime = null;
      final here = _myLocation;
      if (here != null) {
        _updateProgress(here);
      }
    });
    FocusScope.of(context).unfocus();
    _saveState();

    if (_myLocation != null) {
      _controller.move(_myLocation!, 17);
    }
    await _sharingPositionSub?.cancel();
    _sharingPositionSub = null;

    // عرض بيانات المرور المتاحة لكل السائقين؛ إرسال بيانات هذا الهاتف
    // يبقى اختيارياً ولا يتطلبه مجرد مشاهدة الازدحام.
    _startTrafficRefresh();
    if (_trafficSharingEnabled) {
      final ready = await _trafficService.ensureAnonymousSession();
      if (!ready) {
        _msg('تعذّر تفعيل المساهمة من هذا الهاتف. ستستمر الملاحة ومشاهدة بيانات المرور المتاحة.');
      }
    }

    await _initTts();
    if (!mounted || !_navigating) return;
    _announceStart();

    await _positionSub?.cancel();
    _positionSub = Geolocator.getPositionStream(
      locationSettings: LocationSettings(
        accuracy: LocationAccuracy.bestForNavigation,
        distanceFilter: _trafficSharingEnabled ? 0 : 5,
      ),
    ).listen(
      (position) {
        if (!mounted) return;
        final here = LatLng(position.latitude, position.longitude);
        final speed = position.speed;
        setState(() {
          _myLocation = here;
          _speedKmh = speed >= 0 ? speed * 3.6 : null;
          _updateProgress(here);
        });
        _maybeSpeak();
        _checkOffRoute(here, position.accuracy);
        _checkStopReached(here);
        _updateSpeedLimit(here);
        _checkSpeedLimitWarning();
        _checkReportWarnings(here);
        _maybeUpdateArea(here);
        final h = position.heading;
        if (speed >= 1.5 && !h.isNaN && h >= 0 && h <= 360) {
          if (!_hasHeading) {
            _heading = h;
            _hasHeading = true;
          } else {
            final diff = ((h - _heading + 540) % 360) - 180;
            _heading = (_heading + diff * 0.4 + 360) % 360;
          }
        }
        if (_trafficSharingEnabled) {
          _submitTrafficPosition(position);
        }
        final zoom = _controller.camera.zoom;
        final z = zoom < 16 ? 17.0 : zoom;
        final scale = 1 << z.round();
        final shift = 60 * 360 * 0.85 / (256 * scale);
        if (_hasHeading) {
          final target = const Distance().offset(here, shift * 111320, _heading);
          _controller.moveAndRotate(target, z, -_heading);
        } else {
          _controller.move(LatLng(here.latitude + shift, here.longitude), z);
        }
      },
      onError: (_) {
        _msg('تعذّرت متابعة موقعك. تأكد من تفعيل GPS.');
        _stopNavigation();
      },
    );
  }

  void _stopNavigation() {
    _positionSub?.cancel();
    _positionSub = null;
    _trafficRefreshTimer?.cancel();
    _tts.stop();
    if (!mounted) return;
    setState(() {
      _navigating = false;
      _speedKmh = null;
      _spokenStep = -1;
      _spokenStage = 0;
      _offRouteCount = 0;
      _heading = 0;
      _hasHeading = false;
    });
    _controller.rotate(0);
    _saveState();
    // أبقِ بيانات المرور محدثة أثناء التصفح، واستأنف المساهمة إن كانت مفعّلة.
    _startTrafficRefresh();
    if (_trafficSharingEnabled) _startSharingPositionStream();
  }

  bool get _showHistory =>
      _searchFocus.hasFocus &&
      _searchController.text.isEmpty &&
      _history.isNotEmpty;

  Widget _searchBar() {
    final scheme = Theme.of(context).colorScheme;
    return Material(
      elevation: 4,
      color: scheme.surface,
      borderRadius: BorderRadius.circular(12),
      child: TextField(
        controller: _searchController,
        focusNode: _searchFocus,
        textInputAction: TextInputAction.search,
        onChanged: (_) => setState(() {}),
        onSubmitted: (_) => _search(),
        decoration: InputDecoration(
          hintText: 'ابحث عن مدينة أو شارع أو مكان',
          border: InputBorder.none,
          contentPadding:
              const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
          suffixIcon: _searching
              ? const Padding(
                  padding: EdgeInsets.all(12),
                  child: SizedBox(
                    width: 20,
                    height: 20,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                )
              : IconButton(
                  icon: const Icon(Icons.search),
                  onPressed: _search,
                ),
        ),
      ),
    );
  }

  Widget _historyList() {
    final scheme = Theme.of(context).colorScheme;
    return Material(
      elevation: 4,
      color: scheme.surface,
      borderRadius: BorderRadius.circular(12),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxHeight: 280),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 8, 0),
              child: Row(
                children: [
                  const Expanded(
                    child: Text(
                      'آخر عمليات البحث',
                      style: TextStyle(fontWeight: FontWeight.bold),
                    ),
                  ),
                  TextButton(
                    onPressed: _clearHistory,
                    child: const Text('مسح'),
                  ),
                ],
              ),
            ),
            const Divider(height: 1),
            Flexible(
              child: ListView.separated(
                shrinkWrap: true,
                padding: EdgeInsets.zero,
                itemCount: _history.length,
                separatorBuilder: (_, __) => const Divider(height: 1),
                itemBuilder: (context, index) {
                  final place = _history[index];
                  return ListTile(
                    leading: const Icon(Icons.history),
                    title: Text(
                      place.name,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                    onTap: () => _selectPlace(place),
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _resultsList() {
    final scheme = Theme.of(context).colorScheme;
    return Material(
      elevation: 4,
      color: scheme.surface,
      borderRadius: BorderRadius.circular(12),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxHeight: 280),
        child: ListView.separated(
          shrinkWrap: true,
          padding: EdgeInsets.zero,
          itemCount: _results.length,
          separatorBuilder: (_, __) => const Divider(height: 1),
          itemBuilder: (context, index) {
            final place = _results[index];
            return ListTile(
              leading: const Icon(Icons.place_outlined),
              title: Text(
                place.name,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
              onTap: () => _selectPlace(place),
            );
          },
        ),
      ),
    );
  }

  Widget _destinationCard() {
    final scheme = Theme.of(context).colorScheme;
    final hasRoute = _distanceMeters != null && _durationSeconds != null;
    final areasText = _routeAreas.join(' ← ');
    var fastest = 0;
    for (var i = 1; i < _options.length; i++) {
      if (_options[i].duration < _options[fastest].duration) fastest = i;
    }
    return Material(
      elevation: 4,
      color: scheme.surface,
      borderRadius: BorderRadius.circular(12),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          ListTile(
            leading: const Icon(Icons.flag, color: Colors.red),
            title: Text(
              _destinationName ?? 'وجهة محددة على الخريطة',
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
            trailing: IconButton(
              icon: const Icon(Icons.close),
              onPressed: _clearDestination,
            ),
          ),
          if (hasRoute)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
              child: Row(
                children: [
                  const Icon(Icons.route, size: 20),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      '${_formatDistance(_distanceMeters!)}  •  ${_formatDuration(_durationSeconds!)}',
                      style: Theme.of(context).textTheme.titleMedium,
                    ),
                  ),
                ],
              ),
            ),
          if (_routeAreas.isNotEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
              child: Row(
                children: [
                  const Icon(Icons.place_outlined, size: 18),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'عبر: $areasText',
                      style: Theme.of(context).textTheme.bodySmall,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ],
              ),
            ),
          if (_options.length > 1)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
              child: Align(
                alignment: AlignmentDirectional.centerStart,
                child: Wrap(
                  spacing: 8,
                  runSpacing: 4,
                  children: [
                    for (var i = 0; i < _options.length; i++)
                      ChoiceChip(
                        label: Text(_optionLabel(i, fastest)),
                        selected: i == _selected,
                        onSelected: (_) => _selectOption(i),
                      ),
                  ],
                ),
              ),
            ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
            child: SizedBox(
              width: double.infinity,
              child: FilledButton.tonalIcon(
                onPressed: _routing ? null : () => _computeRoute(),
                icon: _routing
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.directions),
                label: Text(hasRoute ? 'إعادة حساب المسار' : 'احسب المسار'),
              ),
            ),
          ),
          if (hasRoute)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
              child: SizedBox(
                width: double.infinity,
                child: FilledButton.icon(
                  onPressed: _startNavigation,
                  icon: const Icon(Icons.navigation),
                  label: const Text('ابدأ الملاحة'),
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _navigationCard() {
    final scheme = Theme.of(context).colorScheme;
    final speed = _speedKmh;
    final step = _steps.isNotEmpty ? _steps[_nextStep] : null;

    var remainingMeters = 0.0;
    var remainingSeconds = 0.0;
    for (var i = _nextStep; i < _steps.length; i++) {
      final current = _steps[i];
      if (i == _nextStep) {
        // Replace the full current step with its live remaining distance/time.
        remainingMeters += _distToNext;
        final fraction = current.distance <= 0
            ? 0.0
            : (_distToNext / current.distance).clamp(0.0, 1.0).toDouble();
        remainingSeconds += current.duration * fraction;
      } else {
        remainingMeters += current.distance;
        remainingSeconds += current.duration;
      }
    }
    final limit = _speedLimit;
    final over = speed != null && limit != null && speed > limit + 5;
    final speedText =
        (speed == null ? '-- كم/س' : '${speed.round()} كم/س') +
            (limit != null ? ' (الحد $limit)' : '');
    final areaText = _currentArea == null ? '' : '$_currentArea • ';

    return Align(
      alignment: Alignment.topLeft,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 275),
        child: Material(
          elevation: 3,
          color: scheme.surface.withOpacity(0.92),
          borderRadius: BorderRadius.circular(10),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    if (step != null) ...[
                      Icon(
                        _maneuverIcon(step.type, step.modifier),
                        size: 30,
                        color: _maneuverColor(step.type, step.modifier),
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              _formatDistance(_distToNext),
                              style: const TextStyle(
                                fontSize: 19,
                                fontWeight: FontWeight.bold,
                                height: 1.1,
                              ),
                            ),
                            Text(
                              step.instruction,
                              style: const TextStyle(fontSize: 15, height: 1.1),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ],
                        ),
                      ),
                    ] else
                      const Expanded(
                        child: Text(
                          'الملاحة جارية',
                          style: TextStyle(fontSize: 16),
                        ),
                      ),
                    IconButton(
                      iconSize: 20,
                      padding: const EdgeInsets.all(4),
                      constraints: const BoxConstraints(),
                      visualDensity: VisualDensity.compact,
                      tooltip: _voiceOn ? 'كتم الصوت' : 'تشغيل الصوت',
                      onPressed: _toggleVoice,
                      icon: Icon(
                        _voiceOn ? Icons.volume_up : Icons.volume_off,
                      ),
                    ),
                    IconButton(
                      iconSize: 20,
                      padding: const EdgeInsets.all(4),
                      constraints: const BoxConstraints(),
                      visualDensity: VisualDensity.compact,
                      tooltip: 'إنهاء الملاحة',
                      onPressed: _stopNavigation,
                      icon: const Icon(Icons.close),
                    ),
                  ],
                ),
                FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: AlignmentDirectional.centerStart,
                  child: Text(
                    '$areaText${_formatDistance(remainingMeters)} • ${_formatDuration(remainingSeconds)} • $speedText',
                    style: TextStyle(
                      fontSize: 14,
                      height: 1.2,
                      color: over ? Colors.red : null,
                      fontWeight: over ? FontWeight.bold : null,
                    ),
                    maxLines: 1,
                  ),
                ),
                if (_options.length > 1)
                  Padding(
                    padding: const EdgeInsets.only(top: 5),
                    child: Wrap(
                      spacing: 5,
                      runSpacing: 4,
                      children: [
                        for (var i = 0; i < _options.length; i++)
                          ChoiceChip(
                            visualDensity: VisualDensity.compact,
                            materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                            label: Text(
                              _optionLabel(i, _fastestOptionIndex()),
                              style: const TextStyle(fontSize: 11),
                            ),
                            selected: i == _selected,
                            onSelected: _routing ? null : (_) => _selectNavigationOption(i),
                          ),
                      ],
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      resizeToAvoidBottomInset: false,
      appBar: AppBar(
        title: const Text('دليلك'),
        centerTitle: true,
        actions: [
          if (_parkedCar != null)
            IconButton(
              icon: const Icon(Icons.directions_car),
              tooltip: 'إدارة مكان سيارتي المحفوظ',
              onPressed: _showParkedCarDetails,
            ),
          IconButton(
            icon: Icon(
              Icons.traffic,
              color: _trafficSharingEnabled ? const Color(0xFF2E7D32) : null,
            ),
            tooltip: 'مشاركة بيانات الازدحام',
            onPressed: _openTrafficSettings,
          ),
          IconButton(
            icon: const Icon(Icons.record_voice_over),
            tooltip: 'إعدادات الصوت',
            onPressed: _openVoiceSettings,
          ),
        ],
      ),
      body: Stack(
        children: [
          FlutterMap(
            mapController: _controller,
            options: MapOptions(
              initialCenter: _start,
              initialZoom: 12,
              minZoom: 3,
              maxZoom: 18,
              onLongPress: (tapPosition, point) =>
                  _setDestinationFromMap(point),
            ),
            children: [
              TileLayer(
                urlTemplate: 'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
                userAgentPackageName: 'com.dalilik.dalilik',
              ),
              if (_parkedCarRoutePoints.length > 1)
                PolylineLayer(
                  polylines: [
                    Polyline(
                      points: _parkedCarRoutePoints,
                      strokeWidth: 6,
                      color: const Color(0xFF7B1FA2),
                      borderStrokeWidth: 2,
                      borderColor: Colors.white,
                    ),
                  ],
                ),
              if (_routePoints.length > 1)
                PolylineLayer(
                  polylines: [
                    for (var i = 0; i < _options.length; i++)
                      if (i != _selected && !_navigating)
                        Polyline(
                          points: _options[i].points,
                          strokeWidth: 5,
                          color: const Color(0xFF90A4AE),
                          borderStrokeWidth: 1.5,
                          borderColor: Colors.white,
                        ),
                    Polyline(
                      points: _routePoints,
                      strokeWidth: 6,
                      color: const Color(0xFF1565C0),
                      borderStrokeWidth: 2,
                      borderColor: Colors.white,
                    ),
                    ..._congestionPolylines(),
                  ],
                ),
              if (_myLocation != null)
                MarkerLayer(
                  rotate: true,
                  markers: [
                    Marker(
                      point: _myLocation!,
                      width: 24,
                      height: 24,
                      child: Container(
                        decoration: BoxDecoration(
                          color: Colors.blue,
                          shape: BoxShape.circle,
                          border: Border.all(color: Colors.white, width: 3),
                          boxShadow: const [
                            BoxShadow(blurRadius: 6, color: Colors.black38),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
              if (_parkedCar != null)
                MarkerLayer(
                  rotate: true,
                  markers: [
                    Marker(
                      point: _parkedCar!,
                      width: 54,
                      height: 58,
                      child: GestureDetector(
                        onTap: _showParkedCarDetails,
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Container(
                              padding: const EdgeInsets.all(5),
                              decoration: BoxDecoration(
                                color: const Color(0xFF00695C),
                                shape: BoxShape.circle,
                                border: Border.all(color: Colors.white, width: 2),
                                boxShadow: const [BoxShadow(blurRadius: 4, color: Colors.black38)],
                              ),
                              child: const Icon(Icons.directions_car, color: Colors.white, size: 20),
                            ),
                            const Text('سيارتي', style: TextStyle(fontSize: 10, fontWeight: FontWeight.bold)),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
              if (_liveTraffic.isNotEmpty)
                MarkerLayer(
                  rotate: true,
                  markers: [
                    for (final traffic in _liveTraffic)
                      if (traffic.observedFlow != 'moving')
                        Marker(
                          point: LatLng(traffic.centerLat, traffic.centerLon),
                          width: 92,
                          height: 48,
                          child: Container(
                            padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 3),
                            decoration: BoxDecoration(
                              color: _trafficColor(traffic.observedFlow),
                              borderRadius: BorderRadius.circular(8),
                              border: Border.all(color: Colors.white, width: 1.5),
                              boxShadow: const [
                                BoxShadow(blurRadius: 4, color: Colors.black38),
                              ],
                            ),
                            child: Column(
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: [
                                Row(
                                  mainAxisAlignment: MainAxisAlignment.center,
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Icon(
                                      traffic.observedFlow == 'stopped'
                                          ? Icons.stop_circle
                                          : Icons.traffic,
                                      color: Colors.white,
                                      size: 13,
                                    ),
                                    const SizedBox(width: 3),
                                    Flexible(
                                      child: Text(
                                        traffic.observedFlow == 'stopped'
                                            ? 'توقف جماعي'
                                            : traffic.observedFlow == 'very_slow'
                                                ? 'بطء شديد'
                                                : 'ازدحام',
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: const TextStyle(
                                          color: Colors.white,
                                          fontSize: 10,
                                          fontWeight: FontWeight.bold,
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                                Text(
                                  '${traffic.averageSpeedKmh.round()} كم/س • ${traffic.contributingVehicles}+',
                                  maxLines: 1,
                                  style: const TextStyle(
                                    color: Colors.white,
                                    fontSize: 9,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                  ],
                ),
              if (_reports.isNotEmpty)
                MarkerLayer(
                  rotate: true,
                  markers: [
                    for (final r in _reports)
                      if (_reportActive(r))
                        Marker(
                          point: r.point,
                          width: 34,
                          height: 34,
                          child: GestureDetector(
                            onTap: () => _showReport(r),
                            child: _reportMarker(r),
                          ),
                        ),
                  ],
                ),
              if (_stops.isNotEmpty)
                MarkerLayer(
                  rotate: true,
                  markers: [
                    for (var i = 0; i < _stops.length; i++)
                      Marker(
                        point: _stops[i].point,
                        width: 40,
                        height: 40,
                        child: Icon(
                          Icons.flag_circle,
                          color: _stopColor(_stops[i]),
                          size: 38,
                        ),
                      ),
                  ],
                ),
              if (_pois.isNotEmpty)
                MarkerLayer(
                  rotate: true,
                  markers: [
                    for (final p in _pois)
                      Marker(
                        point: p.point,
                        width: 40,
                        height: 40,
                        child: GestureDetector(
                          onTap: () => _showPoi(p),
                          child: _poiMarker(p),
                        ),
                      ),
                  ],
                ),
              if (_destination != null)
                MarkerLayer(
                  rotate: true,
                  markers: [
                    Marker(
                      point: _destination!,
                      width: 44,
                      height: 44,
                      alignment: Alignment.topCenter,
                      child: const Icon(
                        Icons.location_on,
                        color: Colors.red,
                        size: 44,
                      ),
                    ),
                  ],
                ),
              RichAttributionWidget(
                attributions: [
                  TextSourceAttribution('© مساهمو OpenStreetMap'),
                  TextSourceAttribution('مسارات العودة: FOSSGIS routing'),
                ],
              ),
            ],
          ),
          Positioned(
            left: 72,
            right: 72,
            bottom: 12,
            child: FilledButton.icon(
              onPressed: _parkingSaving || _parkingRouteLoading
                  ? null
                  : (_parkedCar == null ? _saveCarLocation : _returnToCar),
              icon: (_parkingSaving || _parkingRouteLoading)
                  ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                  : Icon(_parkedCar == null ? Icons.local_parking : Icons.directions_car),
              label: Text(_parkingSaving
                  ? 'جارٍ حفظ الموقع...'
                  : _parkingRouteLoading
                      ? 'جارٍ حساب طريق العودة...'
                      : _parkedCar == null
                          ? 'احفظ مكان سيارتي'
                          : 'العودة إلى سيارتي'),
            ),
          ),
          Positioned(
            left: 16,
            bottom: 48,
            child: Column(
              children: [
                FloatingActionButton.small(
                  heroTag: 'zoom_in',
                  onPressed: () => _zoom(1),
                  child: const Icon(Icons.add),
                ),
                const SizedBox(height: 8),
                FloatingActionButton.small(
                  heroTag: 'zoom_out',
                  onPressed: () => _zoom(-1),
                  child: const Icon(Icons.remove),
                ),
              ],
            ),
          ),
          Positioned(
            right: 16,
            bottom: (_destination != null && _routePoints.length > 1) ? 192 : 136,
            child: FloatingActionButton.small(
              heroTag: 'report',
              tooltip: 'إبلاغ عن الطريق',
              onPressed: _openReportSheet,
              child: const Icon(Icons.campaign),
            ),
          ),
          if (_destination != null && _routePoints.length > 1)
            Positioned(
              right: 16,
              bottom: 136,
              child: FloatingActionButton.small(
                heroTag: 'add_stop',
                tooltip: 'إضافة محطة على الطريق',
                onPressed: _openStopSheet,
                child: const Icon(Icons.add_location_alt),
              ),
            ),
          Positioned(
            right: 16,
            bottom: 64,
            child: FloatingActionButton(
              heroTag: 'locate',
              onPressed: _locateMe,
              child: _locating
                  ? const SizedBox(
                      width: 24,
                      height: 24,
                      child: CircularProgressIndicator(strokeWidth: 3),
                    )
                  : const Icon(Icons.my_location),
            ),
          ),
          Positioned(
            top: 8,
            left: 12,
            right: 12,
            child: Column(
              children: [
                if (_navigating)
                  _navigationCard()
                else ...[
                  _searchBar(),
                  if (_results.isEmpty && !_showHistory) ...[
                    const SizedBox(height: 8),
                    _poiChips(),
                  ],
                  if (_results.isNotEmpty) ...[
                    const SizedBox(height: 8),
                    _resultsList(),
                  ] else if (_showHistory) ...[
                    const SizedBox(height: 8),
                    _historyList(),
                  ] else if (_destination != null) ...[
                    const SizedBox(height: 8),
                    _destinationCard(),
                  ],
                ],
                if (_stops.isNotEmpty) ...[
                  const SizedBox(height: 6),
                  Align(
                    alignment: Alignment.topLeft,
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 275),
                      child: _stopBanner(),
                    ),
                  ),
                ],
                if (_stopPanelOpen && _routePoints.length > 1) ...[
                  const SizedBox(height: 6),
                  Align(
                    alignment: Alignment.topLeft,
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 275),
                      child: StopSheet(
                        key: const ValueKey('stop_panel'),
                        route: _routePoints,
                        me: _myLocation,
                        onPick: _addStop,
                        onClose: () => setState(() => _stopPanelOpen = false),
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}
