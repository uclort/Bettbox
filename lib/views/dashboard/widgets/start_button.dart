import 'package:bett_box/common/common.dart';
import 'package:bett_box/providers/providers.dart';
import 'package:bett_box/state.dart';
import 'package:bett_box/widgets/widgets.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

// BETTBOX-CUSTOM: 仪表盘启动卡片只展示运行时长；上游 1.19.8 新增同名 RunTime provider，故改名。
class DashboardRunTime extends ConsumerWidget {
  const DashboardRunTime({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final runTime = ref.watch(runTimeProvider);
    return SizedBox(
      height: getWidgetHeight(context, 1),
      child: CommonCard(
        info: Info(label: appLocalizations.runTime, iconData: Icons.timer),
        child: Container(
          padding: baseInfoEdgeInsets.copyWith(top: 0),
          alignment: Alignment.bottomLeft,
          child: Text(
            utils.getTimeText(runTime),
            style: context.textTheme.bodyMedium?.toLight.adjustSize(1),
          ),
        ),
      ),
    );
  }
}

class AndroidStartButton extends ConsumerStatefulWidget {
  const AndroidStartButton({super.key});

  @override
  ConsumerState<AndroidStartButton> createState() => _AndroidStartButtonState();
}

class _AndroidStartButtonState extends ConsumerState<AndroidStartButton> {
  bool _isDisabled = false;
  bool? _optimisticStart;

  Future<void> _handleStart() async {
    if (_isDisabled) return;
    final newState =
        ref.read(isSmartStoppedProvider) || ref.read(runTimeProvider) == null;
    setState(() {
      _isDisabled = true;
      _optimisticStart = newState;
    });
    try {
      await globalState.appController.updateStatus(newState);
    } catch (e) {
      commonPrint.error('${newState ? 'Start' : 'Stop'} failed: $e');
    } finally {
      if (mounted) {
        setState(() {
          _isDisabled = false;
          _optimisticStart = null;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(startButtonSelectorStateProvider);
    if (!state.isInit || !state.hasProfile) return const SizedBox.shrink();

    final isRestarting = ref.watch(isRestartingCoreProvider);
    final isSmartStopped = ref.watch(isSmartStoppedProvider);
    final isStart = _optimisticStart ?? ref.watch(runTimeProvider) != null;
    final isLoading = _isDisabled || isRestarting;
    return FloatingActionButton(
      heroTag: null,
      // 上游：智能暂停时点击即恢复内核。
      onPressed: isLoading ? null : _handleStart,
      child: isLoading
          ? const SizedBox(
              width: 24,
              height: 24,
              child: CircularProgressIndicator(strokeWidth: 2),
            )
          : Icon(
              isSmartStopped
                  ? Icons.pause_circle_outline
                  : isStart
                  ? Icons.stop
                  : Icons.play_arrow,
            ),
    );
  }
}

mixin StartToggleMixin<T extends ConsumerStatefulWidget> on ConsumerState<T> {
  bool isToggling = false;
  bool? optimisticStart;

  Future<void> toggleStart() async {
    if (isToggling) return;
    final newState =
        ref.read(isSmartStoppedProvider) || ref.read(runTimeProvider) == null;
    setState(() {
      isToggling = true;
      optimisticStart = newState;
    });
    await globalState.appController.safeRun(
      () => globalState.appController.updateStatus(newState),
    );
    if (mounted) {
      setState(() {
        isToggling = false;
        optimisticStart = null;
      });
    }
  }
}
