import 'package:flutter/material.dart';

import '../model.dart';
import 'motion.dart';

class Ask {
  const Ask(this.label, {this.secret = false});
  final String label;
  final bool secret;
}

Future<String?> askText(BuildContext c, {required String title, required String label, required String action, int lines = 1}) async =>
    (await askFields(c, title: title, fields: [Ask(label)], action: action, lines: lines))?.first;

/// [fill] is a button that fills one of the fields by itself.
Future<List<String>?> askFields(BuildContext c,
        {required String title,
        required List<Ask> fields,
        required String action,
        int lines = 1,
        (String, int, Future<String> Function())? fill}) =>
    showDialog<List<String>>(context: c, barrierDismissible: false, builder: (_) => Reveal(pop: true, child: _Fields(title, fields, action, lines, fill)));

class _Fields extends StatefulWidget {
  const _Fields(this.title, this.fields, this.action, this.lines, this.fill);
  final String title, action;
  final List<Ask> fields;
  final int lines;
  final (String, int, Future<String> Function())? fill;
  @override
  State<_Fields> createState() => _FieldsState();
}

class _FieldsState extends State<_Fields> {
  late final _c = [for (final _ in widget.fields) TextEditingController()];
  bool _hidden = true, _filling = false;
  String? _error;

  @override
  void dispose() {
    for (final c in _c) {
      c.dispose();
    }
    super.dispose();
  }

  void _done() => Navigator.pop(context, [for (final c in _c) c.text]);

  Future<void> _fill() async {
    setState(() {
      _filling = true;
      _error = null;
    });
    try {
      final t = await widget.fill!.$3();
      if (mounted) _c[widget.fill!.$2].text = t;
    } catch (e) {
      _error = AppModel.readable(e);
    }
    if (mounted) setState(() => _filling = false);
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
        title: Text(widget.title),
        scrollable: true,
        content: SizedBox(
          width: 420,
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            for (final (i, f) in widget.fields.indexed)
              Padding(
                padding: const EdgeInsets.only(top: 12),
                child: TextField(
                  controller: _c[i],
                  autofocus: i == 0,
                  obscureText: f.secret && _hidden,
                  enableSuggestions: !f.secret,
                  autocorrect: !f.secret,
                  minLines: widget.lines,
                  maxLines: f.secret || widget.lines == 1 ? 1 : 10,
                  textInputAction: widget.lines > 1
                      ? TextInputAction.newline
                      : i == _c.length - 1 ? TextInputAction.done : TextInputAction.next,
                  onSubmitted: widget.lines == 1 && i == _c.length - 1 ? (_) => _done() : null,
                  decoration: InputDecoration(
                    labelText: f.label,
                    border: const OutlineInputBorder(),
                    suffixIcon: f.secret
                        ? IconButton(
                            tooltip: _hidden ? 'Show' : 'Hide',
                            icon: Icon(_hidden ? Icons.visibility_outlined : Icons.visibility_off_outlined),
                            onPressed: () => setState(() => _hidden = !_hidden),
                          )
                        : null,
                  ),
                ),
              ),
            if (widget.fill != null)
              TextButton.icon(
                onPressed: _filling ? null : _fill,
                icon: _filling
                    ? const SizedBox.square(dimension: 18, child: CircularProgressIndicator(strokeWidth: 2))
                    : const Icon(Icons.my_location_rounded),
                label: Text(widget.fill!.$1),
              ),
            if (_error != null) Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
          ]),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
          FilledButton(onPressed: _done, child: Text(widget.action)),
        ],
      );
}
