import 'package:flutter/material.dart';

import '../common/question_navigation.dart';
import '../models/spaced_review_item.dart';
import '../repositories/question_search_repository.dart';
import '../repositories/spaced_review_repository.dart';
import '../services/daily_review_service.dart';

enum _MemoryFilter {
  all('全部'),
  fresh('待开始'),
  active('复习中'),
  paused('已暂停'),
  mastered('已掌握');

  const _MemoryFilter(this.label);
  final String label;
}

class WrongMemoryList extends StatefulWidget {
  const WrongMemoryList({super.key, required this.onChanged});

  final VoidCallback onChanged;

  @override
  State<WrongMemoryList> createState() => _WrongMemoryListState();
}

class _WrongMemoryListState extends State<WrongMemoryList> {
  static const _pageSize = 40;
  final _review = DailyReviewService();
  final _memory = SpacedReviewRepository();
  final _questions = QuestionSearchRepository();
  final _writing = <String>{};
  _MemoryFilter _filter = _MemoryFilter.all;
  List<String> _ids = [];
  Map<String, SpacedReviewItem> _states = {};
  List<QuestionSearchResult> _items = [];
  int _offset = 0;
  bool _loading = true;
  bool _paging = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  _MemoryFilter _status(String id) => switch (_states[id]?.state) {
    ReviewState.mastered => _MemoryFilter.mastered,
    ReviewState.suspended => _MemoryFilter.paused,
    ReviewState.learning || ReviewState.review => _MemoryFilter.active,
    _ => _MemoryFilter.fresh,
  };

  List<String> get _visibleIds => _filter == _MemoryFilter.all
      ? _ids
      : _ids.where((id) => _status(id) == _filter).toList();

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final ids = await _review.getScopedPoolQuestionIds('wrongMemory');
      final states = await _memory.getItems(ids);
      if (!mounted) return;
      _ids = ids;
      _states = states;
      await _loadPage(reset: true);
    } catch (_) {
      if (mounted) setState(() => _error = '无法加载错题记忆。');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _loadPage({bool reset = false}) async {
    if (_paging) return;
    setState(() {
      _paging = true;
      _error = null;
      if (reset) {
        _offset = 0;
        _items = [];
      }
    });
    try {
      final ids = _visibleIds.skip(_offset).take(_pageSize).toList();
      final questions = await _questions.loadQuestionsByIds(ids);
      if (!mounted) return;
      setState(() {
        _offset += ids.length;
        _items.addAll(questions);
      });
    } catch (_) {
      if (mounted) setState(() => _error = '无法加载题目，请重试。');
    } finally {
      if (mounted) setState(() => _paging = false);
    }
  }

  Future<void> _changeSchedule(String id, bool paused) async {
    if (!_writing.add(id)) return;
    setState(() {});
    try {
      await _memory.setQuestionMemoryPaused(id, paused: paused);
      final updated = await _memory.getItem(id);
      if (!mounted) return;
      widget.onChanged();
      if (updated != null) _states[id] = updated;
      await _loadPage(reset: true);
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('复习安排更新失败：$error')));
      }
    } finally {
      _writing.remove(id);
      if (mounted) setState(() {});
    }
  }

  String _memoryDetails(QuestionSearchResult question) {
    final item = _states[question.questionId];
    final status = _status(question.questionId);
    final rating = switch (item?.lastRating) {
      ReviewRating.again => '重来',
      ReviewRating.hard => '困难',
      ReviewRating.good => '良好',
      ReviewRating.easy => '简单',
      null => null,
    };
    final dates = MaterialLocalizations.of(context);
    String format(int date) =>
        dates.formatShortDate(DateTime.fromMillisecondsSinceEpoch(date));
    return [
      question.subjectName ?? question.bankName,
      status.label,
      if (item != null && item.reps > 0) '复习 ${item.reps} 次',
      if (rating != null) '上次评分 $rating',
      if (item != null && item.lastReviewAt > 0)
        '上次 ${format(item.lastReviewAt)}',
      if (status == _MemoryFilter.active && item!.dueDate > 0)
        if (item.dueDate <= DateTime.now().millisecondsSinceEpoch)
          '今日可复习'
        else
          '到期 ${format(item.dueDate)}',
    ].join(' · ');
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) return const Center(child: CircularProgressIndicator());
    final total = _visibleIds.length;
    return Column(
      children: [
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
          child: Row(
            spacing: 8,
            children: [
              for (final filter in _MemoryFilter.values)
                ChoiceChip(
                  label: Text(filter.label),
                  selected: filter == _filter,
                  onSelected: _paging || _writing.isNotEmpty
                      ? null
                      : (selected) {
                          if (!selected) return;
                          _filter = filter;
                          _loadPage(reset: true);
                        },
                ),
            ],
          ),
        ),
        Expanded(
          child: ListView.builder(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
            itemCount: _items.length + 1,
            itemBuilder: (context, index) {
              if (index == _items.length) {
                if (_paging)
                  return const Center(child: CircularProgressIndicator());
                if (_error != null) {
                  return TextButton(
                    onPressed: _items.isEmpty ? _load : _loadPage,
                    child: Text('$_error 重试'),
                  );
                }
                if (_offset < total) {
                  return TextButton(
                    onPressed: _loadPage,
                    child: Text('加载更多 · $_offset / $total'),
                  );
                }
                return _items.isEmpty
                    ? const Center(
                        child: Padding(
                          padding: EdgeInsets.all(24),
                          child: Text('当前复习范围内没有符合条件的错题。'),
                        ),
                      )
                    : const SizedBox.shrink();
              }
              final question = _items[index];
              final id = question.questionId;
              final status = _status(id);
              final paused = status == _MemoryFilter.paused;
              final title =
                  (question.publicTitle?.isNotEmpty == true
                          ? question.publicTitle!
                          : question.title)
                      .replaceAll(RegExp(r'<[^>]*>'), ' ')
                      .trim();
              return ListTile(
                title: Text(
                  title.isEmpty ? '题目 $id' : title,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
                subtitle: Text(_memoryDetails(question)),
                onTap: () => openQuestionDetailPage(context, question),
                trailing: status == _MemoryFilter.mastered
                    ? null
                    : PopupMenuButton<bool>(
                        enabled: !_paging && _writing.isEmpty,
                        tooltip: '调整复习安排',
                        onSelected: (value) => _changeSchedule(id, value),
                        itemBuilder: (_) => [
                          PopupMenuItem(
                            value: false,
                            child: Text(paused ? '恢复复习' : '安排今天复习'),
                          ),
                          if (!paused)
                            const PopupMenuItem(
                              value: true,
                              child: Text('暂停复习'),
                            ),
                        ],
                      ),
              );
            },
          ),
        ),
      ],
    );
  }
}
