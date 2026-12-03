import 'package:flutter/material.dart';

import '../schedules/bell_closure.dart';
import '../schedules/bell_schedule.dart';
import '../schedules/device_bell_plan.dart';

enum ProfileAction { edit, copy, delete }

class DevicePlanSection extends StatelessWidget {
  const DevicePlanSection({
    super.key,
    required this.profiles,
    required this.selectedProfileId,
    required this.closures,
    required this.rtcTime,
    required this.busy,
    required this.loading,
    required this.profilesError,
    required this.closuresError,
    required this.error,
    required this.scheduleSection,
    required this.onBrowse,
    required this.onRefresh,
    required this.onAddProfile,
    required this.onActivateProfile,
    required this.onProfileAction,
    required this.onToggleProfile,
    required this.onAddClosure,
    required this.onEditClosure,
    required this.onDeleteClosure,
    required this.onToggleClosure,
  });

  final DeviceProfiles? profiles;
  final int? selectedProfileId;
  final List<BellClosure>? closures;
  final DateTime? rtcTime;
  final bool busy;
  final bool loading;
  final String? profilesError;
  final String? closuresError;
  final String? error;
  final Widget scheduleSection;
  final ValueChanged<int?> onBrowse;
  final VoidCallback onRefresh;
  final VoidCallback onAddProfile;
  final ValueChanged<DeviceProfile> onActivateProfile;
  final void Function(DeviceProfile, ProfileAction) onProfileAction;
  final void Function(DeviceProfile, bool) onToggleProfile;
  final VoidCallback onAddClosure;
  final ValueChanged<BellClosure> onEditClosure;
  final ValueChanged<BellClosure> onDeleteClosure;
  final void Function(BellClosure, bool) onToggleClosure;

  @override
  Widget build(BuildContext context) {
    final profiles = this.profiles;
    final holidays = closures;
    final rtc = rtcTime;
    final profilesEditable = !busy && profilesError == null;
    final closuresEditable = !busy && closuresError == null;
    final theme = Theme.of(context);
    final upcoming = holidays
        ?.where((item) =>
            item.enabled && (rtc == null || item.nextDayOnOrAfter(rtc) != null))
        .toList();
    if (rtc != null) {
      upcoming?.sort((a, b) =>
          a.nextDayOnOrAfter(rtc)!.compareTo(b.nextDayOnOrAfter(rtc)!));
    }
    final others =
        holidays?.where((item) => !upcoming!.contains(item)).toList();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
                child: Text('Schedule Profiles',
                    style: theme.textTheme.titleLarge)),
            IconButton(
              tooltip: 'Refresh device plan',
              onPressed: busy ? null : onRefresh,
              icon: const Icon(Icons.refresh),
            ),
          ],
        ),
        if (loading)
          const LinearProgressIndicator(semanticsLabel: 'Updating device plan'),
        if (error != null) _PlanMessage(error!, isError: true),
        if (profilesError != null) _PlanMessage(profilesError!, isError: true),
        if (profiles != null)
          for (final profile in profiles.items)
            _profileRow(
              context,
              profile,
              active: profile.id == profiles.activeId,
              editable: profilesEditable,
              hasRoom: profiles.items.length < DeviceProfile.maxCount,
            ),
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: FilledButton.tonalIcon(
            onPressed: profilesEditable &&
                    profiles != null &&
                    profiles.items.length < DeviceProfile.maxCount
                ? onAddProfile
                : null,
            icon: const Icon(Icons.add),
            label: const Text('Add Profile'),
          ),
        ),
        const SizedBox(height: 16),
        if (profiles != null) ...[
          DropdownButtonFormField<int>(
            key: ValueKey(selectedProfileId),
            value: selectedProfileId,
            isExpanded: true,
            decoration: const InputDecoration(
              labelText: 'Browse schedules by profile',
              border: OutlineInputBorder(),
            ),
            items: [
              for (final profile in profiles.items)
                DropdownMenuItem(
                  value: profile.id,
                  child: Text(
                    profile.id == profiles.activeId
                        ? '${profile.name} (active)'
                        : profile.name,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
            ],
            onChanged: profilesEditable ? onBrowse : null,
          ),
          const SizedBox(height: 8),
        ],
        scheduleSection,
        const SizedBox(height: 16),
        Text('Holidays & Vacations', style: theme.textTheme.titleLarge),
        Wrap(
          spacing: 12,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            if (holidays != null)
              Text('${holidays.length} of ${DeviceClosures.maxCount} saved'),
            FilledButton.tonalIcon(
              onPressed: closuresEditable &&
                      holidays != null &&
                      holidays.length < DeviceClosures.maxCount
                  ? onAddClosure
                  : null,
              icon: const Icon(Icons.event_available_outlined),
              label: const Text('Add Holiday'),
            ),
          ],
        ),
        if (closuresError != null) _PlanMessage(closuresError!, isError: true),
        if (upcoming != null) ...[
          if (upcoming.isEmpty)
            _PlanMessage(rtc == null
                ? 'No enabled holidays or vacations.'
                : 'No upcoming holidays or vacations.'),
          for (final item in upcoming) _closureRow(item, closuresEditable),
          if (others!.isNotEmpty)
            ExpansionTile(
              tilePadding: EdgeInsets.zero,
              title: const Text('Past or disabled closures'),
              children: [
                for (final item in others) _closureRow(item, closuresEditable)
              ],
            ),
        ],
      ],
    );
  }

  Widget _profileRow(BuildContext context, DeviceProfile profile,
      {required bool active, required bool editable, required bool hasRoom}) {
    final mayDelete = !active &&
        profile.id != DeviceProfile.defaultId &&
        profile.scheduleCount == 0;
    final colors = Theme.of(context).colorScheme;
    return Card(
      key: ValueKey('schedule-profile-${profile.id}'),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ListTile(
            title: Wrap(
              spacing: 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Text(profile.name),
                if (active)
                  DecoratedBox(
                    decoration: ShapeDecoration(
                      color: colors.primaryContainer,
                      shape: const StadiumBorder(),
                    ),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 8, vertical: 2),
                      child: Text('Active',
                          style: Theme.of(context)
                              .textTheme
                              .labelMedium
                              ?.copyWith(color: colors.onPrimaryContainer)),
                    ),
                  ),
              ],
            ),
            subtitle: Text([
              if (!profile.enabled) 'Disabled',
              '${profile.scheduleCount} ${profile.scheduleCount == 1 ? 'schedule' : 'schedules'}',
              if (profile.description.isNotEmpty) profile.description,
            ].join('\n')),
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Switch(
                  value: profile.enabled,
                  onChanged: editable && !active
                      ? (value) => onToggleProfile(profile, value)
                      : null,
                ),
                PopupMenuButton<ProfileAction>(
                  enabled: editable,
                  tooltip: 'Actions for ${profile.name}',
                  onSelected: (action) => onProfileAction(profile, action),
                  itemBuilder: (_) => [
                    const PopupMenuItem(
                        value: ProfileAction.edit, child: Text('Edit')),
                    PopupMenuItem(
                        value: ProfileAction.copy,
                        enabled: hasRoom,
                        child: const Text('Copy Profile')),
                    PopupMenuItem(
                        value: ProfileAction.delete,
                        enabled: mayDelete,
                        child: const Text('Delete')),
                  ],
                ),
              ],
            ),
          ),
          if (!active)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 4),
              child: Align(
                alignment: AlignmentDirectional.centerStart,
                child: OutlinedButton(
                  onPressed: editable && profile.enabled
                      ? () => onActivateProfile(profile)
                      : null,
                  child: const Text('Set as Active'),
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _closureRow(BellClosure item, bool editable) => Card(
        child: ListTile(
          title: Text(item.name),
          subtitle: Text(
              '${item.type == ClosureType.holiday ? 'Holiday' : 'Vacation'} · ${_closureDates(item)}'),
          trailing: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Switch(
                value: item.enabled,
                onChanged:
                    editable ? (value) => onToggleClosure(item, value) : null,
              ),
              PopupMenuButton<bool>(
                enabled: editable,
                tooltip: 'Actions for ${item.name}',
                onSelected: (edit) =>
                    (edit ? onEditClosure : onDeleteClosure)(item),
                itemBuilder: (_) => const [
                  PopupMenuItem(value: true, child: Text('Edit')),
                  PopupMenuItem(value: false, child: Text('Delete')),
                ],
              ),
            ],
          ),
        ),
      );
}

String _closureDates(BellClosure item) => item.type == ClosureType.holiday
    ? item.dates.map(BellSchedule.formatDate).join(', ')
    : '${BellSchedule.formatDate(item.startDate)} – ${BellSchedule.formatDate(item.endDate)}';

class _PlanMessage extends StatelessWidget {
  const _PlanMessage(this.message, {this.isError = false});

  final String message;
  final bool isError;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(bottom: 8),
        child: Semantics(
          liveRegion: true,
          child: Text(message,
              style: TextStyle(
                  color: isError ? Theme.of(context).colorScheme.error : null)),
        ),
      );
}
