import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/theme/app_colors.dart';
import '../../dependency/injection.dart';
import '../../services/auth/auth_service.dart';
import '../../domain/entities/expense.dart';
import '../balance/balance_screen.dart';
import '../capture/capture_page.dart';
import '../feed/expense_page.dart';
import '../feed/feed_background.dart';
import '../group/create_group_screen.dart';
import '../group/groups_sheet.dart';
import '../group/join_group_sheet.dart';
import '../jar/budget_cubit.dart';
import '../ledger/ledger_cubit.dart';
import '../month/month_screen.dart';
import '../profile/profile_screen.dart';
import '../widgets/member_avatar.dart';
import '../widgets/side_slide_route.dart';
import '../widgets/tach_mark.dart';

class HomeScreen extends StatefulWidget {
  const HomeScreen({
    super.key,
    required this.onSignOut,
    required this.onAccountDeleted,
  });

  final VoidCallback onSignOut;

  /// Gọi sau khi tài khoản đã bị xóa trên máy chủ, để dọn máy và về màn đăng
  /// nhập.
  final VoidCallback onAccountDeleted;

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> with WidgetsBindingObserver {
  final _pages = PageController();
  final _photoColors = PhotoColors();
  final _cameraColor = ValueNotifier<Color?>(null);
  StreamSubscription<void>? _saveFailures;
  StreamSubscription<void>? _budgetFailures;
  StreamSubscription<LedgerState>? _ledgerChanges;

  /// Khoản chi đang xem ở bảng tin; `null` khi đang ở camera.
  String? _shownExpenseId;
  var _onFeed = false;
  var _capturing = false;

  var _swipeDx = 0.0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _ledgerChanges = context.read<LedgerCubit>().stream.listen(
      _keepShownExpense,
    );
    _saveFailures = context.read<LedgerCubit>().saveFailures.listen(
      _tellSaveFailed,
    );
    _budgetFailures = context.read<BudgetCubit>().saveFailures.listen(
      _tellSaveFailed,
    );
  }

  void _tellSaveFailed(void _) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        const SnackBar(
          content: Text(
            'Chưa lưu được thay đổi vừa rồi. Kiểm tra mạng rồi thử lại.',
          ),
        ),
      );
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      context.read<LedgerCubit>().refresh();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _saveFailures?.cancel();
    _budgetFailures?.cancel();
    _ledgerChanges?.cancel();
    _pages.dispose();
    _photoColors.dispose();
    _cameraColor.dispose();
    super.dispose();
  }

  /// Người khác ghi hoặc xóa khoản chi làm thứ tự trang dịch đi; nhảy theo để
  /// khoản đang xem không bị đổi dưới tay người dùng.
  void _keepShownExpense(LedgerState state) {
    final shown = _shownExpenseId;
    if (shown == null || !_pages.hasClients) return;
    final index = state.expenses.indexWhere((e) => e.id == shown);
    final page = _pages.page?.round() ?? 0;
    if (index < 0) {
      // Khoản đang xem vừa bị xóa: trang này giờ là khoản kế tiếp, hoặc lùi về
      // trang trước nếu nó là khoản cuối. PageView không báo onPageChanged khi
      // bị đẩy lùi như vậy, nên phải tự cập nhật.
      _showPage(math.min(page, state.expenses.length), state.expenses);
    } else if (index + 1 != page) {
      _pages.jumpToPage(index + 1);
    }
  }

  void _onPageChanged(int page) =>
      _showPage(page, context.read<LedgerCubit>().state.expenses);

  void _showPage(int page, List<Expense> expenses) {
    _shownExpenseId = page > 0 && page <= expenses.length
        ? expenses[page - 1].id
        : null;
    final onFeed = page > 0;
    if (onFeed != _onFeed) setState(() => _onFeed = onFeed);
  }

  void _goToPage(int page) {
    _pages.animateToPage(
      page,
      duration: const Duration(milliseconds: 320),
      curve: Curves.easeOutCubic,
    );
  }

  Future<void> _openMonth() async {
    final picked = await Navigator.of(context).push<PickedExpense>(
      SideSlideRoute(fromLeft: true, builder: (_) => const MonthScreen()),
    );
    if (picked == null || !mounted) return;
    // Lịch gộp mọi nhóm, nên khoản được chọn có thể thuộc nhóm khác.
    final cubit = context.read<LedgerCubit>()..switchGroup(picked.groupId);
    final index = cubit.state.expenses.indexWhere(
      (e) => e.id == picked.expenseId,
    );
    if (index < 0) return;
    // Chờ PageView dựng lại theo nhóm mới rồi mới nhảy trang.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _pages.hasClients) _pages.jumpToPage(index + 1);
    });
  }

  void _openBalance() {
    Navigator.of(context).push(
      SideSlideRoute<void>(
        fromLeft: false,
        builder: (_) => const BalanceScreen(),
      ),
    );
  }

  Future<void> _openGroups() async {
    final cubit = context.read<LedgerCubit>();
    final result = await showModalBottomSheet<GroupsSheetResult>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) =>
          BlocProvider.value(value: cubit, child: const GroupsSheet()),
    );
    if (!mounted) return;
    switch (result) {
      case OpenGroup(:final groupId):
        cubit.switchGroup(groupId);
      case OpenPersonal():
        cubit.openPersonal();
      case CreateNewGroup():
        await Navigator.of(context).push(
          MaterialPageRoute<void>(builder: (_) => const CreateGroupScreen()),
        );
      case JoinWithCode():
        if (!await showJoinGroupSheet(context)) return;
      case null:
        return;
    }
    if (mounted && _pages.hasClients) _pages.jumpToPage(0);
  }

  void _openProfile() {
    Navigator.of(context).push(
      SideSlideRoute<void>(
        fromLeft: false,
        builder: (_) => ProfileScreen(
          onSignOut: () {
            Navigator.of(context).popUntil((route) => route.isFirst);
            widget.onSignOut();
          },
          onDeleteAccount: () async {
            await getIt<AuthService>().deleteAccount();
            if (!mounted) return;
            Navigator.of(context).popUntil((route) => route.isFirst);
            widget.onAccountDeleted();
          },
        ),
      ),
    );
  }

  void _onSwipeEnd(DragEndDetails details) {
    final velocity = details.primaryVelocity ?? 0;
    final towardsLeft = (_swipeDx < -72 && velocity <= 0) || velocity < -600;
    final towardsRight = (_swipeDx > 72 && velocity >= 0) || velocity > 600;
    if (towardsLeft) {
      // Vuốt từ phải sang trái: màn mới vào từ bên phải. Ở camera là hồ sơ,
      // đang xem bảng tin là số dư.
      if (_onFeed) {
        _openBalance();
      } else {
        _openProfile();
      }
    } else if (towardsRight) {
      // Vuốt từ trái sang phải: lịch tháng vào từ bên trái.
      if (context.read<LedgerCubit>().state.hasGroup) _openMonth();
    }
  }

  @override
  Widget build(BuildContext context) {
    final state = context.watch<LedgerCubit>().state;
    // Đang ghi dở một khoản thì không vuốt sang hồ sơ, tránh mất số đang gõ.
    final canSwipe = !_capturing;

    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle.light,
      child: Scaffold(
        backgroundColor: TachColors.night,
        body: state.isLoading
            ? const Center(
                child: CircularProgressIndicator(color: TachColors.mintLight),
              )
            : state.loadFailed
            ? _LoadFailedView(
                onRetry: context.read<LedgerCubit>().retryLoad,
                onSignOut: widget.onSignOut,
              )
            : GestureDetector(
                behavior: HitTestBehavior.translucent,
                onHorizontalDragStart: canSwipe ? (_) => _swipeDx = 0 : null,
                onHorizontalDragUpdate: canSwipe
                    ? (details) => _swipeDx += details.primaryDelta ?? 0
                    : null,
                onHorizontalDragEnd: canSwipe ? _onSwipeEnd : null,
                child: !state.hasGroup
                    ? _NoGroupView(
                        state: state,
                        onOpenProfile: _openProfile,
                        onCreateGroup: () => Navigator.of(context).push(
                          MaterialPageRoute<void>(
                            builder: (_) => const CreateGroupScreen(),
                          ),
                        ),
                        onJoinGroup: () => showJoinGroupSheet(context),
                      )
                    : Stack(
                        children: [
                          Positioned.fill(
                            child: FeedBackground(
                              pages: _pages,
                              colors: _photoColors,
                              camera: _cameraColor,
                              expenses: state.expenses,
                            ),
                          ),
                          PageView.builder(
                            controller: _pages,
                            scrollDirection: Axis.vertical,
                            physics: _capturing
                                ? const NeverScrollableScrollPhysics()
                                : null,
                            itemCount: state.expenses.length + 1,
                            onPageChanged: _onPageChanged,
                            itemBuilder: (context, page) {
                              if (page == 0) {
                                return CapturePage(
                                  onBusyChanged: (busy) =>
                                      setState(() => _capturing = busy),
                                  onFrameColorChanged: (color) =>
                                      _cameraColor.value = color,
                                  onOpenFeed: () => _goToPage(1),
                                  onOpenProfile: _openProfile,
                                  onOpenGroups: _openGroups,
                                );
                              }
                              final expense = state.expenses[page - 1];
                              return ExpensePage(
                                key: ValueKey(expense.id),
                                expense: expense,
                                state: state,
                              );
                            },
                          ),
                          Align(
                            alignment: Alignment.bottomCenter,
                            child: IgnorePointer(
                              ignoring: !_onFeed,
                              child: AnimatedOpacity(
                                duration: const Duration(milliseconds: 180),
                                opacity: _onFeed ? 1 : 0,
                                child: _FeedBar(
                                  onMonth: _openMonth,
                                  onCamera: () => _goToPage(0),
                                  onBalance: _openBalance,
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
              ),
      ),
    );
  }
}

class _NoGroupView extends StatelessWidget {
  const _NoGroupView({
    required this.state,
    required this.onOpenProfile,
    required this.onCreateGroup,
    required this.onJoinGroup,
  });

  final LedgerState state;
  final VoidCallback onOpenProfile;
  final VoidCallback onCreateGroup;
  final VoidCallback onJoinGroup;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(28, 6, 16, 20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Align(
              alignment: Alignment.centerRight,
              child: Tooltip(
                message: 'Hồ sơ',
                child: InkWell(
                  customBorder: const CircleBorder(),
                  onTap: onOpenProfile,
                  child: SizedBox.square(
                    dimension: 44,
                    child: Center(
                      child: MemberAvatar(
                        name: state.me.name,
                        tone: state.toneOf(state.meId),
                        photo: state.me.avatarBytes,
                      ),
                    ),
                  ),
                ),
              ),
            ),
            const Spacer(flex: 2),
            const Align(
              alignment: Alignment.centerLeft,
              child: TachMark(size: 64, color: TachColors.mintLight),
            ),
            const SizedBox(height: 22),
            Text('Bạn chưa ở nhóm nào', style: text.headlineMedium),
            const SizedBox(height: 8),
            Padding(
              padding: const EdgeInsets.only(right: 12),
              child: Text(
                'Tạo một nhóm cho phòng trọ, chuyến đi hoặc gia đình để '
                'bắt đầu ghi chi tiêu chung, hoặc nhập mã mời để vào nhóm của '
                'bạn bè.',
                style: text.bodyLarge?.copyWith(
                  color: Colors.white.withValues(alpha: 0.72),
                ),
              ),
            ),
            const Spacer(flex: 3),
            Padding(
              padding: const EdgeInsets.only(right: 12),
              child: FilledButton(
                onPressed: onCreateGroup,
                child: const Text('Tạo nhóm'),
              ),
            ),
            const SizedBox(height: 10),
            Padding(
              padding: const EdgeInsets.only(right: 12),
              child: OutlinedButton(
                onPressed: onJoinGroup,
                style: OutlinedButton.styleFrom(
                  foregroundColor: Colors.white,
                  side: BorderSide(color: Colors.white.withValues(alpha: 0.4)),
                ),
                child: const Text('Nhập mã mời'),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _LoadFailedView extends StatelessWidget {
  const _LoadFailedView({required this.onRetry, required this.onSignOut});

  final VoidCallback onRetry;
  final VoidCallback onSignOut;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(28, 0, 28, 20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Spacer(flex: 2),
            Icon(
              Icons.cloud_off_outlined,
              size: 44,
              color: Colors.white.withValues(alpha: 0.85),
            ),
            const SizedBox(height: 18),
            Text(
              'Chưa tải được dữ liệu',
              textAlign: TextAlign.center,
              style: text.headlineMedium,
            ),
            const SizedBox(height: 8),
            Text(
              'Kiểm tra kết nối mạng rồi thử lại.',
              textAlign: TextAlign.center,
              style: text.bodyLarge?.copyWith(
                color: Colors.white.withValues(alpha: 0.72),
              ),
            ),
            const Spacer(flex: 3),
            FilledButton(onPressed: onRetry, child: const Text('Thử lại')),
            const SizedBox(height: 6),
            TextButton(
              onPressed: onSignOut,
              style: TextButton.styleFrom(
                foregroundColor: Colors.white.withValues(alpha: 0.85),
                minimumSize: const Size(64, 48),
              ),
              child: const Text('Đăng xuất'),
            ),
          ],
        ),
      ),
    );
  }
}

class _FeedBar extends StatelessWidget {
  const _FeedBar({
    required this.onMonth,
    required this.onCamera,
    required this.onBalance,
  });

  final VoidCallback onMonth;
  final VoidCallback onCamera;
  final VoidCallback onBalance;

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      top: false,
      child: SizedBox(
        height: ExpensePage.bottomBarSpace,
        child: Row(
          mainAxisAlignment: MainAxisAlignment.spaceEvenly,
          children: [
            IconButton(
              onPressed: onMonth,
              tooltip: 'Cả tháng',
              iconSize: 32,
              icon: const Icon(
                Symbols.grid_view_rounded,
                fill: 1,
                color: Colors.white,
              ),
            ),
            Semantics(
              button: true,
              label: 'Về camera',
              child: GestureDetector(
                onTap: onCamera,
                child: Container(
                  width: 54,
                  height: 54,
                  padding: const EdgeInsets.all(4),
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    border: Border.all(color: Colors.white, width: 3),
                  ),
                  child: const DecoratedBox(
                    decoration: BoxDecoration(
                      color: Colors.white,
                      shape: BoxShape.circle,
                    ),
                  ),
                ),
              ),
            ),
            IconButton(
              onPressed: onBalance,
              tooltip: 'Số dư',
              iconSize: 32,
              icon: const Icon(
                Symbols.account_balance_wallet_rounded,
                color: Colors.white,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
