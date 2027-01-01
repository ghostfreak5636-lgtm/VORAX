import 'dart:convert';

import '../lib/mission_step.dart';
import 'harness.dart';
import '../lib/prompts.dart';

// The owner ran a five-step mission, the screen said 5 of 5 completed, and the laptop was empty
// because every step's only visible line was "none". These rules decide from evidence, so a step
// cannot be called done when nothing was written.
Future<void> run(Harness h) async {
  const reply = '''
Assigned task: write the threat model
Files inspected: none
Files modified: intel/auto-short/ULTORN.md
Actions performed: wrote the document
Tests executed: none
Test results: none
Errors encountered: none
Remaining work: none

```computer
{"type":"write_file","path":"intel/auto-short/ULTORN.md","content":"# Threat model"}
```
''';

  h.group('Mission step: reading the laptop actions out of a reply');
  final acts = MissionStep.computerActions(reply);
  h.t('one action is found', acts.length == 1, '${acts.length}');
  h.t('its type survives', acts.first['type'] == 'write_file', '${acts.first}');
  h.t('the block is removed from the readable text', !MissionStep.stripBlocks(reply).contains('```computer'));
  h.t('the rest of the report survives', MissionStep.stripBlocks(reply).contains('Files modified'));
  h.t('a broken block is not an action',
      MissionStep.computerActions('```computer\n{not json}\n```').isEmpty);
  h.t('two blocks are both found',
      MissionStep.computerActions('```computer\n{"type":"screenshot"}\n```\n```computer\n{"type":"list_files"}\n```').length == 2);

  h.group('Mission step: which tasks must leave a file');
  h.t('a task naming a markdown file wants one', MissionStep.wantsFile('Write intel/auto-short/ULTORN.md covering risks'));
  h.t('a task naming a lua file wants one', MissionStep.wantsFile('Create src/server/Main.server.lua'));
  h.t('the file is extracted', MissionStep.targetFile('Write intel/auto-short/ULTORN.md') == 'intel/auto-short/ULTORN.md',
      MissionStep.targetFile('Write intel/auto-short/ULTORN.md'));
  h.t('a plain analysis task wants none', !MissionStep.wantsFile('Decide which encryption to use and explain why'));

  h.group('Mission step: the verdict needs evidence');
  final wrote = MissionStep.verdict(
    prompt: 'Write intel/auto-short/ULTORN.md',
    report: reply,
    actions: acts,
    results: [
      {'ok': true}
    ],
  );
  h.t('a successful write is a completed step', wrote.ok, wrote.line);
  h.t('it names the file', wrote.line.contains('ULTORN.md'), wrote.line);
  h.t('the laptop trace is kept', wrote.trace.contains('write_file: done'), wrote.trace);

  final failedWrite = MissionStep.verdict(
    prompt: 'Write intel/auto-short/ULTORN.md',
    report: reply,
    actions: acts,
    results: [
      {'error': 'the laptop helper said 500'}
    ],
  );
  h.t('a failed write is not completed', !failedWrite.ok);
  h.t('the reason is the laptop answer', failedWrite.line.contains('500'), failedWrite.line);

  final claimedOnly = MissionStep.verdict(
    prompt: 'Write intel/auto-short/ULTORN.md',
    report: reply,
    actions: const [],
    results: const [],
  );
  h.t('claiming an edit without an action is not completed', !claimedOnly.ok, claimedOnly.line);
  h.t('and the reason says nothing was written', claimedOnly.line.contains('nothing was written'), claimedOnly.line);

  const honest = 'Files modified: none\nTests executed: none\nTest results: none';
  final wanted = MissionStep.verdict(
    prompt: 'Write intel/auto-short/ULTORN.md',
    report: honest,
    actions: const [],
    results: const [],
  );
  h.t('a file task with no file is not completed', !wanted.ok, wanted.line);
  h.t('the missing file is named', wanted.line.contains('ULTORN.md'), wanted.line);

  final noLaptop = MissionStep.verdict(
    prompt: 'Write intel/auto-short/ULTORN.md',
    report: reply,
    actions: const [],
    results: const [],
    hasLaptop: false,
  );
  h.t('with no laptop the reason says so', noLaptop.line.contains('no laptop'), noLaptop.line);

  final analysis = MissionStep.verdict(
    prompt: 'Decide which encryption to use and explain why',
    report: honest,
    actions: const [],
    results: const [],
  );
  h.t('a thinking step can finish on its report', analysis.ok, analysis.line);
  h.t('and it is labelled report only', analysis.line.contains('report only'), analysis.line);

  final screenshot = MissionStep.verdict(
    prompt: 'Take a screenshot of the game',
    report: honest,
    actions: const [
      {'type': 'screenshot'}
    ],
    results: const [
      {'image_png_b64': 'x'}
    ],
  );
  h.t('an action that ran without writing still counts', screenshot.ok, screenshot.line);
  h.t('and it says what ran', screenshot.line.contains('screenshot'), screenshot.line);

  h.group('Mission step: what was written');
  final two = MissionStep.writtenFiles(
    [
      {
        'type': 'write_files',
        'files': [
          {'path': 'a.md'},
          {'path': 'b.md'},
        ]
      },
      {'type': 'write_file', 'path': 'c.md'},
      {'type': 'write_file', 'path': 'd.md'},
    ],
    [
      {'ok': true},
      {'ok': true},
      {'error': 'denied'},
    ],
  );
  h.t('only successful writes are listed', two.length == 3, '$two');
  h.t('the denied one is left out', !two.contains('d.md'), '$two');
  h.t('the line shows three and hides the rest',
      MissionStep.verdict(
        prompt: 'Write x.md',
        report: honest,
        actions: [
          {
            'type': 'write_files',
            'files': [
              {'path': 'a.md'},
              {'path': 'b.md'},
              {'path': 'c.md'},
              {'path': 'd.md'},
            ]
          }
        ],
        results: [
          {'ok': true}
        ],
      ).line.contains('and 1 more'),
      MissionStep.verdict(
        prompt: 'Write x.md',
        report: honest,
        actions: [
          {
            'type': 'write_files',
            'files': [
              {'path': 'a.md'},
              {'path': 'b.md'},
              {'path': 'c.md'},
              {'path': 'd.md'},
            ]
          }
        ],
        results: [
          {'ok': true}
        ],
      ).line);

  h.t('a claim of edits is recognised', MissionStep.verdict(
        prompt: 'Write x.md',
        report: 'Files modified: lib/a.dart, lib/b.dart',
        actions: const [],
        results: const [],
      ).ok == false);
  h.group('Mission step: reading a file is not writing it');
  const readThenWrite =
      'Read all four intel briefs (ULTORN.md, VODYANITSA.md, MARINER.md, CLIPBOT.md) and complete the full spec document';
  h.t('a path after "read" is not a deliverable', MissionStep.targetFile(readThenWrite) == '',
      MissionStep.targetFile(readThenWrite));
  h.t('but a document is still owed', MissionStep.wantsDocument(readThenWrite));
  h.t(
      'the owed file is named by the title',
      MissionStep.fallbackPath(readThenWrite, 'Complete full spec document') == 'specs/complete-full-spec-document.md',
      MissionStep.fallbackPath(readThenWrite, 'Complete full spec document'));
  h.t('a path after "write" is a deliverable',
      MissionStep.targetFile('Write intel/auto-short/ULTORN.md covering risks') == 'intel/auto-short/ULTORN.md',
      MissionStep.targetFile('Write intel/auto-short/ULTORN.md covering risks'));
  h.t('a path after "create" is a deliverable',
      MissionStep.targetFile('Create src/server/Main.server.lua for the game') == 'src/server/Main.server.lua',
      MissionStep.targetFile('Create src/server/Main.server.lua for the game'));
  h.t('a path after "save" is a deliverable', MissionStep.targetFile('Save the result as out/result.json') == 'out/result.json',
      MissionStep.targetFile('Save the result as out/result.json'));
  h.t('a named write target wins over the title',
      MissionStep.fallbackPath('Write docs/spec.md now', 'Whatever') == 'docs/spec.md',
      MissionStep.fallbackPath('Write docs/spec.md now', 'Whatever'));
  h.t('a title with punctuation makes a clean name',
      MissionStep.fallbackPath('Write a summary', 'Fix: the "release" build!') == 'specs/fix-the-release-build.md',
      MissionStep.fallbackPath('Write a summary', 'Fix: the "release" build!'));
  h.t('an empty title still gets a name', MissionStep.fallbackPath('Write a summary', '') == 'specs/mission-report.md',
      MissionStep.fallbackPath('Write a summary', ''));
  h.t('a task that only reads owes no file', !MissionStep.wantsDocument('Read the briefs and report what you found'));

  h.group('Mission step: the verdict when a document is owed');
  final owed = MissionStep.verdict(
    prompt: readThenWrite,
    report: honest,
    actions: const [],
    results: const [],
  );
  h.t('it is not completed', !owed.ok, owed.line);
  h.t('it names a file to write', owed.needsFile.isNotEmpty, owed.needsFile);
  h.t('the reason says nothing was written', owed.line.contains('nothing was written'), owed.line);
  final noLaptopOwed = MissionStep.verdict(
    prompt: readThenWrite,
    report: honest,
    actions: const [],
    results: const [],
    hasLaptop: false,
  );
  h.t('with no laptop it says so', noLaptopOwed.line.contains('no laptop'), noLaptopOwed.line);
  h.t('and asks for no file it cannot write', noLaptopOwed.needsFile.isEmpty, noLaptopOwed.needsFile);

  h.group('Mission step: the document to file');
  const withDeliverable = 'Assigned task: complete the spec\n'
      'Files modified: none\n'
      'Tests executed: none\n'
      'Test results: none\n'
      '\n'
      'Deliverable:\n'
      '# Shorts uploader spec\n'
      'The uploader queues one video at a time.\n';
  final filed = MissionStep.documentFrom(withDeliverable);
  h.t('a Deliverable section is used', filed.startsWith('# Shorts uploader spec'), filed);
  h.t('the headings are left out', !filed.contains('Assigned task'), filed);
  h.t('without a section the whole reply is the document',
      MissionStep.documentFrom('Just this text').trim() == 'Just this text');
  h.t('computer blocks never end up in the document',
      !MissionStep.documentFrom('Text\n```computer\n{"type":"screenshot"}\n```').contains('```'));


  h.group('Mission step: the path the helper actually saved');
  h.t('the absolute saved path is used',
      MissionStep.savedPath({'ok': true, 'saved': r'C:\Users\me\VisionWork\specs\a.md'}, 'specs/a.md') ==
          r'C:\Users\me\VisionWork\specs\a.md',
      MissionStep.savedPath({'ok': true, 'saved': r'C:\Users\me\VisionWork\specs\a.md'}, 'specs/a.md'));
  h.t('an opened folder is used', MissionStep.savedPath({'ok': true, 'opened': '/home/me/VisionWork'}, '') == '/home/me/VisionWork',
      MissionStep.savedPath({'ok': true, 'opened': '/home/me/VisionWork'}, ''));
  h.t('a folder answer is used', MissionStep.savedPath({'folder': r'C:\VisionWork'}, 'x.md') == r'C:\VisionWork',
      MissionStep.savedPath({'folder': r'C:\VisionWork'}, 'x.md'));
  h.t('without an answer the requested path stands', MissionStep.savedPath({'ok': true}, 'specs/a.md') == 'specs/a.md');
  h.t('an empty saved value falls back', MissionStep.savedPath({'saved': '  '}, 'specs/a.md') == 'specs/a.md');
  h.t('a non text answer falls back', MissionStep.savedPath({'saved': 12}, 'specs/a.md') == 'specs/a.md');
  final real = MissionStep.verdict(
    prompt: 'Write specs/a.md',
    report: honest,
    actions: [
      {'type': 'write_file', 'path': 'specs/a.md'}
    ],
    results: [
      {'ok': true, 'saved': r'C:\Users\me\VisionWork\specs\a.md'}
    ],
  );
  h.t('the step line shows where the file really is', real.line.contains(r'C:\Users\me\VisionWork'), real.line);


  h.group('Mission step: a write needs proof from the disk');
  h.t('a file with a size is proven', MissionStep.writeProven({'exists': true, 'size': 12}, 12));
  h.t('a missing file is not proven', !MissionStep.writeProven({'exists': false}, 12));
  h.t('no size is not proven', !MissionStep.writeProven({'ok': true, 'saved': r'C:\x.md'}, 12));
  h.t('an empty file for real content is not proven', !MissionStep.writeProven({'exists': true, 'size': 0}, 40));
  h.t('an empty write may be zero bytes', MissionStep.writeProven({'exists': true, 'size': 0}, 0));
  h.t('the proof line has the path, the size and the hash',
      MissionStep.proofLine(r'C:\Users\me\VisionWork\a.md', {'size': 812, 'sha256': 'abcdef1234567890ffff'})
          .contains(r'C:\Users\me\VisionWork\a.md (812 bytes, sha256 abcdef123456'),
      MissionStep.proofLine(r'C:\Users\me\VisionWork\a.md', {'size': 812, 'sha256': 'abcdef1234567890ffff'}));
  h.t('a size without a hash still reads', MissionStep.proofLine('a.md', {'size': 3}) == 'a.md (3 bytes)',
      MissionStep.proofLine('a.md', {'size': 3}));
  h.t('no measurements means just the path', MissionStep.proofLine('a.md', const {}) == 'a.md');
  final lied = MissionStep.verdict(
    prompt: 'Write specs/a.md',
    report: honest,
    actions: [
      {'type': 'write_file', 'path': 'specs/a.md', 'content': 'hello'}
    ],
    results: [
      {'ok': true, 'exists': false}
    ],
  );
  h.t('a write the laptop cannot prove fails the step', !lied.ok, lied.line);
  h.t('and the reason says it is not on the disk', lied.line.contains('not on the disk'), lied.line);
  final honestWrite = MissionStep.verdict(
    prompt: 'Write specs/a.md',
    report: honest,
    actions: [
      {'type': 'write_file', 'path': 'specs/a.md', 'content': 'hello'}
    ],
    results: [
      {'ok': true, 'exists': true, 'size': 5, 'sha256': 'aaaabbbbccccdddd', 'saved': r'C:\W\specs\a.md'}
    ],
  );
  h.t('a proven write completes the step', honestWrite.ok, honestWrite.line);


  h.group('Mission step: cutting a full path back to VisionWork');
  h.t('a windows path loses the prefix',
      MissionStep.relativeToWork(r'C:\Users\me\VisionWork\specs\a.md') == 'specs/a.md',
      MissionStep.relativeToWork(r'C:\Users\me\VisionWork\specs\a.md'));
  h.t('a forward slash path works too',
      MissionStep.relativeToWork('VisionWork/specs/a.md') == 'specs/a.md',
      MissionStep.relativeToWork('VisionWork/specs/a.md'));
  h.t('an already relative path is untouched', MissionStep.relativeToWork('specs/a.md') == 'specs/a.md');
  h.t('a bare name is untouched', MissionStep.relativeToWork('a.md') == 'a.md');


  h.group('Mission step: looking is not doing');
  final shot = <Map<String, dynamic>>[
    {'type': 'screenshot'}
  ];
  final shotDone = <Map<String, dynamic>>[
    {'ok': true}
  ];
  final looking = MissionStep.verdict(
    prompt: 'Integrate intel briefs into complete spec. Read the four briefs and write specs/complete.md',
    report: honest,
    actions: shot,
    results: shotDone,
  );
  h.t('a screenshot cannot finish a step that must write', !looking.ok, looking.line);
  h.t('and it says the laptop was only looked at', looking.line.contains('only looked at'), looking.line);
  final reading = MissionStep.verdict(
    prompt: 'Read all four intel briefs and verify they meet the criteria',
    report: honest,
    actions: shot,
    results: shotDone,
  );
  h.t('a screenshot cannot finish a reading step either', !reading.ok, reading.line);
  final wantedLook = MissionStep.verdict(
    prompt: 'Open the game and take a screenshot to show what is on the screen',
    report: honest,
    actions: shot,
    results: shotDone,
  );
  h.t('a step that asks to look accepts a screenshot', wantedLook.ok, wantedLook.line);
  final mixed = MissionStep.verdict(
    prompt: 'Write specs/a.md',
    report: honest,
    actions: [
      {'type': 'screenshot'},
      {'type': 'write_file', 'path': 'specs/a.md', 'content': 'x'},
    ],
    results: [
      {'ok': true},
      {'ok': true, 'exists': true, 'size': 1, 'sha256': 'aa'},
    ],
  );
  h.t('a screenshot plus a real write still completes', mixed.ok, mixed.line);
  h.t('a read is an observation', MissionStep.isObservation({'type': 'read_file'}));
  h.t('a listing is an observation', MissionStep.isObservation({'type': 'list_files'}));
  h.t('a write is not an observation', !MissionStep.isObservation({'type': 'write_file'}));
  h.t('an action step is not an observation', !MissionStep.isObservation({'type': 'run_code'}));


  h.group('Mission step: a report is not a deliverable');
  h.t('a report is kept outside specs',
      MissionStep.reportPath('Integrate intel briefs into complete spec') ==
          '_reports/integrate-intel-briefs-into-complete-spec-report.md',
      MissionStep.reportPath('Integrate intel briefs into complete spec'));
  h.t('an empty title still gets a name', MissionStep.reportPath('') == '_reports/step-report.md');
  final unfinished = '''
Assigned task:
Read all four intel briefs and write the spec
Files modified:
none
Remaining work:
Write complete integrated spec combining all five documents into specs/shorter-uploader.md
''';
  h.t('the worker own words are quoted', MissionStep.remainingWork(unfinished).startsWith('Write complete integrated spec'),
      MissionStep.remainingWork(unfinished));
  h.t('"none" means nothing remains', MissionStep.remainingWork('Remaining work:\nnone') == '');
  h.t('a missing heading is empty', MissionStep.remainingWork('nothing here') == '');
  h.t('a very long line is cut', MissionStep.remainingWork('Remaining work: ${'x' * 400}').length <= 161);

  h.t('a json action round trip keeps its content',
      jsonEncode(MissionStep.computerActions('```computer\n{"type":"write_file","path":"a.md","content":"hi"}\n```').first)
          .contains('"content":"hi"'));

  h.group('Prompts: the block a weak worker can copy');
  final pointed = missionComputerNoteFor('specs/shorter-uploader.md');
  h.t('the ready block names the real file', pointed.contains('"path":"specs/shorter-uploader.md"'));
  h.t('the block is a computer block', pointed.contains('```computer') && pointed.contains('"type":"write_file"'));
  h.t('the note says a sentence is not a tool call', pointed.contains('A sentence about a tool is not a tool call'));
  h.t('the generic note still warns about screenshots', missionComputerNote.contains('screenshot'));
  h.t('the block is asked for first, not last', pointed.contains('start your reply with exactly this block'));

  h.group('Blocks: a document inside JSON is still an instruction');
  const clean = '```computer\n{"type":"write_file","path":"specs/a.md","content":"one line"}\n```';
  h.t('a tidy block is read', MissionStep.computerActions(clean).length == 1);
  // What a model actually sends when the content is a document: real line breaks in the string.
  const realBreaks = '```computer\n{"type":"write_file","path":"specs/shorter-uploader.md","content":"# Spec\n\n## Scope\n- item one\n- item two"}\n```';
  final fixed = MissionStep.computerActions(realBreaks);
  h.t('a block with real line breaks is read', fixed.length == 1, '${fixed.length}');
  h.t('the path survives', fixed.isNotEmpty && fixed.first['path'] == 'specs/shorter-uploader.md', '${fixed.isNotEmpty ? fixed.first['path'] : ''}');
  h.t('the whole document survives', fixed.isNotEmpty && '${fixed.first['content']}'.contains('- item two'), '${fixed.isNotEmpty ? fixed.first['content'] : ''}');
  h.t('nothing is reported unreadable', MissionStep.unreadableBlocks(realBreaks) == 0, '${MissionStep.unreadableBlocks(realBreaks)}');
  // A block with an unescaped quote in the text: no JSON parser will take this one.
  const quoted = '```computer\n{"type":"write_file","path":"specs/b.md","content":"he said "stop" and left"}\n```';
  final q = MissionStep.computerActions(quoted);
  h.t('a block with an unescaped quote still yields the file', q.length == 1 && '${q.first['content']}'.contains('stop'), q.isEmpty ? 'none' : '${q.first['content']}');
  h.t('rubbish is still not an action', MissionStep.computerActions('```computer\nnot json at all\n```').isEmpty);
  h.t('a reply with no block has nothing to read', MissionStep.computerActions('just words').isEmpty);

  h.group('Evidence: a report the laptop can actually accept');
  final long = 'x' * 40000;
  final kept = MissionStep.documentFrom(long);
  h.t('a huge report is cut before it is sent', kept.length < 12500, '${kept.length}');
  h.t('the cut is admitted in the file', kept.contains('cut at'));
  h.t('a short report is left alone', MissionStep.documentFrom('# Spec\n- one') == '# Spec\n- one');
}
