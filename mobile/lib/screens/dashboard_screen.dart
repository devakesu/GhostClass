import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:ghostclass/config/app_config.dart';
import 'package:ghostclass/logic/attendance_utils.dart';
import 'package:ghostclass/logic/error_utils.dart';
import 'package:ghostclass/providers/academic_provider.dart';
import 'package:ghostclass/providers/auth_provider.dart';
import 'package:ghostclass/providers/dashboard_provider.dart';
import 'package:ghostclass/services/api_service.dart';
import 'package:ghostclass/services/logger.dart';
import 'package:ghostclass/widgets/dashboard/class_selection_dialog.dart';
import 'package:ghostclass/widgets/dashboard/course_list_section.dart';
import 'package:ghostclass/widgets/dashboard/header_section.dart';
import 'package:ghostclass/widgets/dashboard/progress_section.dart';
import 'package:ghostclass/widgets/dashboard/stats_grid_section.dart';
import 'package:ghostclass/widgets/dashboard/trend_chart.dart';
import 'package:ghostclass/widgets/loading_overlay.dart';
import 'package:ghostclass/widgets/service_error_view.dart';
import 'package:ghostclass/widgets/service_refresh_indicator.dart';
import 'package:ghostclass/widgets/service_toast.dart';
import 'package:material_ui/material_ui.dart';

class DashboardScreen extends ConsumerStatefulWidget {
  const DashboardScreen({super.key});

  @override
  ConsumerState<DashboardScreen> createState() => _DashboardScreenState();
}

class _DashboardScreenState extends ConsumerState<DashboardScreen> {
  bool _isDialogOpen = false;
  bool _hasSeenSyncing = false;

  void _checkAndShowClassDialog() {
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted || _isDialogOpen) return;
      final user = ref.read(authProvider).value;
      if (user == null) return;
      final profile = user.profile;
      final isSyncing = user.isSyncing;

      if (!isSyncing &&
          (profile?.classField?.id == null ||
              profile!.classField!.id.isEmpty)) {
        setState(() => _isDialogOpen = true);
        await showDialog<void>(
          context: context,
          barrierDismissible: false,
          builder: (context) => const ClassSelectionDialog(),
        );
        if (mounted) {
          setState(() => _isDialogOpen = false);
        }
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final dashboardState = ref.watch(dashboardProvider);
    final data = dashboardState.value;
    final user = ref.watch(authProvider).value;
    final isSyncing = user?.isSyncing ?? false;
    final academicAsync = ref.watch(academicProvider);
    final isSwitchingAcademicPeriod = ref.watch(
      academicPeriodSwitchingProvider,
    );

    if (isSyncing) {
      _hasSeenSyncing = true;
    }

    final isStalePeriod =
        data != null &&
        academicAsync.value != null &&
        (semestersDiffer(
              data.selectedSemester,
              academicAsync.value!.semester,
            ) ||
            yearsDiffer(data.selectedYear, academicAsync.value!.year));

    // `hasData` is true only when we have both attendance data AND tracking
    // data loaded. `DashboardData.trackingLoaded` is false when the fast-path
    // returned before the tracking disk-cache resolved — in that case the
    // overlay stays up until the tracking listener flips it to true.
    final hasData = data != null && data.trackingLoaded;
    if ((isSyncing && !hasData) ||
        (academicAsync.isLoading && !hasData) ||
        (dashboardState.isLoading && !hasData)) {
      return Scaffold(
        backgroundColor: Theme.of(context).scaffoldBackgroundColor,
        body: const LoadingOverlay(isFullScreen: false, showLogo: false),
      );
    }

    if (isStalePeriod) {
      // Semester/year changed — show a descriptive loading state instead of
      // a blank screen, so the user knows we're waiting on EzyGo to update.
      return Scaffold(
        backgroundColor: Theme.of(context).scaffoldBackgroundColor,
        body: const LoadingOverlay(
          isFullScreen: false,
          showLogo: false,
          message: 'Waiting on EzyGo...',
        ),
      );
    }

    if (dashboardState.hasError || data == null) {
      return Scaffold(
        backgroundColor: Theme.of(context).scaffoldBackgroundColor,
        body: ServiceErrorView(
          error: dashboardState.error,
          onRetry: () async {
            if (!mounted) return;
            ref.read(apiServiceProvider).clearCaches();
            ref
              ..invalidate(dashboardProvider)
              ..invalidate(institutionsProvider);
            try {
              if (!mounted) return;
              await ref
                  .read(dashboardProvider.future)
                  .timeout(AppConfig.defaultTimeout);
            } on Object catch (e, st) {
              if (e is TimeoutException ||
                  isEzygoOutageOrCancellation(e) ||
                  isUnauthorizedError(e)) {
                AppLogger.w('DashboardScreen: Retry failed ($e)');
              } else {
                AppLogger.e('DashboardScreen: Retry failed', e, st);
              }
              rethrow;
            }
          },
        ),
      );
    }

    if (user != null && !isSyncing && _hasSeenSyncing) {
      _checkAndShowClassDialog();
    }

    return Scaffold(
      backgroundColor: Theme.of(context).scaffoldBackgroundColor,
      body: Stack(
        children: [
          _DashboardContent(data: data),
          if (isSwitchingAcademicPeriod)
            Positioned.fill(
              child: AbsorbPointer(
                child: ColoredBox(
                  color: Theme.of(context).scaffoldBackgroundColor,
                  child: const LoadingOverlay(
                    isFullScreen: false,
                    showLogo: false,
                    message: 'Switching academic period...',
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _DashboardContent extends ConsumerWidget {
  const _DashboardContent({required this.data});
  final DashboardData data;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final userSettings = ref.watch(
      authProvider.select((v) => v.value?.settings),
    );
    final bunkEnabled = userSettings?.bunkCalculatorEnabled ?? true;
    final targetValue = (userSettings?.targetPercentage ?? 75).toDouble();

    return ServiceRefreshIndicator(
      onRefresh: () async {
        try {
          await ref.read(dashboardProvider.notifier).refresh();
        } on Object {
          if (!context.mounted) rethrow;
          ServiceToast.show(context, 'Refresh failed', isError: true);
          rethrow;
        }
      },
      child: CustomScrollView(
        physics: const BouncingScrollPhysics(
          parent: AlwaysScrollableScrollPhysics(),
        ),
        slivers: [
          HeaderSection(data: data),
          OverallProgressSection(stats: data.stats, targetValue: targetValue),
          TrendChartSection(
            stats: data.stats,
            targetPercentage: targetValue,
            disabledCodes: data.disabledCodes,
            courseTargets: userSettings?.courseTargets ?? const {},
          ),
          StatsGridSection(stats: data.stats, activeCount: data.courses.length),
          const CourseLineupHeader(),
          CourseListSection(
            courses: data.courses,
            stats: data.stats,
            selectedSemester: data.selectedSemester,
            selectedYear: data.selectedYear,
            bunkEnabled: bunkEnabled,
            targetPercentage: targetValue,
            instructors: data.instructors,
            className: data.className,
          ),
          SliverToBoxAdapter(
            child: SizedBox(height: MediaQuery.of(context).padding.bottom + 90),
          ),
        ],
      ),
    );
  }
}
