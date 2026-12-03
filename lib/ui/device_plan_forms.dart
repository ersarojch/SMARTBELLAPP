import 'dart:convert';

import 'package:flutter/material.dart';

import '../ble/ble_command_request.dart';
import '../schedules/bell_schedule.dart';
import '../schedules/device_bell_plan.dart';
import '../schedules/bell_closure.dart';

class ProfileEditor extends StatefulWidget {
  const ProfileEditor({
    super.key,
    required this.id,
    required this.onSave,
    this.profile,
    this.active = false,
  });

  final int id;
  final DeviceProfile? profile;
  final bool active;
  final Future<void> Function(DeviceProfile) onSave;

  @override
  State<ProfileEditor> createState() => _ProfileEditorState();
}

class _ProfileEditorState extends State<ProfileEditor> {
  final _form = GlobalKey<FormState>();
  late final _name = TextEditingController(text: widget.profile?.name);
  late final _description =
      TextEditingController(text: widget.profile?.description);
  late bool _enabled = widget.profile?.enabled ?? true;

  @override
  void dispose() {
    _name.dispose();
    _description.dispose();
    super.dispose();
  }

  Future<bool> _save() async {
    if (!_form.currentState!.validate()) return false;
    await widget.onSave(DeviceProfile(
      id: widget.id,
      name: _name.text.trim(),
      description: _description.text.trim(),
      enabled: _enabled,
      scheduleCount: widget.profile?.scheduleCount ?? 0,
    ));
    return true;
  }

  @override
  Widget build(BuildContext context) => _PlanEditor(
        title: widget.profile == null ? 'Add Profile' : 'Edit Profile',
        form: _form,
        onSave: _save,
        children: [
          _NameField(
              controller: _name,
              label: 'Profile Name',
              hint: 'Exam Schedule',
              maxBytes: DeviceProfile.maxNameBytes),
          const SizedBox(height: 12),
          _DescriptionField(controller: _description),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Enabled'),
            value: _enabled,
            subtitle: widget.active ? const Text('Active profile') : null,
            onChanged: widget.active
                ? null
                : (value) => setState(() => _enabled = value),
          ),
        ],
      );
}

class ClosureEditor extends StatefulWidget {
  const ClosureEditor(
      {super.key, required this.id, required this.onSave, this.closure});

  final int id;
  final BellClosure? closure;
  final Future<void> Function(BellClosure) onSave;

  @override
  State<ClosureEditor> createState() => _ClosureEditorState();
}

class _ClosureEditorState extends State<ClosureEditor> {
  static final _firstDate = DateTime(BellSchedule.firstDateYear);
  static final _lastDate = DateTime(BellSchedule.lastDateYear, 12, 31);

  final _form = GlobalKey<FormState>();
  late final _name = TextEditingController(text: widget.closure?.name);
  late final _dates = <DateTime>{...?widget.closure?.dates};
  late ClosureType _type = widget.closure?.type ?? ClosureType.holiday;
  late bool _enabled = widget.closure?.enabled ?? true;
  late DateTimeRange? _range = _existingRange();
  bool _validateDates = false;

  DateTimeRange? _existingRange() {
    final closure = widget.closure;
    if (closure == null || closure.type != ClosureType.vacation) return null;
    return DateTimeRange(
      start: DateUtils.dateOnly(closure.startDate),
      end: DateUtils.dateOnly(closure.endDate),
    );
  }

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  Future<void> _pickDate() async {
    final date = await showDatePicker(
      context: context,
      initialDate: _dates.isEmpty ? null : DateUtils.dateOnly(_dates.last),
      firstDate: _firstDate,
      lastDate: _lastDate,
    );
    if (mounted && date != null) setState(() => _dates.add(planDay(date)));
  }

  Future<void> _pickRange() async {
    final range = await showDateRangePicker(
      context: context,
      firstDate: _firstDate,
      lastDate: _lastDate,
      initialDateRange: _range,
    );
    if (mounted && range != null) setState(() => _range = range);
  }

  String? get _dateError {
    if (!_validateDates) return null;
    if (_type == ClosureType.holiday && _dates.isEmpty) {
      return 'Choose at least one holiday date.';
    }
    if (_type == ClosureType.vacation && _range == null) {
      return 'Choose a start and end date.';
    }
    return null;
  }

  Future<bool> _save() async {
    setState(() => _validateDates = true);
    if (!_form.currentState!.validate() || _dateError != null) return false;
    final name = _name.text.trim();
    final range = _range;
    final entry = _type == ClosureType.holiday
        ? BellClosure.holiday(
            id: widget.id,
            name: name,
            dates: _dates,
            enabled: _enabled,
          )
        : BellClosure.vacation(
            id: widget.id,
            name: name,
            startDate: range!.start,
            endDate: range.end,
            enabled: _enabled,
          );
    await widget.onSave(entry);
    return true;
  }

  @override
  Widget build(BuildContext context) {
    final dates = _dates.toList()..sort();
    final range = _range;
    final dateError = _dateError;
    return _PlanEditor(
      title: widget.closure == null
          ? 'Add Holiday / Vacation'
          : 'Edit Holiday / Vacation',
      form: _form,
      onSave: _save,
      children: [
        _NameField(controller: _name, label: 'Name', hint: 'Public Holiday'),
        const SizedBox(height: 12),
        SegmentedButton<ClosureType>(
          segments: const [
            ButtonSegment(value: ClosureType.holiday, label: Text('Holiday')),
            ButtonSegment(value: ClosureType.vacation, label: Text('Vacation')),
          ],
          selected: {_type},
          onSelectionChanged: (values) => setState(() => _type = values.single),
        ),
        const SizedBox(height: 12),
        if (_type == ClosureType.holiday) ...[
          OutlinedButton.icon(
            onPressed: dates.length < DeviceClosures.maxHolidayDates
                ? _pickDate
                : null,
            icon: const Icon(Icons.event_outlined),
            label: const Text('Add Holiday Date'),
          ),
          Text(
              '${dates.length} of ${DeviceClosures.maxHolidayDates} dates selected'),
          Wrap(
            spacing: 8,
            children: [
              for (final date in dates)
                InputChip(
                  label: Text(BellSchedule.formatDate(date)),
                  onDeleted: () => setState(() => _dates.remove(date)),
                ),
            ],
          ),
        ] else ...[
          OutlinedButton.icon(
            onPressed: _pickRange,
            icon: const Icon(Icons.date_range_outlined),
            label: const Text('Choose Start and End Dates'),
          ),
          if (range != null) ...[
            Text('Start Date: ${BellSchedule.formatDate(range.start)}'),
            Text('End Date: ${BellSchedule.formatDate(range.end)}'),
          ],
        ],
        if (dateError != null)
          Text(dateError,
              style: TextStyle(color: Theme.of(context).colorScheme.error)),
        const SizedBox(height: 12),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('Enabled'),
          value: _enabled,
          onChanged: (value) => setState(() => _enabled = value),
        ),
      ],
    );
  }
}

class _PlanEditor extends StatefulWidget {
  const _PlanEditor({
    required this.title,
    required this.form,
    required this.children,
    required this.onSave,
  });

  final String title;
  final GlobalKey<FormState> form;
  final List<Widget> children;
  final Future<bool> Function() onSave;

  @override
  State<_PlanEditor> createState() => _PlanEditorState();
}

class _PlanEditorState extends State<_PlanEditor> {
  bool _saving = false;
  String? _error;

  Future<void> _save() async {
    if (_saving) return;
    FocusScope.of(context).unfocus();
    setState(() {
      _error = null;
      _saving = true;
    });
    try {
      final saved = await widget.onSave();
      if (saved && mounted && ModalRoute.of(context)?.isCurrent == true) {
        Navigator.of(context).pop(true);
      }
    } on BleCommandException catch (error) {
      if (mounted) setState(() => _error = error.message);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) => PopScope(
        canPop: !_saving,
        child: Scaffold(
          appBar: AppBar(title: Text(widget.title)),
          body: SafeArea(
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 560),
                child: Form(
                  key: widget.form,
                  child: ListView(
                    padding: const EdgeInsets.all(20),
                    children: [
                      IgnorePointer(
                          ignoring: _saving,
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: widget.children,
                          )),
                      const SizedBox(height: 8),
                      FilledButton(
                          onPressed: _saving ? null : _save,
                          child:
                              Text(_saving ? 'Saving…' : 'Save to Smart Bell')),
                      if (_saving) const LinearProgressIndicator(),
                      if (_error != null)
                        Semantics(
                          liveRegion: true,
                          child: Text(_error!,
                              style: TextStyle(
                                  color: Theme.of(context).colorScheme.error)),
                        ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      );
}

class _NameField extends StatelessWidget {
  const _NameField(
      {required this.controller,
      required this.label,
      required this.hint,
      this.maxBytes});

  final TextEditingController controller;
  final String label;
  final String hint;
  final int? maxBytes;

  @override
  Widget build(BuildContext context) => TextFormField(
        controller: controller,
        textCapitalization: TextCapitalization.words,
        decoration: InputDecoration(
          labelText: label,
          hintText: hint,
          border: const OutlineInputBorder(),
        ),
        validator: (value) {
          final name = value?.trim() ?? '';
          final limit = maxBytes;
          if (name.isEmpty) return 'Enter a name.';
          if (limit != null && utf8.encode(name).length > limit) {
            return 'Use a name of $limit UTF-8 bytes or fewer.';
          }
          return null;
        },
      );
}

class _DescriptionField extends StatelessWidget {
  const _DescriptionField({required this.controller});

  final TextEditingController controller;

  @override
  Widget build(BuildContext context) => TextFormField(
        controller: controller,
        minLines: 2,
        maxLines: 4,
        decoration: const InputDecoration(
          labelText: 'Description (optional)',
          border: OutlineInputBorder(),
        ),
        validator: (value) => utf8.encode(value?.trim() ?? '').length >
                DeviceProfile.maxDescriptionBytes
            ? 'Use ${DeviceProfile.maxDescriptionBytes} UTF-8 bytes or fewer.'
            : null,
      );
}
