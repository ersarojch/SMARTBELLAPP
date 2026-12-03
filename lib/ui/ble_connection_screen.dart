import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_reactive_ble/flutter_reactive_ble.dart';

import '../ble/ble_command_request.dart';
import '../ble/ble_controller.dart';
import '../ble/recent_device_store.dart';
import '../schedules/bell_schedule.dart';
import '../schedules/device_bell_plan.dart';
import '../schedules/bell_closure.dart';
import 'add_schedule_screen.dart';
import 'bell_dashboard.dart';
import 'bell_schedule_section.dart';
import 'ble_security_screen.dart';
import 'device_plan_forms.dart';
import 'device_plan_section.dart';

class BleConnectionScreen extends StatefulWidget {
  const BleConnectionScreen({
    super.key,
    this.autoStartScan = true,
    this.controller,
  });

  final bool autoStartScan;
  final BleController? controller;

  @override
  State<BleConnectionScreen> createState() => _BleConnectionScreenState();
}

class _BleConnectionScreenState extends State<BleConnectionScreen>
    with WidgetsBindingObserver {
  late final BleController _controller;
  late final bool _ownsController;
  Timer? _clockTicker;
  List<BellSchedule>? _schedules;
  List<BellSchedule>? _activeSchedules;
  DeviceProfiles? _profiles;
  bool _receivedProfiles = false;
  List<BellClosure>? _closures;
  int? _browsingProfileId;
  String? _profilesError;
  String? _closuresError;
  String? _planError;
  String? _scheduleError;
  String? _confirmation;
  bool _scanPending = false;
  bool _hadConnection = false;
  bool _clockReadPending = true;
  bool _forceClockRead = false;
  bool _schedulesReadPending = true;
  bool _loadingSchedules = false;
  bool _changingSchedule = false;
  bool _scheduleOverlayOpen = false;
  bool _appPaused = false;
  int _session = 0;

  bool get _schedulesBusy =>
      _loadingSchedules || _changingSchedule || _controller.isRunningCommand;
  bool get _canManageSchedules =>
      _controller.isDeviceReady && !_schedulesBusy && !_scheduleOverlayOpen;
  int? get _selectedProfileId => _browsingProfileId ?? _profiles?.activeId;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _ownsController = widget.controller == null;
    _controller = widget.controller ?? BleController();
    _hadConnection = _controller.canDisconnect;
    _scanPending = widget.autoStartScan;
    _controller.addListener(_controllerChanged);
    unawaited(_controller.loadRecentDevices());
    final lifecycle = WidgetsBinding.instance.lifecycleState;
    if (lifecycle != null && lifecycle != AppLifecycleState.resumed) {
      _controller.setForegroundActive(false);
    }
    _clockTicker = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!_appPaused &&
          !_scheduleOverlayOpen &&
          _controller.currentRtcTime != null) {
        setState(() {});
      }
    });
    WidgetsBinding.instance.addPostFrameCallback((_) => _runPendingWork());
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final active = state == AppLifecycleState.resumed;
    _controller.setForegroundActive(active);
    if (state == AppLifecycleState.hidden ||
        state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached) {
      _appPaused = true;
      _scanPending =
          _scanPending || _controller.status == BleConnectionStatus.scanning;
      unawaited(_controller.stopScan());
    } else if (active) {
      if (_appPaused) {
        _appPaused = false;
        _clockReadPending = true;
        _forceClockRead = true;
      }
      if (widget.autoStartScan &&
          _controller.status == BleConnectionStatus.disconnected) {
        _scanPending = true;
      }
      _queueWork();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _clockTicker?.cancel();
    _controller.removeListener(_controllerChanged);
    if (_ownsController) _controller.dispose();
    super.dispose();
  }

  void _controllerChanged() {
    final hasConnection = _controller.canDisconnect;
    final lostConnection = _hadConnection && !hasConnection;
    setState(() {
      _hadConnection = hasConnection;
      if (lostConnection) {
        _session++;
        _schedules = null;
        _activeSchedules = null;
        _profiles = null;
        _receivedProfiles = false;
        _closures = null;
        _browsingProfileId = null;
        _profilesError = null;
        _closuresError = null;
        _planError = null;
        _scheduleError = null;
        _confirmation = null;
        _loadingSchedules = false;
        _changingSchedule = false;
        _clockReadPending = true;
        _schedulesReadPending = true;
        _scanPending = true;
      }
    });
    if (lostConnection && _scheduleOverlayOpen) {
      // Close forms and any nested date/time pickers belonging to this device.
      scheduleMicrotask(() {
        if (!mounted || !_scheduleOverlayOpen) return;
        final dashboard = ModalRoute.of(context);
        if (dashboard != null) {
          Navigator.of(context)
              .popUntil((route) => identical(route, dashboard));
        }
      });
    }
    _queueWork();
  }

  void _queueWork() => scheduleMicrotask(_runPendingWork);

  void _runPendingWork() {
    if (!mounted || _appPaused) return;
    if (!_controller.isDeviceReady) {
      if (_scanPending && _controller.canStartScan) {
        _scanPending = false;
        unawaited(_controller.startScan(preserveError: true));
      }
      return;
    }
    _scanPending = false;
    if (_scheduleOverlayOpen || _schedulesBusy) return;
    if (_clockReadPending) {
      _clockReadPending = false;
      final readClock = _forceClockRead || _controller.currentRtcTime == null;
      _forceClockRead = false;
      if (readClock) {
        unawaited(_controller.getRtcTime().whenComplete(_queueWork));
        return;
      }
    }
    if (_schedulesReadPending) unawaited(_readSchedules());
  }

  bool _isCurrentSession(int session) =>
      mounted && session == _session && _controller.isDeviceReady;

  Future<void> _readSchedules() async {
    final session = _session;
    setState(() {
      _schedulesReadPending = false;
      _loadingSchedules = true;
      _scheduleError = null;
      _profilesError = null;
      _closuresError = null;
    });

    Future<T?> read<T>(
        Future<T> Function() request, void Function(String) report) async {
      if (!_isCurrentSession(session)) return null;
      try {
        return await request();
      } on BleCommandException catch (error) {
        if (_isCurrentSession(session)) setState(() => report(error.message));
        return null;
      }
    }

    try {
      final profiles = await read(
          _controller.getProfiles, (error) => _profilesError = error);
      final closures = await read(
          _controller.getHolidays, (error) => _closuresError = error);
      if (!_isCurrentSession(session)) return;
      final activeId = profiles?.activeId;
      final browsing = _browsingProfileId;
      final selectedId =
          profiles?.items.any((item) => item.id == browsing) == true
              ? browsing
              : activeId;
      final active = await read(() async {
        final schedules = await _controller.getSchedules();
        if (activeId != null &&
            schedules.any((item) =>
                item.profileId != null && item.profileId != activeId)) {
          throw const BleCommandException(
              'The active profile changed. Refresh the device plan and try again.');
        }
        return schedules;
      }, (error) => _scheduleError = error);
      final selected = selectedId == activeId
          ? active
          : await read(() => _controller.getSchedules(profileId: selectedId),
              (error) => _scheduleError = error);
      if (!_isCurrentSession(session)) return;
      setState(() {
        _profiles = profiles;
        if (profiles != null) {
          _receivedProfiles = true;
          _browsingProfileId = selectedId == activeId ? null : selectedId;
        }
        _closures = closures;
        if (profiles == null && _receivedProfiles) {
          _activeSchedules = null;
          _schedules = null;
        } else {
          _activeSchedules = active
              ?.map((item) => item.copyWith(profileId: activeId))
              .toList();
          _schedules = selected
              ?.map((item) => item.copyWith(profileId: selectedId))
              .toList();
        }
      });
    } finally {
      if (_isCurrentSession(session)) {
        setState(() => _loadingSchedules = false);
        _queueWork();
      }
    }
  }

  void _refreshSchedules() {
    _schedulesReadPending = true;
    _queueWork();
  }

  Future<T?> _showScheduleOverlay<T>(Route<T> route) async {
    _scheduleOverlayOpen = true;
    try {
      return await Navigator.of(context).push(route);
    } finally {
      _scheduleOverlayOpen = false;
      _queueWork();
    }
  }

  Future<void> _openScheduleForm([BellSchedule? existing]) async {
    if (!_canManageSchedules) return;
    final session = _session;
    final profiles = _profiles;
    var usedIds = const <int>{};
    if (existing == null && profiles != null) {
      setState(() => _changingSchedule = true);
      try {
        final inventory = await _controller.getSchedules(all: true);
        if (!_isCurrentSession(session)) return;
        if (inventory.length != profiles.totalSchedules) {
          setState(() => _scheduleError =
              'The schedule count changed. Refresh and try again.');
          return;
        }
        if (inventory.length >= BellSchedule.maxSchedules) {
          setState(() => _scheduleError =
              'Smart Bell already has 20 schedules across its profiles.');
          return;
        }
        usedIds = inventory.map((item) => item.id).toSet();
      } on BleCommandException catch (error) {
        if (_isCurrentSession(session)) {
          setState(() => _scheduleError = error.message);
        }
        return;
      } finally {
        if (_isCurrentSession(session)) {
          setState(() => _changingSchedule = false);
          _queueWork();
        }
      }
    }
    final saved = await _showScheduleOverlay<bool>(
      MaterialPageRoute(
        builder: (_) => AddScheduleScreen(
          controller: _controller,
          schedule: existing,
          profiles: profiles?.items ?? const [],
          selectedProfileId: _selectedProfileId,
          usedScheduleIds: usedIds,
        ),
      ),
    );
    if (!_isCurrentSession(session) || saved != true) return;
    _confirmScheduleChange(
      existing == null
          ? 'Schedule saved successfully.'
          : 'Schedule updated successfully.',
    );
  }

  void _confirmScheduleChange(String message) {
    setState(() {
      _confirmation = message;
      _scheduleError = null;
    });
    _refreshSchedules();
  }

  Future<void> _changeSchedule({
    required Future<void> Function() send,
    required String confirmation,
  }) async {
    if (!_canManageSchedules) return;
    final session = _session;
    setState(() {
      _changingSchedule = true;
      _confirmation = null;
      _scheduleError = null;
    });
    try {
      await send();
      if (_isCurrentSession(session)) _confirmScheduleChange(confirmation);
    } on BleCommandException catch (error) {
      if (_isCurrentSession(session)) {
        setState(() => _scheduleError = error.message);
      }
    } finally {
      if (_isCurrentSession(session)) {
        setState(() => _changingSchedule = false);
        _queueWork();
      }
    }
  }

  Future<void> _toggleSchedule(BellSchedule schedule, bool enabled) =>
      _changeSchedule(
        send: () => _controller.setScheduleEnabled(schedule.id, enabled),
        confirmation: enabled ? 'Schedule enabled.' : 'Schedule disabled.',
      );

  Future<void> _deleteSchedule(BellSchedule schedule) async {
    if (!_canManageSchedules) return;
    final session = _session;
    if (!await _confirmDelete('Delete this bell schedule?', schedule.name) ||
        !_isCurrentSession(session)) return;
    await _changeSchedule(
      send: () => _controller.deleteSchedule(schedule.id),
      confirmation: 'Schedule deleted.',
    );
  }

  Future<bool> _confirmDelete(String title, String name) async =>
      await _showScheduleOverlay<bool>(
        DialogRoute(
          context: context,
          builder: (context) => AlertDialog(
            title: Text(title),
            content: Text(name),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(context).pop(false),
                child: const Text('Cancel'),
              ),
              FilledButton(
                onPressed: () => Navigator.of(context).pop(true),
                child: const Text('Delete'),
              ),
            ],
          ),
        ),
      ) ==
      true;

  void _browseProfile(int? id) {
    if (!_canManageSchedules || id == null || id == _selectedProfileId) return;
    setState(() {
      _browsingProfileId = id == _profiles?.activeId ? null : id;
      _schedules = null;
      _confirmation = null;
    });
    _refreshSchedules();
  }

  Future<void> _changePlan(Future<void> Function() send, String message,
      {bool activatedProfile = false}) async {
    if (!_canManageSchedules) return;
    final session = _session;
    setState(() {
      _changingSchedule = true;
      _planError = null;
    });
    try {
      await send();
      if (!_isCurrentSession(session)) return;
      if (activatedProfile) {
        setState(() {
          _browsingProfileId = null;
          _profiles = null;
          _activeSchedules = null;
          _schedules = null;
          _confirmation = null;
        });
      }
      _showPlanMessage(message);
    } on BleCommandException catch (error) {
      if (_isCurrentSession(session)) {
        setState(() => _planError = error.message);
      }
    } finally {
      if (_isCurrentSession(session)) {
        setState(() => _changingSchedule = false);
        _refreshSchedules();
      }
    }
  }

  Future<void> _openProfileForm([DeviceProfile? profile]) async {
    final profiles = _profiles;
    if (!_canManageSchedules || profiles == null) return;
    final session = _session;
    final id = profile?.id ??
        nextDeviceId(profiles.items.map((item) => item.id), first: 2);
    final saved = await _showScheduleOverlay<bool>(MaterialPageRoute(
      builder: (_) => ProfileEditor(
        id: id,
        profile: profile,
        active: id == profiles.activeId,
        onSave: (result) =>
            _controller.saveProfile(result, create: profile == null),
      ),
    ));
    if (!_isCurrentSession(session) || saved != true) return;
    _confirmPlanSave('Profile saved to Smart Bell.');
  }

  Future<void> _openClosureForm([BellClosure? closure]) async {
    final closures = _closures;
    if (!_canManageSchedules || closures == null) return;
    final session = _session;
    final id = closure?.id ?? nextDeviceId(closures.map((item) => item.id));
    final saved = await _showScheduleOverlay<bool>(MaterialPageRoute(
      builder: (_) => ClosureEditor(
        id: id,
        closure: closure,
        onSave: (result) =>
            _controller.saveHoliday(result, create: closure == null),
      ),
    ));
    if (!_isCurrentSession(session) || saved != true) return;
    _confirmPlanSave('Holiday / vacation saved to Smart Bell.');
  }

  void _showPlanMessage(String message) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(message)),
    );
  }

  void _confirmPlanSave(String message) {
    setState(() => _planError = null);
    _showPlanMessage(message);
    _refreshSchedules();
  }

  Future<void> _deletePlanItem(String title, String name,
      Future<void> Function() send, String message) async {
    if (!_canManageSchedules) return;
    final session = _session;
    if (await _confirmDelete(title, name) && _isCurrentSession(session)) {
      await _changePlan(send, message);
    }
  }

  Future<void> _profileAction(DeviceProfile profile, ProfileAction action) =>
      switch (action) {
        ProfileAction.edit => _openProfileForm(profile),
        ProfileAction.copy => _changePlan(
            () => _controller.copyProfile(profile.id),
            'Profile and its schedules copied to Smart Bell.'),
        ProfileAction.delete => _deletePlanItem(
            'Delete this profile?',
            profile.name,
            () => _controller.deleteProfile(profile.id),
            'Profile deleted.'),
      };

  Future<void> _activateProfile(DeviceProfile profile) async {
    final profiles = _profiles;
    if (!profile.enabled ||
        profiles == null ||
        _profilesError != null ||
        profiles.activeId == profile.id) {
      return;
    }
    await _changePlan(
      () => _controller.activateProfile(profile.id),
      '${profile.name} is now active.',
      activatedProfile: true,
    );
  }

  @override
  Widget build(BuildContext context) {
    final ready = _controller.isDeviceReady;
    final needsPinChange = _controller.pinChangeRequired;
    final waitingForRestart = _controller.needsPinReconnect &&
        _controller.canDisconnect &&
        _controller.isPinRestarting;
    return Scaffold(
      appBar: AppBar(
        title: Text(needsPinChange
            ? 'Set New Pairing PIN'
            : ready
                ? 'Smart Bell'
                : 'Smart Bell Controller'),
        actions: [
          if (ready)
            IconButton(
              icon: const Icon(Icons.settings_outlined),
              tooltip: 'Settings',
              onPressed: () => _showScheduleOverlay<void>(MaterialPageRoute(
                builder: (_) => BleSecuritySettings(controller: _controller),
              )),
            ),
        ],
      ),
      body: SafeArea(
        top: false,
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 640),
            child: ready
                ? _buildDashboard()
                : needsPinChange
                    ? PairingPinForm(
                        controller: _controller, requiredChange: true)
                    : waitingForRestart
                        ? ListView(
                            padding: const EdgeInsets.all(16),
                            children: const [
                              PinRestartNotice(restarting: true)
                            ],
                          )
                        : _buildDiscovery(context),
          ),
        ),
      ),
    );
  }

  Widget _buildDashboard() {
    final deviceId = _controller.selectedDevice?.id;
    final profiles = _profiles;
    final scoped = profiles?.items
        .where((item) => item.id == _selectedProfileId)
        .firstOrNull;
    final deviceSchedules = BellScheduleSection(
      schedules: _schedules,
      profileName: scoped?.name,
      browsingInactiveProfile:
          scoped != null && scoped.id != profiles?.activeId,
      totalSchedules: profiles?.totalSchedules,
      loading: _loadingSchedules,
      busy:
          !_canManageSchedules || (_receivedProfiles && _profilesError != null),
      error: _scheduleError,
      confirmation: _confirmation,
      onRefresh: _refreshSchedules,
      onAdd: _openScheduleForm,
      onEdit: _openScheduleForm,
      onToggle: _toggleSchedule,
      onDelete: _deleteSchedule,
    );
    return ListView(
      key: const ValueKey('connectedDashboard'),
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
      children: [
        BellDashboard(
          controller: _controller,
          schedules: _activeSchedules,
          activeProfileName: profiles?.active.name,
          closures: _closures,
          waitingForClosures: _receivedProfiles && _closures == null,
          scheduleSection: deviceId == null
              ? deviceSchedules
              : DevicePlanSection(
                  key: ValueKey(deviceId),
                  rtcTime: _controller.currentRtcTime,
                  profiles: profiles,
                  selectedProfileId: _selectedProfileId,
                  closures: _closures,
                  busy: !_canManageSchedules,
                  loading: _loadingSchedules || _changingSchedule,
                  profilesError: _profilesError,
                  closuresError: _closuresError,
                  error: _planError,
                  scheduleSection: deviceSchedules,
                  onBrowse: _browseProfile,
                  onRefresh: _refreshSchedules,
                  onAddProfile: _openProfileForm,
                  onActivateProfile: _activateProfile,
                  onProfileAction: _profileAction,
                  onToggleProfile: (profile, enabled) => _changePlan(
                    () => _controller.setProfileEnabled(profile.id, enabled),
                    enabled ? 'Profile enabled.' : 'Profile disabled.',
                  ),
                  onAddClosure: _openClosureForm,
                  onEditClosure: _openClosureForm,
                  onDeleteClosure: (item) => _deletePlanItem(
                    'Delete this holiday / vacation?',
                    item.name,
                    () => _controller.deleteHoliday(item.id),
                    'Holiday / vacation deleted.',
                  ),
                  onToggleClosure: (item, enabled) => _changePlan(
                    () => _controller.setHolidayEnabled(item.id, enabled),
                    enabled
                        ? 'Holiday / vacation enabled.'
                        : 'Holiday / vacation disabled.',
                  ),
                ),
        ),
      ],
    );
  }

  Widget _buildDiscovery(BuildContext context) {
    final devices = _controller.devices;
    final connecting = _controller.status == BleConnectionStatus.connecting;
    final recent = _controller.recentDevices;
    final theme = Theme.of(context);
    final automatic = _controller.isAutoConnecting;
    final status = _controller.isAuthenticating
        ? 'Authenticating ${_controller.selectedDeviceName}…'
        : automatic
            ? 'Auto-connecting to ${_controller.selectedDeviceName}…'
            : _controller.isWaitingToReconnect
                ? 'Waiting to retry the saved connection…'
                : _controller.statusLabel;
    return ListView(
      key: const ValueKey('deviceDiscovery'),
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
      children: [
        Row(
          children: [
            Expanded(
              child: Semantics(liveRegion: true, child: Text(status)),
            ),
            if (connecting)
              OutlinedButton(
                onPressed: _controller.disconnect,
                child: const Text('Cancel'),
              )
            else
              FilledButton.tonalIcon(
                onPressed: _controller.canStartScan
                    ? () {
                        _scanPending = false;
                        unawaited(_controller.startScan());
                      }
                    : null,
                icon: const Icon(Icons.refresh_rounded),
                label: const Text('Refresh Scan'),
              ),
          ],
        ),
        const SizedBox(height: 12),
        if (connecting)
          LinearProgressIndicator(
            semanticsLabel: status,
          ),
        if (_controller.isAuthenticating)
          const Padding(
            padding: EdgeInsets.only(top: 8),
            child: Text(
                'If Android prompts you to pair, enter the Smart Bell’s current six-digit PIN.'),
          ),
        if (_controller.needsPinReconnect)
          PinRestartNotice(restarting: _controller.isPinRestarting),
        if (_controller.errorMessage != null) ...[
          const SizedBox(height: 10),
          _ErrorBanner(
            message: _controller.errorMessage!,
            onDismiss: _controller.clearError,
          ),
        ],
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: TextButton(
            onPressed: () => showPairingPinHelp(context),
            child: const Text('Forgot Pairing PIN?'),
          ),
        ),
        Text('Recently Connected Devices', style: theme.textTheme.titleLarge),
        if (_controller.recentDeviceError != null)
          Text(
            _controller.recentDeviceError!,
            style: TextStyle(color: theme.colorScheme.error),
          )
        else if (recent.isEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text(
              'No saved Smart Bells yet.',
              style: TextStyle(color: theme.colorScheme.onSurfaceVariant),
            ),
          ),
        for (final device in recent)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: _RecentDeviceCard(
              key: ValueKey('recent:${device.id}'),
              device: device,
              controller: _controller,
            ),
          ),
        const SizedBox(height: 20),
        Text('Nearby BLE Devices', style: theme.textTheme.titleLarge),
        if (devices.isEmpty)
          _EmptyDevicesView(
              isScanning: _controller.status == BleConnectionStatus.scanning)
        else
          for (final device in devices)
            Padding(
              padding: const EdgeInsets.only(top: 10),
              child: _DeviceCard(
                key: ValueKey(device.id),
                device: device,
                controller: _controller,
              ),
            ),
      ],
    );
  }
}

class _ErrorBanner extends StatelessWidget {
  const _ErrorBanner({required this.message, required this.onDismiss});

  final String message;
  final VoidCallback onDismiss;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Material(
      color: colors.errorContainer.withOpacity(0.75),
      borderRadius: BorderRadius.circular(16),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 10, 6, 10),
        child: Row(
          children: [
            Icon(Icons.error_outline_rounded, color: colors.onErrorContainer),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                message,
                style: TextStyle(color: colors.onErrorContainer, fontSize: 13),
              ),
            ),
            IconButton(
              tooltip: 'Dismiss',
              onPressed: onDismiss,
              icon: const Icon(Icons.close_rounded),
              color: colors.onErrorContainer,
            ),
          ],
        ),
      ),
    );
  }
}

class _EmptyDevicesView extends StatelessWidget {
  const _EmptyDevicesView({required this.isScanning});

  final bool isScanning;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              isScanning ? Icons.sensors_rounded : Icons.bluetooth_searching,
              size: 48,
              color: const Color(0xFF536473),
            ),
            const SizedBox(height: 14),
            Text(
              isScanning ? 'Searching nearby…' : 'No BLE devices found',
              style: Theme.of(context)
                  .textTheme
                  .titleMedium
                  ?.copyWith(fontWeight: FontWeight.w700),
            ),
            const SizedBox(height: 6),
            Text(
              isScanning
                  ? 'Keep your Smart Bell powered on and close to this phone.'
                  : 'Make sure Bluetooth and SmartBell-01 are turned on, then '
                      'scan again.',
              textAlign: TextAlign.center,
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: const Color(0xFF8B9BAA),
                    height: 1.45,
                  ),
            ),
          ],
        ),
      ),
    );
  }
}

class _DeviceCard extends StatelessWidget {
  const _DeviceCard(
      {super.key, required this.device, required this.controller});

  final DiscoveredDevice device;
  final BleController controller;

  @override
  Widget build(BuildContext context) {
    final isSmartBell = controller.isSmartBellCandidate(device);
    final isSelected = controller.selectedDevice?.id == device.id;
    final isConnecting =
        isSelected && controller.status == BleConnectionStatus.connecting;
    final name =
        device.name.trim().isEmpty ? 'Unnamed BLE device' : device.name.trim();

    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Row(
          children: [
            Container(
              width: 46,
              height: 46,
              decoration: BoxDecoration(
                color: isSmartBell
                    ? const Color(0xFF56E0D2).withOpacity(0.12)
                    : const Color(0xFF28343F),
                borderRadius: BorderRadius.circular(14),
              ),
              child: Icon(
                isSmartBell ? Icons.doorbell_rounded : Icons.bluetooth_rounded,
                color: isSmartBell
                    ? const Color(0xFF56E0D2)
                    : const Color(0xFF9AACBC),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Flexible(
                        child: Text(
                          name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontWeight: FontWeight.w700),
                        ),
                      ),
                      if (isSmartBell) ...[
                        const SizedBox(width: 7),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 7,
                            vertical: 3,
                          ),
                          decoration: BoxDecoration(
                            color: const Color(0xFF56E0D2).withOpacity(0.13),
                            borderRadius: BorderRadius.circular(20),
                          ),
                          child: const Text(
                            'SMART BELL',
                            style: TextStyle(
                              color: Color(0xFF56E0D2),
                              fontSize: 9,
                              fontWeight: FontWeight.w800,
                              letterSpacing: 0.5,
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                  const SizedBox(height: 5),
                  Row(
                    children: [
                      Icon(
                        _signalIcon(device.rssi),
                        size: 14,
                        color: const Color(0xFF7E8F9F),
                      ),
                      const SizedBox(width: 4),
                      Text(
                        '${device.rssi} dBm',
                        style: const TextStyle(
                          color: Color(0xFF8B9BAA),
                          fontSize: 11,
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          device.id,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            color: Color(0xFF667887),
                            fontSize: 11,
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
            const SizedBox(width: 10),
            SizedBox(
              width: 94,
              child: FilledButton(
                onPressed: controller.canConnectDevice(device)
                    ? () => unawaited(controller.connect(device))
                    : null,
                style: FilledButton.styleFrom(
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                ),
                child: Text(
                  isConnecting ? 'Connecting' : 'Connect',
                  maxLines: 1,
                  style: const TextStyle(fontSize: 12),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  IconData _signalIcon(int rssi) {
    if (rssi >= -60) return Icons.signal_cellular_alt_rounded;
    if (rssi >= -80) return Icons.signal_cellular_alt_2_bar_rounded;
    return Icons.signal_cellular_alt_1_bar_rounded;
  }
}

class _RecentDeviceCard extends StatelessWidget {
  const _RecentDeviceCard({
    super.key,
    required this.device,
    required this.controller,
  });

  final RecentDevice device;
  final BleController controller;

  @override
  Widget build(BuildContext context) {
    final local = device.lastConnectedAt.toLocal();
    final localizations = MaterialLocalizations.of(context);
    final date = localizations.formatCompactDate(local);
    final time = localizations.formatTimeOfDay(TimeOfDay.fromDateTime(local));
    final nearby = controller.discoveredDevice(device.id);
    final availability = nearby == null
        ? 'Not seen in scan'
        : nearby.connectable == Connectable.unavailable
            ? 'Seen in scan · unavailable'
            : 'Seen in scan';
    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 10, 8, 10),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(device.name,
                      style: Theme.of(context).textTheme.titleSmall),
                  Text(device.id, style: Theme.of(context).textTheme.bodySmall),
                  Text('Last connected $date at $time',
                      style: Theme.of(context).textTheme.bodySmall),
                  Text(
                    availability,
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            FilledButton.tonal(
              onPressed: nearby != null && controller.canConnectDevice(nearby)
                  ? () => unawaited(controller.connect(nearby))
                  : null,
              child: const Text('Connect'),
            ),
            IconButton(
              tooltip: 'Forget ${device.name}',
              onPressed: controller.canDisconnect
                  ? null
                  : () => unawaited(controller.forgetRecentDevice(device.id)),
              icon: const Icon(Icons.close_rounded),
            ),
          ],
        ),
      ),
    );
  }
}
