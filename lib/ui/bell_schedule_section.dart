import 'package:flutter/material.dart';

import '../schedules/bell_schedule.dart';

class BellScheduleSection extends StatelessWidget {
  const BellScheduleSection({
    super.key,
    required this.schedules,
    required this.loading,
    required this.busy,
    required this.error,
    required this.confirmation,
    required this.onRefresh,
    required this.onAdd,
    required this.onEdit,
    required this.onToggle,
    required this.onDelete,
    this.profileName,
    this.browsingInactiveProfile = false,
    this.totalSchedules,
  });

  final List<BellSchedule>? schedules;
  final bool loading;
  final bool busy;
  final String? error;
  final String? confirmation;
  final VoidCallback onRefresh;
  final VoidCallback onAdd;
  final ValueChanged<BellSchedule> onEdit;
  final void Function(BellSchedule, bool) onToggle;
  final ValueChanged<BellSchedule> onDelete;
  final String? profileName;
  final bool browsingInactiveProfile;
  final int? totalSchedules;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final items = schedules;
    final total = totalSchedules;
    final full = (total ?? items?.length ?? 0) >= BellSchedule.maxSchedules;
    final heading =
        browsingInactiveProfile ? 'Manage Schedules' : 'Bell Schedules';
    final profile = profileName;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(profile == null ? heading : '$heading · $profile',
                  style: theme.textTheme.titleLarge),
            ),
            IconButton(
              tooltip: 'Refresh schedules',
              onPressed: busy ? null : onRefresh,
              icon: const Icon(Icons.refresh_rounded),
            ),
          ],
        ),
        if (browsingInactiveProfile)
          const Padding(
            padding: EdgeInsets.only(bottom: 8),
            child: Text('Viewing an inactive profile.'),
          ),
        Wrap(
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: 12,
          runSpacing: 8,
          children: [
            Text(
              total != null
                  ? '$total of ${BellSchedule.maxSchedules} schedules on Smart Bell'
                  : items == null
                      ? 'Schedule count unavailable'
                      : '${items.length} of ${BellSchedule.maxSchedules} schedules',
              style: theme.textTheme.titleSmall,
            ),
            FilledButton.icon(
              onPressed: full || busy ? null : onAdd,
              icon: const Icon(Icons.add_rounded),
              label: const Text('Add Schedule'),
            ),
          ],
        ),
        if (loading) ...[
          const SizedBox(height: 12),
          const LinearProgressIndicator(semanticsLabel: 'Loading schedules'),
        ],
        if (confirmation != null) _StatusMessage(confirmation!),
        if (error != null) _StatusMessage(error!, isError: true),
        if (items == null && error == null)
          _StatusMessage(
              loading ? 'Loading saved schedules…' : 'Waiting for Smart Bell…')
        else if (items != null && items.isEmpty)
          const _StatusMessage('No bell schedules saved yet.')
        else if (items != null) ...[
          const SizedBox(height: 12),
          for (final schedule in items)
            Padding(
              key: ValueKey(schedule.id),
              padding: const EdgeInsets.only(bottom: 10),
              child: _ScheduleCard(
                schedule: schedule,
                onEdit: busy ? null : () => onEdit(schedule),
                onToggle: busy ? null : (value) => onToggle(schedule, value),
                onDelete: busy ? null : () => onDelete(schedule),
              ),
            ),
        ],
      ],
    );
  }
}

class _StatusMessage extends StatelessWidget {
  const _StatusMessage(this.message, {this.isError = false});

  final String message;
  final bool isError;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: Semantics(
        liveRegion: true,
        child: Text(
          message,
          style: TextStyle(
              color: isError ? colors.error : colors.onSurfaceVariant),
        ),
      ),
    );
  }
}

class _ScheduleCard extends StatelessWidget {
  const _ScheduleCard({
    required this.schedule,
    required this.onToggle,
    required this.onEdit,
    required this.onDelete,
  });

  static const _weekdays = ['Sun', 'Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat'];

  final BellSchedule schedule;
  final ValueChanged<bool>? onToggle;
  final VoidCallback? onEdit;
  final VoidCallback? onDelete;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final days = schedule.days.toList()..sort();
    final dates = schedule.dates.toList()..sort();
    final weekly = schedule.type == BellScheduleType.weekly;
    final time = TimeOfDay(hour: schedule.hour, minute: schedule.minute);
    final localizations = MaterialLocalizations.of(context);
    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 12, 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child:
                      Text(schedule.name, style: theme.textTheme.titleMedium),
                ),
                const SizedBox(width: 8),
                Semantics(
                  label: '${schedule.name} enabled',
                  child: Switch(value: schedule.enabled, onChanged: onToggle),
                ),
              ],
            ),
            Text(
              localizations.formatTimeOfDay(time, alwaysUse24HourFormat: false),
              style: theme.textTheme.headlineSmall,
            ),
            const SizedBox(height: 4),
            Text(weekly
                ? 'Weekly · ${days.map((day) => _weekdays[day]).join(', ')}'
                : 'Specific dates · ${dates.map(localizations.formatShortDate).join(', ')}'),
            const SizedBox(height: 4),
            Text(
              '${schedule.durationSecondsText} sec · ${schedule.enabled ? 'Enabled' : 'Disabled'}',
              style: theme.textTheme.bodySmall,
            ),
            Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                TextButton.icon(
                  onPressed: onEdit,
                  icon: const Icon(Icons.edit_outlined),
                  label: const Text('Edit'),
                ),
                IconButton(
                  tooltip: 'Delete',
                  onPressed: onDelete,
                  icon: const Icon(Icons.delete_outline_rounded),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
