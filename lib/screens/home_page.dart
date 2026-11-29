import 'dart:async';
import 'dart:math';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';

import '../models/song_model.dart';
import '../services/audio_player_service.dart';
import '../services/app_init.dart';
import '../services/music_api_service.dart';
import '../services/play_context_service.dart';
import '../services/recommend_service.dart';
import '../services/sources/source_manager.dart';
import '../theme/app_theme.dart';
import '../utils/navigation_guard.dart';
import '../utils/player_route.dart';
import '../utils/responsive.dart';
import '../widgets/app_ui.dart';
import '../widgets/home_sections.dart';
import '../widgets/source_switcher.dart';
import 'playlist_detail_page.dart';
import 'search_page.dart';

/// 首页：私人 FM 主卡 + 三种形状不同的内容区块 + 榜单 + 歌单广场。
///
/// 视觉走「纸感暖白 + 墨色文字 + 单一钴蓝强调」：标题用大字号建立层级。
/// 1.4.0 起三个推荐区块刻意用**三种不同的编排**（横卡 / 网格 / 排行列表）
/// 区分密度与节奏，不再是把同一排卡片复制三遍。
class HomePage extends StatefulWidget {
  const HomePage({super.key});

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  final _apiService = MusicApiService();

  List<PlaylistModel> _rankings = [];
  bool _loadingRankings = true;
  List<SongModel> _hotSongs = [];
  bool _loadingHotSongs = true;

  /// 「猜你想听」：由**本机播放历史**算出，不上传任何数据；为空则不显示该区块
  List<SongModel> _localPicks = [];
  PlaylistModel? _hotChart;
  List<SongModel> _dailySongs = [];
  bool _loadingDailySongs = true;
  List<PlaylistModel> _squarePlaylists = [];
  bool _loadingSquare = true;
  final Random _random = Random();
  String? _fmCoverUrl;
  SongModel? _fmFirstSong;
  StreamSubscription<SongModel?>? _fmSongSub;
  StreamSubscription<SongSource>? _sourceSub;

  /// 区块标题与内容之间的间距（1.4.0：12 → 16）
  static const EdgeInsets _sectionHeaderPadding = EdgeInsets.fromLTRB(
    AppSpace.page,
    0,
    AppSpace.page,
    AppSpace.lg,
  );

  @override
  void initState() {
    super.initState();
    _loadRankings();
    _loadDailySongs();
    _loadPlaylistSquare();
    _loadFmCover();
    _loadLocalPicks();
    // 音源切换后首页内容必须跟着换（网易云 / 酷狗的榜单、每日推荐互不相通）
    _sourceSub = SourceManager().onSourceChanged.listen(_onSourceChanged);
    // FM 模式切歌时，同步更新首页主卡封面
    _fmSongSub = AudioPlayerService().onCurrentSongChanged.listen((song) {
      final player = AudioPlayerService();
      if (!player.isFmMode || song == null || song.coverUrl == null) return;
      if (song.id == _fmFirstSong?.id) return;
      if (!mounted) return;
      setState(() {
        _fmFirstSong = song;
        _fmCoverUrl = song.coverUrl;
      });
    });
  }

  @override
  void dispose() {
    _fmSongSub?.cancel();
    _sourceSub?.cancel();
    super.dispose();
  }

  /// 音源切换：清空旧音源内容并重新拉取，避免「切了酷狗还在看网易云榜单」。
  void _onSourceChanged(SongSource kind) {
    if (!mounted) return;
    RecommendService.instance.invalidate();
    setState(() {
      _loadingRankings = true;
      _loadingHotSongs = true;
      _loadingDailySongs = true;
      _loadingSquare = true;
      _rankings = [];
      _hotSongs = [];
      _dailySongs = [];
      _localPicks = [];
      _hotChart = null;
      _fmFirstSong = null;
      _fmCoverUrl = null;
    });
    _loadRankings();
    _loadDailySongs();
    _loadPlaylistSquare();
    _loadFmCover();
    _loadLocalPicks();
  }

  /// 「猜你想听」：本地播放历史 + 当前音源的个性化新歌混排。
  ///
  /// 本地部分完全在本机计算，不上传任何数据；新歌来自用户已登录的音源
  /// （网易云每日推荐 / 私人 FM），未登录或取不到时只用本地结果。
  Future<void> _loadLocalPicks() async {
    // 网络 / 音源异常一律静默：拿不到就整块不显示，不能冒泡成未捕获异常
    try {
      final picks = await RecommendService.instance.smartPicks(limit: 12);
      if (!mounted || picks.isEmpty) return;
      setState(() => _localPicks = picks);
    } catch (e) {
      debugPrint('⚠️ 猜你想听加载失败: $e');
    }
  }

  Future<void> _loadRankings() async {
    await ensureInitialized;
    final sm = SourceManager();
    // 酷狗音源：榜单走酷狗（否则会拿到网易云榜单却取不到歌 → 「为空或加载失败」）
    if (sm.currentSource.isKugou) {
      final rankings = await sm.source.topList();
      final hotChart = rankings.firstWhere(
        (r) => r.name.contains('热歌') || r.name.contains('飙升'),
        orElse: () => rankings.isNotEmpty
            ? rankings.first
            : const PlaylistModel(id: '', name: '', source: SongSource.kugou),
      );
      final songs = hotChart.id.isNotEmpty
          ? await sm.source.rankSongs(hotChart.id, limit: 12)
          : <SongModel>[];
      if (!mounted) return;
      setState(() {
        _rankings = rankings;
        _loadingRankings = false;
        _hotSongs = songs.take(12).toList();
        _loadingHotSongs = false;
        _hotChart = hotChart.id.isNotEmpty ? hotChart : null;
      });
      return;
    }

    final results = await Future.wait([
      _apiService.topList(),
      _apiService.playlistDetail('3778678', subCount: 12, limit: 12),
    ]);
    if (!mounted) return;
    final rankings = results[0] as List<PlaylistModel>;
    final songs = results[1] as List<SongModel>;
    final hotChart = rankings.firstWhere(
      (r) => r.name.contains('热歌'),
      orElse: () =>
          rankings.isNotEmpty ? rankings[0] : PlaylistModel(id: '', name: ''),
    );
    setState(() {
      _rankings = rankings;
      _loadingRankings = false;
      _hotSongs = songs.take(12).toList();
      _loadingHotSongs = false;
      _hotChart = hotChart.id.isNotEmpty ? hotChart : null;
    });
  }

  /// 每日推荐：匿名登录的设备账号也能获取（service 内自动处理），
  /// 请求失败时展示空态
  Future<void> _loadDailySongs() async {
    await ensureInitialized;
    try {
      final sm = SourceManager();
      // 酷狗音源：每日推荐走酷狗（否则会拿到网易云歌曲却取不到播放地址）
      final songs = sm.currentSource.isKugou
          ? await sm.source.dailyRecommend()
          : await _apiService.getDailyRecommendSongs();
      if (!mounted) return;
      setState(() {
        _dailySongs = songs.take(12).toList();
        _loadingDailySongs = false;
      });
    } catch (e) {
      debugPrint('⚠️ 获取每日推荐失败: $e');
      if (!mounted) return;
      setState(() => _loadingDailySongs = false);
    }
  }

  /// 歌单广场：每次随机取一页（'全部'+最热列表总量很大，偏移限制在安全范围
  /// 避免越界），空结果回退第一页。首页只展示 6 个，避免把整页拉成无限长。
  Future<void> _loadPlaylistSquare() async {
    await ensureInitialized;
    final offset = _random.nextInt(150) * 18;
    try {
      var playlists = await _apiService.fetchCategoryPlaylists(
        limit: 18,
        offset: offset,
      );
      if (playlists.isEmpty && offset > 0) {
        playlists = await _apiService.fetchCategoryPlaylists(limit: 18);
      }
      if (!mounted) return;
      setState(() {
        _squarePlaylists = playlists;
        _loadingSquare = false;
      });
    } catch (e) {
      debugPrint('⚠️ 歌单广场拉取失败: $e');
      if (!mounted) return;
      setState(() => _loadingSquare = false);
    }
  }

  void _refreshSquare() {
    if (_loadingSquare) return;
    setState(() => _loadingSquare = true);
    _loadPlaylistSquare();
  }

  void _openSquarePlaylist(PlaylistModel playlist) {
    Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => PlaylistDetailPage(playlist: playlist)),
    );
  }

  /// 私人 FM 主卡背景：取 FM 队列第一首歌的封面，失败时保留品牌渐变。
  /// 同时记住这首歌，点卡片进 FM 时直接从它开始播（/personal_fm 每次调用会刷新队列）
  Future<void> _loadFmCover() async {
    await ensureInitialized;
    try {
      final sm = SourceManager();
      // 与 FM 播放保持一致：酷狗音源用每日推荐（网易云 userRadio 的歌在酷狗下取不到地址）
      final songs = sm.currentSource.isKugou
          ? await sm.source.dailyRecommend()
          : await _apiService.userRadio();
      if (!mounted) return;
      if (songs.isNotEmpty && songs.first.coverUrl != null) {
        setState(() {
          _fmFirstSong = songs.first;
          _fmCoverUrl = songs.first.coverUrl;
        });
      }
    } catch (e) {
      debugPrint('⚠️ 获取FM封面失败: $e');
    }
  }

  String _greeting() {
    final hour = DateTime.now().hour;
    if (hour <= 5) return '夜深了';
    if (hour <= 8) return '早上好';
    if (hour <= 11) return '上午好';
    if (hour <= 13) return '中午好';
    if (hour <= 17) return '下午好';
    if (hour <= 19) return '傍晚好';
    return '晚上好';
  }

  String _today() {
    final now = DateTime.now();
    const week = ['一', '二', '三', '四', '五', '六', '日'];
    return '${now.month} 月 ${now.day} 日  星期${week[now.weekday - 1]}';
  }

  void _openRanking(PlaylistModel ranking) {
    Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => PlaylistDetailPage(playlist: ranking)),
    );
  }

  void _openDailyRecommend() {
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => PlaylistDetailPage.daily(
          coverUrl: _dailySongs.isNotEmpty ? _dailySongs.first.coverUrl : null,
        ),
      ),
    );
  }

  void _openFm() async {
    if (NavigationGuard.isPlayerPageOpen) return;
    final audioPlayer = AudioPlayerService();
    await audioPlayer.enterFmMode(startSong: _fmFirstSong);
    if (!mounted || NavigationGuard.isPlayerPageOpen) return;
    await openPlayerPage(context);
  }

  void _playSong(SongModel song) {
    final audioPlayer = AudioPlayerService();
    // 记录播放来源上下文（首页推荐/热歌→无歌单标签），供本地曲风推断使用
    PlayContextService().setSource(kind: PlaySourceKind.home);
    audioPlayer.playAndAdd(song);
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.only(top: MediaQuery.paddingOf(context).top),
      child: ResponsiveContent(
        child: SingleChildScrollView(
          padding: const EdgeInsets.only(
            bottom: AppLayout.bottomInsetWithPlayer,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _buildHeader(),
              // 双音源是核心卖点：紧贴 header，一眼可见，一点即切
              const Padding(
                padding: EdgeInsets.symmetric(horizontal: AppSpace.page),
                child: SourceSwitcher(),
              ),
              const SizedBox(height: AppSpace.lg),
              // 常驻搜索框：固定在页面顶部，不必先找入口再跳界面
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: AppSpace.page),
                child: HomeSearchEntry(onTap: _openSearch),
              ),
              const SizedBox(height: AppSpace.xl),
              Padding(
                padding: const EdgeInsets.fromLTRB(
                  AppSpace.page,
                  0,
                  AppSpace.page,
                  HomeSectionSpacer.height,
                ),
                child: _buildHero(),
              ),
              _buildPickRail(),
              _buildDailyGrid(),
              _buildHotRank(),
              _buildRankingRail(),
              _buildPlaylistSquare(),
              const HomeSectionSpacer(),
            ],
          ),
        ),
      ),
    );
  }

  void _openSearch() {
    Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => const SearchPage()),
    );
  }

  /// 页面头部：问候语 + 日期，左对齐、右侧留空。
  ///
  /// 搜索入口已收敛为下方的常驻搜索框（唯一入口），这里不再放放大镜按钮，
  /// 避免两个搜索入口互相打架。
  Widget _buildHeader() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        AppSpace.page,
        AppSpace.sm,
        AppSpace.page,
        AppSpace.md,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(_greeting(), style: AppType.display),
          const SizedBox(height: AppSpace.xs),
          Text(_today(), style: AppType.caption),
        ],
      ),
    );
  }

  Widget _buildHero() {
    return GestureDetector(
      onTap: _openFm,
      // 宽屏（横屏 / 平板）下 1.86 的比例会把这张卡撑到接近半屏高，
      // 一屏只看得见一张卡。改成「宽幅横幅」：宽度照满，高度封顶，
      // 竖屏仍按原比例，保证两种形态下都是配角而不是主角。
      child: LayoutBuilder(
        builder: (context, constraints) {
          final width = constraints.maxWidth;
          final height = width > 560
              ? (width / 3.2).clamp(200.0, 260.0)
              : (width / 1.86).clamp(150.0, 320.0);
          return SizedBox(height: height, child: _buildHeroCard());
        },
      ),
    );
  }

  Widget _buildHeroCard() {
    return Container(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(AppRadius.hero),
        color: AppColors.ink,
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(AppRadius.hero),
        child: Stack(
          fit: StackFit.expand,
          children: [
            if (_fmCoverUrl != null)
              _FmCoverBackground(url: _fmCoverUrl!)
            else
              const _HeroFallback(),
            // 下压渐变，保证白色文字在任何封面上都可读
            // （图片压暗 scrim：纯黑透明度阶梯，非语义色，保留写法）
            const DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [
                    Color(0x33000000), // scrim: 20% 黑
                    Color(0x14000000), // scrim: 8% 黑
                    Color(0xB3000000), // scrim: 70% 黑
                  ],
                  stops: [0, 0.45, 1],
                ),
              ),
            ),
            Positioned(
              left: 18,
              top: 16,
              child: Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 5,
                ),
                decoration: BoxDecoration(
                  // 图片上的玻璃徽章：nightInk 低透明度描边语义
                  color: AppColors.nightInk.withValues(alpha: 0.16),
                  borderRadius: BorderRadius.circular(AppRadius.pill),
                  border: Border.all(
                    color: AppColors.nightInk.withValues(alpha: 0.24),
                    width: 0.7,
                  ),
                ),
                child: const Text(
                  '私人 FM',
                  style: TextStyle(
                    fontSize: 12,
                    height: 1.1,
                    fontWeight: FontWeight.w600,
                    color: AppColors.nightInk, // 图片上的徽章文字：近白墨色
                  ),
                ),
              ),
            ),
            Positioned(
              left: 18,
              right: 18,
              bottom: 16,
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Text(
                          '为你挑选',
                          style: TextStyle(
                            fontSize: 20,
                            height: 1.2,
                            fontWeight: FontWeight.w700,
                            letterSpacing: -0.3,
                            color: AppColors.nightInk, // 图片标题：近白墨色
                          ),
                        ),
                        const SizedBox(height: AppSpace.xs),
                        Text(
                          _fmFirstSong?.name ?? '根据你的口味实时更新',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 12,
                            height: 1.3,
                            color: AppColors.nightInkOnImage,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: AppSpace.md),
                  Container(
                    width: 52,
                    height: 52,
                    decoration: const BoxDecoration(
                      // 主行动按钮：白底墨图标，与播放页播放键同语义
                      color: Colors.white,
                      shape: BoxShape.circle,
                    ),
                    child: const Icon(
                      Icons.play_arrow_rounded,
                      size: 30,
                      color: AppColors.ink,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// 区块 1：猜你想听，横向大卡（148 封面，一屏 2 张多一点）。
  ///
  /// 为空时整块不渲染（本机没有播放记录时这里本来就没有推荐可说）。
  Widget _buildPickRail() {
    if (_localPicks.isEmpty) return const SizedBox.shrink();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const AppSectionHeader(
          title: '猜你想听',
          padding: _sectionHeaderPadding,
        ),
        PickRail(
          songs: _localPicks,
          coverOf: _coverOf,
          onSongTap: _playSong,
        ),
        const HomeSectionSpacer(),
      ],
    );
  }

  /// 区块 2：每日推荐，两列网格（前 6 首），右上角保留「全部」入口。
  Widget _buildDailyGrid() {
    final isEmpty = !_loadingDailySongs && _dailySongs.isEmpty;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        AppSectionHeader(
          title: '每日推荐',
          actionLabel: '全部',
          onAction: _openDailyRecommend,
          padding: _sectionHeaderPadding,
        ),
        if (isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: AppSpace.page),
            child: Text('暂无内容，稍后再试', style: AppType.caption),
          )
        else
          DailyGrid(
            songs: _dailySongs,
            coverOf: _coverOf,
            onSongTap: _playSong,
            loading: _loadingDailySongs,
          ),
        const HomeSectionSpacer(),
      ],
    );
  }

  /// 区块 3：热歌推荐，紧凑排行列表（前 5 首，带序号与分割线）。
  Widget _buildHotRank() {
    final hasAction = _hotChart != null;
    final isEmpty = !_loadingHotSongs && _hotSongs.isEmpty;
    // 空且没有「榜单」入口时整块不渲染，不占一屏空白
    if (isEmpty && !hasAction) return const SizedBox.shrink();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        AppSectionHeader(
          title: '热歌推荐',
          actionLabel: hasAction ? '榜单' : null,
          onAction: hasAction ? () => _openRanking(_hotChart!) : null,
          padding: _sectionHeaderPadding,
        ),
        if (isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: AppSpace.page),
            child: Text('暂无内容，稍后再试', style: AppType.caption),
          )
        else
          HotRankList(
            songs: _hotSongs,
            coverOf: _coverOf,
            onSongTap: _playSong,
            loading: _loadingHotSongs,
          ),
        const HomeSectionSpacer(),
      ],
    );
  }

  /// 封面取图：区块只负责排版，取图统一由页面提供（含 Referer 与尺寸参数）。
  Widget _coverOf(SongModel song, double side) => _SongCoverImage(
        url: song.coverUrl ?? '',
        width: side,
        height: side,
      );

  Widget _buildRankingRail() {
    if (!_loadingRankings && _rankings.isEmpty) {
      return const SizedBox.shrink();
    }
    final list = _rankings.take(8).toList();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const AppSectionHeader(
          title: '榜单',
          padding: EdgeInsets.fromLTRB(
            AppSpace.page,
            0,
            AppSpace.page,
            AppSpace.md,
          ),
        ),
        if (_loadingRankings)
          _RailSkeleton()
        else
          SizedBox(
            height: 172,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: AppSpace.page),
              itemCount: list.length,
              separatorBuilder: (_, _) => const SizedBox(width: AppSpace.md),
              itemBuilder: (_, i) {
                final ranking = list[i];
                return SizedBox(
                  width: 124,
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: () => _openRanking(ranking),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        AspectRatio(
                          aspectRatio: 1,
                          child: ClipRRect(
                            borderRadius: BorderRadius.circular(AppRadius.card),
                            child: _SongCoverImage(
                              url: ranking.coverUrl ?? '',
                              width: 124,
                              height: 124,
                            ),
                          ),
                        ),
                        const SizedBox(height: AppSpace.sm),
                        Text(
                          ranking.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: AppType.body.copyWith(
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ],
                    ),
                  ),
                );
              },
            ),
          ),
        const HomeSectionSpacer(),
      ],
    );
  }

  /// 歌单广场：3 列 × 2 行，右上角「换一批」。
  Widget _buildPlaylistSquare() {
    if (!_loadingSquare && _squarePlaylists.isEmpty) {
      return const SizedBox.shrink();
    }
    final items = _squarePlaylists.take(6).toList();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        AppSectionHeader(
          title: '歌单广场',
          actionLabel: '换一批',
          onAction: _loadingSquare ? null : _refreshSquare,
          padding: const EdgeInsets.fromLTRB(
            AppSpace.page,
            0,
            AppSpace.page,
            AppSpace.md,
          ),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: AppSpace.page),
          child: LayoutBuilder(
            builder: (context, constraints) {
              // 宽屏多放一列，避免封面被拉成巨幅；行高跟随列宽
              // （固定行高会在宽屏把正方形封面挤出格子）。
              final columns = constraints.maxWidth > 560 ? 4 : 3;
              final cardW =
                  (constraints.maxWidth - AppSpace.sm * (columns - 1)) /
                  columns;
              final count = _loadingSquare ? columns * 2 : items.length;
              return GridView.builder(
                shrinkWrap: true,
                padding: EdgeInsets.zero,
                physics: const NeverScrollableScrollPhysics(),
                gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                  crossAxisCount: columns,
                  mainAxisSpacing: AppSpace.lg,
                  crossAxisSpacing: AppSpace.sm,
                  mainAxisExtent: cardW + 48,
                ),
                itemCount: count,
                itemBuilder: (_, i) {
                  if (_loadingSquare) return _SquareSkeleton(width: cardW);
                  final playlist = items[i];
                  return GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: () => _openSquarePlaylist(playlist),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        AspectRatio(
                          aspectRatio: 1,
                          child: ClipRRect(
                            borderRadius: BorderRadius.circular(
                              AppRadius.row + 2,
                            ),
                            child: _SongCoverImage(
                              url: playlist.coverUrl ?? '',
                              width: cardW,
                              height: cardW,
                            ),
                          ),
                        ),
                        const SizedBox(height: AppSpace.sm),
                        Text(
                          playlist.name,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: AppType.caption.copyWith(
                            color: AppColors.ink,
                            height: 1.35,
                          ),
                        ),
                      ],
                    ),
                  );
                },
              );
            },
          ),
        ),
      ],
    );
  }
}

/// 榜单骨架：与榜单轨（124 封面）同形状，仅 `_buildRankingRail` 使用。
class _RailSkeleton extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: 176,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        physics: const NeverScrollableScrollPhysics(),
        padding: const EdgeInsets.symmetric(horizontal: AppSpace.page),
        itemCount: 3,
        separatorBuilder: (_, _) => const SizedBox(width: AppSpace.md),
        itemBuilder: (_, _) => Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const AppSkeleton(width: 132, height: 132, radius: AppRadius.card),
            const SizedBox(height: AppSpace.sm),
            const AppSkeleton(width: 96, height: 12, radius: 4),
            const SizedBox(height: 6),
            const AppSkeleton(width: 60, height: 10, radius: 4),
          ],
        ),
      ),
    );
  }
}

class _SquareSkeleton extends StatelessWidget {
  const _SquareSkeleton({required this.width});

  final double width;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        AspectRatio(
          aspectRatio: 1,
          child: AppSkeleton(
            width: width,
            height: width,
            radius: AppRadius.row + 2,
          ),
        ),
        const SizedBox(height: AppSpace.sm),
        const AppSkeleton(width: 72, height: 10, radius: 4),
      ],
    );
  }
}

/// 无封面时的主卡底：深色渐变 + 一缕品牌色光晕，不依赖网络。
class _HeroFallback extends StatelessWidget {
  const _HeroFallback();

  @override
  Widget build(BuildContext context) {
    return DecoratedBox(
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [AppColors.nightSurfaceRaised, AppColors.nightCanvas],
        ),
      ),
      child: Stack(
        children: [
          Positioned(
            right: -40,
            top: -60,
            // 品牌蓝 / rose 的氛围光斑：语义色的低透明度变体
            child: _GlowDot(
              size: 220,
              color: AppColors.brand.withValues(alpha: 0.33),
            ),
          ),
          Positioned(
            left: -30,
            bottom: -70,
            child: _GlowDot(
              size: 180,
              color: AppColors.rose.withValues(alpha: 0.2),
            ),
          ),
        ],
      ),
    );
  }
}

class _GlowDot extends StatelessWidget {
  const _GlowDot({required this.size, required this.color});

  final double size;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        gradient: RadialGradient(colors: [color, color.withValues(alpha: 0)]),
      ),
    );
  }
}

class _SongCoverImage extends StatefulWidget {
  const _SongCoverImage({
    required this.url,
    required this.width,
    required this.height,
  });

  final String url;
  final double width;
  final double height;

  @override
  State<_SongCoverImage> createState() => _SongCoverImageState();
}

class _SongCoverImageState extends State<_SongCoverImage> {
  Uint8List? _imageBytes;
  bool _loading = true;

  static final Dio _dio = Dio(
    BaseOptions(
      connectTimeout: const Duration(seconds: 10),
      receiveTimeout: const Duration(seconds: 10),
    ),
  );

  @override
  void initState() {
    super.initState();
    if (widget.url.isEmpty) {
      _loading = false;
    } else {
      _loadImage();
    }
  }

  @override
  void didUpdateWidget(covariant _SongCoverImage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.url != widget.url) {
      _imageBytes = null;
      _loading = widget.url.isNotEmpty;
      if (widget.url.isNotEmpty) _loadImage();
    }
  }

  Future<void> _loadImage() async {
    final url = widget.url;
    try {
      final response = await _dio.get(
        '${url.split('?').first}?param=300y300',
        options: Options(
          responseType: ResponseType.bytes,
          headers: {
            'Referer': 'https://music.163.com',
            'User-Agent':
                'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36',
          },
        ),
      );
      if (!mounted || url != widget.url) return;
      if (response.statusCode == 200 && response.data != null) {
        setState(() {
          _imageBytes = response.data as Uint8List;
          _loading = false;
        });
      } else {
        setState(() => _loading = false);
      }
    } catch (e) {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) {
      return SizedBox(
        width: widget.width,
        height: widget.height,
        child: const ColoredBox(color: AppColors.surfaceMuted),
      );
    }
    if (_imageBytes != null) {
      return Image.memory(
        _imageBytes!,
        width: widget.width,
        height: widget.height,
        fit: BoxFit.cover,
        gaplessPlayback: true,
      );
    }
    return Container(
      width: widget.width,
      height: widget.height,
      color: AppColors.surfaceMuted,
      child: Icon(
        Icons.music_note_rounded,
        color: AppColors.inkTertiary,
        size: widget.width * 0.3,
      ),
    );
  }
}

/// 私人FM主卡背景封面（宽幅裁剪，深色遮罩由外层负责）
class _FmCoverBackground extends StatefulWidget {
  const _FmCoverBackground({required this.url});

  final String url;

  @override
  State<_FmCoverBackground> createState() => _FmCoverBackgroundState();
}

class _FmCoverBackgroundState extends State<_FmCoverBackground> {
  Uint8List? _imageBytes;

  static final Dio _dio = Dio(
    BaseOptions(
      connectTimeout: const Duration(seconds: 10),
      receiveTimeout: const Duration(seconds: 10),
    ),
  );

  @override
  void initState() {
    super.initState();
    _loadImage();
  }

  @override
  void didUpdateWidget(covariant _FmCoverBackground oldWidget) {
    super.didUpdateWidget(oldWidget);
    // FM切歌后URL变化时重新加载封面
    if (oldWidget.url != widget.url) {
      _loadImage();
    }
  }

  Future<void> _loadImage() async {
    final url = widget.url;
    try {
      final response = await _dio.get(
        '${url.split('?').first}?param=800y400',
        options: Options(
          responseType: ResponseType.bytes,
          headers: {
            'Referer': 'https://music.163.com',
            'User-Agent':
                'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36',
          },
        ),
      );
      // 请求期间URL又变了就丢弃这次结果
      if (url != widget.url) return;
      if (response.statusCode == 200 && response.data != null) {
        if (mounted) {
          setState(() => _imageBytes = response.data as Uint8List);
        }
      }
    } catch (e) {
      debugPrint('🎵 FM封面加载失败: $url | 错误: $e');
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_imageBytes != null) {
      return Image.memory(
        _imageBytes!,
        fit: BoxFit.cover,
        gaplessPlayback: true,
      );
    }
    // 加载中/失败时透出底色（深灰），遮罩与文字不受影响
    return const SizedBox.expand();
  }
}
