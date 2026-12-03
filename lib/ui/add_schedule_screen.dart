import 'package:flutter/material.dart';

import '../ble/ble_command_request.dart';
import '../ble/ble_controller.dart';
import '../schedules/bell_schedule.dart';
import '../schedules/device_bell_plan.dart';

class AddScheduleScreen extends StatefulWidget {
  const AddScheduleScreen({
    super.key,
    required this.controller,
    this.schedule,
    this.profiles = const [],
    this.selectedProfileId,
    this.usedScheduleIds = const {},
  });

  final BleController controller;
  final BellSchedule? schedule;
  final List<DeviceProfile> profiles;
  final int? selectedProfileId;
  final Set<int> usedScheduleIds;

  @override
  State<AddScheduleScreen> createState() => _AddScheduleScreenState();
}

class _AddScheduleScreenState extends State<AddScheduleScreen> {
  static const _weekdays = ['Sun', 'Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat'];

  final _formKey = GlobalKey<FormState>();
  final _name = TextEditingController();
  final _id = TextEditingController();
  final _duration = TextEditingController(text: '3');
  final _days = <int>{};
  final _dates = <DateTime>{};

  BellScheduleType _type = BellScheduleType.weekly;
  TimeOfDay? _time;
  bool _enabled = true;
  bool _saving = false;
  bool _attemptedSave = false;
  String? _saveError;
  int? _profileId;

  @override
  void initState() {
    super.initState();
    final schedule = widget.schedule;
    _profileId = schedule?.profileId ?? widget.selectedProfileId;
    final id = schedule?.id ??
        (widget.profiles.isEmpty ? null : nextDeviceId(widget.usedScheduleIds));
    if (id != null) _id.text = id.toString();
    if (schedule == null) return;
    _name.text = schedule.name;
    _duration.text = schedule.durationSecondsText;
    _type = schedule.type;
    _time = TimeOfDay(hour: schedule.hour, minute: schedule.minute);
    _enabled = schedule.enabled;
    _days.addAll(schedule.days);
    _dates.addAll(schedule.dates);
  }

  @override
  void dispose() {
    _name.dispose();
    _id.dispose();
    _duration.dispose();
    super.dispose();
  }

  Future<void> _pickTime() async {
    final picked = await showTimePicker(
      context: context,
      initialTime: _time ?? TimeOfDay.now(),
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(alwaysUse24HourFormat: true),
        child: child!,
      ),
    );
    if (!mounted || picked == null) return;
    setState(() => _time = picked);
  }

  Future<void> _pickDate() async {
    final first = DateTime(BellSchedule.firstDateYear);
    final last = DateTime(BellSchedule.lastDateYear, 12, 31);
    final today = DateUtils.dateOnly(DateTime.now());
    var initial = _dates.isEmpty ? today : _dates.last;
    if (initial.isBefore(first)) initial = first;
    if (initial.isAfter(last)) initial = last;
    final picked = await showDatePicker(
      context: context,
      initialDate: initial,
      firstDate: first,
      lastDate: last,
    );
    if (!mounted || picked == null) return;
    setState(() => _dates.add(DateUtils.dateOnly(picked)));
  }

  Future<void> _save() async {
    if (_saving) return;
    setState(() {
      _attemptedSave = true;
      _saveError = null;
    });

    final time = _time;
    final weekly = _type == BellScheduleType.weekly;
    if (!_formKey.currentState!.validate() ||
        time == null ||
        (weekly ? _days.isEmpty : _dates.isEmpty)) {
      return;
    }

    FocusScope.of(context).unfocus();
    setState(() => _saving = true);
    try {
      final existing = widget.schedule;
      final schedule = BellSchedule(
        id: existing?.id ?? int.parse(_id.text, radix: 10),
        profileId: _profileId,
        name: _name.text.trim(),
        type: _type,
        hour: time.hour,
        minute: time.minute,
        durationMilliseconds:
            BellSchedule.parseDurationSeconds(_duration.text)!,
        enabled: _enabled,
        days: weekly ? Set.unmodifiable(_days) : const {},
        dates: weekly ? const {} : Set.unmodifiable(_dates),
      );
      final controller = widget.controller;
      if (existing == null) {
        await controller.addSchedule(schedule);
      } else {
        await controller.updateSchedule(schedule);
      }
      if (mounted && ModalRoute.of(context)?.isCurrent == true) {
        Navigator.of(context).pop(true);
      }
    } on BleCommandException catch (error) {
      if (mounted) setState(() => _saveError = error.message);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final editing = widget.schedule != null;
    final weekly = _type == BellScheduleType.weekly;
    final time = _time;
    final dates = _dates.toList()..sort();
    final controller = widget.controller;
    return PopScope(
      canPop: !_saving,
      child: Scaffold(
        appBar: AppBar(
          title: Text(editing ? 'Edit Schedule' : 'Add Schedule'),
        ),
        body: SafeArea(
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 560),
              child: Form(
                key: _formKey,
                child: SingleChildScrollView(
                  padding: const EdgeInsets.fromLTRB(20, 16, 20, 24),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      TextFormField(
                        controller: _name,
                        enabled: !_saving,
                        textCapitalization: TextCapitalization.words,
                        maxLength: BellSchedule.maxNameLength,
                        decoration: const InputDecoration(
                          labelText: 'Schedule Name',
                          hintText: 'Morning Assembly',
                          border: OutlineInputBorder(),
                        ),
                        validator: (value) {
                          final name = value?.trim() ?? '';
                          if (name.isEmpty) return 'Enter a schedule name.';
                          if (name.length > BellSchedule.maxNameLength) {
                            return 'Use 24 characters or fewer.';
                          }
                          if (!RegExp(r'^[\x20-\x7E]+$').hasMatch(name)) {
                            return 'Use printable ASCII characters only.';
                          }
                          return null;
                        },
                      ),
                      const SizedBox(height: 8),
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Expanded(
                            child: TextFormField(
                              controller: _id,
                              enabled: !_saving,
                              readOnly: editing,
                              keyboardType: TextInputType.number,
                              decoration: InputDecoration(
                                labelText: 'Schedule ID',
                                helperText:
                                    editing ? 'Fixed ID' : 'Use an unused ID',
                                errorMaxLines: 2,
                                border: const OutlineInputBorder(),
                              ),
                              validator: (value) {
                                final id = int.tryParse(value ?? '', radix: 10);
                                if (id == null ||
                                    id < 1 ||
                                    id > BellSchedule.maxId) {
                                  return 'Enter an ID from 1 to ${BellSchedule.maxId}.';
                                }
                                if (!editing &&
                                    widget.usedScheduleIds.contains(id)) {
                                  return 'This ID is already used on Smart Bell.';
                                }
                                return null;
                              },
                            ),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: TextFormField(
                              controller: _duration,
                              enabled: !_saving,
                              keyboardType:
                                  const TextInputType.numberWithOptions(
                                decimal: true,
                              ),
                              decoration: const InputDecoration(
                                labelText: 'Bell Duration',
                                suffixText: 'sec',
                                helperText: '1–60 seconds',
                                errorMaxLines: 2,
                                border: OutlineInputBorder(),
                              ),
                              validator: (value) {
                                if (BellSchedule.parseDurationSeconds(
                                        value ?? '') ==
                                    null) {
                                  return 'Enter 1 to 60 seconds.';
                                }
                                return null;
                              },
                            ),
                          ),
                        ],
                      ),
                      if (widget.profiles.isNotEmpty) ...[
                        const SizedBox(height: 12),
                        DropdownButtonFormField<int>(
                          value: _profileId,
                          isExpanded: true,
                          decoration: const InputDecoration(
                            labelText: 'Schedule Profile',
                            border: OutlineInputBorder(),
                          ),
                          items: [
                            for (final profile in widget.profiles)
                              DropdownMenuItem(
                                  value: profile.id, child: Text(profile.name)),
                          ],
                          onChanged: _saving
                              ? null
                              : (value) => setState(() => _profileId = value),
                          validator: (value) =>
                              value == null ? 'Select a profile.' : null,
                        ),
                      ],
                      const SizedBox(height: 12),
                      OutlinedButton.icon(
                        onPressed: _saving ? null : _pickTime,
                        icon: const Icon(Icons.schedule_rounded),
                        label: Text(time == null
                            ? 'Choose Time (24-hour)'
                            : 'Time: ${BellSchedule.formatTime(time.hour, time.minute)}'),
                      ),
                      if (_attemptedSave && time == null)
                        const _FormMessage(message: 'Choose a bell time.'),
                      const SizedBox(height: 16),
                      Text('Schedule Type', style: theme.textTheme.titleSmall),
                      const SizedBox(height: 8),
                      SegmentedButton<BellScheduleType>(
                        showSelectedIcon: false,
                        segments: const [
                          ButtonSegment(
                            value: BellScheduleType.weekly,
                            label: Text('Weekly'),
                          ),
                          ButtonSegment(
                            value: BellScheduleType.dates,
                            label: Text('Specific Dates'),
                          ),
                        ],
                        selected: {_type},
                        onSelectionChanged: _saving
                            ? null
                            : (selection) =>
                                setState(() => _type = selection.single),
                      ),
                      const SizedBox(height: 12),
                      if (weekly)
                        Wrap(
                          spacing: 8,
                          runSpacing: 4,
                          children: [
                            for (var day = 0; day < _weekdays.length; day++)
                              FilterChip(
                                label: Text(_weekdays[day]),
                                selected: _days.contains(day),
                                onSelected: _saving
                                    ? null
                                    : (selected) => setState(() {
                                          if (selected) {
                                            _days.add(day);
                                          } else {
                                            _days.remove(day);
                                          }
                                        }),
                              ),
                          ],
                        )
                      else ...[
                        OutlinedButton.icon(
                          onPressed:
                              _saving || dates.length >= BellSchedule.maxDates
                                  ? null
                                  : _pickDate,
                          icon: const Icon(Icons.calendar_today_outlined),
                          label: const Text('Add date'),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          '${dates.length} of ${BellSchedule.maxDates} dates selected',
                          style: theme.textTheme.bodySmall,
                        ),
                        Wrap(
                          spacing: 8,
                          runSpacing: 4,
                          children: [
                            for (final date in dates)
                              InputChip(
                                label: Text(BellSchedule.formatDate(date)),
                                onDeleted: _saving
                                    ? null
                                    : () => setState(() => _dates.remove(date)),
                              ),
                          ],
                        ),
                      ],
                      if (_attemptedSave &&
                          (weekly ? _days.isEmpty : dates.isEmpty))
                        _FormMessage(
                          message: weekly
                              ? 'Select at least one weekday.'
                              : 'Add at least one date.',
                        ),
                      const SizedBox(height: 8),
                      SwitchListTile(
                        contentPadding: EdgeInsets.zero,
                        title: const Text('Enabled'),
                        value: _enabled,
                        onChanged: _saving
                            ? null
                            : (enabled) => setState(() => _enabled = enabled),
                      ),
                      const SizedBox(height: 8),
                      ListenableBuilder(
                        listenable: controller,
                        builder: (context, _) => _saveControls(
                          editing: editing,
                          ready: controller.isDeviceReady,
                          busy: controller.isRunningCommand,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _saveControls(
      {required bool editing, required bool ready, required bool busy}) {
    final message = _saveError ??
        (!ready
            ? 'Connect to SmartBell-01 to save.'
            : (busy && !_saving
                ? 'Wait for the current command to finish.'
                : null));
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        FilledButton.icon(
          onPressed: !ready || busy || _saving ? null : _save,
          icon: _saving
              ? const SizedBox.square(
                  dimension: 16,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const Icon(Icons.save_outlined),
          label: Text(_saving
              ? 'Saving Schedule…'
              : (editing ? 'Save Changes' : 'Save Schedule')),
        ),
        if (message != null) _FormMessage(message: message),
      ],
    );
  }
}

class _FormMessage extends StatelessWidget {
  const _FormMessage({required this.message});

  final String message;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      liveRegion: true,
      child: Padding(
        padding: const EdgeInsets.only(top: 6, bottom: 4),
        child: Text(
          message,
          style: TextStyle(color: Theme.of(context).colorScheme.error),
        ),
      ),
    );
  }
}
