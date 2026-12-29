// `metastatic-dart-parser` — the Dart AST bridge for Metastatic.
//
// The bridge reads a file path as its last argument and writes exactly one
// JSON object to stdout, matching the canonical envelope
// `Metastatic.Adapter.Bridge` decodes:
//
//     dart run bin/bridge.dart parse    <file.dart>  -> {"ok":true,"ast":{...}}
//     dart run bin/bridge.dart unparse  <ast.json>   -> {"ok":true,"source":"..."}
//     dart run bin/bridge.dart fmt      <file.dart>  -> {"ok":true,"source":"..."}
//     dart run bin/bridge.dart selftest              -> {"ok":true,"ast":{...}}
//
// Exit status is always 0 for a *reported* failure and non-zero only when the
// bridge itself could not run (bad usage, unreadable file). The Elixir side
// treats a non-zero exit as "the bridge could not run", so a parse failure
// must not use it.
//
// Stdin is never read: the Elixir side always passes a real temp-file path
// (`Metastatic.Subprocess.run/4` writes the payload there and appends it), so
// an absent path is a usage error rather than an implicit `-`.
library;

import 'dart:convert';
import 'dart:io';

import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:dart_style/dart_style.dart';

import '../lib/from_json.dart';
import '../lib/m1.dart';
import '../lib/to_json.dart';

/// A sample document the `selftest` mode parses and prints.
const String _selftestSource = '''
int add(int a, int b) {
  return a + b;
}

class Greeter {
  final String name;

  Greeter(this.name);

  String greet(int times) {
    var out = '';
    for (var i = 0; i < times; i++) {
      out = '\$out hello \$name';
    }
    return out;
  }
}

void main() {
  var x = add(1, 2);
  if (x > 0) {
    print('positive');
  } else {
    print('non-positive');
  }
}
''';

Future<void> main(List<String> args) async {
  final exitCode = await _run(args);
  exit(exitCode);
}

/// Executes one bridge invocation and returns the process exit status.
Future<int> _run(List<String> args) async {
  final parsed = _parseArgs(args);
  if (parsed == null) {
    _emit(Response.error('UsageError', _usage(), line: 0));
    return 2;
  }

  final (mode, inputArg) = parsed;

  // `selftest` takes no input. Short-circuit before reading so a caller that
  // forgets to close stdin cannot hang the bridge.
  if (mode == 'selftest') {
    _emit(_selftest());
    return 0;
  }

  final input = _readInput(inputArg);
  if (input == null) {
    _emit(
      Response.error('IOError', 'failed to read "$inputArg"', line: 0),
    );
    return 1;
  }

  final response = switch (mode) {
    'parse' => _parseSource(input),
    'unparse' => _unparseSource(input),
    'fmt' => _formatSource(input),
    _ => Response.error('UsageError', 'unknown mode "$mode"', line: 0),
  };

  _emit(response);
  return 0;
}

String _usage() =>
    'usage: bridge.dart <parse|unparse|fmt|selftest> <file path>';

/// Extracts the mode and the optional input path.
///
/// Unknown flags and extra positional arguments are rejected. `--filename` is
/// accepted for compatibility; wire spans always use physical input positions.
(String, String)? _parseArgs(List<String> args) {
  var mode = 'parse';
  var seenMode = false;
  var input = '';

  for (var i = 0; i < args.length; i++) {
    final arg = args[i];

    if (arg == '--filename') {
      if (i + 1 == args.length) return null;
      i++;
      continue;
    }
    if (arg.startsWith('--filename=')) continue;
    if (arg.startsWith('-')) return null;

    if (!seenMode &&
        input.isEmpty &&
        const ['parse', 'unparse', 'fmt', 'selftest'].contains(arg)) {
      mode = arg;
      seenMode = true;
      continue;
    }

    if (input.isNotEmpty) return null;
    input = arg;
  }

  if (input.isEmpty && mode != 'selftest') return null;
  return (mode, input);
}

/// Reads the payload from a file path.
String? _readInput(String path) {
  if (path.isEmpty) return null;
  final file = File(path);
  if (!file.existsSync()) return null;
  try {
    return file.readAsStringSync();
  } on FileSystemException {
    return null;
  }
}

/// Writes a response as a single JSON line.
///
/// A write failure cannot be reported through the protocol, so it is reported
/// on stderr and swallowed — the process still exits 0 so the caller sees the
/// empty stdout as a decode error rather than a crash.
void _emit(Response response) {
  try {
    stdout.writeln(jsonEncode(response.toJson()));
  } on Object catch (error) {
    stderr.writeln('metastatic-dart-parser: failed to write response: $error');
  }
}

/// Parses Dart source into the M1 JSON tree.
///
/// A complete compilation unit is tried first. When that fails the source is
/// retried as a bare expression, matching `Metastatic.Adapters.Dart.parse/1`'s
/// documented contract that it accepts both a file and a single expression.
///
/// The expression path wraps the input in a synthetic statement because
/// `package:analyzer` only exposes a compilation-unit entry point. The
/// wrapper's length is passed to [ToJson] as an offset bias so every span in
/// the returned tree is a *physical* input position.
Response _parseSource(String source) {
  // An empty (or whitespace-only) input has no syntax to abstract. Dart's
  // grammar allows it as an empty compilation unit, but every other
  // Metastatic bridge reports it as a parse error, so this one does too —
  // otherwise `parse("")` succeeds and the adapter disagrees with its peers.
  if (source.trim().isEmpty) {
    return Response.error('ParseError', 'empty input', line: 1);
  }

  final result = parseString(
    content: source,
    path: 'input.dart',
    throwIfDiagnostics: false,
  );

  if (result.errors.isEmpty) {
    final converter = ToJson(result.lineInfo);
    return Response.ast(converter.unit(result.unit).toJson());
  }

  final expression = _parseBareExpression(source);
  if (expression != null) return expression;

  // Report the *file* error: it describes the input the caller actually sent.
  final first = result.errors.first;
  final location = result.lineInfo.getLocation(first.offset);

  return Response.error(
    'ParseError',
    first.message,
    line: location.lineNumber,
  );
}

/// Prefix wrapped around a bare expression so the analyzer can parse it.
///
/// `var __metastatic_expression =` is a valid statement prefix, so appending
/// `;` yields a compilation unit whose single declaration initialises a
/// variable to the expression. The declaration is then discarded and only
/// the initialiser is converted, which is why the bias is exactly this
/// prefix's length.
const String _expressionPrefix = 'var __metastatic_expression =';

/// Parses [source] as a single Dart expression.
///
/// Returns `null` when the source is not exactly one expression, so the
/// caller can report the compilation-unit error instead.
Response? _parseBareExpression(String source) {
  if (source.trim().isEmpty) return null;

  final wrapped = '$_expressionPrefix $source;';

  final result = parseString(
    content: wrapped,
    path: 'input.dart',
    throwIfDiagnostics: false,
  );

  if (result.errors.isNotEmpty) return null;

  final declarations = result.unit.declarations;
  if (declarations.length != 1) return null;

  final declaration = declarations.first;
  if (declaration is! TopLevelVariableDeclaration) return null;

  final variables = declaration.variables.variables;
  if (variables.length != 1) return null;

  final initializer = variables.first.initializer;
  if (initializer == null) return null;

  // The bias is the prefix plus the single separating space, so an offset in
  // the wrapped source maps back to the same offset in the caller's input.
  final converter = ToJson(
    result.lineInfo,
    offsetBias: _expressionPrefix.length + 1,
  );

  return Response.ast(converter.expression(initializer).toJson());
}

/// Reifies an M1 JSON tree back into Dart source.
Response _unparseSource(String payload) {
  final Object? decoded;
  try {
    decoded = jsonDecode(payload);
  } on FormatException catch (error) {
    return Response.error('JSONError', 'invalid JSON: ${error.message}');
  }

  if (decoded is! Map<String, dynamic>) {
    return Response.error('JSONError', 'expected a JSON object');
  }

  // Accept either a bare M1 node or a full `parse` response envelope, so a
  // caller can pipe `parse` output straight back into `unparse`.
  final document = decoded['ast'] is Map<String, dynamic>
      ? decoded['ast'] as Map<String, dynamic>
      : decoded;

  final Node root;
  try {
    root = nodeFromJson(document);
  } on Object catch (error) {
    return Response.error('JSONError', 'invalid M1 node: $error');
  }

  // Printing is validated too: a node whose kind the printer does not know
  // and that has no `source` to fall back on is malformed input, not an
  // empty document.
  final String source;
  try {
    source = FromJson().printNode(root);
  } on FormatException catch (error) {
    return Response.error('ReifyError', error.message);
  } on Object catch (error) {
    return Response.error('ReifyError', 'failed to print M1 node: $error');
  }

  // A root that is not a compilation unit is a bare expression, which is what
  // `parse` returns for input such as `1 + 2`. Printing it yields an
  // expression rather than a file, so it is formatted through the same
  // synthetic wrapper the parse direction uses and then unwrapped again.
  if (root.kind != 'CompilationUnit') {
    return Response.source(_formatExpression(source));
  }

  return Response.source(_format(source));
}

/// Formats a bare expression by wrapping it in a synthetic statement, running
/// `dart_style`, and removing the wrapper again.
///
/// Falls back to the unformatted text when the wrapper cannot be formatted,
/// which is the same contract as [_format]: a partially-reified tree may print
/// source the formatter rejects, and the caller should see what was printed.
String _formatExpression(String source) {
  final wrapped = '$_expressionPrefix $source;';

  try {
    final formatter = DartFormatter(
      languageVersion: DartFormatter.latestLanguageVersion,
    );
    final formatted = formatter.format(wrapped);

    final prefixIndex = formatted.indexOf(_expressionPrefix);
    if (prefixIndex < 0) return source;

    var expression = formatted
        .substring(prefixIndex + _expressionPrefix.length)
        .trim();

    if (expression.endsWith(';')) {
      expression = expression.substring(0, expression.length - 1).trim();
    }

    return expression.isEmpty ? source : expression;
  } on Object {
    return source;
  }
}

/// Parses and re-prints, normalising formatting with `dart_style`.
Response _formatSource(String source) {
  final result = parseString(
    content: source,
    path: 'input.dart',
    throwIfDiagnostics: false,
  );

  if (result.errors.isNotEmpty) {
    final first = result.errors.first;
    final location = result.lineInfo.getLocation(first.offset);

    return Response.error(
      'ParseError',
      first.message,
      line: location.lineNumber,
    );
  }

  return Response.source(
    _format(source),
    meta: {'formatter': 'dart_style'},
  );
}

/// Formats [source] with `dart_style`, falling back to the unformatted text
/// when the printer produced something the formatter cannot parse.
///
/// The fallback is load-bearing: a partially-reified tree can print source
/// that is syntactically invalid, and returning the raw text lets the caller
/// see what the printer produced instead of a formatter error that hides it.
String _format(String source) {
  try {
    final formatter = DartFormatter(
      languageVersion: DartFormatter.latestLanguageVersion,
    );
    return formatter.format(source);
  } on Object {
    return source;
  }
}

/// Parses and prints a sample document, exercising both directions.
Response _selftest() {
  final parseResponse = _parseSource(_selftestSource);
  if (!parseResponse.ok) return parseResponse;

  final ast = parseResponse.ast as Map<String, dynamic>;
  final root = nodeFromJson(ast);
  final printed = _format(FromJson().printNode(root));

  // A round trip that loses the declarations is a real failure, so the
  // selftest asserts on the shape rather than just reporting success.
  final reparsed = _parseSource(printed);
  if (!reparsed.ok) {
    return Response.error(
      'SelftestError',
      'the printed source did not re-parse: '
      '${reparsed.error?.msg ?? 'unknown error'}',
    );
  }

  final reparsedAst = reparsed.ast as Map<String, dynamic>;
  final declarations = (reparsedAst['children'] as List?) ?? const [];
  final kinds = [
    for (final child in declarations) (child as Map)['kind'] as String,
  ];

  if (!kinds.contains('FunctionDeclaration')) {
    return Response.error(
      'SelftestError',
      'round trip lost the function declarations (got $kinds)',
    );
  }

  return Response.ast(ast);
}
