import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';
import 'package:url_launcher/url_launcher.dart';
import '../../../core/localization/app_strings.dart';
import '../../../core/network/platform_features_repository.dart';
import '../../../core/network/road_routing_service.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/utils/session_manager.dart';
import '../../../core/widgets/platform_feature_dialogs.dart';
import '../../../core/widgets/trip_history_sheet.dart';
import '../../../core/widgets/vehicle_docs_dialog.dart';
import '../../alerts/models/safety_alert.dart';
import '../data/tracking_repository.dart';
import '../models/student_stop.dart';
import '../models/trip_telemetry.dart';

class LiveTrackingScreen extends StatefulWidget {
  final SessionManager sessionManager;
  final TrackingRepository? repository;
  final RoadRoutingService? routingService;

  const LiveTrackingScreen({
    super.key,
    required this.sessionManager,
    this.repository,
    this.routingService,
  });

  @override
  State<LiveTrackingScreen> createState() => _LiveTrackingScreenState();
}

class _LiveTrackingScreenState extends State<LiveTrackingScreen> {
  late final TrackingRepository _repository;
  late final RoadRoutingService _routingService;
  final PlatformFeaturesRepository _platformRepo = PlatformFeaturesRepository();
  final _mapController = MapController();

  TripTelemetry? _telemetry;
  List<StudentStop> _stops = [];
  List<LatLng>? _roadPath;
  ArrivalEstimateResult? _nextStopArrival;
  bool _hasActiveTrip = true;
  bool _isLoading = true;
  bool _isPanelExpanded = true;

  // US-09 Early Absence state
  String? _activeAbsenceChild;
  String? _activeAbsenceReasonKey;

  // US-14 Service Rating state
  int? _submittedRating;

  @override
  void initState() {
    super.initState();
    _repository = widget.repository ?? TrackingRepository();
    _routingService = widget.routingService ?? RoadRoutingService.instance;
    _loadTrackingData();
  }

  void _fitCameraToRoute() {
    if (!mounted) return;
    final pts = <LatLng>[
      if (_telemetry != null)
        LatLng(_telemetry!.currentLatitude, _telemetry!.currentLongitude),
      ..._stops.map((s) => LatLng(s.latitude, s.longitude)),
    ];
    if (pts.length < 2) return;
    try {
      _mapController.fitCamera(
        CameraFit.bounds(
          bounds: LatLngBounds.fromPoints(pts),
          padding: EdgeInsets.fromLTRB(40, 60, 40, _isPanelExpanded ? 240 : 96),
        ),
      );
    } catch (_) {}
  }

  Future<void> _loadTrackingData({bool forceRetry = false}) async {
    setState(() => _isLoading = true);
    final token = widget.sessionManager.token ?? '';
    final result = await _repository.getParentActiveTrip(
      token,
      parentId: widget.sessionManager.profileId,
      userId: widget.sessionManager.userId,
      sessionManager: widget.sessionManager,
    );

    final sortedStops = result.stops.toList()
      ..sort((a, b) => a.order.compareTo(b.order));

    List<LatLng>? roadPath;
    ArrivalEstimateResult? arrival;
    if (result.hasActiveTrip) {
      final routePts = sortedStops.length >= 2
          ? sortedStops.map((s) => LatLng(s.latitude, s.longitude)).toList()
          : [
              if (result.telemetry != null)
                LatLng(result.telemetry!.currentLatitude, result.telemetry!.currentLongitude),
              ...sortedStops.map((s) => LatLng(s.latitude, s.longitude)),
            ];
      if (routePts.length >= 2) {
        final road = await _routingService.getRoadRoute(routePts, forceRetry: forceRetry);
        roadPath = road?.path;
      }

      final nextStop = sortedStops.where((s) => !s.isPickedUp).firstOrNull;
      if (nextStop != null && result.telemetry != null) {
        arrival = await _routingService.estimateArrival(
          LatLng(result.telemetry!.currentLatitude, result.telemetry!.currentLongitude),
          LatLng(nextStop.latitude, nextStop.longitude),
        );
      }
    }

    if (mounted) {
      setState(() {
        _hasActiveTrip = result.hasActiveTrip;
        _telemetry = result.telemetry;
        _stops = sortedStops;
        _roadPath = roadPath;
        _nextStopArrival = arrival;
        _isLoading = false;
      });
      WidgetsBinding.instance.addPostFrameCallback((_) => _fitCameraToRoute());
    }
  }

  void _showDriverVehicleSheet() {
    showModalBottomSheet(
      context: context,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(24))),
      builder: (ctx) => Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Center(
              child: Container(
                width: 40,
                height: 4,
                decoration: BoxDecoration(color: Colors.grey.shade300, borderRadius: BorderRadius.circular(2)),
              ),
            ),
            const SizedBox(height: 16),
            Row(
              children: [
                Container(
                  padding: const EdgeInsets.all(8),
                  decoration: BoxDecoration(
                    color: AppTheme.primaryNavy.withValues(alpha: 0.1),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: const Icon(Icons.verified_user, color: AppTheme.primaryNavy),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    AppStrings.tr('tracking_vehicle_sheet_title'),
                    style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 17, color: AppTheme.primaryNavy),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 16),
            _buildVehicleDetailRow(
              Icons.directions_bus,
              AppStrings.tr('tracking_vehicle_unit_label'),
              _telemetry?.vehicleModel ?? AppStrings.tr('tracking_vehicle_unit_val'),
            ),
            _buildVehicleDetailRow(
              Icons.confirmation_number_outlined,
              AppStrings.tr('tracking_vehicle_plate_label'),
              _telemetry?.vehiclePlate ?? 'ABC-123',
            ),
            _buildVehicleDetailRow(
              Icons.palette_outlined,
              AppStrings.tr('tracking_vehicle_color_label'),
              AppStrings.tr('tracking_vehicle_color_val'),
            ),
            _buildVehicleDetailRow(
              Icons.badge_outlined,
              AppStrings.tr('tracking_vehicle_driver_label'),
              '${_telemetry?.driverName ?? "Carlos Ramirez"} · Lic. ${_telemetry?.driverLicenseCategory ?? "A-IIIa"} (${_telemetry?.driverLicense ?? "Q-44556677"})',
            ),
            _buildVehicleDetailRow(
              Icons.security,
              AppStrings.tr('tracking_vehicle_soat_label'),
              (_telemetry?.soatPolicy != null && _telemetry!.soatPolicy!.isNotEmpty)
                  ? '${_telemetry?.soatInsurer ?? "Rímac Seguros"} · ${_telemetry!.soatPolicy} (${_formatExpiry(_telemetry?.soatExpiresAt)})'
                  : AppStrings.tr('tracking_vehicle_soat_val'),
            ),
            _buildVehicleDetailRow(
              Icons.phone_android,
              AppStrings.tr('tracking_vehicle_phone_label'),
              _telemetry?.driverPhone ?? '+51 987 654 321',
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton.icon(
                    style: OutlinedButton.styleFrom(
                      foregroundColor: AppTheme.primaryNavy,
                      side: const BorderSide(color: AppTheme.primaryNavy),
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                      padding: const EdgeInsets.symmetric(vertical: 12),
                    ),
                    icon: const Icon(Icons.verified_user_outlined, size: 18),
                    label: Text(
                      AppStrings.tr('docs_view_verify_btn'),
                      style: const TextStyle(fontSize: 12, fontWeight: FontWeight.bold),
                    ),
                    onPressed: () {
                      Navigator.pop(ctx);
                      _openVehicleDocsDialog();
                    },
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: ElevatedButton.icon(
                    style: ElevatedButton.styleFrom(
                      backgroundColor: AppTheme.primaryNavy,
                      foregroundColor: Colors.white,
                      minimumSize: const Size(0, 44),
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                      padding: const EdgeInsets.symmetric(vertical: 12),
                    ),
                    icon: const Icon(Icons.phone, size: 18),
                    label: Text(
                      AppStrings.tr('tracking_btn_call_driver'),
                      style: const TextStyle(fontSize: 12, fontWeight: FontWeight.bold),
                    ),
                    onPressed: () {
                      Navigator.pop(ctx);
                      _callDriver();
                    },
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildVehicleDetailRow(IconData icon, String label, String value) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 18, color: AppTheme.primaryNavy),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(label, style: const TextStyle(fontSize: 11, color: Colors.grey)),
                Text(value, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _callDriver() async {
    final phoneUri = Uri.parse('tel:+51987654321');
    try {
      if (await canLaunchUrl(phoneUri)) {
        await launchUrl(phoneUri);
      } else {
        await launchUrl(phoneUri, mode: LaunchMode.externalApplication);
      }
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(AppStrings.tr('tracking_calling_snack')),
            backgroundColor: Colors.green,
          ),
        );
      }
    }
  }

  void _showStopsSheet() {
    showModalBottomSheet(
      context: context,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(24))),
      builder: (ctx) => Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Center(
              child: Container(
                width: 40,
                height: 4,
                decoration: BoxDecoration(color: Colors.grey.shade300, borderRadius: BorderRadius.circular(2)),
              ),
            ),
            const SizedBox(height: 14),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Expanded(
                  child: Text(
                    AppStrings.tr('tracking_stops_sheet_title'),
                    style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 17, color: AppTheme.primaryNavy),
                  ),
                ),
                Text(
                  AppStrings.trf('tracking_stops_count', {'count': _stops.length}),
                  style: const TextStyle(fontSize: 12, color: Colors.grey, fontWeight: FontWeight.bold),
                ),
              ],
            ),
            const SizedBox(height: 12),
            Flexible(
              child: ListView.separated(
                shrinkWrap: true,
                itemCount: _stops.length,
                separatorBuilder: (context, index) => const Divider(height: 1),
                itemBuilder: (context, idx) {
                  final stop = _stops[idx];
                  final isSchool = stop.studentName.contains('Colegio') || stop.studentName.contains('School');
                  return ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: CircleAvatar(
                      radius: 16,
                      backgroundColor: isSchool
                          ? Colors.red.shade100
                          : (stop.isPickedUp ? Colors.green.shade100 : Colors.orange.shade100),
                      child: Icon(
                        isSchool ? Icons.school : (stop.isPickedUp ? Icons.check : Icons.person_pin),
                        size: 16,
                        color: isSchool
                            ? Colors.red.shade900
                            : (stop.isPickedUp ? Colors.green.shade900 : Colors.orange.shade900),
                      ),
                    ),
                    title: Text(stop.studentName, style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13)),
                    subtitle: Text(stop.address, style: const TextStyle(fontSize: 11)),
                    trailing: Text(
                      stop.estimatedTime,
                      style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 12, color: AppTheme.primaryNavy),
                    ),
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }

  String _formatExpiry(String? raw) {
    if (raw == null || raw.isEmpty) return '12/2026';
    if (RegExp(r'^\d{4}-\d{2}-\d{2}').hasMatch(raw)) {
      return '${raw.substring(5, 7)}/${raw.substring(0, 4)}';
    }
    if (RegExp(r'^\d{2}/\d{2}/\d{4}$').hasMatch(raw)) {
      return '${raw.substring(3, 5)}/${raw.substring(6, 10)}';
    }
    return raw;
  }

  void _openVehicleDocsDialog() {
    showVehicleDocsDialog(
      context,
      driverName: _telemetry?.driverName ?? 'Carlos Ramirez',
      vehiclePlate: _telemetry?.vehiclePlate ?? 'ABC-123',
      licenseNumber: _telemetry?.driverLicense ?? 'Q-44556677',
      licenseCategory: _telemetry?.driverLicenseCategory ?? 'A-IIIa',
      soatPolicy: _telemetry?.soatPolicy ?? 'SOAT-2026-88412',
      soatExpiry: _formatExpiry(_telemetry?.soatExpiresAt),
    );
  }

  void _openTripHistory() {
    showTripHistorySheet(
      context,
      repository: _repository,
      token: widget.sessionManager.token ?? '',
      allowRating: true,
      onRateTrip: (record, stars, _) {
        if (mounted) {
          setState(() => _submittedRating = stars);
        }
      },
    );
  }

  Future<void> _showReportAbsenceDialog() async {
    final telemetryChildren = _telemetry?.children.map((c) => c.name).toList() ?? const [];
    final derivedChildren = telemetryChildren.isNotEmpty
        ? telemetryChildren
        : _stops
            .map((s) => s.studentName.replaceAll(' (Hijo)', '').trim())
            .where((name) =>
                name.isNotEmpty &&
                !name.toLowerCase().contains('colegio') &&
                !name.toLowerCase().contains('destino') &&
                !name.toLowerCase().contains('parque') &&
                !name.toLowerCase().contains('plaza') &&
                !name.toLowerCase().contains('óvalo'))
            .toList();
    final childOptions = derivedChildren.isNotEmpty ? derivedChildren : ['Mateo Nery', 'Luciana Nery'];
    String selectedChild = childOptions.first;
    String selectedReasonKey = 'absence_reason_medical';
    final notesCtrl = TextEditingController();

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (context, setDialogState) {
          return AlertDialog(
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
            title: Row(
              children: [
                const Icon(Icons.event_busy, color: AppTheme.primaryNavy),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    AppStrings.tr('absence_dialog_title'),
                    style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 17, color: AppTheme.primaryNavy),
                  ),
                ),
              ],
            ),
            content: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  DropdownButtonFormField<String>(
                    initialValue: selectedChild,
                    isExpanded: true,
                    decoration: InputDecoration(
                      labelText: AppStrings.tr('absence_child_label'),
                      border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
                    ),
                    items: childOptions
                        .map((child) => DropdownMenuItem(value: child, child: Text(child)))
                        .toList(),
                    onChanged: (val) {
                      if (val != null) setDialogState(() => selectedChild = val);
                    },
                  ),
                  const SizedBox(height: 12),
                  DropdownButtonFormField<String>(
                    initialValue: selectedReasonKey,
                    isExpanded: true,
                    decoration: InputDecoration(
                      labelText: AppStrings.tr('absence_reason_label'),
                      border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
                    ),
                    items: [
                      'absence_reason_medical',
                      'absence_reason_family',
                      'absence_reason_other',
                    ]
                        .map((key) => DropdownMenuItem(value: key, child: Text(AppStrings.tr(key))))
                        .toList(),
                    onChanged: (val) {
                      if (val != null) setDialogState(() => selectedReasonKey = val);
                    },
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: notesCtrl,
                    maxLines: 2,
                    decoration: InputDecoration(
                      labelText: AppStrings.tr('absence_notes_label'),
                      hintText: AppStrings.tr('absence_notes_hint'),
                      border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
                    ),
                  ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: Text(AppStrings.tr('common_cancel')),
              ),
              ElevatedButton(
                style: ElevatedButton.styleFrom(
                  backgroundColor: AppTheme.primaryNavy,
                  foregroundColor: Colors.white,
                  minimumSize: const Size(0, 40),
                ),
                onPressed: () => Navigator.pop(ctx, true),
                child: Text(AppStrings.tr('absence_submit_btn')),
              ),
            ],
          );
        },
      ),
    );

    if (confirmed == true && mounted) {
      final notes = notesCtrl.text.trim();
      final reasonEs = selectedReasonKey == 'absence_reason_medical'
          ? 'Cita médica'
          : selectedReasonKey == 'absence_reason_family'
              ? 'Viaje familiar'
              : 'Otro motivo';
      final reasonEn = selectedReasonKey == 'absence_reason_medical'
          ? 'Medical appointment'
          : selectedReasonKey == 'absence_reason_family'
              ? 'Family trip'
              : 'Other';

      final matchedChild = _telemetry?.children
          .where((c) => c.name.toLowerCase() == selectedChild.toLowerCase())
          .firstOrNull;

      await _repository.reportEarlyAbsence(
        tripId: _telemetry?.tripId ?? 'TRP-2026-08',
        studentName: selectedChild,
        reason: AppStrings.tr(selectedReasonKey),
        notes: notes,
        token: widget.sessionManager.token ?? '',
        childId: matchedChild?.childId,
        routeId: _telemetry?.routeId,
      );

      SafetyAlert.addAlert(
        title: 'Ausencia Temprana Reportada',
        titleEn: 'Early Absence Reported',
        message: '$selectedChild no abordará hoy ($reasonEs).${notes.isNotEmpty ? ' $notes' : ''}',
        messageEn: '$selectedChild will not board today ($reasonEn).${notes.isNotEmpty ? ' $notes' : ''}',
        type: 'INFO',
      );

      if (mounted) {
        setState(() {
          _activeAbsenceChild = selectedChild;
          _activeAbsenceReasonKey = selectedReasonKey;
        });
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(AppStrings.trf('absence_saved_snack', {'child': selectedChild})),
            backgroundColor: const Color(0xFF10B981),
            behavior: SnackBarBehavior.floating,
          ),
        );
      }
    }
    notesCtrl.dispose();
  }

  Future<void> _showRateServiceDialog() async {
    int selectedStars = _submittedRating ?? 5;
    final commentCtrl = TextEditingController();

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (context, setDialogState) {
          return AlertDialog(
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
            title: Text(
              AppStrings.tr('rate_service_dialog_title'),
              style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 17, color: AppTheme.primaryNavy),
            ),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  _telemetry?.routeName ?? AppStrings.tr('driver_route_title'),
                  style: TextStyle(fontSize: 12, color: Colors.grey.shade700, fontWeight: FontWeight.w600),
                ),
                const SizedBox(height: 12),
                Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: List.generate(5, (index) {
                    final star = index + 1;
                    return IconButton(
                      icon: Icon(
                        star <= selectedStars ? Icons.star_rounded : Icons.star_border_rounded,
                        color: Colors.amber.shade600,
                        size: 32,
                      ),
                      tooltip: '$star',
                      onPressed: () => setDialogState(() => selectedStars = star),
                    );
                  }),
                ),
                const SizedBox(height: 8),
                TextField(
                  controller: commentCtrl,
                  maxLines: 2,
                  decoration: InputDecoration(
                    labelText: AppStrings.tr('rate_service_comment_label'),
                    hintText: AppStrings.tr('rate_service_comment_hint'),
                    border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
                  ),
                ),
              ],
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: Text(AppStrings.tr('common_cancel')),
              ),
              ElevatedButton(
                style: ElevatedButton.styleFrom(
                  backgroundColor: AppTheme.primaryNavy,
                  foregroundColor: Colors.white,
                  minimumSize: const Size(0, 40),
                ),
                onPressed: () => Navigator.pop(ctx, true),
                child: Text(AppStrings.tr('rate_service_submit_btn')),
              ),
            ],
          );
        },
      ),
    );

    if (confirmed == true && mounted) {
      await _repository.submitServiceRating(
        tripId: _telemetry?.tripId ?? 'TRP-2026-08',
        stars: selectedStars,
        comment: commentCtrl.text.trim(),
        token: widget.sessionManager.token ?? '',
      );
      if (mounted) {
        setState(() => _submittedRating = selectedStars);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(AppStrings.trf('rate_service_saved_snack', {'stars': selectedStars})),
            backgroundColor: const Color(0xFF10B981),
            behavior: SnackBarBehavior.floating,
          ),
        );
      }
    }
    commentCtrl.dispose();
  }

  Widget _buildLegendItem(Color color, String text) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 8,
          height: 8,
          decoration: BoxDecoration(color: color, shape: BoxShape.circle),
        ),
        const SizedBox(width: 5),
        Text(text, style: const TextStyle(fontSize: 10, fontWeight: FontWeight.w600)),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final busPos = _telemetry != null
        ? LatLng(_telemetry!.currentLatitude, _telemetry!.currentLongitude)
        : const LatLng(-12.0965, -77.0360);

    return ValueListenableBuilder<AppLanguage>(
      valueListenable: AppStrings.currentLanguage,
      builder: (context, _, _) {
        return Scaffold(
          appBar: AppBar(
            title: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  AppStrings.tr('tracking_title'),
                  style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
                ),
                if (_telemetry != null)
                  Text(
                    _telemetry!.routeName,
                    style: const TextStyle(fontSize: 12, color: Colors.black54, fontWeight: FontWeight.normal),
                  ),
              ],
            ),
            actions: [
              IconButton(
                icon: const Icon(Icons.history_rounded),
                tooltip: AppStrings.tr('trip_history_btn'),
                onPressed: _openTripHistory,
              ),
              IconButton(
                icon: const Icon(Icons.list_alt_rounded),
                tooltip: AppStrings.tr('tracking_tooltip_stops'),
                onPressed: _showStopsSheet,
              ),
              IconButton(
                icon: const Icon(Icons.refresh),
                tooltip: AppStrings.tr('tracking_tooltip_refresh'),
                onPressed: () => _loadTrackingData(forceRetry: true),
              ),
            ],
          ),
          body: _isLoading
              ? const Center(child: CircularProgressIndicator())
              : !_hasActiveTrip
                  ? Center(
                      child: Padding(
                        padding: const EdgeInsets.all(24),
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            const Icon(
                              Icons.directions_bus_outlined,
                              size: 60,
                              color: AppTheme.primaryNavy,
                            ),
                            const SizedBox(height: 16),
                            Text(
                              AppStrings.tr('tracking_no_trip_title'),
                              textAlign: TextAlign.center,
                              style: const TextStyle(
                                fontSize: 18,
                                fontWeight: FontWeight.bold,
                                color: AppTheme.primaryNavy,
                              ),
                            ),
                            const SizedBox(height: 8),
                            Text(
                              AppStrings.tr('tracking_no_trip_subtitle'),
                              textAlign: TextAlign.center,
                              style: const TextStyle(
                                fontSize: 13,
                                color: Colors.black54,
                                height: 1.4,
                              ),
                            ),
                            const SizedBox(height: 20),
                            OutlinedButton.icon(
                              onPressed: _loadTrackingData,
                              icon: const Icon(Icons.refresh),
                              label: Text(AppStrings.tr('tracking_tooltip_refresh')),
                            ),
                          ],
                        ),
                      ),
                    )
                  : Stack(
                  children: [
                    FlutterMap(
                      mapController: _mapController,
                      options: MapOptions(
                        initialCenter: busPos,
                        initialZoom: 14.5,
                        onMapReady: _fitCameraToRoute,
                      ),
                      children: [
                        TileLayer(
                          urlTemplate: 'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
                          userAgentPackageName: 'pe.edu.upc.routeguard.crossapp',
                        ),
                        if ((_roadPath != null && _roadPath!.length >= 2) ||
                            _stops.length >= 2)
                          PolylineLayer(
                            polylines: [
                              Polyline(
                                points: (_roadPath != null && _roadPath!.length >= 2)
                                    ? _roadPath!
                                    : [
                                        busPos,
                                        ..._stops.map(
                                          (s) => LatLng(s.latitude, s.longitude),
                                        ),
                                      ],
                                strokeWidth: 4.5,
                                color: AppTheme.primaryNavy.withValues(alpha: 0.85),
                              ),
                            ],
                          ),
                        MarkerLayer(
                          markers: [
                            Marker(
                              point: busPos,
                              width: 54,
                              height: 54,
                              child: Container(
                                decoration: BoxDecoration(
                                  color: AppTheme.primaryNavy,
                                  shape: BoxShape.circle,
                                  boxShadow: [
                                    BoxShadow(
                                      color: Colors.black.withValues(alpha: 0.3),
                                      blurRadius: 8,
                                      offset: const Offset(0, 4),
                                    ),
                                  ],
                                  border: Border.all(color: Colors.white, width: 2.5),
                                ),
                                child: const Icon(
                                  Icons.directions_bus,
                                  color: Colors.white,
                                  size: 28,
                                ),
                              ),
                            ),
                            ..._stops.map((stop) {
                              final isSchool = stop.studentName.contains('Colegio') || stop.studentName.contains('School');
                              final isPicked = stop.isPickedUp;
                              return Marker(
                                point: LatLng(stop.latitude, stop.longitude),
                                width: 44,
                                height: 44,
                                child: Container(
                                  decoration: BoxDecoration(
                                    color: isSchool
                                        ? Colors.red.shade700
                                        : (isPicked ? Colors.green.shade600 : Colors.orange.shade700),
                                    shape: BoxShape.circle,
                                    border: Border.all(color: Colors.white, width: 2),
                                  ),
                                  child: Icon(
                                    isSchool ? Icons.school : (isPicked ? Icons.check : Icons.person_pin),
                                    color: Colors.white,
                                    size: 22,
                                  ),
                                ),
                              );
                            }),
                          ],
                        ),
                      ],
                    ),
                    Positioned(
                      top: 12,
                      right: 12,
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                        decoration: BoxDecoration(
                          color: Colors.white.withValues(alpha: 0.94),
                          borderRadius: BorderRadius.circular(14),
                          boxShadow: [
                            BoxShadow(
                              color: Colors.black.withValues(alpha: 0.1),
                              blurRadius: 8,
                              offset: const Offset(0, 2),
                            ),
                          ],
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            _buildLegendItem(AppTheme.primaryNavy, AppStrings.tr('tracking_legend_bus')),
                            const SizedBox(height: 4),
                            _buildLegendItem(Colors.green.shade600, AppStrings.tr('tracking_legend_boarded')),
                            const SizedBox(height: 4),
                            _buildLegendItem(Colors.orange.shade700, AppStrings.tr('tracking_legend_next')),
                            const SizedBox(height: 4),
                            _buildLegendItem(Colors.red.shade700, AppStrings.tr('tracking_legend_school')),
                          ],
                        ),
                      ),
                    ),
                    Positioned(
                      left: 16,
                      right: 16,
                      bottom: 16,
                      child: Card(
                        elevation: 6,
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
                        child: AnimatedSize(
                          duration: const Duration(milliseconds: 220),
                          curve: Curves.easeInOut,
                          child: ConstrainedBox(
                            constraints: BoxConstraints(
                              maxHeight: _isPanelExpanded
                                  ? MediaQuery.of(context).size.height * 0.56
                                  : 78,
                            ),
                            child: SingleChildScrollView(
                              padding: EdgeInsets.fromLTRB(16, 10, 16, _isPanelExpanded ? 16 : 10),
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  InkWell(
                                    borderRadius: BorderRadius.circular(12),
                                    onTap: () {
                                      setState(() => _isPanelExpanded = !_isPanelExpanded);
                                      WidgetsBinding.instance.addPostFrameCallback((_) => _fitCameraToRoute());
                                    },
                                    child: Column(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        Center(
                                          child: Container(
                                            width: 36,
                                            height: 4,
                                            margin: const EdgeInsets.only(bottom: 6),
                                            decoration: BoxDecoration(
                                              color: Colors.grey.shade300,
                                              borderRadius: BorderRadius.circular(2),
                                            ),
                                          ),
                                        ),
                                        Row(
                                          children: [
                                            Container(
                                              width: 10,
                                              height: 10,
                                              decoration: const BoxDecoration(
                                                color: Color(0xFF10B981),
                                                shape: BoxShape.circle,
                                              ),
                                            ),
                                            const SizedBox(width: 8),
                                            Expanded(
                                              child: Text(
                                                _isPanelExpanded
                                                    ? AppStrings.tr('tracking_trip_in_progress')
                                                    : '${AppStrings.tr('tracking_trip_in_progress')} · ${_telemetry?.driverName ?? 'Carlos Ramirez'}',
                                                maxLines: 1,
                                                overflow: TextOverflow.ellipsis,
                                                style: const TextStyle(
                                                  fontSize: 13,
                                                  fontWeight: FontWeight.bold,
                                                  color: Color(0xFF047857),
                                                  letterSpacing: 0.3,
                                                ),
                                              ),
                                            ),
                                            const SizedBox(width: 6),
                                            Text(
                                              '${_telemetry?.speedKmh ?? 0} km/h',
                                              style: const TextStyle(
                                                fontSize: 13,
                                                fontWeight: FontWeight.bold,
                                                color: AppTheme.primaryNavy,
                                              ),
                                            ),
                                            if (!_isPanelExpanded)
                                              IconButton(
                                                visualDensity: VisualDensity.compact,
                                                padding: EdgeInsets.zero,
                                                constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
                                                icon: const Icon(Icons.phone, color: Colors.green, size: 18),
                                                tooltip: AppStrings.tr('tracking_tooltip_call'),
                                                onPressed: _callDriver,
                                              ),
                                            IconButton(
                                              key: const ValueKey('tracking_panel_toggle'),
                                              visualDensity: VisualDensity.compact,
                                              padding: EdgeInsets.zero,
                                              constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
                                              icon: Icon(
                                                _isPanelExpanded
                                                    ? Icons.keyboard_arrow_down_rounded
                                                    : Icons.keyboard_arrow_up_rounded,
                                                color: AppTheme.primaryNavy,
                                              ),
                                              tooltip: AppStrings.tr(
                                                _isPanelExpanded
                                                    ? 'tracking_collapse_panel'
                                                    : 'tracking_expand_panel',
                                              ),
                                              onPressed: () {
                                                setState(() => _isPanelExpanded = !_isPanelExpanded);
                                                WidgetsBinding.instance.addPostFrameCallback((_) => _fitCameraToRoute());
                                              },
                                            ),
                                          ],
                                        ),
                                      ],
                                    ),
                                  ),
                                  if (_isPanelExpanded) ...[
                                if ((_telemetry?.speedKmh ?? 0) <= 0) ...[
                                  const SizedBox(height: 8),
                                  Container(
                                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                                    decoration: BoxDecoration(
                                      color: AppTheme.errorContainer,
                                      borderRadius: BorderRadius.circular(8),
                                      border: Border.all(color: AppTheme.errorColor.withValues(alpha: 0.3)),
                                    ),
                                    child: Row(
                                      children: [
                                        const Icon(Icons.warning_amber_rounded, color: AppTheme.errorColor, size: 16),
                                        const SizedBox(width: 6),
                                        Expanded(
                                          child: Text(
                                            AppStrings.tr('tracking_gps_stale'),
                                            style: const TextStyle(
                                              fontSize: 11,
                                              color: AppTheme.errorColor,
                                              fontWeight: FontWeight.w600,
                                            ),
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ],
                                if (_activeAbsenceChild != null) ...[
                                  const SizedBox(height: 8),
                                  Container(
                                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                                    decoration: BoxDecoration(
                                      color: Colors.amber.shade50,
                                      borderRadius: BorderRadius.circular(10),
                                      border: Border.all(color: Colors.amber.shade300),
                                    ),
                                    child: Row(
                                      children: [
                                        Icon(Icons.event_busy, color: Colors.amber.shade900, size: 16),
                                        const SizedBox(width: 8),
                                        Expanded(
                                          child: Text(
                                            AppStrings.trf('absence_active_banner', {
                                              'child': _activeAbsenceChild!,
                                              'reason': AppStrings.tr(_activeAbsenceReasonKey ?? 'absence_reason_other'),
                                            }),
                                            style: TextStyle(
                                              fontSize: 11,
                                              fontWeight: FontWeight.w600,
                                              color: Colors.amber.shade900,
                                            ),
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ],
                                const Divider(height: 20),
                                Row(
                                  children: [
                                    CircleAvatar(
                                      radius: 20,
                                      backgroundColor: AppTheme.primaryNavy.withValues(alpha: 0.1),
                                      child: const Icon(Icons.person, color: AppTheme.primaryNavy),
                                    ),
                                    const SizedBox(width: 12),
                                    Expanded(
                                      child: Column(
                                        crossAxisAlignment: CrossAxisAlignment.start,
                                        children: [
                                          Text(
                                            _telemetry?.driverName ?? 'Carlos Ramirez',
                                            style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 14),
                                          ),
                                          Text(
                                            AppStrings.trf('tracking_plate_prefix', {
                                              'plate': _telemetry?.vehiclePlate ?? 'ABC-123',
                                            }),
                                            style: const TextStyle(fontSize: 12, color: Colors.black54),
                                          ),
                                        ],
                                      ),
                                    ),
                                    IconButton(
                                      icon: const Icon(Icons.phone, color: Colors.green),
                                      tooltip: AppStrings.tr('tracking_tooltip_call'),
                                      onPressed: _callDriver,
                                    ),
                                    IconButton(
                                      icon: const Icon(Icons.shield_outlined, color: AppTheme.primaryNavy),
                                      tooltip: AppStrings.tr('tracking_tooltip_security'),
                                      onPressed: _showDriverVehicleSheet,
                                    ),
                                  ],
                                ),
                                const SizedBox(height: 8),
                                // US-12 SOAT & License summary + Verify Docs
                                SizedBox(
                                  width: double.infinity,
                                  child: Wrap(
                                    spacing: 8,
                                    runSpacing: 6,
                                    alignment: WrapAlignment.spaceBetween,
                                    crossAxisAlignment: WrapCrossAlignment.center,
                                    children: [
                                      Container(
                                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                                        decoration: BoxDecoration(
                                          color: const Color(0xFF10B981).withValues(alpha: 0.12),
                                          borderRadius: BorderRadius.circular(8),
                                        ),
                                        child: Text(
                                          AppStrings.trf('docs_summary_chip', {
                                            'date': _formatExpiry(_telemetry?.soatExpiresAt),
                                            'cat': _telemetry?.driverLicenseCategory ?? 'A-IIIa',
                                          }),
                                          style: const TextStyle(
                                            fontSize: 11,
                                            fontWeight: FontWeight.w600,
                                            color: Color(0xFF047857),
                                          ),
                                        ),
                                      ),
                                      TextButton.icon(
                                        onPressed: _openVehicleDocsDialog,
                                        style: TextButton.styleFrom(
                                          foregroundColor: AppTheme.primaryNavy,
                                          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                                          minimumSize: Size.zero,
                                          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                                        ),
                                        icon: const Icon(Icons.verified_user_outlined, size: 14),
                                        label: Text(
                                          AppStrings.tr('docs_view_verify_btn'),
                                          style: const TextStyle(fontSize: 11, fontWeight: FontWeight.bold),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                                const SizedBox(height: 10),
                                Container(
                                  padding: const EdgeInsets.all(10),
                                  decoration: BoxDecoration(
                                    color: Colors.green.shade50,
                                    borderRadius: BorderRadius.circular(12),
                                    border: Border.all(color: Colors.green.shade200),
                                  ),
                                  child: Row(
                                    children: [
                                      const Icon(Icons.check_circle, color: Colors.green, size: 20),
                                      const SizedBox(width: 8),
                                      Expanded(
                                        child: Text(
                                          _nextStopArrival != null &&
                                                  _stops.any((s) => !s.isPickedUp)
                                              ? AppStrings.trf(
                                                  'tracking_eta_summary',
                                                  {
                                                    'stop': _stops
                                                        .firstWhere((s) => !s.isPickedUp)
                                                        .address,
                                                    'eta': _nextStopArrival!.etaMinutes,
                                                  },
                                                )
                                              : AppStrings.tr('tracking_child_boarded_eta'),
                                          style: const TextStyle(fontSize: 12, color: Colors.black87),
                                        ),
                                      ),
                                      TextButton(
                                        onPressed: _showStopsSheet,
                                        style: TextButton.styleFrom(
                                          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                                          minimumSize: Size.zero,
                                          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                                        ),
                                        child: Text(
                                          AppStrings.tr('tracking_btn_itinerary'),
                                          style: const TextStyle(fontSize: 11, fontWeight: FontWeight.bold),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                                const SizedBox(height: 10),
                                // US-15 Trip History, US-09 Report Absence, US-14 Rate Service
                                Wrap(
                                  spacing: 8,
                                  runSpacing: 6,
                                  alignment: WrapAlignment.center,
                                  children: [
                                    ActionChip(
                                      avatar: const Icon(Icons.history_rounded, size: 15, color: AppTheme.primaryNavy),
                                      label: Text(
                                        AppStrings.tr('trip_history_btn'),
                                        style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w600),
                                      ),
                                      onPressed: _openTripHistory,
                                    ),
                                    ActionChip(
                                      avatar: const Icon(Icons.event_busy_outlined, size: 15, color: AppTheme.primaryNavy),
                                      label: Text(
                                        AppStrings.tr('absence_report_btn'),
                                        style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w600),
                                      ),
                                      onPressed: _showReportAbsenceDialog,
                                    ),
                                    ActionChip(
                                      avatar: Icon(
                                        _submittedRating != null ? Icons.star_rounded : Icons.star_outline_rounded,
                                        size: 16,
                                        color: Colors.amber.shade800,
                                      ),
                                      backgroundColor: _submittedRating != null ? Colors.amber.shade50 : null,
                                      label: Text(
                                        _submittedRating != null
                                            ? AppStrings.trf('rate_service_chip', {'stars': _submittedRating!})
                                            : AppStrings.tr('rate_service_btn'),
                                        style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w600),
                                      ),
                                      onPressed: _showRateServiceDialog,
                                    ),
                                    ActionChip(
                                      avatar: const Icon(Icons.campaign_outlined, size: 15, color: AppTheme.primaryNavy),
                                      label: Text(
                                        AppStrings.tr('announcements_btn'),
                                        style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w600),
                                      ),
                                      onPressed: () => PlatformFeatureDialogs.showAnnouncementsDialog(
                                        context,
                                        repo: _platformRepo,
                                        token: widget.sessionManager.token ?? '',
                                        canPublish: false,
                                        routeId: _telemetry?.routeId,
                                      ),
                                    ),
                                    ActionChip(
                                      avatar: const Icon(Icons.edit_location_alt_outlined, size: 15, color: AppTheme.primaryNavy),
                                      label: Text(
                                        AppStrings.tr('pickup_opt_btn'),
                                        style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w600),
                                      ),
                                      onPressed: () => PlatformFeatureDialogs.showPickupAndOptimizationDialog(
                                        context,
                                        repo: _platformRepo,
                                        token: widget.sessionManager.token ?? '',
                                        canRequestChange: true,
                                        canApproveChanges: false,
                                        routeId: _telemetry?.routeId ??
                                            'f0000000-0000-0000-0000-000000000001',
                                        defaultChild: _telemetry?.children
                                                .map((c) => c.name.trim())
                                                .where((n) => n.isNotEmpty)
                                                .firstOrNull ??
                                            _stops
                                                .map((s) => s.studentName.replaceAll(' (Hijo)', '').trim())
                                                .where((n) => n.isNotEmpty && !n.toLowerCase().contains('colegio'))
                                                .firstOrNull ??
                                            'Mateo Nery',
                                      ),
                                    ),
                                    ActionChip(
                                      avatar: const Icon(Icons.chat_bubble_outline, size: 15, color: AppTheme.primaryNavy),
                                      label: Text(
                                        AppStrings.tr('chat_btn'),
                                        style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w600),
                                      ),
                                      onPressed: () => PlatformFeatureDialogs.showChatDialog(
                                        context,
                                        repo: _platformRepo,
                                        token: widget.sessionManager.token ?? '',
                                        userId: widget.sessionManager.userId ?? '',
                                        userName: widget.sessionManager.fullName,
                                        userRole: widget.sessionManager.role,
                                        routeId: _telemetry?.routeId ??
                                            'f0000000-0000-0000-0000-000000000001',
                                      ),
                                    ),
                                  ],
                                ),
                                const SizedBox(height: 10),
                                SizedBox(
                                  width: double.infinity,
                                  child: ElevatedButton.icon(
                                    style: ElevatedButton.styleFrom(
                                      backgroundColor: const Color(0xFF047857),
                                      foregroundColor: Colors.white,
                                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                                      padding: const EdgeInsets.symmetric(vertical: 12),
                                    ),
                                    icon: const Icon(Icons.call, size: 18),
                                    label: Text(
                                      AppStrings.trf('tracking_btn_call_driver_named', {
                                        'name': _telemetry?.driverName ?? 'Carlos Ramírez',
                                      }),
                                      style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13),
                                    ),
                                    onPressed: _callDriver,
                                  ),
                                ),
                                  ],
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
        );
      },
    );
  }
}
