import 'package:flutter/material.dart';

import '../../app_language.dart';
import '../../local_store.dart';
import '../../module_subscriptions.dart';
import '../widgets/focus_ring.dart';
import '../widgets/form_text_field.dart';

class ModuleRepositoriesDialog extends StatefulWidget {
  const ModuleRepositoriesDialog({super.key, required this.store});
  final LocalStore store;
  @override
  State<ModuleRepositoriesDialog> createState() =>
      _ModuleRepositoriesDialogState();
}

class _ModuleRepositoriesDialogState extends State<ModuleRepositoriesDialog> {
  late final _subscriptions = ModuleSubscriptions(widget.store.preferences);
  late final _epoch = widget.store.profileEpoch;
  String? _error;
  bool get _allowed =>
      widget.store.profile.admin &&
      !widget.store.locked &&
      widget.store.transformed &&
      widget.store.profileEpoch == _epoch;

  Future<void> _save(
    List<ModuleSubscription> sources, {
    String? selected,
  }) async {
    if (!_allowed) return;
    try {
      await _subscriptions.save(
        sources,
        selected: selected ?? _subscriptions.selected,
      );
      if (mounted) setState(() => _error = null);
    } catch (error) {
      if (mounted) setState(() => _error = '$error');
    }
  }

  Future<void> _edit([ModuleSubscription? initial]) async {
    final value = await showDialog<ModuleSubscription>(
      context: context,
      builder: (_) => ModuleRepositoryEditor(initial: initial),
    );
    if (value == null || !_allowed) return;
    await _save([
      for (final source in _subscriptions.sources)
        if (source.url != initial?.url) source,
      value,
    ], selected: value.url);
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(tr('模块仓库')),
    scrollable: true,
    content: SizedBox(
      width: 560,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(tr('启用的原仓库用于自动更新。停用或删除仓库会保留已安装模块，修改地址后已有来源绑定仍保留原地址。')),
          for (final source in _subscriptions.sources) ...[
            ListTile(
              selected: source.url == _subscriptions.selected,
              title: Text(source.name),
              subtitle: Text(
                moduleRepositoryLabel(source.url),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
              leading: Icon(
                source.url == _subscriptions.selected
                    ? Icons.check_circle
                    : Icons.storage,
              ),
              onTap: source.enabled && _allowed
                  ? () => _save(_subscriptions.sources, selected: source.url)
                  : null,
            ),
            Wrap(
              spacing: 8,
              children: [
                FocusRing(
                  radius: 20,
                  child: TextButton(
                    onPressed: _allowed ? () => _edit(source) : null,
                    child: Text(tr('编辑')),
                  ),
                ),
                FocusRing(
                  radius: 20,
                  child: TextButton(
                    onPressed: _allowed
                        ? () => _save([
                            for (final item in _subscriptions.sources)
                              item.url == source.url
                                  ? ModuleSubscription(
                                      name: item.name,
                                      url: item.url,
                                      enabled: !item.enabled,
                                    )
                                  : item,
                          ])
                        : null,
                    child: Text(source.enabled ? tr('停用') : tr('启用')),
                  ),
                ),
                FocusRing(
                  radius: 20,
                  child: TextButton(
                    onPressed: _allowed
                        ? () => _save([
                            for (final item in _subscriptions.sources)
                              if (item.url != source.url) item,
                          ])
                        : null,
                    child: Text(tr('删除')),
                  ),
                ),
              ],
            ),
          ],
          if (_error != null)
            Text(
              _error!,
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
        ],
      ),
    ),
    actions: [
      FocusRing(
        radius: 20,
        child: TextButton(
          onPressed: _allowed ? _edit : null,
          child: Text(tr('新增仓库')),
        ),
      ),
      FocusRing(
        radius: 20,
        child: FilledButton(
          onPressed: () => Navigator.pop(context),
          child: Text(tr('完成')),
        ),
      ),
    ],
  );
}

class ModuleRepositoryEditor extends StatefulWidget {
  const ModuleRepositoryEditor({super.key, this.initial});
  final ModuleSubscription? initial;
  @override
  State<ModuleRepositoryEditor> createState() => _ModuleRepositoryEditorState();
}

class _ModuleRepositoryEditorState extends State<ModuleRepositoryEditor> {
  late final _name = TextEditingController(text: widget.initial?.name);
  late final _url = TextEditingController(text: widget.initial?.url);
  late bool _enabled = widget.initial?.enabled ?? true;
  String? _error;
  @override
  void dispose() {
    _name.dispose();
    _url.dispose();
    super.dispose();
  }

  void _submit() {
    try {
      Navigator.pop(
        context,
        ModuleSubscription.fromJson({
          'name': _name.text,
          'url': _url.text,
          'enabled': _enabled,
        }),
      );
    } on FormatException catch (error) {
      setState(() => _error = error.message);
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(widget.initial == null ? tr('新增仓库') : tr('编辑仓库')),
    scrollable: true,
    content: SizedBox(
      width: 440,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          FormTextField(
            controller: _name,
            maxLength: 128,
            decoration: InputDecoration(labelText: tr('仓库名称')),
          ),
          FormTextField(
            controller: _url,
            url: true,
            decoration: InputDecoration(labelText: tr('索引地址')),
            onSubmitted: (_) => _submit(),
          ),
          SwitchListTile(
            title: Text(tr('启用仓库')),
            value: _enabled,
            onChanged: (value) => setState(() => _enabled = value),
          ),
          if (_error != null) Text(_error!),
        ],
      ),
    ),
    actions: [
      FocusRing(
        radius: 20,
        child: TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(tr('取消')),
        ),
      ),
      FocusRing(
        radius: 20,
        child: FilledButton(onPressed: _submit, child: Text(tr('保存'))),
      ),
    ],
  );
}
