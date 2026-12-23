import 'package:flutter/material.dart';
import 'package:transfer_core/transfer_core.dart';

import '../model.dart';
import 'activity_page.dart';
import 'motion.dart';
import 'shell.dart';

/// Shows text, passwords and the like at once, with the button to copy them.
Future<void> showArrived(BuildContext context, AppModel m, Activity a) => showModalBottomSheet<void>(
      context: context,
      useRootNavigator: true,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (c) {
        final all = [for (final (r, _) in a.arrived) r];
        final now = all.where((r) => r.kind.isInline).toList(), files = all.length - now.length;
        final folder = all.any((r) => r.kind == ItemKind.folder);
        return ConstrainedBox(
          constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(c).height * .8),
          child: SafeArea(
            child: ListView(shrinkWrap: true, padding: const EdgeInsets.fromLTRB(20, 0, 12, 20), children: [
              Semantics(
                header: true,
                child: Text('${a.peer} sent ${now.length == 1 && files == 0 ? describeReceived(now.first) : '${all.length} items'}',
                    style: Theme.of(c).textTheme.titleLarge),
              ),
              for (final (i, r) in now.take(10).indexed) Reveal(index: i + 3, child: ReceivedView(m, r)),
              if (now.length > 10 || files > 0)
                Padding(
                  padding: const EdgeInsets.only(top: 12),
                  child: Align(
                    alignment: AlignmentDirectional.centerStart,
                    child: TextButton(
                      onPressed: () {
                        Navigator.pop(c);
                        Shell.of(context)?.go(2);
                      },
                      child: Text(files == 0
                          ? 'See all'
                          : files == 1
                          ? 'See the ${folder ? 'folder' : 'file'} too'
                          : 'See the $files ${folder ? 'files and folders' : 'files'} too'),
                    ),
                  ),
                ),
            ]),
          ),
        );
      },
    );
