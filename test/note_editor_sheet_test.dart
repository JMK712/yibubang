import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yibubang/models/note.dart';
import 'package:yibubang/widgets/note_editor_sheet.dart';

void main() {
  for (final wide in [true, false]) {
    for (final editing in [false, true]) {
      testWidgets(
        '${wide ? 'wide' : 'narrow'} note ${editing ? 'editing' : 'creation'} shows one header',
        (tester) async {
          tester.view.devicePixelRatio = 1;
          tester.view.physicalSize = Size(wide ? 1000 : 390, 800);
          addTearDown(tester.view.resetPhysicalSize);
          addTearDown(tester.view.resetDevicePixelRatio);
          final note = editing
              ? QuestionNote(
                  id: 'note',
                  questionId: 'question',
                  content: 'Original note',
                  images: [],
                  timestamp: 1,
                  updatedAt: 1,
                )
              : null;
          await tester.pumpWidget(
            MaterialApp(
              home: Scaffold(
                body: Builder(
                  builder: (context) => TextButton(
                    onPressed: () =>
                        showNoteEditorSheet(context, existingNote: note),
                    child: const Text('Open editor'),
                  ),
                ),
              ),
            ),
          );

          await tester.tap(find.text('Open editor'));
          await tester.pumpAndSettle();
          expect(
            wide ? find.byType(Dialog) : find.byType(BottomSheet),
            findsOneWidget,
          );
          expect(find.text(editing ? '编辑笔记' : '写笔记'), findsOneWidget);
          expect(find.byIcon(Icons.close), findsOneWidget);
          expect(find.byType(TextField), findsOneWidget);
          expect(find.text('保存'), findsOneWidget);
          if (editing) expect(find.text('Original note'), findsOneWidget);

          await tester.tap(find.byIcon(Icons.close));
          await tester.pumpAndSettle();
          expect(find.byType(TextField), findsNothing);
        },
      );
    }
  }
}
