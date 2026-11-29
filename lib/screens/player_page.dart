import 'dart:async';
import 'dart:ui';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderAbstractViewport;
import 'package:flutter/services.dart';
import 'package:flutter_svg/flutter_svg.dart';
import '../models/song_model.dart';
import '../services/audio_player_service.dart';
import '../services/song_download_service.dart';
import '../services/share/wrensong_share_service.dart';
import '../services/user_library_service.dart';
import '../theme/app_theme.dart';
import '../widgets/app_ui.dart';
import '../widgets/design_dialog.dart';
import '../services/sources/source_manager.dart';
import '../utils/responsive.dart';
import '../widgets/lyric_picker_sheet.dart';
import '../widgets/sound_effect_sheet.dart';

class PlayerPage extends StatefulWidget {
  const PlayerPage({super.key});

  @override
  State<PlayerPage> createState() => _PlayerPageState();
}

class _PlayerPageState extends State<PlayerPage> {
  final AudioPlayerService _audioPlayer = AudioPlayerService();
  StreamSubscription<PlayerState>? _stateSub;
  StreamSubscription<SongModel?>? _currentSongSub;
  StreamSubscription<PlayMode>? _playModeSub;
  StreamSubscription<bool>? _fmModeSub;
  StreamSubscription<String>? _fallbackSub;
  bool _isFmMode = false;
  final ValueNotifier<PlayMode> _playModeNotifier = ValueNotifier<PlayMode>(
    PlayMode.loop,
  );
  bool _isPlaying = false;
  bool _coverCollapsed = false;
  String? _currentCoverUrl;
  Uint8List? _coverBytes;
  String? _fetchingUrl;

  /// 下载中：按钮显示进度并禁用重复点击
  bool _downloading = false;
  double _downloadProgress = 0;

  /// 分享中：唤起 Wrensong 期间禁用分享按钮，避免连点拉起两个分享面板
  bool _sharing = false;

  /// 定时关闭的秒级刷新（只在开启定时时才 setState）
  Timer? _sleepTick;

  @override
  void initState() {
    super.initState();
    _isPlaying = _audioPlayer.isPlaying;
    _playModeNotifier.value = _audioPlayer.playMode;
    _isFmMode = _audioPlayer.isFmMode;
    _loadCover();

    _stateSub = _audioPlayer.onStateChanged.listen((state) {
      if (mounted) {
        setState(() {
          _isPlaying = state == PlayerState.playing;
        });
      }
    });

    _currentSongSub = _audioPlayer.onCurrentSongChanged.listen((song) {
      if (!mounted) return;
      if (song != null) {
        // 切歌时保留上一首封面继续显示，新封面加载完成后再替换
        _loadCover();
      } else {
        // 完全无歌曲时才清空封面，显示占位图
        _currentCoverUrl = null;
        _coverBytes = null;
        _fetchingUrl = null;
      }
      setState(() {});
    });

    _playModeSub = _audioPlayer.onPlayModeChanged.listen((mode) {
      if (mounted) {
        _playModeNotifier.value = mode;
      }
    });

    _fmModeSub = _audioPlayer.onFmModeChanged.listen((isFm) {
      if (mounted) {
        setState(() {
          _isFmMode = isFm;
        });
      }
    });

    // 音源回退轻提示：「已回退网易云」
    // 定时关闭的倒计时：每秒刷新一次按钮文案（未开启时不做任何 setState）
    _sleepTick = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted) return;
      if (_audioPlayer.hasSleepTimer) setState(() {});
    });

    _fallbackSub = SourceManager().onFallbackHint.listen((msg) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(msg), duration: const Duration(seconds: 2)),
      );
    });
  }

  void _loadCover() {
    final song = _audioPlayer.currentSong;
    if (song?.coverUrl == null) {
      // 新歌没有封面：保留上一首封面继续显示，不退回占位图
      _fetchingUrl = null;
      return;
    }
    final newUrl = song!.coverUrl!;
    if (newUrl == _currentCoverUrl && _coverBytes != null) return;
    _currentCoverUrl = newUrl;
    final cached = AudioPlayerService.cachedCover(_currentCoverUrl!);
    if (cached != null) {
      _coverBytes = cached;
      _fetchingUrl = null;
    } else if (_fetchingUrl != newUrl) {
      _fetchingUrl = newUrl;
      _fetchCover(_currentCoverUrl!);
    }
  }

  Future<void> _fetchCover(String url) async {
    await AudioPlayerService.preFetchCover(url);
    if (!mounted) return;
    if (_currentCoverUrl != url) return; // 已切到其他歌，丢弃过期结果
    final bytes = AudioPlayerService.cachedCover(url);
    if (bytes != null) {
      setState(() {
        _coverBytes = bytes;
        _fetchingUrl = null;
      });
    } else {
      if (_fetchingUrl == url) {
        _fetchingUrl = null;
      }
    }
  }

  @override
  void dispose() {
    _stateSub?.cancel();
    _currentSongSub?.cancel();
    _playModeSub?.cancel();
    _fmModeSub?.cancel();
    _fallbackSub?.cancel();
    _sleepTick?.cancel();
    _playModeNotifier.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    final bp = Responsive.of(size);
    final split = Responsive.isPlayerSplit(bp);
    // `_coverCollapsed` 只服务竖屏（点卡片展开大歌词）。横屏是另一套形态：
    // 右半屏常驻歌词，封面是静态图，点它没有任何反应。
    // 深色页面：系统栏用浅色图标，避免 ColorOS 手势条自动垫浅色背景
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: const SystemUiOverlayStyle(
        statusBarColor: Colors.transparent,
        statusBarIconBrightness: Brightness.light,
        systemNavigationBarColor: Colors.transparent,
        systemNavigationBarIconBrightness: Brightness.light,
        systemNavigationBarContrastEnforced: false,
      ),
      child: Scaffold(
        backgroundColor: AppColors.night,
        body: Stack(
          fit: StackFit.expand,
          children: [
            _buildBlurredBackground(),
            SafeArea(child: split ? _buildSplitBody() : _buildColumnBody()),
          ],
        ),
      ),
    );
  }

  /// 单列形态（手机竖屏 B1 / 平板竖屏 B3）：基线布局，保持改造前观感
  Widget _buildColumnBody() {
    return Column(
      children: [
        _buildTopBar(),
        const SizedBox(height: 34),
        _buildCoverAndSongInfo(),
        // 大歌词区域：出现时上移淡入，收起时下移淡出（与封面动画同步 200ms）
        Expanded(
          child: AnimatedSwitcher(
            duration: const Duration(milliseconds: 200),
            switchInCurve: Curves.easeInOut,
            switchOutCurve: Curves.easeInOut,
            transitionBuilder: (child, animation) {
              final slide = Tween<Offset>(
                begin: const Offset(0, 0.04),
                end: Offset.zero,
              ).animate(animation);
              return FadeTransition(
                opacity: animation,
                child: SlideTransition(position: slide, child: child),
              );
            },
            child: _coverCollapsed
                ? const FullLyricDisplay(key: ValueKey('lyrics'))
                : const SizedBox.expand(key: ValueKey('lyrics_empty')),
          ),
        ),
        AnimatedSwitcher(
          duration: const Duration(milliseconds: 200),
          switchInCurve: Curves.easeInOut,
          switchOutCurve: Curves.easeInOut,
          transitionBuilder: (child, animation) =>
              FadeTransition(opacity: animation, child: child),
          child: _coverCollapsed
              ? const SizedBox(
                  width: double.infinity,
                  key: ValueKey('song_info_empty'),
                )
              : Column(
                  key: const ValueKey('song_info_visible'),
                  children: [
                    Padding(
                      padding: const EdgeInsets.only(left: 25),
                      child: _buildSongInfo(collapsed: false),
                    ),
                    const SizedBox(height: 18),
                  ],
                ),
        ),
        Transform.translate(
          offset: const Offset(0, -12),
          child: const ProgressBar(),
        ),
        const SizedBox(height: 0),
        Transform.translate(
          offset: const Offset(0, -24),
          child: _buildControls(),
        ),
        Transform.translate(
          offset: const Offset(0, -12),
          child: _buildActionRow(),
        ),
        const SizedBox(height: AppSpace.xl),
      ],
    );
  }

  /// 左右分栏形态（手机横屏 B2 / 平板横屏 B4 / 超宽屏 B5）。
  ///
  /// 横屏有自己的一套形态，**不照搬竖屏**：
  ///
  /// ```text
  /// ┌──────────────────────────────────────────────┐
  /// │  ⌄         正在播放              音源   音效  │
  /// │  ┌────────┐   ○ 小鱼翻身探脑瓜                 │
  /// │  │        │   ○ 虫儿醒来说着悄悄话             │
  /// │  │  封面  │   ● 屋檐雨落滴滴答                 │
  /// │  └────────┘   ○ 新生希望在枝桠                 │
  /// │    歌名 ♡     ○ 春风送我青云白马               │
  /// │    歌手       ○ 春天在我心里发芽               │
  /// │  ──────●──────────────                        │
  /// │  01:23              03:12                     │
  /// │  ⟳   ⏮   ▶   ⏭   ☰                          │
  /// │  ⬇   ↗   ⏱   ⋯（只有图标，无文字，贴左栏）     │
  /// └──────────────────────────────────────────────┘
  /// ```
  ///
  /// 与竖屏的三处刻意差异：
  /// 1. **歌词常驻右半屏**多行滚动，不存在「点封面切换歌词」这种交互——
  ///    封面是静态图，点了没有任何反应；
  /// 2. 左栏只放封面 / 歌名 / 进度 / 播放控制，不塞歌词行；
  /// 3. 下载 / 分享 / 定时 / 更多 收在左栏下方、左对齐，**纯图标不带文字**。
  Widget _buildSplitBody() {
    return Column(
      children: [
        _buildTopBar(),
        Expanded(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // 左 48% / 右 52%：歌词行普遍比封面信息长，右栏略宽更耐读
              Expanded(flex: 48, child: _buildSplitLeft()),
              Expanded(
                flex: 52,
                child: Padding(
                  padding: const EdgeInsets.only(right: AppSpace.md),
                  child: LayoutBuilder(
                    builder: (context, constraints) {
                      final vh = constraints.maxHeight;
                      // 字号跟着**栏宽**走：一行约 13 个汉字。
                      // 固定 26 在 568×320 会把「雨纷纷 旧故里草木深」折成两行，
                      // 不封顶又会在平板上放大到 40+。扣掉左右各 25 的内边距。
                      final lyricCap = ((constraints.maxWidth - 56) / 13).clamp(
                        20.0,
                        32.0,
                      );
                      return FullLyricDisplay(
                        // 当前行悬停在视口 28% 处（_doScroll 的锚点），上下留白
                        // 只需保证首行 / 末行也能滚到该锚点
                        topPadding: (vh * 0.28).clamp(24.0, 160.0),
                        bottomPadding: (vh * 0.72).clamp(80.0, 400.0),
                        maxFontSize: lyricCap,
                      );
                    },
                  ),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: AppSpace.sm),
      ],
    );
  }

  /// 分栏左栏：封面 + 歌名 + 进度 + 控制。
  ///
  /// 手机横屏的逻辑高度可能只有 360 左右（可用高度 ≈ 230），而控制行必然要占
  /// 一行。为了保证「宁可没有封面，也不能没有功能」，按可用高度三级降级：
  ///
  /// - `>= 420`：常规结构，封面用 [Expanded] 自适应剩余空间；
  /// - `240 ~ 420`：封面按可用高度取三成（72~200），整列用 [FittedBox] 兜底；
  /// - `< 240`：**隐藏封面**，只留歌名 / 艺人 + 进度 + 控制。
  ///
  /// 三种分支都不使用滚动容器——播放页必须一屏可见。
  Widget _buildSplitLeft() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(24, 0, 16, 0),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final availableHeight = constraints.maxHeight;
          if (availableHeight >= 470) {
            return _buildSplitLeftFull();
          }
          if (availableHeight >= 290) {
            return _buildSplitLeftCompact(
              availableHeight,
              constraints.maxWidth,
            );
          }
          return _buildSplitLeftTiny(constraints);
        },
      ),
    );
  }

  /// 封面：正方形、居中，受 [maxHeight] 与 [Responsive.coverMaxSide] 双重约束。
  ///
  /// 横屏下封面**不可点**（没有「点一下切歌词」这种交互），所以这里直接返回
  /// 图片本身，不包任何手势。
  Widget _buildSplitCover({required double maxHeight}) {
    return Center(
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxWidth: Responsive.coverMaxSide,
          maxHeight: maxHeight < Responsive.coverMaxSide
              ? maxHeight
              : Responsive.coverMaxSide,
        ),
        child: AspectRatio(
          aspectRatio: 1,
          child: ClipRRect(
            borderRadius: BorderRadius.circular(AppRadius.row),
            child: _coverImageFill(),
          ),
        ),
      ),
    );
  }

  /// 三档中最大的一档：可用高度充足，封面吃满剩余空间。
  Widget _buildSplitLeftFull() {
    return Column(
      children: [
        const SizedBox(height: AppSpace.sm),
        Expanded(child: _buildSplitCover(maxHeight: Responsive.coverMaxSide)),
        const SizedBox(height: 14),
        // 与上方封面（Center 居中）对齐：歌名/歌手/爱心同样居中
        SizedBox(
          width: double.infinity,
          child: _buildSongInfo(collapsed: true, center: true),
        ),
        const SizedBox(height: 10),
        const ProgressBar(),
        const SizedBox(height: AppSpace.sm),
        _buildSplitTransport(),
        const SizedBox(height: AppSpace.sm),
      ],
    );
  }

  /// 中档：小高度横屏（**手机横屏的主场景**，如 720×480 / 1080p 逻辑高 360）。
  ///
  /// [availableHeight] 是左栏可用高度（已扣掉 TopBar 与底部留白）。
  /// 封面吃**剩余空间**（其他内容预留 236），而不是按固定百分比：动作行并入
  /// 左栏后若仍按比例取封面，整列会被 FittedBox 缩小，动作图标热区随之跌破
  /// 44（640×360 实测缩到 41.8），既点不准也破坏了「控制 / 动作两行同轴」。
  Widget _buildSplitLeftCompact(double availableHeight, double maxWidth) {
    final coverSide = (availableHeight - 236).clamp(48.0, 200.0);
    return FittedBox(
      fit: BoxFit.scaleDown,
      child: SizedBox(
        width: maxWidth,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const SizedBox(height: AppSpace.xs),
            _buildSplitCover(maxHeight: coverSide),
            const SizedBox(height: 10),
            SizedBox(
              width: double.infinity,
              child: _buildSongInfo(
                collapsed: true,
                center: true,
                titleSize: 17,
              ),
            ),
            const SizedBox(height: AppSpace.sm),
            const ProgressBar(),
            const SizedBox(height: AppSpace.xs),
            _buildSplitTransport(),
            const SizedBox(height: AppSpace.xs),
          ],
        ),
      ),
    );
  }

  /// 最小档：可用高度 < 240 时**放弃封面**，但控制与四个动作入口一个都不能少。
  ///
  /// 外层套 [FittedBox] 只作保险：正常小高度横屏按原尺寸居中显示，一旦被
  /// 分屏压到更矮就整体等比缩小，绝不允许出现 overflow。
  Widget _buildSplitLeftTiny(BoxConstraints constraints) {
    return FittedBox(
      fit: BoxFit.scaleDown,
      child: SizedBox(
        width: constraints.maxWidth,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            SizedBox(
              width: double.infinity,
              child: _buildSongInfo(
                collapsed: true,
                center: true,
                titleSize: 16,
                titleGap: 2,
              ),
            ),
            const SizedBox(height: AppSpace.sm),
            const ProgressBar(),
            const SizedBox(height: 6),
            _buildSplitTransport(),
            const SizedBox(height: AppSpace.xs),
          ],
        ),
      ),
    );
  }

  /// 背景：封面（或占位图）**自身高斯模糊** + 暗色蒙层。
  ///
  /// 用 [ImageFiltered] 直接模糊图片，而非 [BackdropFilter] 采样背板——
  /// 后者在页面转场 / 频繁重建时**每帧都要重算整屏模糊**，是播放页关闭时
  /// 卡顿、掉帧的主因；前者配合 [RepaintBoundary] 只需光栅化一次，
  /// 转场时仅做位图位移，开销极低。
  Widget _buildBlurredBackground() {
    final blur = ImageFilter.blur(sigmaX: 30, sigmaY: 30);
    final Widget image = _coverBytes != null
        ? Image.memory(
            _coverBytes!,
            fit: BoxFit.cover,
            width: double.infinity,
            height: double.infinity,
            gaplessPlayback: true,
          )
        : Image.asset(
            'assets/images/Such_Music_Logo.png',
            fit: BoxFit.cover,
            width: double.infinity,
            height: double.infinity,
          );

    return RepaintBoundary(
      child: Stack(
        fit: StackFit.expand,
        children: [
          ColoredBox(
            color: AppColors.nightSurfaceRaised,
            child: ImageFiltered(imageFilter: blur, child: image),
          ),
          ColoredBox(color: AppColors.nightScrim),
        ],
      ),
    );
  }

  Widget _buildTopBar() {
    // 标题用 Stack + Align 做**绝对居中**：左右控件宽度天然不等
    // （左侧只有一个收起键，右侧是音源标签 + 音效），如果用 Row 的
    // Expanded 居中，标题会被右侧挤得偏左。这里改成叠层各占一角。
    return SizedBox(
      height: 52,
      child: Stack(
        children: [
          const IgnorePointer(
            child: Align(
              alignment: Alignment.center,
              child: Text(
                '正在播放',
                style: TextStyle(
                  fontFamily: 'MiSans',
                  fontSize: 12,
                  height: 1.1,
                  fontWeight: FontWeight.w500,
                  letterSpacing: 0.2,
                  color: AppColors.nightInkOnImage,
                ),
              ),
            ),
          ),
          Align(
            alignment: Alignment.centerLeft,
            child: SizedBox(
              width: 44,
              height: 44,
              child: IconButton(
                onPressed: () => Navigator.pop(context),
                tooltip: '收起播放页',
                icon: const Icon(
                  Icons.keyboard_arrow_down_rounded,
                  size: 26,
                  color: AppColors.nightInk, // 深色页主图标：近白墨色
                ),
              ),
            ),
          ),
          Align(
            alignment: Alignment.centerRight,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                // 音源标签限宽：名字过长时省略，而不是把标题顶走
                ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 96),
                  child: _buildPlayerSourceBadge(),
                ),
                SizedBox(
                  width: 44,
                  height: 44,
                  child: IconButton(
                    onPressed: () async {
                      final ok = await showSoundEffectSheet(context);
                      if (ok == null || !mounted) return;
                      setState(() {});
                    },
                    tooltip: '音效',
                    icon: const Icon(
                      Icons.graphic_eq_rounded,
                      size: 22,
                      color: AppColors.nightInk, // 深色页主图标：近白墨色
                    ),
                  ),
                ),
                const SizedBox(width: AppSpace.xs),
              ],
            ),
          ),
        ],
      ),
    );
  }

  /// 当前播放歌曲的音源标识（REQ-07）
  Widget _buildPlayerSourceBadge() {
    final label = _audioPlayer.currentSong?.source.label;
    if (label == null || label.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(right: AppSpace.sm),
      child: AppTag(
        text: label,
        color: AppColors.nightInk,
        // 深色页上的半透明标签底：亮色描边语义，保留白色透明度写法
        background: Colors.white.withValues(alpha: 0.18),
      ),
    );
  }

  Widget _buildCoverAndSongInfo() {
    final size = MediaQuery.sizeOf(context);
    final coverSize = Responsive.coverSize(size, Responsive.of(size));
    const collapsedSize = 70.0;
    final collapsedHeight = collapsedSize + 8.0;

    return AnimatedContainer(
      duration: const Duration(milliseconds: 200),
      curve: Curves.easeInOut,
      width: coverSize,
      height: _coverCollapsed ? collapsedHeight : coverSize,
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          Positioned(
            top: 4.0,
            left: collapsedSize + 12.0,
            right: 0,
            child: AnimatedOpacity(
              duration: const Duration(milliseconds: 200),
              curve: Curves.easeInOut,
              opacity: _coverCollapsed ? 1.0 : 0.0,
              child: AnimatedSlide(
                duration: const Duration(milliseconds: 200),
                curve: Curves.easeInOut,
                // 与小封面同步：上移浮现
                offset: _coverCollapsed ? Offset.zero : const Offset(0, 0.4),
                child: _buildSongInfo(collapsed: true),
              ),
            ),
          ),
          // 大封面：收起时下移淡出
          Positioned(
            top: -8.0,
            left: 0,
            child: IgnorePointer(
              ignoring: _coverCollapsed,
              child: AnimatedOpacity(
                duration: const Duration(milliseconds: 200),
                curve: Curves.easeInOut,
                opacity: _coverCollapsed ? 0.0 : 1.0,
                child: AnimatedSlide(
                  duration: const Duration(milliseconds: 200),
                  curve: Curves.easeInOut,
                  offset: _coverCollapsed ? const Offset(0, 0.3) : Offset.zero,
                  child: GestureDetector(
                    onTap: () => setState(() => _coverCollapsed = true),
                    child: Container(
                      width: coverSize,
                      height: coverSize,
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(AppRadius.hero),
                        boxShadow: [
                          BoxShadow(
                            color: AppColors.nightScrim,
                            blurRadius: 30,
                            spreadRadius: 20,
                            offset: const Offset(0, 5),
                          ),
                        ],
                      ),
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(AppRadius.hero),
                        child: _coverImage(coverSize),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
          // 小封面：收起时上移浮现
          Positioned(
            top: -8.0,
            left: 0,
            child: IgnorePointer(
              ignoring: !_coverCollapsed,
              child: AnimatedOpacity(
                duration: const Duration(milliseconds: 200),
                curve: Curves.easeInOut,
                opacity: _coverCollapsed ? 1.0 : 0.0,
                child: AnimatedSlide(
                  duration: const Duration(milliseconds: 200),
                  curve: Curves.easeInOut,
                  offset: _coverCollapsed ? Offset.zero : const Offset(0, 0.4),
                  child: GestureDetector(
                    onTap: () => setState(() => _coverCollapsed = false),
                    child: Container(
                      width: collapsedSize,
                      height: collapsedSize,
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(6),
                      ),
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(6),
                        child: _coverImage(collapsedSize),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// 封面图片（大小共用同一份字节缓存）
  Widget _coverImage(double size) {
    return _coverBytes != null
        ? Image.memory(
            _coverBytes!,
            key: ValueKey(_currentCoverUrl),
            width: size,
            height: size,
            fit: BoxFit.cover,
          )
        : _buildDefaultCover(size);
  }

  /// 分栏形态：封面由父级 AspectRatio 约束，此处不指定尺寸，直接铺满
  Widget _coverImageFill() {
    return _coverBytes != null
        ? Image.memory(
            _coverBytes!,
            key: ValueKey(_currentCoverUrl),
            fit: BoxFit.cover,
          )
        : Container(
            color: AppColors.nightSurfaceRaised,
            child: Image.asset(
              'assets/images/Such_Music_Logo.png',
              fit: BoxFit.contain,
            ),
          );
  }

  Widget _buildDefaultCover(double size) {
    return ClipRRect(
      borderRadius: BorderRadius.circular(AppRadius.row),
      child: Container(
        width: size,
        height: size,
        color: AppColors.nightSurfaceRaised,
        child: Image.asset(
          'assets/images/Such_Music_Logo.png',
          width: size,
          height: size,
          fit: BoxFit.contain,
        ),
      ),
    );
  }

  /// 歌名 / 歌手（+ 可选歌词）。
  ///
  /// [center] 为 true 时**整体居中** —— 分栏（横屏）形态下封面由 Center 居中，
  /// 歌名/歌手必须同样居中，否则会明显偏左、与封面不对齐。
  ///
  /// [titleSize] / [titleGap] 供横屏小高度档位压缩行高使用；默认值与改造前
  /// 完全一致，竖屏（`_buildColumnBody`）传默认值 → 视觉零变化。
  Widget _buildSongInfo({
    required bool collapsed,
    bool center = false,
    double titleSize = 20,
    double titleGap = 5,
  }) {
    final song = _audioPlayer.currentSong;
    final cross = center ? CrossAxisAlignment.center : CrossAxisAlignment.start;
    final textAlign = center ? TextAlign.center : TextAlign.left;

    if (song == null) {
      return Column(
        crossAxisAlignment: cross,
        children: [
          Text(
            '暂无播放歌曲',
            maxLines: 1,
            textAlign: textAlign,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontFamily: 'MiSans',
              fontSize: titleSize,
              height: 1.3,
              fontWeight: FontWeight.w700,
              color: AppColors.nightInk, // 深色页主文字：近白墨色
            ),
          ),
          const SizedBox(height: AppSpace.xs),
          Text(
            '快去挑一首喜欢的歌吧',
            maxLines: 1,
            textAlign: textAlign,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 12,
              color: AppColors.nightInkOnImage, // 叠图次级文字：近白半透
            ),
          ),
        ],
      );
    }

    final centered = textAlign == TextAlign.center;
    final child = Column(
      crossAxisAlignment: cross,
      children: [
        Row(
          mainAxisAlignment: centered
              ? MainAxisAlignment.center
              : MainAxisAlignment.start,
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            Flexible(
              child: Column(
                crossAxisAlignment: cross,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    song.name,
                    maxLines: 1,
                    textAlign: textAlign,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: titleSize,
                      height: 1.25,
                      fontWeight: FontWeight.w700,
                      letterSpacing: -0.2,
                      color: AppColors.nightInk, // 深色页主文字：近白墨色
                    ),
                  ),
                  SizedBox(height: titleGap),
                  Text(
                    song.artist.isEmpty ? '未知歌手' : song.artist,
                    maxLines: 1,
                    textAlign: textAlign,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w400,
                      color: AppColors.nightInkOnImage, // 叠图次级文字：近白半透
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: AppSpace.sm),
            _LikeButton(song: song),
          ],
        ),
        if (!collapsed) ...[const SizedBox(height: AppSpace.sm), const LyricDisplay()],
      ],
    );
    if (collapsed) return child;
    return child;
  }

  /// 热区包裹：图标视觉尺寸不变，仅把点击区域扩到 ≥48×48dp
  Widget _hitTarget(Widget child) {
    return SizedBox(
      width: Responsive.minTouchTarget,
      height: Responsive.minTouchTarget,
      child: Center(child: child),
    );
  }

  // ── 操作行：下载 / 分享 / 定时 / 更多（对齐原版播放页）────────────

  String _sleepLabel() {
    final left = _audioPlayer.sleepRemaining;
    if (left == null) return '定时';
    final m = left.inMinutes;
    if (m <= 0) return '即将停止';
    return '剩 $m 分';
  }

  /// 动作行：下载 / 分享 / 定时 / 更多。
  ///
  /// [compact] 仅用于横屏分栏（空间紧张）：按钮视觉尺寸缩小，但点击热区
  /// 仍然补到 44 高；竖屏传默认 false → 与改造前完全一致。
  ///
  /// [iconOnly] 横屏底部专用：**只画图标不画文字**，`label` 仅作为无障碍
  /// 语义保留（TalkBack 仍能念出「下载 / 分享 / 定时 / 更多」）。
  Widget _buildActionRow({bool compact = false, bool iconOnly = false}) {
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceEvenly,
      children: _actionButtons(compact: compact, iconOnly: iconOnly),
    );
  }

  /// 四个动作入口（下载 / 分享 / 定时 / 更多），供竖屏整行与横屏网格共用。
  List<Widget> _actionButtons({bool compact = false, bool iconOnly = false}) {
    final song = _audioPlayer.currentSong;
    final hasSong = song != null;
    final hasSleep = _audioPlayer.hasSleepTimer;
    return <Widget>[
      _ActionButton(
        icon: Icons.download_rounded,
        label: _downloading
            ? '${(_downloadProgress * 100).clamp(0, 100).toInt()}%'
            : '下载',
        onTap: hasSong && !_downloading ? _downloadCurrent : null,
        compact: compact,
        iconOnly: iconOnly,
        // 纯图标时没有文字可写进度，改用图标位置的进度环表达
        progress: iconOnly && _downloading ? _downloadProgress : null,
      ),
      _ActionButton(
        icon: Icons.ios_share_rounded,
        // 分享中改文案：用户能看到「点了、在等」，也不会以为没反应而连点
        label: _sharing ? '分享中' : '分享',
        onTap: hasSong && !_sharing ? _shareCurrent : null,
        compact: compact,
        iconOnly: iconOnly,
      ),
      _ActionButton(
        icon: hasSleep ? Icons.timer_rounded : Icons.timer_outlined,
        // 竖屏文字就是状态本身（「剩 12 分」）；纯图标时读屏需要完整语义
        label: iconOnly
            ? (hasSleep ? '定时关闭：${_sleepLabel()}' : '定时关闭')
            : _sleepLabel(),
        active: hasSleep,
        onTap: _showSleepSheet,
        compact: compact,
        iconOnly: iconOnly,
      ),
      _ActionButton(
        icon: Icons.more_horiz_rounded,
        label: '更多',
        onTap: hasSong ? _showMoreSheet : null,
        compact: compact,
        iconOnly: iconOnly,
      ),
    ];
  }

  Future<void> _downloadCurrent() async {
    final song = _audioPlayer.currentSong;
    if (song == null || _downloading) return;
    setState(() {
      _downloading = true;
      _downloadProgress = 0;
    });
    final result = await SongDownloadService.instance.download(
      song,
      onProgress: (p) {
        if (mounted) setState(() => _downloadProgress = p);
      },
    );
    if (!mounted) return;
    setState(() => _downloading = false);
    DesignToast.show(context, result.message);
  }

  /// 分享当前歌曲：优先唤起 Wrensong，任何失败都降级为「复制歌曲信息」。
  ///
  /// 为什么表单和降级都在这里做：分享是「一次点击要么拉起对方面板、要么
  /// 给用户一份可粘贴的文本」，中间不允许出现「点了没反应」的空档。
  Future<void> _shareCurrent() async {
    final song = _audioPlayer.currentSong;
    if (song == null || _sharing) return;
    setState(() => _sharing = true);
    try {
      final result = await WrensongShareService.instance.shareSong(song);
      if (!mounted) return;
      switch (result) {
        case WrensongShareOk():
          // Wrensong 面板已经拉起，本 App 不再叠一层 toast
          break;
        case WrensongShareNotInstalled():
          await _copyShareText(song, '未安装 Wrensong，已复制歌曲信息');
        case WrensongShareNotSupportedLocal():
          await _copyShareText(song, '本地歌曲已复制信息');
        case WrensongShareFailed():
          await _copyShareText(song, '分享未完成，已复制歌曲信息');
      }
    } finally {
      if (mounted) setState(() => _sharing = false);
    }
  }

  /// 降级：把 `歌名 - 歌手 + 链接` 放进剪贴板并提示。
  Future<void> _copyShareText(SongModel song, String toast) async {
    await Clipboard.setData(
      ClipboardData(text: WrensongShareService.shareTextOf(song)),
    );
    if (!mounted) return;
    DesignToast.show(context, toast);
  }

  Future<void> _showSleepSheet() async {
    final options = const [15, 30, 60, 90];
    final minutes = await showModalBottomSheet<int>(
      context: context,
      backgroundColor: AppColors.surface,
      showDragHandle: true,
      // 横屏（尤其小高度横屏）里默认弹层最高只有 9/16 屏高，
      // 4 个选项 + 标题放不下会 overflow；允许按内容高度撑开并兜底滚动。
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(
          top: Radius.circular(AppRadius.sheet),
        ),
      ),
      builder: (ctx) => SafeArea(
        top: false,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Padding(
                padding: EdgeInsets.fromLTRB(
                  AppSpace.xl,
                  AppSpace.sm,
                  AppSpace.xl,
                  AppSpace.md,
                ),
                child: Text('定时关闭', style: AppType.title),
              ),
              AppHairline(indent: AppSpace.xl),
              for (final m in options)
                _SheetRow(
                  icon: Icons.timer_outlined,
                  title: '$m 分钟后停止',
                  onTap: () => Navigator.pop(ctx, m),
                ),
              if (_audioPlayer.hasSleepTimer)
                _SheetRow(
                  icon: Icons.timer_off_outlined,
                  title: '关闭定时',
                  subtitle: '当前 ${_sleepLabel()}',
                  onTap: () => Navigator.pop(ctx, 0),
                ),
              const SizedBox(height: AppSpace.sm),
            ],
          ),
        ),
      ),
    );
    if (minutes == null) return;
    if (minutes == 0) {
      _audioPlayer.cancelSleepTimer();
      if (mounted) DesignToast.show(context, '已关闭定时关闭');
    } else {
      _audioPlayer.startSleepTimer(Duration(minutes: minutes));
      if (mounted) DesignToast.show(context, '$minutes 分钟后停止播放');
    }
    if (mounted) setState(() {});
  }

  Future<void> _showMoreSheet() async {
    final song = _audioPlayer.currentSong;
    if (song == null) return;
    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: AppColors.surface,
      showDragHandle: true,
      // 同上：横屏高度不足时让面板按内容撑开，内容真的超高才滚动
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(
          top: Radius.circular(AppRadius.sheet),
        ),
      ),
      builder: (ctx) => SafeArea(
        top: false,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Padding(
                padding: EdgeInsets.fromLTRB(
                  AppSpace.xl,
                  AppSpace.sm,
                  AppSpace.xl,
                  AppSpace.md,
                ),
                child: Text('歌曲信息', style: AppType.title),
              ),
              AppHairline(indent: AppSpace.xl),
              _InfoRow(label: '歌名', value: song.name),
              _InfoRow(
                label: '歌手',
                value: song.artist.isEmpty ? '未知歌手' : song.artist,
              ),
              _InfoRow(
                label: '专辑',
                value: song.album.isEmpty ? '—' : song.album,
              ),
              _InfoRow(label: '音源', value: song.source.label),
              _InfoRow(label: '时长', value: _formatSeconds(song.duration)),
              _InfoRow(label: '歌曲 ID', value: song.id, selectable: true),
              const Padding(
                padding: EdgeInsets.all(AppSpace.xl),
                child: Text(
                  '长按可复制歌曲 ID。下载与分享走的是同一条取址链路，能播就能下。',
                  style: AppType.caption,
                ),
              ),
              const SizedBox(height: AppSpace.sm),
            ],
          ),
        ),
      ),
    );
  }

  String _formatSeconds(int? ms) {
    if (ms == null || ms <= 0) return '—';
    final total = ms ~/ 1000;
    final m = (total ~/ 60).toString().padLeft(2, '0');
    final s = (total % 60).toString().padLeft(2, '0');
    return '$m:$s';
  }

  /// 播放控制五件套：循环 / 上一首 / 播放 / 下一首 / 列表（横竖屏共用）。
  List<Widget> _controlItems() {
    return <Widget>[
      _hitTarget(
        _isFmMode
            ? Opacity(
                opacity: 0.3,
                child: SvgPicture.asset(
                  'assets/images/svg/Play_cycle.svg',
                  width: 24,
                  height: 24,
                  colorFilter: const ColorFilter.mode(
                    AppColors.nightInk, // 深色页控制图标：近白墨色
                    BlendMode.srcIn,
                  ),
                ),
              )
            : GestureDetector(
                onTap: () => _audioPlayer.togglePlayMode(),
                child: ValueListenableBuilder<PlayMode>(
                  valueListenable: _playModeNotifier,
                  builder: (_, mode, _) {
                    final icon = switch (mode) {
                      PlayMode.loop => 'assets/images/svg/Play_cycle.svg',
                      PlayMode.single => 'assets/images/svg/play-once.svg',
                      PlayMode.shuffle => 'assets/images/svg/shuffle-one.svg',
                    };
                    // 播放模式切换：纯淡入淡出 + 轻微缩放，不做旋转
                    // （旋转会让图标像在「转圈」，切换顺序 / 随机时尤其明显）
                    return AnimatedSwitcher(
                      duration: const Duration(milliseconds: 220),
                      switchInCurve: Curves.easeOutCubic,
                      switchOutCurve: Curves.easeOutCubic,
                      transitionBuilder: (child, animation) {
                        return FadeTransition(
                          opacity: animation,
                          child: ScaleTransition(
                            scale: Tween<double>(
                              begin: 0.84,
                              end: 1.0,
                            ).animate(animation),
                            child: child,
                          ),
                        );
                      },
                      child: SvgPicture.asset(
                        icon,
                        key: ValueKey<PlayMode>(mode),
                        width: 24,
                        height: 24,
                        colorFilter: const ColorFilter.mode(
                          AppColors.nightInk, // 深色页控制图标：近白墨色
                          BlendMode.srcIn,
                        ),
                      ),
                    );
                  },
                ),
              ),
      ),
      _hitTarget(
        GestureDetector(
          onTap: _isFmMode ? null : () => _audioPlayer.playPrevious(),
          child: Opacity(
            opacity: _isFmMode ? 0.3 : 1.0,
            child: SvgPicture.asset(
              'assets/images/svg/Previous.svg',
              width: 32,
              height: 32,
              colorFilter: const ColorFilter.mode(
                AppColors.nightInk, // 深色页控制图标：近白墨色
                BlendMode.srcIn,
              ),
            ),
          ),
        ),
      ),
      Container(
        width: 68,
        height: 68,
        decoration: const BoxDecoration(
          shape: BoxShape.circle,
          // 深色页主行动按钮：白底墨图标是播放页核心视觉，保留纯白
          color: Colors.white,
        ),
        child: IconButton(
          onPressed: () => _audioPlayer.togglePlayPause(),
          tooltip: _isPlaying ? '暂停' : '播放',
          icon: Icon(
            _isPlaying ? Icons.pause_rounded : Icons.play_arrow_rounded,
            size: 36,
            color: AppColors.ink,
          ),
        ),
      ),
      _hitTarget(
        GestureDetector(
          onTap: () => _audioPlayer.playNext(),
          child: SvgPicture.asset(
            'assets/images/svg/Next.svg',
            width: 32,
            height: 32,
            colorFilter: const ColorFilter.mode(
              AppColors.nightInk, // 深色页控制图标：近白墨色
              BlendMode.srcIn,
            ),
          ),
        ),
      ),
      _hitTarget(
        _isFmMode
            ? GestureDetector(
                onTap: () => _audioPlayer.fmTrash(),
                child: SvgPicture.asset(
                  'assets/images/svg/thumb_down.svg',
                  width: 28,
                  height: 28,
                  colorFilter: const ColorFilter.mode(
                    AppColors.nightInk, // 深色页控制图标：近白墨色
                    BlendMode.srcIn,
                  ),
                ),
              )
            : GestureDetector(
                onTap: () => _showPlaylistSheet(context),
                child: SvgPicture.asset(
                  'assets/images/svg/Playlist_Alternate.svg',
                  width: 24,
                  height: 24,
                  colorFilter: const ColorFilter.mode(
                    AppColors.nightInk, // 深色页控制图标：近白墨色
                    BlendMode.srcIn,
                  ),
                ),
              ),
      ),
    ];
  }

  /// 竖屏控制行：保持 430 设计稿的 spaceBetween + 左右 25 内边距。
  Widget _buildControls() {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 25),
      child: LayoutBuilder(
        builder: (context, constraints) {
          // 5 项最小总宽：48*4 + 72 = 264；空间不足时整体等比缩放，避免溢出
          const minNeeded = Responsive.minTouchTarget * 4 + 72;
          final items = _controlItems();
          if (constraints.maxWidth >= minNeeded) {
            return Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: items,
            );
          }
          return FittedBox(
            fit: BoxFit.scaleDown,
            child: SizedBox(
              width: minNeeded,
              height: 72,
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: items,
              ),
            ),
          );
        },
      ),
    );
  }

  /// 横屏「控制行 + 动作行」组合块：**两行共用同一个 5 槽网格**。
  ///
  /// 动作行 4 个图标落在槽 1 / 2 / 4 / 5，分别与上方的循环、上一首、
  /// 下一首、列表**中心逐一对齐**（播放键正下方留空）。旧实现两行各自
  /// spaceBetween / spaceEvenly，4 槽与 5 槽的均分基准不同，底部首尾比
  /// 上方各缩进约 40px，肉眼可见「底下比上面少一圈」。
  Widget _buildSplitTransport() {
    return LayoutBuilder(
      builder: (context, constraints) {
        // 与竖屏同一套最小宽度：不足时整块等比缩放，两行缩放比一致 → 永远对齐
        const minNeeded = Responsive.minTouchTarget * 4 + 72;
        final actions = _actionButtons(compact: true, iconOnly: true);
        final content = Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                for (final item in _controlItems())
                  Expanded(child: Center(child: item)),
              ],
            ),
            const SizedBox(height: 6),
            Row(
              children: [
                Expanded(child: Center(child: actions[0])),
                Expanded(child: Center(child: actions[1])),
                // 播放键正下方留空：两行共享 5 槽网格，这里是对齐的代价也是意义
                const Expanded(child: SizedBox.shrink()),
                Expanded(child: Center(child: actions[2])),
                Expanded(child: Center(child: actions[3])),
              ],
            ),
          ],
        );
        if (constraints.maxWidth >= minNeeded) return content;
        return FittedBox(
          fit: BoxFit.scaleDown,
          child: SizedBox(width: minNeeded, child: content),
        );
      },
    );
  }

  void _showPlaylistSheet(BuildContext context) {
    showModalBottomSheet(
      context: context,
      backgroundColor: AppColors.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(AppRadius.sheet)),
      ),
      builder: (ctx) {
        return StatefulBuilder(
          builder: (ctx, setSheetState) {
            final playlist = _audioPlayer.playlist;
            final currentIndex = _audioPlayer.currentIndex;
            return Column(
              children: [
                Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: AppSpace.lg,
                    vertical: 14,
                  ),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Text(
                        '播放列表 (${playlist.length})',
                        style: const TextStyle(
                          color: AppColors.ink,
                          fontSize: 15,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      Row(
                        children: [
                          if (playlist.isNotEmpty)
                            GestureDetector(
                              onTap: () async {
                                await _audioPlayer.clearPlaylist();
                                if (!ctx.mounted) return;
                                setSheetState(() {});
                              },
                              child: const Padding(
                                padding: EdgeInsets.symmetric(
                                  horizontal: AppSpace.sm,
                                  vertical: AppSpace.xs,
                                ),
                                child: Text(
                                  '清空',
                                  style: TextStyle(
                                    color: AppColors.danger,
                                    fontSize: 15,
                                  ),
                                ),
                              ),
                            ),
                          GestureDetector(
                            onTap: () => Navigator.pop(ctx),
                            child: const Icon(
                              Icons.close,
                              color: AppColors.inkSecondary,
                              size: 22,
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
                const Divider(height: 1, color: AppColors.hairline),
                Expanded(
                  child: playlist.isEmpty
                      ? const Center(
                          child: Text(
                            '播放列表为空',
                            style: TextStyle(color: AppColors.inkTertiary),
                          ),
                        )
                      : ListView.builder(
                          itemCount: playlist.length,
                          itemBuilder: (ctx, index) {
                            final song = playlist[index];
                            final isCurrent = index == currentIndex;
                            return ListTile(
                              leading: isCurrent
                                  ? const Icon(
                                      Icons.equalizer,
                                      color: AppColors.brand,
                                      size: 22,
                                    )
                                  : Text(
                                      '${index + 1}',
                                      style: TextStyle(
                                        color: AppColors.inkTertiary,
                                        fontSize: 15,
                                      ),
                                    ),
                              title: Text(
                                song.name,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  color: isCurrent
                                      ? AppColors.brand
                                      : AppColors.ink,
                                  fontSize: 15,
                                  fontWeight: isCurrent
                                      ? FontWeight.w600
                                      : FontWeight.normal,
                                ),
                              ),
                              subtitle: Text(
                                song.artist,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  color: AppColors.inkTertiary,
                                  fontSize: 12,
                                ),
                              ),
                              trailing: GestureDetector(
                                onTap: () async {
                                  await _audioPlayer.removeFromPlaylist(index);
                                  if (!ctx.mounted) return;
                                  setSheetState(() {});
                                },
                                child: const Padding(
                                  padding: EdgeInsets.all(6),
                                  child: Icon(
                                    Icons.close,
                                    color: AppColors.inkTertiary,
                                    size: 18,
                                  ),
                                ),
                              ),
                              onTap: () async {
                                await _audioPlayer.playAtIndex(index);
                                if (!ctx.mounted) return;
                                setSheetState(() {});
                              },
                            );
                          },
                        ),
                ),
              ],
            );
          },
        );
      },
    );
  }
}

class ProgressBar extends StatefulWidget {
  const ProgressBar({super.key});

  @override
  State<ProgressBar> createState() => _ProgressBarState();
}

class _ProgressBarState extends State<ProgressBar> {
  final AudioPlayerService _audioPlayer = AudioPlayerService();
  StreamSubscription<Duration>? _positionSub;
  StreamSubscription<Duration>? _durationSub;
  Duration _position = Duration.zero;
  Duration _duration = Duration.zero;
  bool _isSeeking = false;

  @override
  void initState() {
    super.initState();
    _position = _audioPlayer.position;
    _duration = _audioPlayer.duration;
    _positionSub = _audioPlayer.onPositionChanged.listen((pos) {
      if (mounted && !_isSeeking) {
        setState(() {
          _position = pos;
        });
      }
    });
    _durationSub = _audioPlayer.onDurationChanged.listen((dur) {
      if (mounted) {
        setState(() {
          _duration = dur;
        });
      }
    });
  }

  @override
  void dispose() {
    _positionSub?.cancel();
    _durationSub?.cancel();
    super.dispose();
  }

  String _formatDuration(Duration d) {
    final minutes = d.inMinutes.remainder(60).toString().padLeft(2, '0');
    final seconds = d.inSeconds.remainder(60).toString().padLeft(2, '0');
    return '$minutes:$seconds';
  }

  @override
  Widget build(BuildContext context) {
    final progress = _duration.inMilliseconds > 0
        ? _position.inMilliseconds / _duration.inMilliseconds
        : 0.0;

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 25),
      child: LayoutBuilder(
        builder: (context, constraints) {
          // 受内容上限约束的进度条宽度：手机竖屏 == 原「屏宽-50」，超宽屏不超宽
          final maxWidth =
              Responsive.contentWidth(MediaQuery.sizeOf(context)) - 50;
          final barWidth = constraints.maxWidth < maxWidth
              ? constraints.maxWidth
              : maxWidth;
          return Column(
            children: [
              SizedBox(
                width: barWidth,
                height: 20,
                child: GestureDetector(
                  onTapUp: (details) {
                    final pos = (details.localPosition.dx / barWidth).clamp(
                      0.0,
                      1.0,
                    );
                    final seekPos = Duration(
                      milliseconds: (pos * _duration.inMilliseconds).round(),
                    );
                    setState(() {
                      _position = seekPos;
                    });
                    _audioPlayer.seek(seekPos);
                  },
                  onHorizontalDragUpdate: (details) {
                    setState(() {
                      _isSeeking = true;
                      final pos = (details.localPosition.dx / barWidth).clamp(
                        0.0,
                        1.0,
                      );
                      _position = Duration(
                        milliseconds: (pos * _duration.inMilliseconds).round(),
                      );
                    });
                  },
                  onHorizontalDragEnd: (_) {
                    _isSeeking = false;
                    _audioPlayer.seek(_position);
                  },
                  child: Stack(
                    clipBehavior: Clip.none,
                    alignment: Alignment.centerLeft,
                    children: [
                      Container(
                        width: barWidth,
                        height: 5,
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(2.5),
                          color: AppColors.nightOnImageTrack, // 进度槽：近白 22%
                        ),
                      ),
                      Container(
                        width: barWidth * progress.clamp(0.0, 1.0),
                        height: 5,
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(2.5),
                          color: AppColors.nightInk, // 进度已播：近白墨色
                        ),
                      ),
                      Positioned(
                        left: barWidth * progress.clamp(0.0, 1.0) - 5,
                        top: 5,
                        child: Container(
                          width: 10,
                          height: 10,
                          decoration: const BoxDecoration(
                            shape: BoxShape.circle,
                            color: AppColors.nightInk,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: AppSpace.xs),
              SizedBox(
                width: barWidth,
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text(
                      _formatDuration(_position),
                      style: const TextStyle(
                        color: AppColors.nightInkOnImageMuted,
                        fontSize: 12,
                      ),
                    ),
                    Text(
                      _formatDuration(_duration),
                      style: const TextStyle(
                        color: AppColors.nightInkOnImageMuted,
                        fontSize: 12,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}

class LyricDisplay extends StatefulWidget {
  const LyricDisplay({super.key});

  @override
  State<LyricDisplay> createState() => _LyricDisplayState();
}

class _LyricDisplayState extends State<LyricDisplay> {
  final AudioPlayerService _audioPlayer = AudioPlayerService();
  StreamSubscription<String>? _lyricSub;
  String _currentLyric = '';

  @override
  void initState() {
    super.initState();
    _currentLyric = _audioPlayer.currentLyric;
    _lyricSub = _audioPlayer.onLyricChanged.listen((lyric) {
      if (mounted) {
        setState(() {
          _currentLyric = lyric;
        });
      }
    });
  }

  @override
  void dispose() {
    _lyricSub?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: 20,
      width: double.infinity,
      child: AnimatedSwitcher(
        duration: const Duration(milliseconds: 300),
        layoutBuilder: (Widget? currentChild, List<Widget> previousChildren) {
          return Stack(
            alignment: Alignment.centerLeft,
            children: <Widget>[...previousChildren, ?currentChild],
          );
        },
        transitionBuilder: (Widget child, Animation<double> animation) {
          final isNew = child.key == ValueKey(_currentLyric);
          final offset = isNew
              ? Tween<Offset>(begin: const Offset(0, 0.5), end: Offset.zero)
              : Tween<Offset>(begin: Offset.zero, end: const Offset(0, -0.5));
          final curve = isNew
              ? const Interval(0.4, 1.0, curve: Curves.easeInOut)
              : Curves.easeInOut;
          return ClipRect(
            child: SlideTransition(
              position: offset.animate(
                CurvedAnimation(parent: animation, curve: curve),
              ),
              child: FadeTransition(
                opacity: isNew
                    ? CurvedAnimation(parent: animation, curve: curve)
                    : animation,
                child: child,
              ),
            ),
          );
        },
        child: Text(
          _currentLyric,
          key: ValueKey<String>(_currentLyric),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          // 与多行歌词同理：显式字体，别让中文掉到引擎默认字体
          style: const TextStyle(
            fontFamily: 'MiSans',
            fontSize: 15,
            color: AppColors.nightInkOnImage,
          ),
        ),
      ),
    );
  }
}

class FullLyricDisplay extends StatefulWidget {
  const FullLyricDisplay({
    super.key,
    this.topPadding = 200.0,
    this.bottomPadding = 500.0,
    this.maxFontSize,
  });

  /// 歌词列表顶部留白（分栏形态下按视口高比例传入）
  final double topPadding;

  /// 歌词列表底部留白
  final double bottomPadding;

  /// 当前行字号上限（可选）。
  ///
  /// 分栏形态的歌词只有半屏宽，字号跟着整屏 UI 缩放放大时一行放不下，
  /// 会折成两行破坏「一句一行」的读谱感；横屏按栏宽传一个较小的上限。
  final double? maxFontSize;

  @override
  State<FullLyricDisplay> createState() => _FullLyricDisplayState();
}

class _FullLyricDisplayState extends State<FullLyricDisplay> {
  final AudioPlayerService _audioPlayer = AudioPlayerService();
  StreamSubscription<String>? _lyricSub;
  StreamSubscription<List<LyricLine>>? _lyricsSub;
  StreamSubscription<Duration>? _positionSub;
  List<LyricLine> _lyrics = [];
  int _currentIndex = -1;
  late final ScrollController _scrollController;
  bool _userScrolling = false;
  Timer? _scrollResumeTimer;
  final Map<int, GlobalKey> _itemKeys = {};

  void _afterLayout(VoidCallback callback) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) callback();
    });
  }

  @override
  void initState() {
    super.initState();
    _lyrics = _audioPlayer.lyrics;
    _currentIndex = _audioPlayer.currentLyricIndex;
    _scrollController = ScrollController();
    _afterLayout(_doScroll);

    _lyricsSub = _audioPlayer.onLyricsChanged.listen((lyrics) {
      if (mounted) {
        setState(() {
          _lyrics = lyrics;
          _currentIndex = _audioPlayer.currentLyricIndex;
        });
        if (!_userScrolling) _doScroll();
      }
    });

    _lyricSub = _audioPlayer.onLyricChanged.listen((_) {
      if (mounted) {
        setState(() {
          _currentIndex = _audioPlayer.currentLyricIndex;
        });
        if (!_userScrolling) _doScroll();
      }
    });

    _positionSub = _audioPlayer.onPositionChanged.listen((_) {
      if (mounted) {
        final newIndex = _audioPlayer.currentLyricIndex;
        if (newIndex != _currentIndex) {
          setState(() {
            _currentIndex = newIndex;
          });
          if (!_userScrolling) _doScroll();
        }
      }
    });
  }

  // 区分用户拖动与程序自动滚动：只有带 dragDetails（手指触摸拖动）的
  // 滚动通知才算用户操作；程序 animateTo 产生的通知 dragDetails 为 null
  void _onUserDragStart() {
    _userScrolling = true;
    _scrollResumeTimer?.cancel();
  }

  void _onUserDragEnd() {
    if (!_userScrolling) return;
    _scrollResumeTimer?.cancel();
    // 用户停手3秒后恢复自动跟随；若当前行仍在可视区域内则不打断浏览
    _scrollResumeTimer = Timer(const Duration(seconds: 3), () {
      if (mounted) {
        _userScrolling = false;
        if (!_isCurrentLineVisible()) _doScroll();
      }
    });
  }

  // 当前行是否完整在可视区域内
  bool _isCurrentLineVisible() {
    if (_currentIndex < 0) return false;
    final ctx = _itemKeys[_currentIndex]?.currentContext;
    if (ctx == null || !ctx.mounted) return false; // 未构建 = 不可见
    final box = ctx.findRenderObject() as RenderBox?;
    if (box == null || !box.hasSize) return false;
    final revealTop = RenderAbstractViewport.of(
      box,
    ).getOffsetToReveal(box, 0.0).offset;
    final itemH = box.size.height;
    final offset = _scrollController.offset;
    final viewportH = _scrollController.position.viewportDimension;
    return revealTop >= offset && revealTop + itemH <= offset + viewportH;
  }

  // 自动滚动到当前高亮歌词行（行顶精确停靠在视口 28% 高度处，在顶部渐隐区之下）
  void _doScroll() {
    if (_currentIndex < 0 || _lyrics.isEmpty) return;
    if (!_scrollController.hasClients) return;
    final anchorY = _scrollController.position.viewportDimension * 0.28;
    final key = _itemKeys[_currentIndex];

    if (key != null && key.currentContext != null) {
      // 情况1：当前歌词行已构建，按其真实渲染位置精确计算目标偏移
      _scrollToLine(
        key.currentContext!,
        anchorY,
        const Duration(milliseconds: 300),
      );
    } else {
      // 情况2：目标行被懒加载回收：按已构建行的平均高度估算粗滚，
      // 行构建出来后再做一次精确定位
      double sum = 0;
      int count = 0;
      _itemKeys.forEach((_, k) {
        final c = k.currentContext;
        if (c != null && c.mounted) {
          final b = c.findRenderObject() as RenderBox?;
          if (b != null && b.hasSize) {
            sum += b.size.height;
            count++;
          }
        }
      });
      final estimatedItemHeight = count > 0 ? sum / count : 46.0;
      final targetOffset =
          _currentIndex * estimatedItemHeight + widget.topPadding - anchorY;
      final clampedOffset = targetOffset.clamp(
        0.0,
        _scrollController.position.maxScrollExtent,
      );
      _scrollController
          .animateTo(
            clampedOffset,
            duration: const Duration(milliseconds: 300),
            curve: Curves.easeOut,
          )
          .then((_) {
            // 第二步：item构建完成后精确停靠
            _afterLayout(() {
              if (!mounted) return;
              final key = _itemKeys[_currentIndex];
              if (key != null && key.currentContext != null) {
                _scrollToLine(
                  key.currentContext!,
                  anchorY,
                  const Duration(milliseconds: 150),
                );
              }
            });
          });
    }
  }

  // 用目标行的真实渲染位置计算滚动偏移，保证每行停靠位置一致
  void _scrollToLine(BuildContext ctx, double anchorY, Duration duration) {
    final box = ctx.findRenderObject() as RenderBox?;
    if (box == null || !box.hasSize) return;
    final viewport = RenderAbstractViewport.of(box);
    final target = (viewport.getOffsetToReveal(box, 0.0).offset - anchorY)
        .clamp(0.0, _scrollController.position.maxScrollExtent);
    _scrollController.animateTo(
      target,
      duration: duration,
      curve: Curves.easeOut,
    );
  }

  @override
  void dispose() {
    _lyricSub?.cancel();
    _lyricsSub?.cancel();
    _positionSub?.cancel();
    _scrollResumeTimer?.cancel();
    _scrollController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // 没有歌词：给出明确提示 + 「搜索歌词」入口（本地音乐常见场景）
    if (_lyrics.isEmpty) {
      final song = AudioPlayerService().currentSong;
      if (song == null) return const SizedBox.shrink();
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(
              Icons.lyrics_outlined,
              size: 34,
              color: AppColors.nightInkOnImage,
            ),
            const SizedBox(height: 10),
            const Text(
              '这首歌暂时没有匹配到歌词',
              style: TextStyle(
                color: AppColors.nightInkOnImageMuted,
                fontSize: 12,
              ),
            ),
            const SizedBox(height: 14),
            OutlinedButton.icon(
              style: OutlinedButton.styleFrom(
                foregroundColor: AppColors.nightInk,
                side: const BorderSide(color: AppColors.nightOnImageBorder),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(AppRadius.card),
                ),
                padding: const EdgeInsets.symmetric(
                  horizontal: AppSpace.lg,
                  vertical: AppSpace.sm,
                ),
              ),
              onPressed: () async {
                final ok = await showLyricPickerSheet(context, song);
                if (ok) await AudioPlayerService().reloadLyrics();
              },
              icon: const Icon(Icons.search, size: 16),
              label: const Text('搜索歌词', style: TextStyle(fontSize: 12)),
            ),
          ],
        ),
      );
    }

    // 歌词字号：以 430 设计稿为基准随 UI 缩放，封顶 lyricFontMax（不随宽度线性放大）
    final scale = Responsive.uiScale(MediaQuery.sizeOf(context));
    final cap = widget.maxFontSize;
    final currentBase = Responsive.clampLyricFont(scale * 30);
    final otherBase = Responsive.clampLyricFont(scale * 24);
    final currentFont = cap == null
        ? currentBase
        : (currentBase > cap ? cap : currentBase);
    final otherFont = cap == null
        ? otherBase
        : (otherBase > cap * 0.82 ? cap * 0.82 : otherBase);

    // 上下渐隐遮罩：歌词靠近边缘时淡出，避免生硬截断。
    // 底部从 78% 就开始淡出（原 85% 太晚，最后一行会以近实色半截贴在屏底）；
    // 顶部收紧到 18% 与底部对称。
    return ShaderMask(
      shaderCallback: (rect) => const LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: [
          Colors.transparent,
          Colors.white,
          Colors.white,
          Colors.transparent,
        ],
        stops: [0.0, 0.18, 0.78, 1.0],
      ).createShader(rect),
      blendMode: BlendMode.dstIn,
      child: NotificationListener<ScrollNotification>(
        onNotification: (n) {
          if (n is ScrollStartNotification) {
            if (n.dragDetails != null) _onUserDragStart();
          } else if (n is ScrollUpdateNotification) {
            if (n.dragDetails != null) _onUserDragStart();
          } else if (n is ScrollEndNotification) {
            _onUserDragEnd();
          }
          return false;
        },
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 25),
          child: ListView.builder(
            controller: _scrollController,
            padding: EdgeInsets.only(
              top: widget.topPadding,
              bottom: widget.bottomPadding,
            ),
            itemCount: _lyrics.length,
            itemBuilder: (context, index) {
              final isCurrent = index == _currentIndex;
              final lyric = _lyrics[index];

              if (!_itemKeys.containsKey(index)) {
                _itemKeys[index] = GlobalKey();
              }

              final distance = (index - _currentIndex).abs();
              final scale = isCurrent ? 1.0 : 0.8;
              final opacity = isCurrent
                  ? 1.0
                  : distance <= 2
                  ? 0.6
                  : distance <= 5
                  ? 0.35
                  : 0.15;

              return GestureDetector(
                key: _itemKeys[index],
                onTap: () {
                  _audioPlayer.seek(lyric.timestamp);
                  _userScrolling = false;
                  _scrollResumeTimer?.cancel();
                },
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 6),
                  child: AnimatedScale(
                    scale: scale,
                    duration: const Duration(milliseconds: 800),
                    curve: Curves.easeOut,
                    alignment: Alignment.centerLeft,
                    child: AnimatedOpacity(
                      opacity: opacity,
                      duration: const Duration(milliseconds: 800),
                      curve: Curves.easeOut,
                      // 字号 / 字重 / 发光随高亮**平滑过渡**（此前为瞬变，观感生硬）
                      child: AnimatedDefaultTextStyle(
                        duration: const Duration(milliseconds: 800),
                        curve: Curves.easeOut,
                        textAlign: TextAlign.left,
                        style: TextStyle(
                          // 必须显式指定：DefaultTextStyle 的 style 不继承
                          // ThemeData.fontFamily，留空会掉到引擎默认字体
                          // （中文直接没有字形，渲染成豆腐块）。
                          fontFamily: 'MiSans',
                          fontSize: isCurrent ? currentFont : otherFont,
                          fontWeight: isCurrent
                              ? FontWeight.bold
                              : FontWeight.normal,
                          // 歌词统一用 nightInk（近白）打底，**层级只由外层
                          // AnimatedOpacity 阶梯表达**（1.0 / 0.6 / 0.35 / 0.15）。
                          // 这里若再换成 nightInkTertiary 这类不透明灰，就是双重
                          // 衰减：深色背景下尚可，一旦封面偏亮（背景取封面模糊色）
                          // 灰色会直接糊进背景，远处歌词不可读。
                          color: AppColors.nightInk,
                          height: 1.4,
                          shadows: isCurrent
                              ? [
                                  // 当前句辉光：nightInk 低透明度晕染
                                  Shadow(
                                    color: AppColors.nightInk.withValues(
                                      alpha: 0.22,
                                    ),
                                    blurRadius: 16,
                                  ),
                                ]
                              : const [
                                  Shadow(
                                    color: Colors.transparent,
                                    blurRadius: 0,
                                  ),
                                ],
                        ),
                        child: Text(lyric.text, textAlign: TextAlign.left),
                      ),
                    ),
                  ),
                ),
              );
            },
          ),
        ),
      ),
    );
  }
}

/// 播放页的点赞按钮：点一下加入「我喜欢的音乐」，再点取消。
///
/// 只在这一处放按钮，不新增独立页面——点赞结果统一出现在「歌单 → 我喜欢的音乐」。
class _LikeButton extends StatefulWidget {
  const _LikeButton({required this.song});

  final SongModel song;

  @override
  State<_LikeButton> createState() => _LikeButtonState();
}

class _LikeButtonState extends State<_LikeButton>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 260),
  );
  late final Animation<double> _scale = TweenSequence<double>([
    TweenSequenceItem(tween: Tween(begin: 1.0, end: 1.28), weight: 45),
    TweenSequenceItem(tween: Tween(begin: 1.28, end: 1.0), weight: 55),
  ]).animate(CurvedAnimation(parent: _controller, curve: Curves.easeOut));

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _toggle() async {
    final nowLiked = await UserLibraryService.instance.toggleLike(widget.song);
    if (!mounted) return;
    _controller.forward(from: 0);
    DesignToast.show(context, nowLiked ? '已加入我喜欢的音乐' : '已取消喜欢');
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<int>(
      valueListenable: UserLibraryService.instance.version,
      builder: (_, _, _) {
        final liked = UserLibraryService.instance.isLiked(widget.song.id);
        return GestureDetector(
          onTap: _toggle,
          behavior: HitTestBehavior.opaque,
          child: Padding(
            padding: const EdgeInsets.all(6),
            child: ScaleTransition(
              scale: _scale,
              child: Icon(
                liked ? Icons.favorite : Icons.favorite_border,
                size: 22,
                color: liked ? AppColors.rose : AppColors.nightInkOnImage,
              ),
            ),
          ),
        );
      },
    );
  }
}

/// 播放页底部操作按钮：图标 + 文案，44 以上热区。
class _ActionButton extends StatelessWidget {
  const _ActionButton({
    required this.icon,
    required this.label,
    this.onTap,
    this.active = false,
    this.compact = false,
    this.iconOnly = false,
    this.progress,
  });

  final IconData icon;
  final String label;
  final VoidCallback? onTap;

  /// 激活态（定时关闭生效中）用纯白 + 600 字重，与普通入口区分
  final bool active;

  /// 紧凑形态（横屏分栏用）：视觉 52×36 / 图标 20 / 间距 2 / 字号 11。
  ///
  /// 视觉缩小是为了不把小高度横屏挤爆，但**点击热区仍补到 44 高**
  /// （见 [build] 里的 [SizedBox]），避免按钮变小后点不中。
  final bool compact;

  /// 纯图标形态（横屏底部四个入口）：不画文字，[label] 只进无障碍语义。
  ///
  /// 热区 44×44、图标 22 居中；下载中用 [progress] 画进度环代替图标，
  /// 保证「没有文字」时状态依然可见。
  final bool iconOnly;

  /// 下载进度 0~1，仅 [iconOnly] 下生效（竖屏用文字百分比表达）
  final double? progress;

  /// 紧凑形态的最小点击热区高度（Material 可点区域下限）
  static const double _compactHitHeight = 44;

  /// 纯图标形态的热区边长（正方形，Material 可点区域下限）
  static const double _iconOnlyHitSide = 44;

  @override
  Widget build(BuildContext context) {
    final enabled = onTap != null;

    if (iconOnly) {
      return Semantics(
        label: label,
        button: true,
        enabled: enabled,
        child: Opacity(
          opacity: enabled ? 1 : 0.32,
          child: GestureDetector(
            onTap: onTap,
            behavior: HitTestBehavior.opaque,
            child: SizedBox(
              width: _iconOnlyHitSide,
              height: _iconOnlyHitSide,
              child: Center(
                child: progress != null
                    ? SizedBox(
                        width: 20,
                        height: 20,
                        child: CircularProgressIndicator(
                          value: progress,
                          strokeWidth: 2,
                          color: AppColors.nightInk.withValues(alpha: 0.9),
                          backgroundColor: AppColors.nightInk.withValues(
                            alpha: 0.18,
                          ),
                        ),
                      )
                    : Icon(
                        icon,
                        size: 22,
                        color: AppColors.nightInk.withValues(
                          alpha: active ? 1 : 0.86,
                        ),
                      ),
              ),
            ),
          ),
        ),
      );
    }

    final boxWidth = compact ? 52.0 : 64.0;
    final visualHeight = compact ? 36.0 : 56.0;
    final hitHeight = compact ? _compactHitHeight : 56.0;
    final iconSize = compact ? 20.0 : 22.0;
    final iconGap = compact ? 2.0 : 5.0;
    final fontSize = compact ? 11.0 : 12.0;
    return Opacity(
      opacity: enabled ? 1 : 0.32,
      child: GestureDetector(
        onTap: onTap,
        behavior: HitTestBehavior.opaque,
        child: SizedBox(
          width: boxWidth,
          height: hitHeight,
          child: Center(
            child: SizedBox(
              height: visualHeight,
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(
                    icon,
                    size: iconSize,
                    color: AppColors.nightInk.withValues(
                      alpha: active ? 1 : 0.86,
                    ),
                  ),
                  SizedBox(height: iconGap),
                  Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontFamily: 'MiSans',
                      fontSize: fontSize,
                      height: 1.1,
                      fontWeight: active ? FontWeight.w600 : FontWeight.w400,
                      color: AppColors.nightInk.withValues(
                        alpha: active ? 0.95 : 0.62,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 弹层里的动作行
class _SheetRow extends StatelessWidget {
  const _SheetRow({
    required this.icon,
    required this.title,
    this.subtitle,
    required this.onTap,
  });

  final IconData icon;
  final String title;
  final String? subtitle;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: AppSpace.xl,
          vertical: AppSpace.md,
        ),
        child: Row(
          children: [
            Container(
              width: 40,
              height: 40,
              decoration: BoxDecoration(
                color: AppColors.surfaceMuted,
                borderRadius: BorderRadius.circular(AppRadius.row),
              ),
              child: Icon(icon, size: 20, color: AppColors.inkSecondary),
            ),
            const SizedBox(width: AppSpace.md),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(title, style: AppType.body),
                  if (subtitle != null) ...[
                    const SizedBox(height: 2),
                    Text(
                      subtitle!,
                      style: AppType.caption.copyWith(
                        color: AppColors.inkTertiary,
                      ),
                    ),
                  ],
                ],
              ),
            ),
            const Icon(
              Icons.chevron_right_rounded,
              size: 20,
              color: AppColors.inkDisabled,
            ),
          ],
        ),
      ),
    );
  }
}

/// 弹层里的只读信息行
class _InfoRow extends StatelessWidget {
  const _InfoRow({
    required this.label,
    required this.value,
    this.selectable = false,
  });

  final String label;
  final String value;
  final bool selectable;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: AppSpace.xl, vertical: 9),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 64,
            child: Text(
              label,
              style: AppType.caption.copyWith(color: AppColors.inkTertiary),
            ),
          ),
          Expanded(
            child: selectable
                ? SelectableText(
                    value,
                    style: AppType.body.copyWith(fontSize: 12),
                  )
                : Text(value, style: AppType.body.copyWith(fontSize: 12)),
          ),
        ],
      ),
    );
  }
}
