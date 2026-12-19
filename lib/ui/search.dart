import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../app/notebook.dart';
import '../app/capture_session_controller.dart';
import '../app/inference_runtime.dart';
import '../app/record_search.dart';
import '../platform/local_models.dart';
import 'common.dart';
import '../domain/search_page.dart' as paging;
import 'detail.dart';
import 'voice_query.dart';
import '../platform/capture_controller.dart';
import 'result_playback.dart';

typedef _SearchViewport = ({int count, double offset});

class SearchPage extends StatefulWidget {
  const SearchPage({
    super.key,
    required this.book,
    this.models,
    this.captureSession,
    this.microphone,
    this.voice = false,
  });
  final Notebook book;
  final LocalModels? models;
  final CaptureSessionController? captureSession;
  final bool voice;
  final MicrophoneInput? microphone;
  @override
  State<SearchPage> createState() => _SearchPageState();
}

class _SearchPageState extends State<SearchPage> with WidgetsBindingObserver {
  final text = TextEditingController();
  final inputFocus = FocusNode();
  bool autofocusInput = true;
  bool inputCanFocus = true;
  final scroll = ScrollController();
  DateTimeRange? range;
  String dateChoice = 'all';
  paging.SearchQuery? confirmed, resultQuery;
  List<paging.SearchHitSummary> hits = [];
  paging.SearchCursor? next;
  paging.SearchCancellation? cancellation;
  _SearchViewport? pendingSourceRefresh;
  bool busy = false, semantic = false, reviewVoice = false;
  int semanticHits = 0;
  bool resultUsedSemantic = false;
  bool resultsOutdated = false, errorMore = false, errorAtEnd = false;
  int? knownTotal;
  String? error, fallback, changeNotice, inputError;
  int generation = 0, voiceEpoch = 0;
  int resultEpoch = 0;
  bool noticeAnnounced = false;

  paging.SearchQuery query(
    String value, {
    paging.SearchMatchMode mode = paging.SearchMatchMode.standard,
  }) => paging.SearchQuery(
    matchMode: mode,
    text: value.trim(),
    from: range?.start,
    to: range?.end,
  );
  bool matchesDraft(paging.SearchQuery value) {
    bool sameDay(DateTime? a, DateTime? b) =>
        a?.year == b?.year && a?.month == b?.month && a?.day == b?.day;
    return value.text == text.text.trim() &&
        sameDay(value.from, range?.start) &&
        sameDay(value.to, range?.end);
  }

  bool get busySameQuery =>
      busy &&
      confirmed?.matchMode == paging.SearchMatchMode.standard &&
      matchesDraft(confirmed!);
  bool get stale =>
      resultQuery != null && (resultsOutdated || !matchesDraft(resultQuery!));
  List<paging.SearchMatchMode> get availableScopes {
    final current = resultQuery?.matchMode;
    if (current == null || busy || stale || reviewVoice || error != null) {
      return const [];
    }
    return [
      if (semanticHits > 0) paging.SearchMatchMode.keyword,
      if (current != paging.SearchMatchMode.standard)
        paging.SearchMatchMode.standard
      else if (semantic && resultUsedSemantic)
        paging.SearchMatchMode.related,
    ];
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    widget.book.contentChanges.addListener(sourceChanged);
    scroll.addListener(scrolled);
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      var ready = false;
      try {
        ready =
            await (widget.captureSession?.runtime.ready(
                  InferenceCapability.semantic,
                ) ??
                widget.models?.ready(InferenceCapability.semantic) ??
                Future.value(false));
      } catch (_) {
        /* Keyword lookup does not require a model. */
      }
      if (!mounted) return;
      setState(() => semantic = ready);
      if (widget.voice) voice();
    });
  }

  @override
  void dispose() {
    voiceEpoch++;
    WidgetsBinding.instance.removeObserver(this);
    widget.book.contentChanges.removeListener(sourceChanged);
    scroll.dispose();
    cancellation?.cancel();
    text.dispose();
    inputFocus.dispose();
    generation++;
    super.dispose();
  }

  void invalidate() {
    cancellation?.cancel();
    cancellation = null;
    generation++;
    next = null;
    busy = false;
    error = null;
    inputError = null;
    errorMore = false;
    errorAtEnd = false;
    changeNotice = null;
    noticeAnnounced = false;
    resultsOutdated = resultQuery != null;
    pendingSourceRefresh = null;
  }

  void clearResults() {
    resultEpoch++;
    hits = [];
    resultQuery = null;
    fallback = null;
    knownTotal = null;
    semanticHits = 0;
    resultUsedSemantic = false;
    resultsOutdated = false;
  }

  void edited() {
    voiceEpoch++;
    setState(() {
      invalidate();
      if (text.text.trim().isEmpty) {
        clearResults();
        confirmed = null;
        reviewVoice = false;
      }
    });
  }

  void sourceChanged() {
    if (!mounted) return;
    final previous = confirmed;
    final canRefresh =
        previous != null && !reviewVoice && matchesDraft(previous);
    final hadQuery = previous != null;
    // Remember only presentation coordinates. Record text from the previous
    // source generation must disappear even when the next inference is slow.
    final viewport =
        pendingSourceRefresh ??
        (resultQuery != null && resultQuery!.identity == previous?.identity
            ? (
                count: hits.length,
                offset: scroll.hasClients ? scroll.offset : 0.0,
              )
            : (count: 0, offset: 0.0));
    setState(() {
      invalidate();
      clearResults();
      if (!canRefresh && hadQuery) changeNotice = '记录已变化，提交查找后更新结果。';
    });
    if (canRefresh) {
      run(previous, sourceRefresh: viewport);
    } else if (hadQuery) {
      announceChange();
    }
  }

  Future<void> submitSearch() async {
    if (text.text.trim().isEmpty) return;
    late paging.SearchQuery requested;
    try {
      requested = query(text.text);
    } on NotebookException catch (e) {
      setState(
        () => inputError = text.text.trim().length > 10000
            ? '查找文字过长，请缩短后重试。'
            : userError(e),
      );
      return;
    }
    if (busy && confirmed?.identity == requested.identity) return;
    FocusScope.of(context).unfocus();
    await run(requested, toTop: true);
  }

  Future<void> changeScope(paging.SearchMatchMode mode) async {
    if (!availableScopes.contains(mode)) return;
    FocusScope.of(context).unfocus();
    await run(query(resultQuery!.text, mode: mode), toTop: true);
  }

  void scrolled() {
    if (scroll.hasClients &&
        scroll.position.extentAfter < 400 &&
        next != null &&
        !busy &&
        !stale &&
        error == null &&
        confirmed != null) {
      run(confirmed!, more: true);
    }
  }

  Future<void> retry() async {
    final requested = confirmed;
    if (requested == null) return;
    final viewport = pendingSourceRefresh;
    await run(
      requested,
      more: errorMore,
      toTop: !errorAtEnd && viewport == null,
      sourceRefresh: viewport,
    );
  }

  Future<void> run(
    paging.SearchQuery requested, {
    bool more = false,
    bool toTop = false,
    _SearchViewport? sourceRefresh,
  }) async {
    if (more && (busy || next == null || stale)) return;
    final previousCount = hits.length;
    final cursor = more ? next : null;
    final version = ++generation;
    if (!more) {
      cancellation?.cancel();
      cancellation = paging.SearchCancellation();
    }
    final token = cancellation;
    final embedder = semantic
        ? (widget.captureSession?.runtime ?? widget.models)
        : null;
    setState(() {
      if (!more) resultEpoch++;
      confirmed = requested;
      reviewVoice = false;
      busy = true;
      error = null;
      errorMore = false;
      errorAtEnd = false;
      changeNotice = null;
      noticeAnnounced = false;
      pendingSourceRefresh = sourceRefresh;
      if (!more) {
        next = null;
        resultsOutdated = resultQuery != null;
      }
    });
    var restarted = false;
    try {
      var found = await widget.book.searchPage(
        requested,
        after: cursor,
        embedder: embedder,
        cancellation: token,
      );
      if (!mounted || version != generation) return;
      restarted = found.reset;
      if (restarted) {
        setState(() {
          resultsOutdated = resultQuery != null;
          next = null;
        });
        found = await widget.book.searchPage(
          requested,
          embedder: embedder,
          cancellation: token,
        );
        if (!mounted || version != generation) return;
        if (found.reset) throw const NotebookException('记录正在变化，请再查找一次。');
      }
      var collected = [...found.entries];
      final wanted = sourceRefresh?.count ?? (restarted ? previousCount : 0);
      while (collected.length < wanted && found.next != null) {
        final following = await widget.book.searchPage(
          requested,
          after: found.next,
          embedder: embedder,
          cancellation: token,
        );
        if (!mounted || version != generation) return;
        if (following.reset) {
          if (restarted) throw const NotebookException('记录正在变化，请再查找一次。');
          restarted = true;
          setState(() {
            resultsOutdated = resultQuery != null;
            next = null;
          });
          found = await widget.book.searchPage(
            requested,
            embedder: embedder,
            cancellation: token,
          );
          if (!mounted || version != generation) return;
          if (found.reset) throw const NotebookException('记录正在变化，请再查找一次。');
          collected = [...found.entries];
        } else {
          found = following;
          collected.addAll(found.entries);
        }
      }
      setState(() {
        final append = more && !restarted;
        hits = append ? [...hits, ...collected] : collected;
        // Approximate indexing describes retrieval, not the matches on screen.
        semanticHits =
            (append ? semanticHits : 0) +
            collected
                .where((hit) => hit.kind == paging.MatchKind.semantic)
                .length;
        resultQuery = requested;
        resultsOutdated = false;
        next = found.next;
        knownTotal = found.knownTotal;
        resultUsedSemantic = found.semanticUsed;
        fallback = found.fallbackReason;
        busy = false;
        if (sourceRefresh != null) {
          changeNotice = '记录已变化，已重新查找。';
        } else if (restarted) {
          changeNotice = '查找已刷新，已重新载入结果。';
        }
      });
      announceChange();
      final offset = toTop ? 0.0 : sourceRefresh?.offset;
      if (offset != null) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted || generation != version) return;
          pendingSourceRefresh = null;
          if (scroll.hasClients) {
            scroll.jumpTo(offset.clamp(0.0, scroll.position.maxScrollExtent));
          }
        });
      }
    } catch (e) {
      if (!mounted || generation != version) return;
      setState(() {
        error = userError(e);
        errorMore = more && !restarted;
        errorAtEnd = more;
        busy = false;
        if (restarted) {
          next = null;
          resultsOutdated = resultQuery != null;
        }
      });
    }
  }

  void announceChange() {
    if (!mounted ||
        changeNotice == null ||
        noticeAnnounced ||
        !(ModalRoute.of(context)?.isCurrent ?? true)) {
      return;
    }
    noticeAnnounced = true;
    notice(context, changeNotice!);
  }

  bool isCurrentResult(int epoch) => mounted && epoch == resultEpoch;

  Future<void> openHit(String id, int epoch) async {
    if (!isCurrentResult(epoch)) return;
    final position = scroll.hasClients ? scroll.offset : 0.0;
    final identity = confirmed?.identity;
    // Route focus restoration must not scroll the search field back on screen.
    setState(() {
      autofocusInput = false;
      inputCanFocus = false;
    });
    inputFocus.canRequestFocus = false;
    try {
      await openDetail(context, widget.book, id, models: widget.models);
    } finally {
      if (mounted) {
        setState(() => inputCanFocus = true);
        announceChange();
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && confirmed?.identity == identity && scroll.hasClients) {
            scroll.jumpTo(position.clamp(0.0, scroll.position.maxScrollExtent));
          }
        });
      }
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) voiceEpoch++;
  }

  Future<void> voice() async {
    final epoch = ++voiceEpoch;
    if (widget.book.captureActive) {
      notice(context, '请先处理当前录音，再说出查找线索。');
      return;
    }
    var ready = false;
    try {
      ready =
          await (widget.captureSession?.runtime.ready(
                InferenceCapability.speech,
              ) ??
              widget.models?.ready(InferenceCapability.speech) ??
              Future.value(false));
    } catch (_) {
      /* Keep the text path available. */
    }
    if (!mounted ||
        epoch != voiceEpoch ||
        !(ModalRoute.of(context)?.isCurrent ?? false) ||
        (WidgetsBinding.instance.lifecycleState != null &&
            WidgetsBinding.instance.lifecycleState !=
                AppLifecycleState.resumed)) {
      return;
    }
    if (!ready) {
      notice(context, '语音模型未就绪，可直接输入文字查找，或在设置下载模型。');
      return;
    }
    // Clear this field's focus history before the sheet can restore it.
    inputFocus.unfocus();
    final result = await openVoiceQuery(
      context,
      widget.book,
      widget.models,
      captureSession: widget.captureSession,
      microphone: widget.microphone,
    );
    if (!mounted ||
        epoch != voiceEpoch ||
        !(ModalRoute.of(context)?.isCurrent ?? false) ||
        result is! String) {
      return;
    }
    setState(() {
      invalidate();
      text.text = result;
      reviewVoice = true;
      clearResults();
      confirmed = null;
    });
  }

  void applyDates(String choice, DateTimeRange? value) {
    final previous = confirmed;
    setState(() {
      invalidate();
      dateChoice = choice;
      range = value;
    });
    if (previous != null && !reviewVoice) {
      // Keep a deliberate text-only selection across date refinements.
      final mode = previous.matchMode == paging.SearchMatchMode.keyword
          ? paging.SearchMatchMode.keyword
          : paging.SearchMatchMode.standard;
      run(query(previous.text, mode: mode), toTop: true);
    }
  }

  void chooseDates(String choice) {
    final now = widget.book.clock();
    final today = DateTime(now.year, now.month, now.day);
    if (choice == 'custom') {
      dates();
      return;
    }
    applyDates(
      choice,
      choice == 'all'
          ? null
          : DateTimeRange(
              start: choice == 'today'
                  ? today
                  : DateTime(now.year, now.month, now.day - 6),
              end: today,
            ),
    );
  }

  Future<void> dates() async {
    final selected = await showDateRangePicker(
      context: context,
      firstDate: DateTime(2000),
      lastDate: DateTime(2100),
      initialDateRange: range,
      helpText: '按记录创建日期筛选',
    );
    if (selected != null && mounted) applyDates('custom', selected);
  }

  String dateText(DateTime? from, DateTime? to) {
    String day(DateTime d) => '${d.year}/${d.month}/${d.day}';
    if (from == null) return '全部日期';
    return '${day(from)} 至 ${day(to!)}';
  }

  String get countText {
    final complete = next == null && knownTotal != null;
    final count = complete ? '找到 $knownTotal 条记录' : '已显示 ${hits.length} 条记录';
    if (resultQuery?.matchMode == paging.SearchMatchMode.keyword) {
      return '只看原词 · $count';
    }
    if (semanticHits == 0 ||
        resultQuery?.matchMode == paging.SearchMatchMode.related) {
      return count;
    }
    if (complete && semanticHits == hits.length) {
      return '近似匹配 $semanticHits 条，请核对原文';
    }
    return '$count，含 $semanticHits 条近似匹配';
  }

  Widget scopeButton(paging.SearchMatchMode mode) {
    final title = Text(switch (mode) {
      paging.SearchMatchMode.keyword => '只看原词',
      paging.SearchMatchMode.standard => '恢复默认查找',
      paging.SearchMatchMode.related => '查找相近手记',
    });
    return hits.isEmpty
        ? OutlinedButton(onPressed: () => changeScope(mode), child: title)
        : TextButton(onPressed: () => changeScope(mode), child: title);
  }

  Widget? scopeActions() {
    final modes = availableScopes;
    final clearDate = hits.isEmpty && range != null;
    if (modes.isEmpty) {
      return clearDate
          ? OutlinedButton(
              onPressed: () => applyDates('all', null),
              child: const Text('清除日期条件'),
            )
          : null;
    }
    return Wrap(
      alignment: hits.isEmpty ? WrapAlignment.center : WrapAlignment.start,
      spacing: 8,
      runSpacing: hits.isEmpty ? 8 : 0,
      children: [
        for (final mode in modes) scopeButton(mode),
        if (clearDate)
          TextButton(
            onPressed: () => applyDates('all', null),
            child: const Text('清除日期条件'),
          ),
      ],
    );
  }

  Widget failure() => SliverPadding(
    padding: const EdgeInsets.fromLTRB(20, 8, 20, 8),
    sliver: SliverToBoxAdapter(
      child: PaperSurface(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              errorAtEnd ? '后续记录未能加载' : '暂时无法查找',
              style: Theme.of(context).textTheme.titleMedium,
            ),
            const SizedBox(height: 8),
            Text(error!),
            const SizedBox(height: 8),
            OutlinedButton(onPressed: retry, child: const Text('重试查找')),
          ],
        ),
      ),
    ),
  );

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('找一下')),
    backgroundColor: Theme.of(context).scaffoldBackgroundColor,
    body: SafeArea(
      top: false,
      child: ReadingWidth(
        child: CustomScrollView(
          key: const Key('search-scroll'),
          controller: scroll,
          keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
          slivers: [
            SliverPadding(
              padding: const EdgeInsets.fromLTRB(20, 12, 20, 8),
              sliver: SliverToBoxAdapter(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    TextField(
                      key: const Key('search-input'),
                      controller: text,
                      focusNode: inputFocus,
                      canRequestFocus: inputCanFocus,
                      autofocus: autofocusInput && !widget.voice,
                      keyboardType: TextInputType.text,
                      textInputAction: TextInputAction.search,
                      minLines: 1,
                      // Let the page scroll as one unit. A fixed line count can
                      // silently hide the end of the recognized question.
                      maxLines: reviewVoice ? null : 1,
                      inputFormatters: reviewVoice
                          ? [FilteringTextInputFormatter.singleLineFormatter]
                          : null,
                      maxLength: 500,
                      decoration: InputDecoration(
                        hintText: semantic ? '输入关键词或描述' : '输入记得的关键词',
                        hintMaxLines: 2,
                        errorText: inputError,
                        counterText: '',
                        prefixIcon: reviewVoice
                            ? null
                            : const Icon(Icons.search_rounded),
                        suffixIcon: text.text.isEmpty
                            ? null
                            : IconButton(
                                tooltip: '清空查找内容',
                                onPressed: () {
                                  text.clear();
                                  edited();
                                },
                                icon: const Icon(Icons.close_rounded, size: 20),
                              ),
                      ),
                      onChanged: (_) => edited(),
                      onSubmitted: (_) => submitSearch(),
                    ),
                    if (reviewVoice) ...[
                      const SizedBox(height: 8),
                      Semantics(
                        liveRegion: true,
                        child: Text(
                          '识别文字可以修改，核对名称和数字后点“查找”。',
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                      ),
                    ],
                    const SizedBox(height: 12),
                    LayoutBuilder(
                      builder: (context, constraints) {
                        final voiceButton = OutlinedButton.icon(
                          onPressed: voice,
                          icon: const Icon(Icons.mic_none_rounded),
                          label: Text(reviewVoice ? '重说' : '语音查找'),
                        );
                        final searchButton = FilledButton(
                          key: const Key('search-submit'),
                          onPressed: text.text.trim().isEmpty || busySameQuery
                              ? null
                              : submitSearch,
                          child: Text(busySameQuery ? '查找中' : '查找'),
                        );
                        if (MediaQuery.textScalerOf(context).scale(16) > 22) {
                          return Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              voiceButton,
                              const SizedBox(height: 10),
                              searchButton,
                            ],
                          );
                        }
                        return Row(
                          children: [
                            Expanded(flex: 3, child: voiceButton),
                            const SizedBox(width: 12),
                            Expanded(flex: 2, child: searchButton),
                          ],
                        );
                      },
                    ),
                    if (reviewVoice)
                      Align(
                        alignment: AlignmentDirectional.centerStart,
                        child: TextButton(
                          onPressed: () {
                            text.clear();
                            edited();
                          },
                          child: const Text('取消语音查询'),
                        ),
                      ),
                    const SizedBox(height: 12),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        for (final choice in const [
                          ('all', '全部'),
                          ('today', '今天'),
                          ('week', '最近七天'),
                          ('custom', '自定义'),
                        ])
                          ChoiceChip(
                            key: Key('search-date-${choice.$1}'),
                            label: Text(choice.$2),
                            selected: dateChoice == choice.$1,
                            showCheckmark: false,
                            onSelected: (_) => chooseDates(choice.$1),
                          ),
                      ],
                    ),
                    if (range != null)
                      Padding(
                        padding: const EdgeInsets.only(top: 8),
                        child: Text(
                          '按创建日期：${dateText(range?.start, range?.end)}',
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                      ),
                  ],
                ),
              ),
            ),
            if (busy)
              const SliverToBoxAdapter(
                child: LinearProgressIndicator(minHeight: 2),
              ),
            if (error != null && !errorAtEnd) failure(),
            if (changeNotice != null)
              SliverPadding(
                padding: const EdgeInsets.fromLTRB(20, 8, 20, 8),
                sliver: SliverToBoxAdapter(
                  child: Text(
                    changeNotice!,
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                ),
              ),
            if (resultQuery != null)
              SliverPadding(
                padding: const EdgeInsets.fromLTRB(20, 12, 20, 8),
                sliver: SliverToBoxAdapter(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        '“${resultQuery!.text}” · ${dateText(resultQuery!.from, resultQuery!.to)}',
                        key: const Key('search-result-context'),
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                      const SizedBox(height: 4),
                      Semantics(
                        liveRegion: true,
                        child: Text(
                          stale ? '尚未更新 · 上次已显示 ${hits.length} 条记录' : countText,
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                      ),
                      if (hits.isNotEmpty)
                        scopeActions() ?? const SizedBox.shrink(),
                      if (resultQuery!.matchMode ==
                              paging.SearchMatchMode.related &&
                          hits.isNotEmpty)
                        Text(
                          '相近手记，供参考',
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                      if (stale && !busy && error == null)
                        Text(
                          '输入或条件已修改，点“查找”更新结果。',
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                      if (fallback != null)
                        Padding(
                          padding: const EdgeInsets.only(top: 8),
                          child: Text(
                            fallback!,
                            style: Theme.of(context).textTheme.bodySmall,
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            if (hits.isNotEmpty)
              SliverPadding(
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
                sliver: SliverList.builder(
                  itemCount: hits.length,
                  itemBuilder: (context, i) {
                    final entry = hits[i];
                    final epoch = resultEpoch;
                    return SearchSummaryRow(
                      key: ValueKey('${entry.id}:$epoch'),
                      book: widget.book,
                      entry: entry,
                      keyword: entry.kind == paging.MatchKind.keyword
                          ? RecordSearch.normalize(resultQuery!.text)
                          : '',
                      isCurrent: () => isCurrentResult(epoch),
                      onTap: () => openHit(entry.id, epoch),
                      onParent: entry.parentId == null
                          ? null
                          : () => openHit(entry.parentId!, epoch),
                    );
                  },
                ),
              )
            else if (!busy &&
                error == null &&
                !reviewVoice &&
                (resultQuery != null || changeNotice == null))
              SliverFillRemaining(
                hasScrollBody: false,
                child: resultQuery != null && !stale
                    ? EmptyState(
                        icon: Icons.search_off_rounded,
                        title: switch (resultQuery!.matchMode) {
                          paging.SearchMatchMode.keyword => '没有找到包含原词的记录',
                          paging.SearchMatchMode.related => '没有找到相近手记',
                          paging.SearchMatchMode.standard => '没有找到相关记录',
                        },
                        detail:
                            resultQuery!.matchMode ==
                                paging.SearchMatchMode.keyword
                            ? '正在匹配整段输入。试试缩短关键词，或恢复默认查找。'
                            : range == null
                            ? '换个关键词，再试一次。'
                            : '试试其他关键词，或放宽日期范围。',
                        action: scopeActions(),
                      )
                    : EmptyState(
                        icon: Icons.search_rounded,
                        title: resultQuery != null
                            ? '上次查找没有结果，尚未更新'
                            : '找回之前的想法',
                        detail: '输入关键词后，点击“查找”或使用键盘查找。',
                      ),
              ),
            if (error != null && errorAtEnd) failure(),
            if (next != null && !busy && !stale && error == null)
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.all(20),
                  child: OutlinedButton(
                    onPressed: () => run(confirmed!, more: true),
                    child: const Text('继续加载'),
                  ),
                ),
              ),
            const SliverToBoxAdapter(child: SizedBox(height: 24)),
          ],
        ),
      ),
    ),
  );
}

/// Keep the source spelling and let the actual font and width decide when
/// context before a literal hit would push it beyond the ellipsis.
class _ResultText extends StatelessWidget {
  const _ResultText(this.source, this.match, this.style, this.lines);

  final String source;
  final CharacterRange? match;
  final TextStyle style;
  final int lines;

  @override
  Widget build(BuildContext context) {
    final match = this.match;
    if (match == null) {
      return Text(
        source,
        style: style,
        maxLines: lines,
        overflow: TextOverflow.ellipsis,
      );
    }

    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final contrast = MediaQuery.highContrastOf(context);
    final highlight = TextStyle(
      fontWeight: FontWeight.w700,
      color: contrast ? colors.onPrimary : colors.onSurface,
      backgroundColor: contrast
          ? colors.primary
          : Color.alphaBlend(
              colors.primary.withValues(
                alpha: theme.brightness == Brightness.dark ? .24 : .14,
              ),
              theme.scaffoldBackgroundColor,
            ),
    );
    final sourceStyle = MediaQuery.boldTextOf(context)
        ? style.copyWith(fontWeight: FontWeight.bold)
        : style;
    TextSpan span(String prefix) => TextSpan(
      style: sourceStyle,
      children: [
        TextSpan(text: prefix),
        TextSpan(text: match.current, style: highlight),
        TextSpan(text: match.stringAfter),
      ],
    );
    Widget label(TextSpan value) =>
        Text.rich(value, maxLines: lines, overflow: TextOverflow.ellipsis);

    final before = match.stringBefore;
    final full = span(before);
    if (before.isEmpty) return label(full);
    return LayoutBuilder(
      builder: (context, bounds) {
        final painter = TextPainter(
          textDirection: Directionality.of(context),
          textScaler: MediaQuery.textScalerOf(context),
          locale: Localizations.maybeLocaleOf(context),
          maxLines: lines,
          ellipsis: '…',
        );
        bool visible(TextSpan candidate, int start) {
          painter.text = candidate;
          painter.layout(maxWidth: bounds.maxWidth);
          if (!painter.didExceedMaxLines) return true;
          final end = start + match.current.length;
          final last = TextSelection(
            baseOffset: end - match.currentCharacters.last.length,
            extentOffset: end,
          );
          return painter.getBoxesForSelection(last).isNotEmpty;
        }

        try {
          if (visible(full, before.length)) return label(full);
          final line = before.substring(before.lastIndexOf('\n') + 1);
          final prefix = '…${line.characters.takeLast(6)}';
          final trimmed = span(prefix);
          return label(visible(trimmed, prefix.length) ? trimmed : span('…'));
        } finally {
          painter.dispose();
        }
      },
    );
  }
}

/// A display-only projection. Opening a result reads its current full source.
class SearchSummaryRow extends StatelessWidget {
  const SearchSummaryRow({
    super.key,
    required this.book,
    required this.entry,
    this.keyword = '',
    required this.isCurrent,
    required this.onTap,
    this.onParent,
  });
  final Notebook book;
  final paging.SearchHitSummary entry;
  final String keyword;
  final bool Function() isCurrent;
  final VoidCallback onTap;
  final VoidCallback? onParent;

  CharacterRange? _match(String source) {
    if (keyword.isEmpty) return null;
    final text = source.trim();
    final folded = RecordSearch.normalize(text);
    final offset = folded.indexOf(keyword);
    // Width, whitespace and case folding currently preserve UTF-16 offsets.
    if (offset < 0 || folded.length != text.length) return null;
    return CharacterRange.at(text, offset, offset + keyword.length);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    var preview = entry.snippet.trim();
    if (preview.startsWith('${entry.title}\n')) {
      preview = preview.substring(entry.title.length).trimLeft();
    }
    // Keep the original heading when a long first line also matches in the excerpt.
    final showPreview = preview.isNotEmpty && preview != entry.title.trim();
    final previewMatch = showPreview ? _match(preview) : null;
    final local = entry.createdAt.toUtc().add(
      Duration(minutes: entry.offsetMinutes),
    );
    final time =
        '${local.year}年${local.month}月${local.day}日 ${local.hour.toString().padLeft(2, '0')}:${local.minute.toString().padLeft(2, '0')}';
    return Material(
      color: theme.scaffoldBackgroundColor,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(4, 20, 4, 16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _ResultText(
                entry.title,
                previewMatch == null ? _match(entry.title) : null,
                theme.textTheme.titleMedium!.copyWith(fontSize: 18),
                2,
              ),
              if (showPreview) ...[
                const SizedBox(height: 8),
                _ResultText(
                  preview,
                  previewMatch,
                  theme.textTheme.bodyMedium!,
                  3,
                ),
              ],
              const SizedBox(height: 12),
              Wrap(
                spacing: 12,
                runSpacing: 8,
                children: [
                  Text(time, style: theme.textTheme.bodySmall),
                  Text(
                    entry.hasAudio
                        ? '音频 ${durationText(entry.durationMs)}'
                        : '文字',
                    style: theme.textTheme.bodySmall,
                  ),
                  if (entry.kind == paging.MatchKind.semantic)
                    Text('近似匹配', style: theme.textTheme.bodySmall),
                  if (entry.parentId != null)
                    Text('追加内容', style: theme.textTheme.bodySmall),
                ],
              ),
              const SizedBox(height: 12),
              if (entry.parentId != null)
                entry.parentTitle == null
                    ? Text('所属原记录已不可用', style: theme.textTheme.bodySmall)
                    : TextButton(
                        onPressed: onParent,
                        child: Text(
                          '所属：${entry.parentTitle}',
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          textAlign: TextAlign.start,
                        ),
                      ),
              if (entry.hasAudio)
                ResultPlaybackButton(
                  book: book,
                  id: entry.id,
                  isCurrent: isCurrent,
                ),
              const Divider(height: 1),
            ],
          ),
        ),
      ),
    );
  }
}
