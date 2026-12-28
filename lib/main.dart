import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:http/http.dart' as http;
import 'package:intl/intl.dart';
import 'package:latlong2/latlong.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';

const String kDefaultBaseUrl = 'http://100.75.243.10:8080';

const List<Map<String, String>> kServerPresets = [
  {'label': 'Hotspot (10.42.0.1)', 'url': 'http://10.42.0.1:8080'},
  {'label': 'Office Wi-Fi', 'url': 'http://192.168.50.111:8080'},
  {'label': 'Tailscale', 'url': 'http://100.75.243.10:8080'},
  {'label': 'mDNS (.local)', 'url': 'http://lonrix-cm5.local:8080'},
];

const List<String> kResolutions = ['640x480', '1280x720', '1920x1080'];
const List<int> kFpsOptions = [5, 15, 25, 30];
const List<int> kLoopOptions = [1, 3, 5, 30];

// Exact design tokens
const Color kDarkBg = Color(0xFF0F1115);
const Color kDarkCard = Color(0xFF171A21);
const Color kDarkInner = Color(0xFF11141B);
const Color kDarkBorder = Color(0xFF262B36);

const Color kLightBg = Color(0xFFF3F5F9);
const Color kLightCard = Color(0xFFFFFFFF);
const Color kLightInner = Color(0xFFF1F5F9);
const Color kLightBorder = Color(0xFFE2E8F0);

const Color kBlue = Color(0xFF2563EB);
const Color kBlueBright = Color(0xFF3B82F6);
const Color kGreen = Color(0xFF16A34A);
const Color kGreenBright = Color(0xFF22C55E);
const Color kRed = Color(0xFFDC2626);
const Color kRedBright = Color(0xFFEF4444);
const Color kAmber = Color(0xFFF59E0B);
const Color kSlate = Color(0xFF64748B);

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const LonrixDashcamApp());
}

// ---------------------------------------------------------------------------
// THEME HELPER
// ---------------------------------------------------------------------------
class _AppColors {
  final bool isDark;
  const _AppColors._(this.isDark);

  factory _AppColors.of(BuildContext context) {
    return _AppColors._(Theme.of(context).brightness == Brightness.dark);
  }

  Color get bg => isDark ? kDarkBg : kLightBg;
  Color get card => isDark ? kDarkCard : kLightCard;
  Color get inner => isDark ? kDarkInner : kLightInner;
  Color get border => isDark ? kDarkBorder : kLightBorder;
  Color get textPrimary => isDark ? Colors.white : const Color(0xFF0F172A);
  Color get textMuted =>
      isDark ? const Color(0xFF94A3B8) : const Color(0xFF475569);
  Color get chipBg => isDark ? const Color(0xFF1E232D) : const Color(0xFFF1F5F9);
  Color get tableHeaderBg =>
      isDark ? const Color(0xFF13161C) : const Color(0xFFF8FAFC);
  Color get dateHeaderBg =>
      isDark ? const Color(0xFF1B2130) : const Color(0xFFEFF6FF);
}

// ---------------------------------------------------------------------------
// PARSING & FORMATTING HELPERS
// ---------------------------------------------------------------------------
double _asDouble(dynamic value, [double fallback = 0.0]) {
  if (value is num) return value.toDouble();
  if (value is String) {
    final cleaned = value.replaceAll(RegExp(r'[^0-9.\-]'), '');
    return double.tryParse(cleaned) ?? fallback;
  }
  return fallback;
}

int _asInt(dynamic value, [int fallback = 0]) {
  if (value is int) return value;
  if (value is num) return value.round();
  if (value is String) {
    final parsed = double.tryParse(value.trim());
    if (parsed != null) return parsed.round();
  }
  return fallback;
}

bool _asBool(dynamic value) {
  if (value is bool) return value;
  if (value is num) return value != 0;
  if (value is String) {
    final lower = value.trim().toLowerCase();
    return lower == 'true' ||
        lower == '1' ||
        lower == 'yes' ||
        lower == 'on' ||
        lower == 'ok' ||
        lower == 'fix';
  }
  return false;
}

String _cleanBaseUrl(String raw) {
  var clean = raw.trim();
  if (clean.isEmpty) return kDefaultBaseUrl;
  while (clean.endsWith('/')) {
    clean = clean.substring(0, clean.length - 1);
  }
  if (!clean.startsWith('http://') && !clean.startsWith('https://')) {
    clean = 'http://$clean';
  }
  return clean;
}

String _formatTimer(dynamic raw) {
  if (raw == null) return '--:--';
  if (raw is String) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty || trimmed == '--' || trimmed == '--:--') return '--:--';
    if (trimmed.contains(':')) return trimmed;
    final parsed = double.tryParse(trimmed);
    if (parsed == null) return trimmed;
    raw = parsed;
  }
  if (raw is num) {
    if (!raw.isFinite || raw <= 0) return '--:--';
    final total = raw.round();
    final h = total ~/ 3600;
    final m = (total % 3600) ~/ 60;
    final s = total % 60;
    final mm = m.toString().padLeft(2, '0');
    final ss = s.toString().padLeft(2, '0');
    return h > 0 ? '${h.toString().padLeft(2, '0')}:$mm:$ss' : '$mm:$ss';
  }
  return '--:--';
}

int _durationToSeconds(dynamic raw) {
  if (raw == null) return 0;
  if (raw is num) return raw.isFinite && raw > 0 ? raw.round() : 0;
  final s = raw.toString().trim().toLowerCase();
  if (s.isEmpty || s == '--') return 0;
  if (s.contains(':')) {
    final parts = s.split(':').map((p) => int.tryParse(p.trim()) ?? 0).toList();
    if (parts.length == 3) return parts[0] * 3600 + parts[1] * 60 + parts[2];
    if (parts.length == 2) return parts[0] * 60 + parts[1];
  }
  final hm = RegExp(r'(\d+)\s*h').firstMatch(s);
  final mm = RegExp(r'(\d+)\s*m').firstMatch(s);
  final sm = RegExp(r'(\d+)\s*s').firstMatch(s);
  if (hm != null || mm != null || sm != null) {
    final h = int.tryParse(hm?.group(1) ?? '0') ?? 0;
    final m = int.tryParse(mm?.group(1) ?? '0') ?? 0;
    final sec = int.tryParse(sm?.group(1) ?? '0') ?? 0;
    return h * 3600 + m * 60 + sec;
  }
  final plain = double.tryParse(s);
  if (plain != null && plain > 0) return plain.round();
  return 0;
}

String _formatMinSec(int seconds) {
  if (seconds <= 0) return '0 m 00 s';
  final m = seconds ~/ 60;
  final s = seconds % 60;
  return '$m m ${s.toString().padLeft(2, '0')} s';
}

String _formatHourMin(int seconds) {
  final h = seconds ~/ 3600;
  final m = (seconds % 3600) ~/ 60;
  return '$h h $m m';
}

String _resolutionLabel(int width, int height) {
  if (height >= 2160) return '4K';
  if (height >= 1440) return '1440p';
  if (height >= 1080) return '1080p';
  if (height >= 720) return '720p';
  if (height >= 480) return '480p';
  if (width > 0 && height > 0) return '${width}x$height';
  return '1080p';
}

String _extractDateKey(Map<String, dynamic> file) {
  final rawDate = (file['date'] ?? '').toString().trim();
  if (rawDate.isNotEmpty) {
    final m1 = RegExp(r'(\d{4})[-_/](\d{2})[-_/](\d{2})').firstMatch(rawDate);
    if (m1 != null) return '${m1.group(1)}-${m1.group(2)}-${m1.group(3)}';
    final m2 = RegExp(r'(\d{2})[-_/](\d{2})[-_/](\d{4})').firstMatch(rawDate);
    if (m2 != null) return '${m2.group(3)}-${m2.group(2)}-${m2.group(1)}';
    final m3 = RegExp(r'(\d{4})(\d{2})(\d{2})').firstMatch(rawDate);
    if (m3 != null) return '${m3.group(1)}-${m3.group(2)}-${m3.group(3)}';
  }
  final name = (file['name'] ?? '').toString();
  final fn = RegExp(r'(\d{4})_(\d{2})(\d{2})_').firstMatch(name);
  if (fn != null) return '${fn.group(1)}-${fn.group(2)}-${fn.group(3)}';
  final fn2 = RegExp(r'(\d{4})(\d{2})(\d{2})').firstMatch(name);
  if (fn2 != null) return '${fn2.group(1)}-${fn2.group(2)}-${fn2.group(3)}';
  return rawDate.isNotEmpty ? rawDate : 'Unknown';
}

String _formatDateHeading(String key) {
  final parsed = DateTime.tryParse(key);
  if (parsed != null) return DateFormat('dd MMM yyyy').format(parsed);
  return key;
}

String _formatTime12h(Map<String, dynamic> file) {
  final raw = (file['time'] ?? '').toString().trim();
  if (raw.isNotEmpty) {
    if (raw.toLowerCase().contains('am') || raw.toLowerCase().contains('pm')) {
      return raw;
    }
    final m = RegExp(r'(\d{1,2}):(\d{2})(?::(\d{2}))?').firstMatch(raw);
    if (m != null) {
      final hh = int.tryParse(m.group(1) ?? '0') ?? 0;
      final mm = int.tryParse(m.group(2) ?? '0') ?? 0;
      final ss = int.tryParse(m.group(3) ?? '0') ?? 0;
      final dt = DateTime(2000, 1, 1, hh, mm, ss);
      return DateFormat('hh:mm:ss a').format(dt);
    }
    final dash = RegExp(r'(\d{2})-(\d{2})-(\d{2})').firstMatch(raw);
    if (dash != null) {
      final hh = int.tryParse(dash.group(1) ?? '0') ?? 0;
      final mm = int.tryParse(dash.group(2) ?? '0') ?? 0;
      final ss = int.tryParse(dash.group(3) ?? '0') ?? 0;
      final dt = DateTime(2000, 1, 1, hh, mm, ss);
      return DateFormat('hh:mm:ss a').format(dt);
    }
  }
  final name = (file['name'] ?? '').toString();
  final fn = RegExp(r'_\d{4}_(\d{2})(\d{2})(\d{2})').firstMatch(name);
  if (fn != null) {
    final hh = int.tryParse(fn.group(1) ?? '0') ?? 0;
    final mm = int.tryParse(fn.group(2) ?? '0') ?? 0;
    final ss = int.tryParse(fn.group(3) ?? '0') ?? 0;
    final dt = DateTime(2000, 1, 1, hh, mm, ss);
    return DateFormat('hh:mm:ss a').format(dt);
  }
  return raw.isNotEmpty ? raw : '--';
}

String _formatCoord(dynamic lat, dynamic lon) {
  if (lat == null || lon == null) return '';
  final latNum = _asDouble(lat, double.nan);
  final lonNum = _asDouble(lon, double.nan);
  if (latNum.isNaN || lonNum.isNaN || (latNum == 0 && lonNum == 0)) return '';
  final ns = latNum >= 0 ? 'N' : 'S';
  final ew = lonNum >= 0 ? 'E' : 'W';
  return '$ns:${latNum.abs().toStringAsFixed(5)} $ew:${lonNum.abs().toStringAsFixed(5)}';
}

String _cloudStateOf(Map<String, dynamic> file) {
  final raw = file['cloud'];
  if (raw is String) return raw.trim().toLowerCase();
  if (raw is bool) return raw ? 'uploaded' : 'not uploaded';
  if (raw is Map) {
    final st = raw['state'] ?? raw['status'];
    if (st != null) return st.toString().trim().toLowerCase();
  }
  return 'not uploaded';
}

bool _isUploaded(Map<String, dynamic> file) {
  final st = _cloudStateOf(file);
  return st == 'uploaded' ||
      st == 'done' ||
      st == 'synced' ||
      st == 'complete' ||
      st == 'completed' ||
      st == 'ok';
}

bool _isUploadActive(Map<String, dynamic> file) {
  final st = _cloudStateOf(file);
  return st == 'queued' ||
      st == 'uploading' ||
      st == 'in_progress' ||
      st == 'sending';
}

bool _isVideoFile(Map<String, dynamic> file) {
  final type = (file['type'] ?? '').toString().toLowerCase();
  final name = (file['name'] ?? '').toString().toLowerCase();
  if (type.contains('video') || type == 'mp4' || type == 'mkv') return true;
  return name.endsWith('.mp4') || name.endsWith('.mkv') || name.endsWith('.avi');
}

bool _isImageFile(Map<String, dynamic> file) {
  final type = (file['type'] ?? '').toString().toLowerCase();
  final name = (file['name'] ?? '').toString().toLowerCase();
  if (type.contains('image') || type.contains('photo') || type == 'jpg') {
    return true;
  }
  return name.endsWith('.jpg') ||
      name.endsWith('.jpeg') ||
      name.endsWith('.png');
}

String _gpsCategoryOf(Map<String, dynamic> file) {
  final gps = file['gps'];
  if (gps is Map) {
    final state = (gps['state'] ?? '').toString().trim().toLowerCase();
    final pct = _asDouble(gps['pct'], -1);
    final fix = _asBool(gps['fix']);
    if (state == 'ok' ||
        state == 'good' ||
        state == 'full' ||
        state == 'gps ok' ||
        (fix && pct >= 80)) {
      return 'ok';
    }
    if (state == 'partial' ||
        state == 'weak' ||
        state == 'limited' ||
        (pct > 0 && pct < 80)) {
      return 'partial';
    }
    return 'none';
  }
  if (gps is String) {
    final s = gps.trim().toLowerCase();
    if (s == 'ok' || s == 'good' || s == 'full') return 'ok';
    if (s == 'partial' || s == 'weak') return 'partial';
  }
  return 'none';
}

Future<bool> _openExternalUrl(BuildContext context, String url) async {
  final uri = Uri.parse(url);
  final ok = await launchUrl(uri, mode: LaunchMode.externalApplication);
  if (!ok && context.mounted) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('Could not open $url')),
    );
  }
  return ok;
}

// ---------------------------------------------------------------------------
// APP ROOT
// ---------------------------------------------------------------------------
class LonrixDashcamApp extends StatefulWidget {
  const LonrixDashcamApp({super.key});

  @override
  State<LonrixDashcamApp> createState() => _LonrixDashcamAppState();
}

class _LonrixDashcamAppState extends State<LonrixDashcamApp> {
  ThemeMode _themeMode = ThemeMode.dark;

  @override
  void initState() {
    super.initState();
    _loadThemeMode();
  }

  Future<void> _loadThemeMode() async {
    final prefs = await SharedPreferences.getInstance();
    final saved = prefs.getString('dashcam_theme_mode');
    if (!mounted) return;
    setState(() {
      _themeMode = saved == 'light' ? ThemeMode.light : ThemeMode.dark;
    });
  }

  Future<void> _toggleThemeMode() async {
    final next =
        _themeMode == ThemeMode.dark ? ThemeMode.light : ThemeMode.dark;
    setState(() => _themeMode = next);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      'dashcam_theme_mode',
      next == ThemeMode.light ? 'light' : 'dark',
    );
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Lonrix Dashcam',
      debugShowCheckedModeBanner: false,
      themeMode: _themeMode,
      theme: ThemeData(
        brightness: Brightness.light,
        scaffoldBackgroundColor: kLightBg,
        cardColor: kLightCard,
        colorScheme: ColorScheme.fromSeed(
          seedColor: kBlue,
          brightness: Brightness.light,
        ).copyWith(primary: kBlue, surface: kLightCard),
        dividerColor: kLightBorder,
        useMaterial3: true,
      ),
      darkTheme: ThemeData(
        brightness: Brightness.dark,
        scaffoldBackgroundColor: kDarkBg,
        cardColor: kDarkCard,
        colorScheme: ColorScheme.fromSeed(
          seedColor: kBlueBright,
          brightness: Brightness.dark,
        ).copyWith(primary: kBlueBright, surface: kDarkCard),
        dividerColor: kDarkBorder,
        useMaterial3: true,
      ),
      home: MainShell(
        themeMode: _themeMode,
        onToggleTheme: _toggleThemeMode,
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// GLOBAL HEADER + TOP CENTERED NAVIGATION SHELL
// ---------------------------------------------------------------------------
class MainShell extends StatefulWidget {
  final ThemeMode themeMode;
  final VoidCallback? onToggleTheme;

  const MainShell({
    super.key,
    this.themeMode = ThemeMode.dark,
    this.onToggleTheme,
  });

  @override
  State<MainShell> createState() => _MainShellState();
}

class _MainShellState extends State<MainShell> {
  int _tabIndex = 0;
  String _baseUrl = kDefaultBaseUrl;
  bool _loadingConfig = true;
  bool _connected = false;
  bool _recording = false;

  @override
  void initState() {
    super.initState();
    _loadBaseUrl();
  }

  Future<void> _loadBaseUrl() async {
    final prefs = await SharedPreferences.getInstance();
    if (!mounted) return;
    setState(() {
      _baseUrl = _cleanBaseUrl(
        prefs.getString('dashcam_base_url') ?? kDefaultBaseUrl,
      );
      _loadingConfig = false;
    });
  }

  Future<void> _updateBaseUrl(String newUrl) async {
    final clean = _cleanBaseUrl(newUrl);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('dashcam_base_url', clean);
    if (!mounted) return;
    setState(() {
      _baseUrl = clean;
      _connected = false;
    });
  }

  Future<void> _logoutReset() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Log out & Reset?'),
        content: const Text(
          'Clear saved server URL and reset connection back to default Tailscale address?',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Log out'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove('dashcam_base_url');
    if (!mounted) return;
    setState(() {
      _baseUrl = kDefaultBaseUrl;
      _connected = false;
      _recording = false;
      _tabIndex = 2;
    });
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('Session cleared. Reset to default URL.')),
    );
  }

  void _onStatusUpdate({required bool connected, required bool recording}) {
    if (!mounted) return;
    if (_connected != connected || _recording != recording) {
      setState(() {
        _connected = connected;
        _recording = recording;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = _AppColors.of(context);
    if (_loadingConfig) {
      return Scaffold(
        backgroundColor: c.bg,
        body: const Center(child: CircularProgressIndicator()),
      );
    }

    final Widget page = switch (_tabIndex) {
      0 => LiveViewScreen(
          key: ValueKey('live-$_baseUrl'),
          baseUrl: _baseUrl,
          onStatusUpdate: _onStatusUpdate,
        ),
      1 => FilesScreen(
          key: ValueKey('files-$_baseUrl'),
          baseUrl: _baseUrl,
        ),
      _ => SettingsScreen(
          key: ValueKey('settings-$_baseUrl'),
          baseUrl: _baseUrl,
          onSaveUrl: _updateBaseUrl,
        ),
    };

    return Scaffold(
      backgroundColor: c.bg,
      body: SafeArea(
        child: Column(
          children: [
            // Top centered navigation bar
            Container(
              decoration: BoxDecoration(
                color: c.card,
                border: Border(bottom: BorderSide(color: c.border)),
              ),
              child: Center(
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    _TopNavTab(
                      label: 'Live',
                      active: _tabIndex == 0,
                      onTap: () => setState(() => _tabIndex = 0),
                    ),
                    const SizedBox(width: 8),
                    _TopNavTab(
                      label: 'Files',
                      active: _tabIndex == 1,
                      onTap: () => setState(() => _tabIndex = 1),
                    ),
                    const SizedBox(width: 8),
                    _TopNavTab(
                      label: 'Settings',
                      active: _tabIndex == 2,
                      onTap: () => setState(() => _tabIndex = 2),
                    ),
                  ],
                ),
              ),
            ),

            // Header row: Lonrix Dashcam | Standby pill | Light/Dark | Log out
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
              decoration: BoxDecoration(
                color: c.bg,
                border: Border(bottom: BorderSide(color: c.border)),
              ),
              child: Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 1440),
                  child: Wrap(
                    alignment: WrapAlignment.spaceBetween,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    spacing: 12,
                    runSpacing: 8,
                    children: [
                      Text(
                        'Lonrix Dashcam',
                        style: TextStyle(
                          fontSize: 22,
                          fontWeight: FontWeight.w800,
                          color: c.textPrimary,
                          letterSpacing: -0.3,
                        ),
                      ),
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          _PillBadge(
                            label: _recording ? 'Recording' : 'Standby',
                            color: _recording ? kRedBright : kSlate,
                            dotColor: _recording
                                ? kRedBright
                                : (_connected ? kGreenBright : kSlate),
                          ),
                          _HeaderButton(
                            icon: c.isDark
                                ? Icons.light_mode_outlined
                                : Icons.dark_mode_outlined,
                            label: c.isDark ? 'Light mode' : 'Dark mode',
                            onTap: widget.onToggleTheme,
                          ),
                          _HeaderButton(
                            icon: Icons.logout,
                            label: 'Log out',
                            onTap: _logoutReset,
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            ),

            // Page body
            Expanded(
              child: Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 1440),
                  child: page,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _TopNavTab extends StatelessWidget {
  final String label;
  final bool active;
  final VoidCallback onTap;

  const _TopNavTab({
    required this.label,
    required this.active,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final c = _AppColors.of(context);
    return InkWell(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 13),
        decoration: BoxDecoration(
          border: Border(
            bottom: BorderSide(
              color: active ? kBlueBright : Colors.transparent,
              width: 2.5,
            ),
          ),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 14,
            fontWeight: active ? FontWeight.w700 : FontWeight.w500,
            color: active ? kBlueBright : c.textMuted,
          ),
        ),
      ),
    );
  }
}

class _HeaderButton extends StatelessWidget {
  final IconData icon;
  final String label;
  final VoidCallback? onTap;

  const _HeaderButton({
    required this.icon,
    required this.label,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final c = _AppColors.of(context);
    return OutlinedButton.icon(
      onPressed: onTap,
      icon: Icon(icon, size: 15, color: c.textPrimary),
      label: Text(
        label,
        style: TextStyle(fontSize: 12, color: c.textPrimary),
      ),
      style: OutlinedButton.styleFrom(
        backgroundColor: c.card,
        side: BorderSide(color: c.border),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        minimumSize: const Size(0, 34),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
      ),
    );
  }
}

class _PillBadge extends StatelessWidget {
  final String label;
  final Color color;
  final Color? dotColor;
  final IconData? icon;

  const _PillBadge({
    required this.label,
    required this.color,
    this.dotColor,
    this.icon,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: color.withValues(alpha: 0.45)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (dotColor != null) ...[
            Container(
              width: 7,
              height: 7,
              decoration: BoxDecoration(color: dotColor, shape: BoxShape.circle),
            ),
            const SizedBox(width: 6),
          ],
          if (icon != null) ...[
            Icon(icon, size: 12, color: color),
            const SizedBox(width: 4),
          ],
          Text(
            label,
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w700,
              color: color,
            ),
          ),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// 1. LIVE TAB (2-COLUMN DESKTOP / 1-COLUMN MOBILE)
// ---------------------------------------------------------------------------
class LiveViewScreen extends StatefulWidget {
  final String baseUrl;
  final void Function({required bool connected, required bool recording})?
      onStatusUpdate;

  const LiveViewScreen({
    super.key,
    required this.baseUrl,
    this.onStatusUpdate,
  });

  @override
  State<LiveViewScreen> createState() => _LiveViewScreenState();
}

class _LiveViewScreenState extends State<LiveViewScreen>
    with WidgetsBindingObserver {
  Timer? _pollTimer;
  Timer? _wmTimer;
  Timer? _clockTimer;
  Timer? _streamRetryTimer;

  bool _connected = false;
  bool _recording = false;
  bool _busyRecord = false;
  bool _busySnap = false;
  bool _togglingUpload = false;

  int _streamTimestamp = DateTime.now().millisecondsSinceEpoch;
  bool _streamErrored = false;
  String _nowStamp = DateFormat('dd-MM-yyyy HH:mm:ss').format(DateTime.now());

  // Recording state
  String _recFile = '';
  String _segDuration = '--:--';
  String _recDuration = '--:--';
  int _loopMinutes = 30;
  int _resWidth = 1920;
  int _resHeight = 1080;
  int _fps = 5;

  // GPS state
  bool _gpsFix = false;
  int _sats = 0;
  double? _speedKmh;
  String _coordsText = '';

  // Cloud Upload state
  String _uploadState = 'off';
  String _uploadMessage =
      'Auto upload is OFF - select videos on the Files page to upload them';
  bool _uploadEnabled = false;
  int _uploadedCount = 0;
  int _notUploadedCount = 0;

  // System tiles
  String _cpuTemp = '--';
  String _ssdFree = '--';
  String _simText = 'Waiting (SIM7600G-H)';

  // Watermark overlay
  String _wmLeft = '000km/h N:--.---- E:--.----';
  String _wmCenter = 'LONRIX LTD';

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _pollStatus();
    _pollWm();
    _pollTimer =
        Timer.periodic(const Duration(seconds: 2), (_) => _pollStatus());
    _wmTimer = Timer.periodic(const Duration(seconds: 1), (_) => _pollWm());
    _clockTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) {
        setState(() {
          _nowStamp = DateFormat('dd-MM-yyyy HH:mm:ss').format(DateTime.now());
        });
      }
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _refreshStream();
      _pollStatus();
      _pollWm();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _pollTimer?.cancel();
    _wmTimer?.cancel();
    _clockTimer?.cancel();
    _streamRetryTimer?.cancel();
    super.dispose();
  }

  void _refreshStream() {
    _streamRetryTimer?.cancel();
    _streamRetryTimer = null;
    if (!mounted) return;
    setState(() {
      _streamErrored = false;
      _streamTimestamp = DateTime.now().millisecondsSinceEpoch;
    });
  }

  void _scheduleReconnect() {
    if (_streamRetryTimer?.isActive ?? false) return;
    _streamRetryTimer = Timer(const Duration(seconds: 3), () {
      _streamRetryTimer = null;
      if (mounted) {
        setState(() {
          _streamTimestamp = DateTime.now().millisecondsSinceEpoch;
        });
      }
    });
  }

  Future<void> _pollStatus() async {
    try {
      final res = await http
          .get(Uri.parse('${widget.baseUrl}/api/status'))
          .timeout(const Duration(seconds: 3));
      if (res.statusCode == 200) {
        final data = jsonDecode(res.body) as Map<String, dynamic>;
        final gps = data['gps'] is Map
            ? Map<String, dynamic>.from(data['gps'] as Map)
            : const <String, dynamic>{};
        final upload = data['upload'] is Map
            ? Map<String, dynamic>.from(data['upload'] as Map)
            : const <String, dynamic>{};
        final sim = data['sim'] is Map
            ? Map<String, dynamic>.from(data['sim'] as Map)
            : const <String, dynamic>{};
        final cfg = data['config'] is Map
            ? Map<String, dynamic>.from(data['config'] as Map)
            : const <String, dynamic>{};

        final recording = _asBool(data['recording']);
        final wasOffline = !_connected;

        final rawSpeed = gps['speed'] ?? gps['speed_kmh'] ?? data['speed'];
        final rawTemp = data['temp'];
        final simNet = (sim['network'] ?? '').toString().trim();
        final simSt = (sim['status'] ?? '').toString().trim();
        final simCombined = [
          if (simSt.isNotEmpty) simSt,
          if (simNet.isNotEmpty) '($simNet)',
        ].join(' ');

        final enabled = _asBool(upload['enabled']);
        final upState = (upload['state'] ?? (enabled ? 'idle' : 'off'))
            .toString()
            .trim();
        final upMsg = (upload['message'] ?? '').toString().trim();

        if (!mounted) return;
        setState(() {
          _connected = true;
          _recording = recording;
          _recFile = (data['rec_file'] ?? '').toString().trim();
          _segDuration = _formatTimer(data['seg_duration']);
          _recDuration = _formatTimer(data['rec_duration']);
          _loopMinutes = _asInt(cfg['loop_minutes'], _loopMinutes);
          _resWidth = _asInt(cfg['width'], _resWidth);
          _resHeight = _asInt(cfg['height'], _resHeight);
          _fps = _asInt(cfg['fps'], _fps);

          _gpsFix = _asBool(gps['fix'] ?? data['gps_fix'] ?? data['fix']);
          _sats = _asInt(gps['sats'] ?? data['sats'], 0);
          _speedKmh =
              rawSpeed != null ? _asDouble(rawSpeed, 0.0) : (_gpsFix ? 0 : null);
          _coordsText = _formatCoord(
            gps['lat'] ?? data['lat'],
            gps['lon'] ?? data['lon'],
          );

          _uploadEnabled = enabled;
          _uploadState = upState.isNotEmpty ? upState : (enabled ? 'idle' : 'off');
          _uploadMessage = upMsg.isNotEmpty
              ? upMsg
              : (enabled
                  ? 'Auto upload is ON'
                  : 'Auto upload is OFF - select videos on the Files page to upload them');
          _uploadedCount = _asInt(upload['uploaded'], _uploadedCount);
          _notUploadedCount = _asInt(upload['pending'], _notUploadedCount);

          if (rawTemp != null) {
            final tStr = rawTemp.toString().trim();
            _cpuTemp = tStr.isEmpty
                ? '--'
                : (tStr.contains('°') ? tStr : '$tStr °C');
          }
          _ssdFree = (data['free_storage'] ?? data['free_gb'] ?? '--').toString();
          if (simCombined.isNotEmpty) _simText = simCombined;
        });

        widget.onStatusUpdate?.call(connected: true, recording: recording);
        if (wasOffline && _streamErrored) _refreshStream();
        return;
      }
    } catch (_) {}
    if (!mounted) return;
    setState(() => _connected = false);
    widget.onStatusUpdate?.call(connected: false, recording: false);
  }

  Future<void> _pollWm() async {
    try {
      final res = await http
          .get(Uri.parse('${widget.baseUrl}/api/wm'))
          .timeout(const Duration(seconds: 2));
      if (res.statusCode == 200 && mounted) {
        final d = jsonDecode(res.body) as Map<String, dynamic>;
        final left = (d['left'] ?? '').toString().trim();
        final center = (d['center'] ?? '').toString().trim();
        setState(() {
          if (left.isNotEmpty) _wmLeft = left;
          if (center.isNotEmpty) _wmCenter = center;
        });
      }
    } catch (_) {}
  }

  Future<void> _toggleRecord() async {
    if (_busyRecord) return;
    setState(() => _busyRecord = true);
    final endpoint = _recording ? '/api/record/stop' : '/api/record/start';
    try {
      await http
          .post(Uri.parse('${widget.baseUrl}$endpoint'))
          .timeout(const Duration(seconds: 6));
      await _pollStatus();
    } catch (e) {
      _showSnack('Failed to toggle recording: $e');
    } finally {
      if (mounted) setState(() => _busyRecord = false);
    }
  }

  Future<void> _takeSnap() async {
    if (_busySnap) return;
    setState(() => _busySnap = true);
    try {
      final res = await http
          .post(Uri.parse('${widget.baseUrl}/api/snap'))
          .timeout(const Duration(seconds: 6));
      _showSnack(
        res.statusCode == 200
            ? 'Snapshot captured!'
            : 'Snapshot returned ${res.statusCode}',
      );
    } catch (e) {
      _showSnack('Snapshot failed: $e');
    } finally {
      if (mounted) setState(() => _busySnap = false);
    }
  }

  Future<void> _toggleAutoUpload() async {
    if (_togglingUpload) return;
    setState(() => _togglingUpload = true);
    try {
      await http
          .post(Uri.parse('${widget.baseUrl}/api/upload/toggle'))
          .timeout(const Duration(seconds: 5));
      await _pollStatus();
    } catch (e) {
      _showSnack('Failed to toggle auto upload: $e');
    } finally {
      if (mounted) setState(() => _togglingUpload = false);
    }
  }

  void _openFullscreen() {
    Navigator.of(context).push(
      MaterialPageRoute(
        fullscreenDialog: true,
        builder: (_) => _LiveFullscreenPage(
          baseUrl: widget.baseUrl,
          initialTimestamp: _streamTimestamp,
          initialRecording: _recording,
          initialConnected: _connected,
          wmLeft: _wmLeft,
          wmCenter: _wmCenter,
          nowStamp: _nowStamp,
          gpsFix: _gpsFix,
          sats: _sats,
        ),
      ),
    );
  }

  void _showSnack(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
  }

  Widget _buildVideoPlayer(_AppColors c) {
    final resBadge = '${_resolutionLabel(_resWidth, _resHeight)} • $_fps fps';

    return Container(
      decoration: BoxDecoration(
        color: Colors.black,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: c.border),
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(13),
        child: AspectRatio(
          aspectRatio: 16 / 9,
          child: Stack(
            fit: StackFit.expand,
            children: [
              Image.network(
                '${widget.baseUrl}/stream?t=$_streamTimestamp',
                key: ValueKey('stream-$_streamTimestamp'),
                fit: BoxFit.cover,
                gaplessPlayback: true,
                errorBuilder: (_, __, ___) {
                  _streamErrored = true;
                  _scheduleReconnect();
                  return Center(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Icons.videocam_off,
                          size: 46,
                          color: Colors.grey.shade700,
                        ),
                        const SizedBox(height: 8),
                        Text(
                          _connected
                              ? 'Reconnecting live stream...'
                              : 'Offline — waiting for camera stream',
                          style: TextStyle(color: Colors.grey.shade400),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          widget.baseUrl,
                          style: TextStyle(
                            color: Colors.grey.shade600,
                            fontSize: 12,
                          ),
                        ),
                      ],
                    ),
                  );
                },
              ),

              // Top watermark bar (monospace white text)
              Positioned(
                top: 0,
                left: 0,
                right: 0,
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 8,
                  ),
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [
                        Colors.black.withValues(alpha: 0.72),
                        Colors.transparent,
                      ],
                    ),
                  ),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          _wmLeft,
                          style: const TextStyle(
                            fontFamily: 'monospace',
                            fontSize: 11,
                            color: Colors.white,
                            fontWeight: FontWeight.w600,
                          ),
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      Text(
                        _wmCenter,
                        style: const TextStyle(
                          fontFamily: 'monospace',
                          fontSize: 12,
                          color: Colors.white,
                          fontWeight: FontWeight.bold,
                          letterSpacing: 1.2,
                        ),
                      ),
                      Expanded(
                        child: Text(
                          _nowStamp,
                          textAlign: TextAlign.right,
                          style: const TextStyle(
                            fontFamily: 'monospace',
                            fontSize: 11,
                            color: Colors.white,
                            fontWeight: FontWeight.w600,
                          ),
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ],
                  ),
                ),
              ),

              // Below top-right: GPS signal icon + 4 bars + sats + NO FIX / FIX
              Positioned(
                top: 34,
                right: 12,
                child: _GpsSignalOverlay(fix: _gpsFix, sats: _sats),
              ),

              // Bottom gradient for controls readability
              Positioned(
                bottom: 0,
                left: 0,
                right: 0,
                height: 92,
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.bottomCenter,
                      end: Alignment.topCenter,
                      colors: [
                        Colors.black.withValues(alpha: 0.75),
                        Colors.transparent,
                      ],
                    ),
                  ),
                ),
              ),

              // Bottom-left LIVE / REC pill
              Positioned(
                bottom: 16,
                left: 14,
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 5,
                  ),
                  decoration: BoxDecoration(
                    color: Colors.black.withValues(alpha: 0.65),
                    borderRadius: BorderRadius.circular(999),
                    border: Border.all(
                      color: _recording
                          ? kRedBright.withValues(alpha: 0.7)
                          : kGreenBright.withValues(alpha: 0.7),
                    ),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Container(
                        width: 7,
                        height: 7,
                        decoration: BoxDecoration(
                          color: _recording ? kRedBright : kGreenBright,
                          shape: BoxShape.circle,
                        ),
                      ),
                      const SizedBox(width: 6),
                      Text(
                        _recording ? 'REC' : 'LIVE',
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 11,
                          fontWeight: FontWeight.bold,
                          letterSpacing: 0.8,
                        ),
                      ),
                    ],
                  ),
                ),
              ),

              // Bottom-center round shutter button (Start/Stop Recording)
              Positioned(
                bottom: 12,
                left: 0,
                right: 0,
                child: Center(
                  child: GestureDetector(
                    onTap: _busyRecord ? null : _toggleRecord,
                    child: Container(
                      width: 60,
                      height: 60,
                      padding: const EdgeInsets.all(4),
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        border: Border.all(color: Colors.white, width: 3.5),
                        color: Colors.black.withValues(alpha: 0.25),
                      ),
                      child: AnimatedContainer(
                        duration: const Duration(milliseconds: 180),
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: _recording ? kRedBright : Colors.white,
                        ),
                        child: _busyRecord
                            ? const Padding(
                                padding: EdgeInsets.all(14),
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                  color: Colors.black,
                                ),
                              )
                            : null,
                      ),
                    ),
                  ),
                ),
              ),

              // Bottom-right: resolution • fps + snap + refresh + fullscreen
              Positioned(
                bottom: 12,
                right: 12,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 7,
                        vertical: 2,
                      ),
                      margin: const EdgeInsets.only(bottom: 6),
                      decoration: BoxDecoration(
                        color: Colors.black.withValues(alpha: 0.6),
                        borderRadius: BorderRadius.circular(6),
                      ),
                      child: Text(
                        resBadge,
                        style: const TextStyle(
                          fontSize: 10,
                          color: Colors.white70,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        _VideoCornerButton(
                          tooltip: 'Take Snapshot',
                          icon: Icons.camera_alt_outlined,
                          onPressed: _busySnap ? null : _takeSnap,
                        ),
                        const SizedBox(width: 6),
                        _VideoCornerButton(
                          tooltip: 'Refresh Live',
                          icon: Icons.refresh,
                          onPressed: () {
                            _refreshStream();
                            _pollStatus();
                            _pollWm();
                          },
                        ),
                        const SizedBox(width: 6),
                        _VideoCornerButton(
                          tooltip: 'Full Screen',
                          icon: Icons.fullscreen,
                          onPressed: _openFullscreen,
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildRightPanel(_AppColors c) {
    final totalUp = _uploadedCount + _notUploadedCount;
    final upProgress =
        totalUp > 0 ? (_uploadedCount / totalUp).clamp(0.0, 1.0) : 0.0;
    final upStateLower = _uploadState.toLowerCase();
    final Color upBadgeColor = upStateLower.contains('upload')
        ? kBlueBright
        : (upStateLower.contains('idle') || upStateLower.contains('done')
            ? kGreenBright
            : kSlate);
    final String upBadgeText = upStateLower.contains('upload')
        ? 'Uploading'
        : (_uploadEnabled ? 'Idle' : 'Off');

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // 1. RECORDING Card
        _DarkPanelCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text(
                    'RECORDING',
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w800,
                      letterSpacing: 0.7,
                      color: c.textMuted,
                    ),
                  ),
                  _PillBadge(
                    label: _recording ? 'Recording' : 'Standby',
                    color: _recording ? kRedBright : kSlate,
                    dotColor: _recording ? kRedBright : kSlate,
                  ),
                ],
              ),
              const SizedBox(height: 10),
              Text(
                _recording && _recFile.isNotEmpty
                    ? _recFile
                    : 'No recording running',
                style: TextStyle(
                  fontSize: 13,
                  color: _recording ? c.textPrimary : c.textMuted,
                  fontWeight: _recording ? FontWeight.w600 : FontWeight.w400,
                ),
                overflow: TextOverflow.ellipsis,
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  _InnerMetricBox(label: 'Segment', value: _segDuration),
                  const SizedBox(width: 8),
                  _InnerMetricBox(label: 'Total', value: _recDuration),
                  const SizedBox(width: 8),
                  _InnerMetricBox(label: 'Loop', value: '$_loopMinutes min'),
                ],
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),

        // 2. GPS Card
        _DarkPanelCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text(
                    'GPS',
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w800,
                      letterSpacing: 0.7,
                      color: c.textMuted,
                    ),
                  ),
                  _PillBadge(
                    label: _gpsFix ? 'Fix' : 'No fix',
                    color: _gpsFix ? kGreenBright : kRedBright,
                  ),
                ],
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  _InnerMetricBox(
                    label: 'Speed',
                    value: _speedKmh != null
                        ? '${_speedKmh!.toStringAsFixed(0)} km/h'
                        : '--',
                  ),
                  const SizedBox(width: 8),
                  _InnerMetricBox(label: 'Satellites', value: '$_sats'),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 8,
                      ),
                      decoration: BoxDecoration(
                        color: c.inner,
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(color: c.border),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Map',
                            style: TextStyle(fontSize: 11, color: c.textMuted),
                          ),
                          const SizedBox(height: 2),
                          InkWell(
                            onTap: () => _openExternalUrl(
                              context,
                              '${widget.baseUrl}/gps',
                            ),
                            child: const Text(
                              'Open',
                              style: TextStyle(
                                fontSize: 14,
                                fontWeight: FontWeight.w700,
                                color: kBlueBright,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              Text(
                _gpsFix && _coordsText.isNotEmpty
                    ? _coordsText
                    : 'Waiting for GPS fix...',
                style: TextStyle(
                  fontFamily: 'monospace',
                  fontSize: 12,
                  color: _gpsFix ? c.textPrimary : c.textMuted,
                ),
                overflow: TextOverflow.ellipsis,
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),

        // 3. CLOUD UPLOAD Card
        _DarkPanelCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text(
                    'CLOUD UPLOAD',
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w800,
                      letterSpacing: 0.7,
                      color: c.textMuted,
                    ),
                  ),
                  _PillBadge(label: upBadgeText, color: upBadgeColor),
                ],
              ),
              const SizedBox(height: 10),
              Text(
                _uploadMessage,
                style: TextStyle(fontSize: 12, color: c.textMuted),
              ),
              const SizedBox(height: 10),
              ClipRRect(
                borderRadius: BorderRadius.circular(4),
                child: LinearProgressIndicator(
                  value: upStateLower.contains('uploading') && totalUp == 0
                      ? null
                      : upProgress,
                  minHeight: 5,
                  color: kBlueBright,
                  backgroundColor: c.inner,
                ),
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  _InnerMetricBox(
                    label: 'Uploaded',
                    value: '$_uploadedCount',
                  ),
                  const SizedBox(width: 8),
                  _InnerMetricBox(
                    label: 'Not uploaded',
                    value: '$_notUploadedCount',
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 8,
                      ),
                      decoration: BoxDecoration(
                        color: c.inner,
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(color: c.border),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Auto upload',
                            style: TextStyle(fontSize: 11, color: c.textMuted),
                            overflow: TextOverflow.ellipsis,
                          ),
                          const SizedBox(height: 3),
                          InkWell(
                            onTap: _togglingUpload ? null : _toggleAutoUpload,
                            borderRadius: BorderRadius.circular(6),
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 10,
                                vertical: 2,
                              ),
                              decoration: BoxDecoration(
                                color: _uploadEnabled
                                    ? kGreen.withValues(alpha: 0.25)
                                    : kSlate.withValues(alpha: 0.25),
                                borderRadius: BorderRadius.circular(6),
                                border: Border.all(
                                  color: _uploadEnabled ? kGreenBright : kSlate,
                                ),
                              ),
                              child: Text(
                                _uploadEnabled ? 'ON' : 'OFF',
                                style: TextStyle(
                                  fontSize: 11,
                                  fontWeight: FontWeight.w800,
                                  color: _uploadEnabled
                                      ? kGreenBright
                                      : c.textPrimary,
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),

        // 4. System Stats Row (3 compact dark tiles side-by-side)
        Row(
          children: [
            _SystemTile(label: 'CPU', value: _cpuTemp),
            const SizedBox(width: 10),
            _SystemTile(label: 'SSD free', value: _ssdFree),
            const SizedBox(width: 10),
            _SystemTile(label: '4G / SIM', value: _simText),
          ],
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = _AppColors.of(context);
    return LayoutBuilder(
      builder: (context, constraints) {
        final isDesktop = constraints.maxWidth >= 960;
        return RefreshIndicator(
          onRefresh: () async {
            _refreshStream();
            await Future.wait([_pollStatus(), _pollWm()]);
          },
          child: SingleChildScrollView(
            physics: const AlwaysScrollableScrollPhysics(),
            padding: const EdgeInsets.all(20),
            child: isDesktop
                ? Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(flex: 13, child: _buildVideoPlayer(c)),
                      const SizedBox(width: 16),
                      Expanded(flex: 7, child: _buildRightPanel(c)),
                    ],
                  )
                : Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      _buildVideoPlayer(c),
                      const SizedBox(height: 14),
                      _buildRightPanel(c),
                    ],
                  ),
          ),
        );
      },
    );
  }
}

class _GpsSignalOverlay extends StatelessWidget {
  final bool fix;
  final int sats;

  const _GpsSignalOverlay({required this.fix, required this.sats});

  @override
  Widget build(BuildContext context) {
    final int activeBars = fix
        ? (sats >= 8
            ? 4
            : sats >= 6
                ? 3
                : sats >= 4
                    ? 2
                    : 1)
        : (sats >= 4 ? 1 : 0);
    final Color activeColor = fix ? kGreenBright : kRedBright;

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: 0.62),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.satellite_alt, size: 12, color: activeColor),
          const SizedBox(width: 5),
          Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: List.generate(4, (i) {
              final lit = i < activeBars;
              return Container(
                width: 3,
                height: 5.0 + (i * 2.8),
                margin: const EdgeInsets.only(right: 2),
                decoration: BoxDecoration(
                  color: lit ? activeColor : Colors.white24,
                  borderRadius: BorderRadius.circular(1),
                ),
              );
            }),
          ),
          const SizedBox(width: 4),
          Text(
            '$sats',
            style: const TextStyle(
              fontFamily: 'monospace',
              fontSize: 11,
              color: Colors.white,
              fontWeight: FontWeight.bold,
            ),
          ),
          const SizedBox(width: 5),
          Text(
            fix ? 'FIX' : 'NO FIX',
            style: TextStyle(
              fontSize: 10,
              fontWeight: FontWeight.w800,
              color: activeColor,
            ),
          ),
        ],
      ),
    );
  }
}

class _VideoCornerButton extends StatelessWidget {
  final String tooltip;
  final IconData icon;
  final VoidCallback? onPressed;

  const _VideoCornerButton({
    required this.tooltip,
    required this.icon,
    this.onPressed,
  });

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.black.withValues(alpha: 0.65),
      borderRadius: BorderRadius.circular(8),
      child: InkWell(
        onTap: onPressed,
        borderRadius: BorderRadius.circular(8),
        child: Tooltip(
          message: tooltip,
          child: Container(
            width: 34,
            height: 34,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: Colors.white24),
            ),
            child: Icon(icon, size: 18, color: Colors.white),
          ),
        ),
      ),
    );
  }
}

class _DarkPanelCard extends StatelessWidget {
  final Widget child;
  const _DarkPanelCard({required this.child});

  @override
  Widget build(BuildContext context) {
    final c = _AppColors.of(context);
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: c.card,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: c.border),
      ),
      child: child,
    );
  }
}

class _InnerMetricBox extends StatelessWidget {
  final String label;
  final String value;

  const _InnerMetricBox({required this.label, required this.value});

  @override
  Widget build(BuildContext context) {
    final c = _AppColors.of(context);
    return Expanded(
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        decoration: BoxDecoration(
          color: c.inner,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: c.border),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              label,
              style: TextStyle(fontSize: 11, color: c.textMuted),
              overflow: TextOverflow.ellipsis,
            ),
            const SizedBox(height: 2),
            Text(
              value,
              style: TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w700,
                color: c.textPrimary,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
              overflow: TextOverflow.ellipsis,
            ),
          ],
        ),
      ),
    );
  }
}

class _SystemTile extends StatelessWidget {
  final String label;
  final String value;

  const _SystemTile({required this.label, required this.value});

  @override
  Widget build(BuildContext context) {
    final c = _AppColors.of(context);
    return Expanded(
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        decoration: BoxDecoration(
          color: c.card,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: c.border),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              label,
              style: TextStyle(fontSize: 11, color: c.textMuted),
            ),
            const SizedBox(height: 3),
            Text(
              value,
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w700,
                color: c.textPrimary,
              ),
              overflow: TextOverflow.ellipsis,
            ),
          ],
        ),
      ),
    );
  }
}

class _LiveFullscreenPage extends StatefulWidget {
  final String baseUrl;
  final int initialTimestamp;
  final bool initialRecording;
  final bool initialConnected;
  final String wmLeft;
  final String wmCenter;
  final String nowStamp;
  final bool gpsFix;
  final int sats;

  const _LiveFullscreenPage({
    required this.baseUrl,
    required this.initialTimestamp,
    required this.initialRecording,
    required this.initialConnected,
    required this.wmLeft,
    required this.wmCenter,
    required this.nowStamp,
    required this.gpsFix,
    required this.sats,
  });

  @override
  State<_LiveFullscreenPage> createState() => _LiveFullscreenPageState();
}

class _LiveFullscreenPageState extends State<_LiveFullscreenPage> {
  late int _timestamp;

  @override
  void initState() {
    super.initState();
    _timestamp = widget.initialTimestamp;
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      body: SafeArea(
        child: Stack(
          fit: StackFit.expand,
          children: [
            InteractiveViewer(
              maxScale: 4,
              child: Center(
                child: Image.network(
                  '${widget.baseUrl}/stream?t=$_timestamp',
                  key: ValueKey('fs-$_timestamp'),
                  fit: BoxFit.contain,
                  gaplessPlayback: true,
                  errorBuilder: (_, __, ___) => const Center(
                    child: Icon(
                      Icons.videocam_off,
                      color: Colors.white54,
                      size: 64,
                    ),
                  ),
                ),
              ),
            ),
            Positioned(
              top: 0,
              left: 0,
              right: 0,
              child: Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                color: Colors.black.withValues(alpha: 0.65),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        widget.wmLeft,
                        style: const TextStyle(
                          fontFamily: 'monospace',
                          color: Colors.white,
                          fontSize: 12,
                        ),
                      ),
                    ),
                    Text(
                      widget.wmCenter,
                      style: const TextStyle(
                        fontFamily: 'monospace',
                        color: Colors.white,
                        fontWeight: FontWeight.bold,
                        fontSize: 13,
                      ),
                    ),
                    Expanded(
                      child: Text(
                        widget.nowStamp,
                        textAlign: TextAlign.right,
                        style: const TextStyle(
                          fontFamily: 'monospace',
                          color: Colors.white,
                          fontSize: 12,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
            Positioned(
              top: 42,
              right: 14,
              child: _GpsSignalOverlay(fix: widget.gpsFix, sats: widget.sats),
            ),
            Positioned(
              bottom: 16,
              left: 16,
              child: _PillBadge(
                label: widget.initialRecording
                    ? 'REC'
                    : (widget.initialConnected ? 'LIVE' : 'OFFLINE'),
                color: widget.initialRecording ? kRedBright : kGreenBright,
                dotColor: widget.initialRecording ? kRedBright : kGreenBright,
              ),
            ),
            Positioned(
              bottom: 16,
              right: 16,
              child: Row(
                children: [
                  _VideoCornerButton(
                    tooltip: 'Refresh Live',
                    icon: Icons.refresh,
                    onPressed: () {
                      setState(() {
                        _timestamp = DateTime.now().millisecondsSinceEpoch;
                      });
                    },
                  ),
                  const SizedBox(width: 8),
                  _VideoCornerButton(
                    tooltip: 'Exit Full Screen',
                    icon: Icons.fullscreen_exit,
                    onPressed: () => Navigator.of(context).pop(),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// 2. FILES TAB ("Saved Captures & Clips")
// ---------------------------------------------------------------------------
class FilesScreen extends StatefulWidget {
  final String baseUrl;
  const FilesScreen({super.key, required this.baseUrl});

  @override
  State<FilesScreen> createState() => _FilesScreenState();
}

class _FilesScreenState extends State<FilesScreen> {
  List<Map<String, dynamic>> _files = [];
  bool _loading = true;
  bool _busyBatch = false;

  String _typeFilter = 'All'; // All, Videos, Images
  String _gpsFilter = 'All GPS'; // All GPS, GPS OK, Partial, No fix / No log
  String _selectedDateKey = 'All Dates';
  DateTime? _pickedDate;
  bool _sortNewest = true;
  final TextEditingController _searchCtrl = TextEditingController();
  final TextEditingController _dateInputCtrl = TextEditingController();
  String _query = '';
  final Set<String> _selected = <String>{};

  @override
  void initState() {
    super.initState();
    _fetchFiles();
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    _dateInputCtrl.dispose();
    super.dispose();
  }

  Future<void> _fetchFiles() async {
    setState(() => _loading = true);
    try {
      final res = await http
          .get(Uri.parse('${widget.baseUrl}/api/files'))
          .timeout(const Duration(seconds: 8));
      if (res.statusCode == 200) {
        final decoded = jsonDecode(res.body);
        final list = decoded is List
            ? decoded
            : (decoded is Map ? (decoded['files'] ?? []) : []);
        final parsed = List<Map<String, dynamic>>.from(
          (list as Iterable).map(
            (e) => e is String
                ? <String, dynamic>{'name': e}
                : Map<String, dynamic>.from(e as Map),
          ),
        );
        if (!mounted) return;
        setState(() {
          _files = parsed;
          _selected.removeWhere(
            (name) => !parsed.any((f) => (f['name'] ?? '').toString() == name),
          );
          _loading = false;
        });
        return;
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Failed to load files: $e')),
        );
      }
    }
    if (mounted) setState(() => _loading = false);
  }

  Future<void> _pickDate() async {
    final now = DateTime.now();
    final picked = await showDatePicker(
      context: context,
      initialDate: _pickedDate ?? now,
      firstDate: DateTime(2020),
      lastDate: DateTime(2035),
    );
    if (picked != null && mounted) {
      final key = DateFormat('yyyy-MM-dd').format(picked);
      setState(() {
        _pickedDate = picked;
        _selectedDateKey = key;
        _dateInputCtrl.text = DateFormat('dd-MM-yyyy').format(picked);
      });
    }
  }

  void _applyToday() {
    final now = DateTime.now();
    final key = DateFormat('yyyy-MM-dd').format(now);
    setState(() {
      _pickedDate = now;
      _selectedDateKey = key;
      _dateInputCtrl.text = DateFormat('dd-MM-yyyy').format(now);
    });
  }

  void _clearFilters() {
    setState(() {
      _typeFilter = 'All';
      _gpsFilter = 'All GPS';
      _selectedDateKey = 'All Dates';
      _pickedDate = null;
      _dateInputCtrl.clear();
      _sortNewest = true;
      _searchCtrl.clear();
      _query = '';
    });
  }

  String _sortKey(Map<String, dynamic> file) {
    final d = _extractDateKey(file);
    final t = (file['time'] ?? '').toString();
    final n = (file['name'] ?? '').toString();
    return '$d $t $n';
  }

  List<Map<String, dynamic>> _filteredFiles() {
    final q = _query.trim().toLowerCase();
    final list = _files.where((f) {
      if (_typeFilter == 'Videos' && !_isVideoFile(f)) return false;
      if (_typeFilter == 'Images' && !_isImageFile(f)) return false;

      if (_gpsFilter != 'All GPS') {
        final cat = _gpsCategoryOf(f);
        if (_gpsFilter == 'GPS OK' && cat != 'ok') return false;
        if (_gpsFilter == 'Partial' && cat != 'partial') return false;
        if (_gpsFilter == 'No fix / No log' && cat != 'none') return false;
      }

      if (_selectedDateKey != 'All Dates' &&
          _extractDateKey(f) != _selectedDateKey) {
        return false;
      }

      if (q.isNotEmpty) {
        final name = (f['name'] ?? '').toString().toLowerCase();
        final time = (f['time'] ?? '').toString().toLowerCase();
        final date = (f['date'] ?? '').toString().toLowerCase();
        if (!name.contains(q) && !time.contains(q) && !date.contains(q)) {
          return false;
        }
      }
      return true;
    }).toList();

    list.sort((a, b) {
      final cmp = _sortKey(a).compareTo(_sortKey(b));
      return _sortNewest ? -cmp : cmp;
    });
    return list;
  }

  void _selectAllNotUploaded(List<Map<String, dynamic>> visible) {
    setState(() {
      for (final f in visible) {
        if (_isVideoFile(f) && !_isUploaded(f)) {
          final name = (f['name'] ?? '').toString();
          if (name.isNotEmpty) _selected.add(name);
        }
      }
    });
  }

  Future<void> _queueSelectedUploads() async {
    if (_selected.isEmpty || _busyBatch) return;
    setState(() => _busyBatch = true);
    try {
      final res = await http
          .post(
            Uri.parse('${widget.baseUrl}/api/upload/queue'),
            headers: {'Content-Type': 'application/json'},
            body: jsonEncode({'names': _selected.toList()}),
          )
          .timeout(const Duration(seconds: 8));
      if (!mounted) return;
      if (res.statusCode == 200) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Queued ${_selected.length} video(s) for upload'),
          ),
        );
        setState(() => _selected.clear());
        await _fetchFiles();
      } else {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Upload queue returned ${res.statusCode}')),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Upload queue failed: $e')),
        );
      }
    } finally {
      if (mounted) setState(() => _busyBatch = false);
    }
  }

  Future<void> _cancelUpload(String name) async {
    try {
      final res = await http
          .post(
            Uri.parse('${widget.baseUrl}/api/upload/cancel'),
            headers: {'Content-Type': 'application/json'},
            body: jsonEncode({
              'names': [name],
            }),
          )
          .timeout(const Duration(seconds: 6));
      if (!mounted) return;
      if (res.statusCode == 200) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Cancelled upload for $name')),
        );
        await _fetchFiles();
      } else {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Cancel returned ${res.statusCode}')),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Cancel failed: $e')),
        );
      }
    }
  }

  Future<void> _confirmAndDelete(String name) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Delete File?'),
        content: Text('Permanently delete "$name" from the CM5 SSD?'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: kRed),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;

    try {
      final res = await http
          .post(
            Uri.parse('${widget.baseUrl}/api/delete'),
            headers: {'Content-Type': 'application/json'},
            body: jsonEncode({'file': name}),
          )
          .timeout(const Duration(seconds: 6));
      if (!mounted) return;
      if (res.statusCode == 200) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Deleted $name')),
        );
        _selected.remove(name);
        await _fetchFiles();
      } else {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Delete returned ${res.statusCode}')),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Delete failed: $e')),
        );
      }
    }
  }

  Widget _filterChip(String label, bool active, VoidCallback onTap) {
    final c = _AppColors.of(context);
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(999),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
        decoration: BoxDecoration(
          color: active ? kBlue : c.chipBg,
          borderRadius: BorderRadius.circular(999),
          border: Border.all(color: active ? kBlueBright : c.border),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 12,
            fontWeight: FontWeight.w600,
            color: active ? Colors.white : c.textPrimary,
          ),
        ),
      ),
    );
  }

  Widget _gpsBadge(Map<String, dynamic> file) {
    final cat = _gpsCategoryOf(file);
    if (cat == 'ok') {
      return const _PillBadge(label: 'GPS OK', color: kGreenBright);
    }
    if (cat == 'partial') {
      return const _PillBadge(label: 'Partial', color: kAmber);
    }
    return const _PillBadge(label: 'No GPS fix', color: kRedBright);
  }

  Widget _cloudBadge(Map<String, dynamic> file) {
    if (_isUploaded(file)) {
      return const _PillBadge(
        label: 'Uploaded',
        color: kGreenBright,
        icon: Icons.cloud_done_outlined,
      );
    }
    if (_isUploadActive(file)) {
      return const _PillBadge(
        label: 'Uploading',
        color: kBlueBright,
        icon: Icons.cloud_upload_outlined,
      );
    }
    return const _PillBadge(
      label: 'Not uploaded',
      color: kSlate,
      icon: Icons.cloud_outlined,
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = _AppColors.of(context);
    final totalAll = _files.length;
    final totalVideos = _files.where(_isVideoFile).length;
    final totalImages = _files.where(_isImageFile).length;

    final filtered = _filteredFiles();
    final filteredVideos = filtered.where(_isVideoFile).length;
    final filteredImages = filtered.where(_isImageFile).length;
    final totalSecs = filtered.fold<int>(
      0,
      (sum, f) => sum + _durationToSeconds(f['duration']),
    );

    final dateKeysSet = _files.map(_extractDateKey).toSet();
    final sortedDateKeys = dateKeysSet.toList()
      ..sort((a, b) => _sortNewest ? -a.compareTo(b) : a.compareTo(b));
    final dropdownDates = ['All Dates', ...sortedDateKeys];
    final effectiveDropdownValue = dropdownDates.contains(_selectedDateKey)
        ? _selectedDateKey
        : 'All Dates';

    // Group filtered files by date
    final grouped = <String, List<Map<String, dynamic>>>{};
    for (final f in filtered) {
      final k = _extractDateKey(f);
      grouped.putIfAbsent(k, () => <Map<String, dynamic>>[]).add(f);
    }

    return SingleChildScrollView(
      padding: const EdgeInsets.all(20),
      child: Container(
        padding: const EdgeInsets.all(20),
        decoration: BoxDecoration(
          color: c.card,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: c.border),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // Header row: Saved Captures & Clips | GPS Map Player | Master Excel (.csv) | Refresh
            Wrap(
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: 12,
              runSpacing: 10,
              children: [
                Text(
                  'Saved Captures & Clips',
                  style: TextStyle(
                    fontSize: 19,
                    fontWeight: FontWeight.w800,
                    color: c.textPrimary,
                  ),
                ),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    ElevatedButton.icon(
                      onPressed: () =>
                          _openExternalUrl(context, '${widget.baseUrl}/gps'),
                      icon: const Icon(Icons.map_outlined, size: 16),
                      label: const Text('GPS Map Player'),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: kBlue,
                        foregroundColor: Colors.white,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(8),
                        ),
                      ),
                    ),
                    ElevatedButton.icon(
                      onPressed: () => _openExternalUrl(
                        context,
                        '${widget.baseUrl}/api/master_csv',
                      ),
                      icon: const Icon(Icons.table_chart_outlined, size: 16),
                      label: const Text('Master Excel (.csv)'),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: kGreen,
                        foregroundColor: Colors.white,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(8),
                        ),
                      ),
                    ),
                    OutlinedButton.icon(
                      onPressed: _loading ? null : _fetchFiles,
                      icon: const Icon(Icons.refresh, size: 16),
                      label: const Text('Refresh'),
                      style: OutlinedButton.styleFrom(
                        foregroundColor: c.textPrimary,
                        backgroundColor: c.inner,
                        side: BorderSide(color: c.border),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(8),
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ),
            const SizedBox(height: 16),

            // Filter Row 1: Type chips
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                _filterChip(
                  'All ($totalAll)',
                  _typeFilter == 'All',
                  () => setState(() => _typeFilter = 'All'),
                ),
                _filterChip(
                  'Videos ($totalVideos)',
                  _typeFilter == 'Videos',
                  () => setState(() => _typeFilter = 'Videos'),
                ),
                _filterChip(
                  'Images ($totalImages)',
                  _typeFilter == 'Images',
                  () => setState(() => _typeFilter = 'Images'),
                ),
              ],
            ),
            const SizedBox(height: 8),

            // Filter Row 2: GPS chips
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: ['All GPS', 'GPS OK', 'Partial', 'No fix / No log']
                  .map(
                    (g) => _filterChip(
                      g,
                      _gpsFilter == g,
                      () => setState(() => _gpsFilter = g),
                    ),
                  )
                  .toList(),
            ),
            const SizedBox(height: 10),

            // Filter Row 3: Date picker, Dropdown All Dates (N), Today, Sort toggle, Clear
            Wrap(
              spacing: 8,
              runSpacing: 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                SizedBox(
                  width: 155,
                  child: TextField(
                    controller: _dateInputCtrl,
                    readOnly: true,
                    onTap: _pickDate,
                    style: TextStyle(fontSize: 13, color: c.textPrimary),
                    decoration: InputDecoration(
                      hintText: 'dd-mm-yyyy',
                      hintStyle: TextStyle(color: c.textMuted, fontSize: 12),
                      suffixIcon: Icon(
                        Icons.calendar_today_outlined,
                        size: 16,
                        color: c.textMuted,
                      ),
                      filled: true,
                      fillColor: c.inner,
                      isDense: true,
                      contentPadding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 10,
                      ),
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(8),
                        borderSide: BorderSide(color: c.border),
                      ),
                      enabledBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(8),
                        borderSide: BorderSide(color: c.border),
                      ),
                    ),
                  ),
                ),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                  decoration: BoxDecoration(
                    color: c.inner,
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(color: c.border),
                  ),
                  child: DropdownButtonHideUnderline(
                    child: DropdownButton<String>(
                      value: effectiveDropdownValue,
                      dropdownColor: c.card,
                      style: TextStyle(fontSize: 13, color: c.textPrimary),
                      items: dropdownDates.map((d) {
                        final label = d == 'All Dates'
                            ? 'All Dates (${sortedDateKeys.length})'
                            : _formatDateHeading(d);
                        return DropdownMenuItem(value: d, child: Text(label));
                      }).toList(),
                      onChanged: (v) {
                        if (v == null) return;
                        setState(() {
                          _selectedDateKey = v;
                          if (v == 'All Dates') {
                            _pickedDate = null;
                            _dateInputCtrl.clear();
                          } else {
                            final dt = DateTime.tryParse(v);
                            _pickedDate = dt;
                            _dateInputCtrl.text = dt != null
                                ? DateFormat('dd-MM-yyyy').format(dt)
                                : v;
                          }
                        });
                      },
                    ),
                  ),
                ),
                OutlinedButton(
                  onPressed: _applyToday,
                  style: OutlinedButton.styleFrom(
                    foregroundColor: c.textPrimary,
                    backgroundColor: c.inner,
                    side: BorderSide(color: c.border),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(8),
                    ),
                  ),
                  child: const Text('Today'),
                ),
                OutlinedButton.icon(
                  onPressed: () => setState(() => _sortNewest = !_sortNewest),
                  icon: Icon(
                    _sortNewest ? Icons.arrow_downward : Icons.arrow_upward,
                    size: 15,
                  ),
                  label: Text(_sortNewest ? 'Newest' : 'Oldest'),
                  style: OutlinedButton.styleFrom(
                    foregroundColor: c.textPrimary,
                    backgroundColor: c.inner,
                    side: BorderSide(color: c.border),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(8),
                    ),
                  ),
                ),
                OutlinedButton(
                  onPressed: _clearFilters,
                  style: OutlinedButton.styleFrom(
                    foregroundColor: c.textMuted,
                    backgroundColor: c.inner,
                    side: BorderSide(color: c.border),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(8),
                    ),
                  ),
                  child: const Text('Clear'),
                ),
              ],
            ),
            const SizedBox(height: 10),

            // Filter Row 4: Full-width search input
            TextField(
              controller: _searchCtrl,
              style: TextStyle(fontSize: 13, color: c.textPrimary),
              decoration: InputDecoration(
                hintText: 'Search filename or time (e.g. 12-32)',
                hintStyle: TextStyle(color: c.textMuted, fontSize: 13),
                prefixIcon: Icon(Icons.search, size: 18, color: c.textMuted),
                suffixIcon: _query.isNotEmpty
                    ? IconButton(
                        icon: Icon(Icons.clear, size: 16, color: c.textMuted),
                        onPressed: () {
                          _searchCtrl.clear();
                          setState(() => _query = '');
                        },
                      )
                    : null,
                filled: true,
                fillColor: c.inner,
                isDense: true,
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(8),
                  borderSide: BorderSide(color: c.border),
                ),
                enabledBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(8),
                  borderSide: BorderSide(color: c.border),
                ),
              ),
              onChanged: (v) => setState(() => _query = v),
            ),
            const SizedBox(height: 10),

            // Summary line
            Text(
              'Showing ${filtered.length} of $totalAll ($filteredVideos videos, $filteredImages images) • Total recorded: ${_formatHourMin(totalSecs)}',
              style: TextStyle(fontSize: 12, color: c.textMuted),
            ),
            const SizedBox(height: 12),

            // Batch Upload Bar
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              decoration: BoxDecoration(
                color: c.inner,
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: c.border),
              ),
              child: Wrap(
                alignment: WrapAlignment.spaceBetween,
                crossAxisAlignment: WrapCrossAlignment.center,
                spacing: 12,
                runSpacing: 8,
                children: [
                  Text(
                    _selected.isEmpty
                        ? 'Tick videos to upload them to the cloud'
                        : '${_selected.length} selected',
                    style: TextStyle(
                      fontSize: 13,
                      color: _selected.isEmpty ? c.textMuted : c.textPrimary,
                      fontWeight: _selected.isEmpty
                          ? FontWeight.w400
                          : FontWeight.w600,
                    ),
                  ),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      OutlinedButton(
                        onPressed: () => _selectAllNotUploaded(filtered),
                        style: OutlinedButton.styleFrom(
                          foregroundColor: c.textPrimary,
                          side: BorderSide(color: c.border),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(8),
                          ),
                        ),
                        child: const Text('Select all not uploaded'),
                      ),
                      OutlinedButton(
                        onPressed: _selected.isEmpty
                            ? null
                            : () => setState(() => _selected.clear()),
                        style: OutlinedButton.styleFrom(
                          foregroundColor: c.textMuted,
                          side: BorderSide(color: c.border),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(8),
                          ),
                        ),
                        child: const Text('Clear'),
                      ),
                      ElevatedButton.icon(
                        onPressed: (_selected.isEmpty || _busyBatch)
                            ? null
                            : _queueSelectedUploads,
                        icon: const Icon(Icons.cloud_upload_outlined, size: 16),
                        label: const Text('Upload selected'),
                        style: ElevatedButton.styleFrom(
                          backgroundColor: kBlue,
                          foregroundColor: Colors.white,
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(8),
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
            const SizedBox(height: 16),

            // Date-grouped table
            if (_loading)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 48),
                child: Center(child: CircularProgressIndicator()),
              )
            else if (grouped.isEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 48),
                child: Center(
                  child: Text(
                    'No files match your filters.',
                    style: TextStyle(color: c.textMuted),
                  ),
                ),
              )
            else
              ...grouped.entries.map((entry) {
                final dateHeading = _formatDateHeading(entry.key);
                final rows = entry.value;
                final dayVids = rows.where(_isVideoFile).length;
                final daySecs = rows.fold<int>(
                  0,
                  (sum, f) => sum + _durationToSeconds(f['duration']),
                );

                return Padding(
                  padding: const EdgeInsets.only(bottom: 18),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      // Blue left-bordered date header bar
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 14,
                          vertical: 10,
                        ),
                        decoration: BoxDecoration(
                          color: c.dateHeaderBg,
                          border: const Border(
                            left: BorderSide(color: kBlueBright, width: 3.5),
                          ),
                          borderRadius: const BorderRadius.only(
                            topRight: Radius.circular(8),
                            bottomRight: Radius.circular(8),
                          ),
                        ),
                        child: Wrap(
                          alignment: WrapAlignment.spaceBetween,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          spacing: 8,
                          children: [
                            Text(
                              dateHeading,
                              style: TextStyle(
                                fontSize: 14,
                                fontWeight: FontWeight.w800,
                                color: c.textPrimary,
                              ),
                            ),
                            Text(
                              '$dayVids videos • ${_formatMinSec(daySecs)} recorded',
                              style: TextStyle(
                                fontSize: 12,
                                color: c.textMuted,
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 6),

                      // Horizontal scrollable table
                      SingleChildScrollView(
                        scrollDirection: Axis.horizontal,
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(minWidth: 1060),
                          child: Container(
                            decoration: BoxDecoration(
                              border: Border.all(color: c.border),
                              borderRadius: BorderRadius.circular(10),
                            ),
                            child: ClipRRect(
                              borderRadius: BorderRadius.circular(9),
                              child: Column(
                                children: [
                                  // Table Header
                                  Container(
                                    color: c.tableHeaderBg,
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 12,
                                      vertical: 10,
                                    ),
                                    child: Row(
                                      children: [
                                        _headerCell('TIME', 108, c),
                                        _headerCell('FILE NAME', 270, c),
                                        _headerCell('DURATION', 100, c),
                                        _headerCell('SIZE', 84, c),
                                        _headerCell('RESOLUTION', 140, c),
                                        _headerCell('GPS', 105, c),
                                        _headerCell('CLOUD', 125, c),
                                        _headerCell('ACTIONS', 225, c),
                                      ],
                                    ),
                                  ),
                                  ...rows.map((item) => _buildFileRow(item, c)),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                );
              }),
          ],
        ),
      ),
    );
  }

  Widget _headerCell(String text, double width, _AppColors c) {
    return SizedBox(
      width: width,
      child: Text(
        text,
        style: TextStyle(
          fontSize: 11,
          fontWeight: FontWeight.w800,
          letterSpacing: 0.6,
          color: c.textMuted,
        ),
      ),
    );
  }

  Widget _buildFileRow(Map<String, dynamic> item, _AppColors c) {
    final name = (item['name'] ?? '').toString();
    final size = (item['size'] ?? '--').toString();
    final meta = (item['meta'] ?? '').toString();
    final durSecs = _durationToSeconds(item['duration']);
    final durText = isDurationPresent(item) ? _formatMinSec(durSecs) : '--';
    final isVideo = _isVideoFile(item);
    final isSelected = _selected.contains(name);
    final uploading = _isUploadActive(item);

    return Container(
      decoration: BoxDecoration(
        color: isSelected
            ? kBlue.withValues(alpha: 0.08)
            : Colors.transparent,
        border: Border(top: BorderSide(color: c.border)),
      ),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      child: Row(
        children: [
          // TIME in blue
          SizedBox(
            width: 108,
            child: Text(
              _formatTime12h(item),
              style: const TextStyle(
                fontSize: 12,
                color: kBlueBright,
                fontWeight: FontWeight.w600,
                fontFeatures: [FontFeature.tabularFigures()],
              ),
            ),
          ),

          // Checkbox + bold FILE NAME
          SizedBox(
            width: 270,
            child: Row(
              children: [
                if (isVideo)
                  SizedBox(
                    width: 28,
                    height: 28,
                    child: Checkbox(
                      value: isSelected,
                      onChanged: (v) {
                        setState(() {
                          if (v == true) {
                            _selected.add(name);
                          } else {
                            _selected.remove(name);
                          }
                        });
                      },
                    ),
                  )
                else
                  const SizedBox(width: 28),
                const SizedBox(width: 4),
                Expanded(
                  child: Text(
                    name,
                    style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w700,
                      color: c.textPrimary,
                    ),
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ],
            ),
          ),

          // DURATION with clock icon
          SizedBox(
            width: 100,
            child: Row(
              children: [
                Icon(Icons.access_time, size: 13, color: c.textMuted),
                const SizedBox(width: 4),
                Expanded(
                  child: Text(
                    durText,
                    style: TextStyle(
                      fontSize: 12,
                      color: c.textPrimary,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ],
            ),
          ),

          // SIZE
          SizedBox(
            width: 84,
            child: Text(
              size,
              style: TextStyle(fontSize: 12, color: c.textMuted),
              overflow: TextOverflow.ellipsis,
            ),
          ),

          // RESOLUTION in blue
          SizedBox(
            width: 140,
            child: Text(
              meta.isNotEmpty ? meta : (isVideo ? '1920x1080' : 'Image'),
              style: const TextStyle(
                fontSize: 12,
                color: kBlueBright,
                fontWeight: FontWeight.w600,
              ),
              overflow: TextOverflow.ellipsis,
            ),
          ),

          // GPS badge
          SizedBox(
            width: 105,
            child: Align(
              alignment: Alignment.centerLeft,
              child: _gpsBadge(item),
            ),
          ),

          // CLOUD badge (+ optional cancel icon if uploading)
          SizedBox(
            width: 125,
            child: Row(
              children: [
                Flexible(child: _cloudBadge(item)),
                if (uploading)
                  IconButton(
                    tooltip: 'Cancel upload',
                    padding: EdgeInsets.zero,
                    constraints: const BoxConstraints(
                      minWidth: 24,
                      minHeight: 24,
                    ),
                    icon: const Icon(
                      Icons.close,
                      size: 14,
                      color: kAmber,
                    ),
                    onPressed: () => _cancelUpload(name),
                  ),
              ],
            ),
          ),

          // ACTIONS: View (blue), Download (dark), Delete (red)
          SizedBox(
            width: 225,
            child: Row(
              children: [
                ElevatedButton(
                  onPressed: () {
                    if (isVideo) {
                      Navigator.push(
                        context,
                        MaterialPageRoute(
                          builder: (_) => GpsMapScreen(
                            baseUrl: widget.baseUrl,
                            clipName: name,
                          ),
                        ),
                      );
                    } else {
                      _openExternalUrl(
                        context,
                        '${widget.baseUrl}/captures/${Uri.encodeComponent(name)}',
                      );
                    }
                  },
                  style: ElevatedButton.styleFrom(
                    backgroundColor: kBlue,
                    foregroundColor: Colors.white,
                    padding: const EdgeInsets.symmetric(horizontal: 10),
                    minimumSize: const Size(0, 30),
                    textStyle: const TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w700,
                    ),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(6),
                    ),
                  ),
                  child: const Text('View'),
                ),
                const SizedBox(width: 6),
                OutlinedButton(
                  onPressed: () => _openExternalUrl(
                    context,
                    '${widget.baseUrl}/captures/${Uri.encodeComponent(name)}',
                  ),
                  style: OutlinedButton.styleFrom(
                    backgroundColor: c.inner,
                    foregroundColor: c.textPrimary,
                    side: BorderSide(color: c.border),
                    padding: const EdgeInsets.symmetric(horizontal: 10),
                    minimumSize: const Size(0, 30),
                    textStyle: const TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                    ),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(6),
                    ),
                  ),
                  child: const Text('Download'),
                ),
                const SizedBox(width: 6),
                ElevatedButton(
                  onPressed: () => _confirmAndDelete(name),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: kRed,
                    foregroundColor: Colors.white,
                    padding: const EdgeInsets.symmetric(horizontal: 10),
                    minimumSize: const Size(0, 30),
                    textStyle: const TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w700,
                    ),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(6),
                    ),
                  ),
                  child: const Text('Delete'),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  bool isDurationPresent(Map<String, dynamic> item) {
    final d = item['duration'];
    return d != null && d.toString().trim().isNotEmpty && _isVideoFile(item);
  }
}

// ---------------------------------------------------------------------------
// 3. GPS MAP PLAYER SCREEN (/gps equivalent)
// ---------------------------------------------------------------------------
class GpsMapScreen extends StatefulWidget {
  final String baseUrl;
  final String clipName;

  const GpsMapScreen({
    super.key,
    required this.baseUrl,
    required this.clipName,
  });

  @override
  State<GpsMapScreen> createState() => _GpsMapScreenState();
}

class _GpsMapScreenState extends State<GpsMapScreen> {
  List<LatLng> _routePoints = [];
  bool _loading = true;
  double _maxSpeed = 0;
  double _avgSpeed = 0;
  String _distance = '';

  @override
  void initState() {
    super.initState();
    _loadGpsPoints();
  }

  Future<void> _loadGpsPoints() async {
    try {
      final res = await http
          .get(
            Uri.parse(
              '${widget.baseUrl}/api/gps?file=${Uri.encodeComponent(widget.clipName)}',
            ),
          )
          .timeout(const Duration(seconds: 8));
      if (res.statusCode == 200) {
        final data = jsonDecode(res.body);
        final points = data is List
            ? data
            : (data is Map ? (data['points'] ?? []) : []);
        final coords = <LatLng>[];
        double maxSpd = 0;
        double sumSpd = 0;
        int spdCount = 0;

        for (final p in points as Iterable) {
          if (p is! Map) continue;
          final lat = _asDouble(p['lat'], double.nan);
          final lon = _asDouble(p['lon'], double.nan);
          final spd = _asDouble(p['speed_kmh'] ?? p['speed'], 0.0);
          if (!lat.isNaN && !lon.isNaN && lat != 0 && lon != 0) {
            coords.add(LatLng(lat, lon));
            if (spd > maxSpd) maxSpd = spd;
            sumSpd += spd;
            spdCount++;
          }
        }

        if (data is Map && data['summary'] is Map) {
          final s = data['summary'] as Map;
          if (s['max_speed'] != null) {
            maxSpd = _asDouble(s['max_speed'], maxSpd);
          }
          if (s['avg_speed'] != null) {
            _avgSpeed = _asDouble(s['avg_speed'], 0);
          }
          final dist = s['distance_km'] ?? s['distance'];
          if (dist != null) _distance = '$dist km';
        }
        if (_avgSpeed == 0 && spdCount > 0) _avgSpeed = sumSpd / spdCount;

        if (!mounted) return;
        setState(() {
          _routePoints = coords;
          _maxSpeed = maxSpd;
          _loading = false;
        });
        return;
      }
    } catch (_) {}
    if (mounted) setState(() => _loading = false);
  }

  @override
  Widget build(BuildContext context) {
    final c = _AppColors.of(context);
    final center = _routePoints.isNotEmpty
        ? _routePoints.first
        : const LatLng(18.1067, 83.3956);

    return Scaffold(
      backgroundColor: c.bg,
      appBar: AppBar(
        backgroundColor: c.card,
        foregroundColor: c.textPrimary,
        title: Text(widget.clipName, style: const TextStyle(fontSize: 14)),
        actions: [
          IconButton(
            tooltip: 'Open in Browser /gps Player',
            icon: const Icon(Icons.open_in_browser),
            onPressed: () => _openExternalUrl(
              context,
              '${widget.baseUrl}/gps?file=${Uri.encodeComponent(widget.clipName)}',
            ),
          ),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : Column(
              children: [
                Expanded(
                  child: FlutterMap(
                    options: MapOptions(initialCenter: center, initialZoom: 15),
                    children: [
                      TileLayer(
                        urlTemplate:
                            'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
                        userAgentPackageName: 'com.lonrix.dashcam',
                      ),
                      if (_routePoints.isNotEmpty)
                        PolylineLayer(
                          polylines: [
                            Polyline(
                              points: _routePoints,
                              strokeWidth: 4,
                              color: kBlueBright,
                            ),
                          ],
                        ),
                      if (_routePoints.isNotEmpty)
                        MarkerLayer(
                          markers: [
                            Marker(
                              point: _routePoints.first,
                              width: 32,
                              height: 32,
                              child: const Icon(
                                Icons.location_on,
                                color: kGreenBright,
                                size: 32,
                              ),
                            ),
                            Marker(
                              point: _routePoints.last,
                              width: 32,
                              height: 32,
                              child: const Icon(
                                Icons.flag,
                                color: kRedBright,
                                size: 28,
                              ),
                            ),
                          ],
                        ),
                    ],
                  ),
                ),
                Container(
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                    color: c.card,
                    border: Border(top: BorderSide(color: c.border)),
                  ),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceAround,
                    children: [
                      _MapStat('GPS POINTS', '${_routePoints.length}', c),
                      _MapStat(
                        'MAX SPEED',
                        '${_maxSpeed.toStringAsFixed(1)} km/h',
                        c,
                        color: kBlueBright,
                      ),
                      _MapStat(
                        'AVG SPEED',
                        '${_avgSpeed.toStringAsFixed(1)} km/h',
                        c,
                      ),
                      if (_distance.isNotEmpty)
                        _MapStat('DISTANCE', _distance, c),
                    ],
                  ),
                ),
              ],
            ),
    );
  }
}

class _MapStat extends StatelessWidget {
  final String label;
  final String value;
  final _AppColors c;
  final Color? color;

  const _MapStat(this.label, this.value, this.c, {this.color});

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(label, style: TextStyle(fontSize: 10, color: c.textMuted)),
        const SizedBox(height: 2),
        Text(
          value,
          style: TextStyle(
            fontSize: 15,
            fontWeight: FontWeight.bold,
            color: color ?? c.textPrimary,
          ),
        ),
      ],
    );
  }
}

// ---------------------------------------------------------------------------
// 4. SETTINGS TAB
// ---------------------------------------------------------------------------
class SettingsScreen extends StatefulWidget {
  final String baseUrl;
  final Future<void> Function(String) onSaveUrl;

  const SettingsScreen({
    super.key,
    required this.baseUrl,
    required this.onSaveUrl,
  });

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  late final TextEditingController _urlCtrl;
  String _resolution = '1920x1080';
  int _fps = 5;
  int _loopMinutes = 30;
  bool _loadingCfg = true;
  bool _savingCfg = false;

  @override
  void initState() {
    super.initState();
    _urlCtrl = TextEditingController(text: widget.baseUrl);
    _fetchCurrentConfig();
  }

  @override
  void dispose() {
    _urlCtrl.dispose();
    super.dispose();
  }

  Future<void> _fetchCurrentConfig() async {
    setState(() => _loadingCfg = true);
    try {
      final res = await http
          .get(Uri.parse('${widget.baseUrl}/api/status'))
          .timeout(const Duration(seconds: 4));
      if (res.statusCode == 200) {
        final d = jsonDecode(res.body) as Map<String, dynamic>;
        final cfg = d['config'] is Map
            ? Map<String, dynamic>.from(d['config'] as Map)
            : const <String, dynamic>{};
        final w = _asInt(cfg['width'], 0);
        final h = _asInt(cfg['height'], 0);
        final resStr = (w > 0 && h > 0) ? '${w}x$h' : _resolution;
        final fps = _asInt(cfg['fps'], _fps);
        final loop = _asInt(cfg['loop_minutes'], _loopMinutes);
        if (!mounted) return;
        setState(() {
          if (kResolutions.contains(resStr)) _resolution = resStr;
          if (kFpsOptions.contains(fps)) _fps = fps;
          if (kLoopOptions.contains(loop)) _loopMinutes = loop;
          _loadingCfg = false;
        });
        return;
      }
    } catch (_) {}
    if (mounted) setState(() => _loadingCfg = false);
  }

  Future<void> _saveAndRestartStream() async {
    if (_savingCfg) return;
    final parts = _resolution.split('x');
    final w = int.parse(parts[0]);
    final h = int.parse(parts[1]);

    setState(() => _savingCfg = true);
    try {
      final res = await http
          .post(
            Uri.parse('${widget.baseUrl}/api/config'),
            headers: {'Content-Type': 'application/json'},
            body: jsonEncode({
              'width': w,
              'height': h,
              'fps': _fps,
              'loop_minutes': _loopMinutes,
            }),
          )
          .timeout(const Duration(seconds: 8));
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            res.statusCode == 200
                ? 'Settings saved & stream restarting!'
                : 'Config update returned ${res.statusCode}',
          ),
        ),
      );
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Failed to save settings: $e')),
        );
      }
    } finally {
      if (mounted) setState(() => _savingCfg = false);
    }
  }

  Future<void> _confirmPowerAction(
    String endpoint,
    String title,
    String body,
    Color btnColor,
  ) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('$title?'),
        content: Text(body),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: btnColor),
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(title),
          ),
        ],
      ),
    );
    if (ok != true) return;
    try {
      final res = await http
          .post(Uri.parse('${widget.baseUrl}$endpoint'))
          .timeout(const Duration(seconds: 5));
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            res.statusCode == 200
                ? '$title command sent!'
                : '$title returned ${res.statusCode}',
          ),
        ),
      );
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('$title failed: $e')),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = _AppColors.of(context);
    return ListView(
      padding: const EdgeInsets.all(20),
      children: [
        // 1. Dashcam Server Address
        _DarkPanelCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Dashcam Server Address',
                style: TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w800,
                  color: c.textPrimary,
                ),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: _urlCtrl,
                style: TextStyle(color: c.textPrimary, fontSize: 13),
                decoration: InputDecoration(
                  hintText: kDefaultBaseUrl,
                  filled: true,
                  fillColor: c.inner,
                  isDense: true,
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(8),
                    borderSide: BorderSide(color: c.border),
                  ),
                  enabledBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(8),
                    borderSide: BorderSide(color: c.border),
                  ),
                ),
              ),
              const SizedBox(height: 10),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: kServerPresets.map((p) {
                  final active = _urlCtrl.text.trim() == p['url'];
                  return ActionChip(
                    label: Text(
                      p['label']!,
                      style: TextStyle(
                        fontSize: 12,
                        color: active ? Colors.white : c.textPrimary,
                      ),
                    ),
                    backgroundColor: active ? kBlue : c.inner,
                    side: BorderSide(color: active ? kBlueBright : c.border),
                    onPressed: () => setState(() => _urlCtrl.text = p['url']!),
                  );
                }).toList(),
              ),
              const SizedBox(height: 12),
              ElevatedButton.icon(
                onPressed: () async {
                  await widget.onSaveUrl(_urlCtrl.text);
                  if (context.mounted) {
                    ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(content: Text('Dashcam address saved!')),
                    );
                  }
                },
                icon: const Icon(Icons.save, size: 17),
                label: const Text('Save & Connect'),
                style: ElevatedButton.styleFrom(
                  backgroundColor: kBlue,
                  foregroundColor: Colors.white,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(8),
                  ),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 14),

        // 2. Camera & Dashcam Settings
        _DarkPanelCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      'Camera & Dashcam Settings',
                      style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w800,
                        color: c.textPrimary,
                      ),
                    ),
                  ),
                  IconButton(
                    tooltip: 'Reload config',
                    onPressed: _loadingCfg ? null : _fetchCurrentConfig,
                    icon: Icon(Icons.refresh, color: c.textMuted, size: 20),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              DropdownButtonFormField<String>(
                value: _resolution,
                dropdownColor: c.card,
                style: TextStyle(color: c.textPrimary, fontSize: 13),
                decoration: InputDecoration(
                  labelText: 'Resolution',
                  filled: true,
                  fillColor: c.inner,
                  isDense: true,
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(8),
                    borderSide: BorderSide(color: c.border),
                  ),
                  enabledBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(8),
                    borderSide: BorderSide(color: c.border),
                  ),
                ),
                items: kResolutions
                    .map((r) => DropdownMenuItem(value: r, child: Text(r)))
                    .toList(),
                onChanged: (v) {
                  if (v != null) setState(() => _resolution = v);
                },
              ),
              const SizedBox(height: 12),
              DropdownButtonFormField<int>(
                value: _fps,
                dropdownColor: c.card,
                style: TextStyle(color: c.textPrimary, fontSize: 13),
                decoration: InputDecoration(
                  labelText: 'FPS',
                  filled: true,
                  fillColor: c.inner,
                  isDense: true,
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(8),
                    borderSide: BorderSide(color: c.border),
                  ),
                  enabledBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(8),
                    borderSide: BorderSide(color: c.border),
                  ),
                ),
                items: kFpsOptions
                    .map((f) => DropdownMenuItem(value: f, child: Text('$f')))
                    .toList(),
                onChanged: (v) {
                  if (v != null) setState(() => _fps = v);
                },
              ),
              const SizedBox(height: 12),
              DropdownButtonFormField<int>(
                value: _loopMinutes,
                dropdownColor: c.card,
                style: TextStyle(color: c.textPrimary, fontSize: 13),
                decoration: InputDecoration(
                  labelText: 'Loop Segment (min)',
                  filled: true,
                  fillColor: c.inner,
                  isDense: true,
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(8),
                    borderSide: BorderSide(color: c.border),
                  ),
                  enabledBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(8),
                    borderSide: BorderSide(color: c.border),
                  ),
                ),
                items: kLoopOptions
                    .map(
                      (m) => DropdownMenuItem(
                        value: m,
                        child: Text('$m min'),
                      ),
                    )
                    .toList(),
                onChanged: (v) {
                  if (v != null) setState(() => _loopMinutes = v);
                },
              ),
              const SizedBox(height: 14),
              ElevatedButton.icon(
                onPressed: _savingCfg ? null : _saveAndRestartStream,
                icon: const Icon(Icons.check_circle_outline, size: 17),
                label: Text(
                  _savingCfg ? 'Saving...' : 'Save & Restart Stream',
                ),
                style: ElevatedButton.styleFrom(
                  backgroundColor: kGreen,
                  foregroundColor: Colors.white,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 18,
                    vertical: 12,
                  ),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(8),
                  ),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 14),

        // 3. Power Control / CM5 System Controls
        _DarkPanelCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Power Control / CM5 System Controls',
                style: TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w800,
                  color: c.textPrimary,
                ),
              ),
              const SizedBox(height: 12),
              Wrap(
                spacing: 12,
                runSpacing: 10,
                children: [
                  ElevatedButton.icon(
                    onPressed: () => _confirmPowerAction(
                      '/api/reboot',
                      'Reboot CM5',
                      'Reboot the CM5 dashcam unit? Live stream and recording will briefly stop.',
                      Colors.amber.shade800,
                    ),
                    icon: const Icon(Icons.restart_alt, size: 18),
                    label: const Text('Reboot CM5'),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: kAmber,
                      foregroundColor: Colors.black,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 18,
                        vertical: 12,
                      ),
                      textStyle: const TextStyle(fontWeight: FontWeight.w700),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(8),
                      ),
                    ),
                  ),
                  ElevatedButton.icon(
                    onPressed: () => _confirmPowerAction(
                      '/api/shutdown',
                      'Shutdown CM5',
                      'Power off the CM5 dashcam unit? You will need a physical power cycle to turn it back on.',
                      kRed,
                    ),
                    icon: const Icon(Icons.power_settings_new, size: 18),
                    label: const Text('Shutdown CM5'),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: kRed,
                      foregroundColor: Colors.white,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 18,
                        vertical: 12,
                      ),
                      textStyle: const TextStyle(fontWeight: FontWeight.w700),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(8),
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ],
    );
  }
}
