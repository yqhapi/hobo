import 'package:flutter/widgets.dart';
import 'package:prism_ui/prism_ui.dart';

import '../../data/library_search.dart';
import 'capsule.dart';

/// 「我的赞」与「收藏」共用的搜索栏与本地索引同步状态条。
///
/// 搜索实时过滤本地已缓存的全量条目（按发布人昵称/备注 + 博文正文 + 转发原博）；
/// 若还有更早记录未拉取，可点「同步全部」在后台节流续页并落盘缓存，后续秒搜。
class LibrarySearchBar extends StatelessWidget {
  const LibrarySearchBar({
    super.key,
    required this.controller,
    required this.query,
    required this.onQueryChanged,
    required this.cachedCount,
    required this.matchCount,
    required this.hasMore,
    required this.syncing,
    this.onStartSync,
    this.onStopSync,
    this.hintText = '搜索发布人或博文内容',
    this.mediaFilter,
    this.onMediaFilterChanged,
  });

  final TextEditingController controller;
  final String query;
  final ValueChanged<String> onQueryChanged;
  final int cachedCount;
  final int matchCount;
  final bool hasMore;
  final bool syncing;
  final VoidCallback? onStartSync;
  final VoidCallback? onStopSync;
  final String hintText;
  final LibraryMediaFilter? mediaFilter;
  final ValueChanged<LibraryMediaFilter>? onMediaFilterChanged;

  @override
  Widget build(BuildContext context) {
    final scheme = context.colorScheme;
    final searching = query.trim().isNotEmpty;
    final statusText = syncing
        ? (searching
              ? '已找到 $matchCount 条 · 正在同步（已缓存 $cachedCount 条）'
              : '正在同步更早记录… 已缓存 $cachedCount 条')
        : hasMore
        ? (searching
              ? '已找到 $matchCount / $cachedCount 条（还有更早记录）'
              : '已缓存 $cachedCount 条（还有更早记录）')
        : (searching
              ? '已找到 $matchCount / $cachedCount 条（已同步全部）'
              : '已缓存全部 $cachedCount 条，支持本地秒搜');

    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SearchField(
            controller: controller,
            hintText: hintText,
            onChanged: onQueryChanged,
          ),
          if (mediaFilter != null && onMediaFilterChanged != null) ...[
            const SizedBox(height: 8),
            HoboCapsule<LibraryMediaFilter>(
              value: mediaFilter!,
              onChanged: onMediaFilterChanged!,
              height: 34,
              segments: [
                for (final f in LibraryMediaFilter.values) (f, f.label),
              ],
            ),
          ],
          const SizedBox(height: 6),
          Row(
            children: [
              if (syncing) ...[
                ActivityIndicator(size: 13, color: scheme.primary),
                const SizedBox(width: 6),
              ],
              Expanded(
                child: Text(
                  statusText,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AppTextStyle.caption1.of(context).copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ),
              if (syncing && onStopSync != null)
                GestureDetector(
                  onTap: onStopSync,
                  behavior: HitTestBehavior.opaque,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 6,
                      vertical: 2,
                    ),
                    child: Text(
                      '暂停',
                      style: AppTextStyle.caption1
                          .of(context, emphasized: true)
                          .copyWith(color: scheme.primary),
                    ),
                  ),
                )
              else if (!syncing && hasMore && onStartSync != null)
                GestureDetector(
                  onTap: onStartSync,
                  behavior: HitTestBehavior.opaque,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 6,
                      vertical: 2,
                    ),
                    child: Text(
                      searching ? '同步更早' : '同步全部',
                      style: AppTextStyle.caption1
                          .of(context, emphasized: true)
                          .copyWith(color: scheme.primary),
                    ),
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }
}
