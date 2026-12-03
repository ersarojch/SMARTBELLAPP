import 'package:flutter/material.dart';

import '../ble/ble_controller.dart';
import '../ble/rtc_sync_request.dart';
import '../schedules/bell_schedule.dart';
import '../schedules/bell_timeline.dart';
import '../schedules/bell_closure.dart';

class BellDashboard extends StatelessWidget {
  const BellDashboard({
    super.key,
    required this.controller,
    required this.schedules,
    required this.scheduleSection,
    this.activeProfileName,
    this.closures,
    this.waitingForClosures = false,
  });

  final BleController controller;
  final List<BellSchedule>? schedules;
  final Widget scheduleSection;
  final String? activeProfileName;
  final List<BellClosure>? closures;
  final bool waitingForClosures;

  @override
  Widget build(BuildContext context) {
    final now = controller.currentRtcTime;
    final saved = schedules;
    final closures = this.closures ?? const <BellClosure>[];
    final activeClosures = now == null
        ? const <BellClosure>[]
        : closures.where((item) => item.enabled && item.covers(now)).toList();
    final timeline = now == null || saved == null || waitingForClosures
        ? null
        : BellTimeline.calculate(now, saved, closures: closures);
    final unavailable = now == null
        ? 'Waiting for a valid RTC reading.'
        : waitingForClosures
            ? 'Next bell is unavailable until holidays are loaded.'
            : 'Next bell will appear once saved schedules are loaded.';
    final activeProfile = activeProfileName;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _ConnectedHeader(controller: controller, now: now),
        if (activeProfile != null)
          Padding(
            padding: const EdgeInsets.only(top: 12),
            child: Text('Active Profile · $activeProfile',
                style: Theme.of(context).textTheme.titleLarge),
          ),
        if (activeClosures.isNotEmpty)
          _DashboardCard(children: [
            const Text('Holiday / Vacation Active',
                style: TextStyle(fontWeight: FontWeight.bold)),
            Text(activeClosures.map((item) => item.name).join(', ')),
            const Text('Scheduled ringing is paused today.'),
          ]),
        const SizedBox(height: 12),
        _QuickActions(controller: controller),
        const SizedBox(height: 12),
        _NextBellCard(
            now: now, bells: timeline?.next, unavailable: unavailable),
        const SizedBox(height: 12),
        _TodayCard(now: now, bells: timeline?.today),
        const SizedBox(height: 16),
        scheduleSection,
      ],
    );
  }
}

class _ConnectedHeader extends StatelessWidget {
  const _ConnectedHeader({required this.controller, required this.now});

  final BleController controller;
  final DateTime? now;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final rtc = now;
    final deviceName = controller.selectedDeviceName;
    final pending = controller.isReadingRtc || controller.isSyncingRtc;
    final error = controller.rtcError;
    return _DashboardCard(
      children: [
        Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('Device: $deviceName',
                      style: theme.textTheme.titleMedium),
                  Text('Connection: Connected',
                      style: TextStyle(color: theme.colorScheme.primary)),
                ],
              ),
            ),
            const SizedBox(width: 8),
            OutlinedButton(
              onPressed: controller.disconnect,
              child: const Text('Disconnect'),
            ),
          ],
        ),
        const SizedBox(height: 8),
        if (rtc != null)
          Wrap(
            spacing: 16,
            runSpacing: 4,
            children: [
              Text('RTC Date: ${BellSchedule.formatDate(rtc)}'),
              Text(
                'RTC Time: ${rtc.toIso8601String().substring(11, 19)}',
                style: const TextStyle(
                    fontFeatures: [FontFeature.tabularFigures()]),
              ),
            ],
          )
        else if (error != null)
          _ResultText(error, isError: true)
        else
          Text(
            pending ? 'Reading the device clock…' : 'RTC time unavailable.',
            style: theme.textTheme.bodyMedium
                ?.copyWith(color: theme.colorScheme.onSurfaceVariant),
          ),
      ],
    );
  }
}

class _NextBellCard extends StatelessWidget {
  const _NextBellCard({
    required this.now,
    required this.bells,
    required this.unavailable,
  });

  final DateTime? now;
  final List<BellOccurrence>? bells;
  final String unavailable;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final next = bells;
    final ringsAt = next == null || next.isEmpty ? null : next.first.ringsAt;
    final clock = now;
    return _DashboardCard(
      backgroundColor:
          Color.alphaBlend(colors.primary.withOpacity(0.10), colors.surface),
      children: [
        Row(
          children: [
            Icon(Icons.notifications_active_outlined, color: colors.primary),
            const SizedBox(width: 8),
            Text('Next Bell', style: theme.textTheme.titleMedium),
          ],
        ),
        const SizedBox(height: 8),
        if (ringsAt == null || clock == null)
          Text(next == null ? unavailable : 'No upcoming bells')
        else ...[
          Semantics(
            label: 'Time until the next bell',
            child: FittedBox(
              fit: BoxFit.scaleDown,
              alignment: Alignment.centerLeft,
              child: Text(
                BellTimeline.formatCountdown(ringsAt.difference(clock)),
                style: theme.textTheme.displaySmall?.copyWith(
                  color: colors.primary,
                  fontWeight: FontWeight.w700,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ),
          ),
          Text(
            '${BellSchedule.formatDate(ringsAt)} at ${_ringTime(context, ringsAt)}',
            style: theme.textTheme.bodyMedium
                ?.copyWith(color: colors.onSurfaceVariant),
          ),
          const SizedBox(height: 8),
          for (final bell in next!)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Row(
                children: [
                  Expanded(
                    child: Text(bell.schedule.name,
                        style: theme.textTheme.titleMedium),
                  ),
                  const SizedBox(width: 8),
                  Text('${bell.schedule.durationSecondsText} sec'),
                ],
              ),
            ),
        ],
      ],
    );
  }
}

class _TodayCard extends StatelessWidget {
  const _TodayCard({required this.now, required this.bells});

  final DateTime? now;
  final List<BellOccurrence>? bells;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final items = bells;
    final clock = now;
    return Card(
      margin: EdgeInsets.zero,
      clipBehavior: Clip.antiAlias,
      child: ExpansionTile(
        title: Text("Today's Schedule", style: theme.textTheme.titleMedium),
        subtitle: items == null ? null : Text('${items.length} enabled today'),
        expandedCrossAxisAlignment: CrossAxisAlignment.start,
        childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
        children: [
          if (items == null || clock == null)
            const Text("Today's bells need RTC time and saved schedules.")
          else if (items.isEmpty)
            const Text('No enabled bells scheduled for today.')
          else
            for (final item in items) ...[
              const Divider(height: 16),
              _TodayBell(occurrence: item, past: item.ringsAt.isBefore(clock)),
            ],
        ],
      ),
    );
  }
}

class _TodayBell extends StatelessWidget {
  const _TodayBell({required this.occurrence, required this.past});

  final BellOccurrence occurrence;
  final bool past;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final bell = occurrence.schedule;
    return ListTile(
      contentPadding: EdgeInsets.zero,
      title: Text(
        bell.name,
        style: past ? TextStyle(color: colors.onSurfaceVariant) : null,
      ),
      subtitle: Text(
          '${_ringTime(context, occurrence.ringsAt)} · ${bell.durationSecondsText} sec'),
      trailing: Text(
        past ? 'Past' : 'Upcoming',
        style:
            TextStyle(color: past ? colors.onSurfaceVariant : colors.primary),
      ),
    );
  }
}

class _QuickActions extends StatelessWidget {
  const _QuickActions({required this.controller});

  final BleController controller;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final available = !controller.isRunningCommand;
    final sync = controller.syncResult;
    final bell = controller.bellResult;
    final lastSync = controller.lastSuccessfulSync;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Wrap(
          spacing: 8,
          runSpacing: 4,
          children: [
            FilledButton.tonalIcon(
              onPressed: available ? controller.getRtcTime : null,
              icon: const Icon(Icons.access_time_rounded),
              label: Text(
                  controller.isReadingRtc ? 'Reading RTC…' : 'Get RTC Time'),
            ),
            FilledButton.tonalIcon(
              onPressed: available ? controller.syncRtc : null,
              icon: const Icon(Icons.sync_rounded),
              label: Text(
                  controller.isSyncingRtc ? 'Syncing RTC…' : 'Sync RTC Time'),
            ),
            FilledButton.tonalIcon(
              onPressed: available ? controller.testBell : null,
              icon: const Icon(Icons.notifications_active_outlined),
              label: Text(
                  controller.isTestingBell ? 'Testing bell…' : 'Test Bell'),
            ),
          ],
        ),
        if (bell != null) _ResultText(bell.message, isError: bell.isError),
        if (sync != null) _ResultText(sync.message, isError: sync.isError),
        if (lastSync != null)
          Text(
            'Last successful sync: ${formatRtcDateTime(lastSync).replaceFirst('T', ' ')}',
            style: theme.textTheme.bodySmall
                ?.copyWith(color: theme.colorScheme.onSurfaceVariant),
          ),
      ],
    );
  }
}

class _DashboardCard extends StatelessWidget {
  const _DashboardCard({required this.children, this.backgroundColor});

  final List<Widget> children;
  final Color? backgroundColor;

  @override
  Widget build(BuildContext context) => Card(
        margin: EdgeInsets.zero,
        color: backgroundColor,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: children,
          ),
        ),
      );
}

class _ResultText extends StatelessWidget {
  const _ResultText(this.message, {required this.isError});

  final String message;
  final bool isError;

  @override
  Widget build(BuildContext context) => Semantics(
        liveRegion: true,
        child: Text(
          message,
          style: isError
              ? TextStyle(color: Theme.of(context).colorScheme.error)
              : null,
        ),
      );
}

String _ringTime(BuildContext context, DateTime time) =>
    MaterialLocalizations.of(context).formatTimeOfDay(
      TimeOfDay(hour: time.hour, minute: time.minute),
      alwaysUse24HourFormat: false,
    );
