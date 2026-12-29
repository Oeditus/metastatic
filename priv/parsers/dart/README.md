# Dart parser bridge

`metastatic-dart-parser` is the Dart AST bridge for Metastatic. It parses Dart
source into the language-neutral **M1** JSON tree that
`Metastatic.Adapters.Dart.ToMeta` pattern-matches on, and reifies that tree
back to `dart_style`-formatted source.

It is the Dart analogue of `priv/parsers/go/`: the bridge speaks the same
protocol, emits the same M1 shape, and is invoked the same way.

## Protocol

The Elixir side (`Metastatic.Adapter.Bridge` / `Metastatic.Subprocess`) writes
the payload to a temp file and appends its path as the **last** argument:

```
dart run bin/bridge.dart parse    <file.dart>   -> {"ok":true,"ast":{...}}
dart run bin/bridge.dart unparse  <ast.json>    -> {"ok":true,"source":"..."}
dart run bin/bridge.dart fmt      <file.dart>   -> {"ok":true,"source":"..."}
dart run bin/bridge.dart selftest [<file>]      -> {"ok":true,"ast":{...}}
```

Exactly **one** JSON object is written to stdout. Stdin is never read — an
absent path is a usage error rather than an implicit `-`.

Exit status is `0` for a *reported* failure (`{"ok":false,...}`) and non-zero
only when the bridge itself could not run (bad usage, unreadable file). The
Elixir side treats a non-zero exit as "the bridge could not run", so a parse
failure must not use it.

### Error envelope

```json
{"ok": false, "error": {"type": "ParseError", "msg": "...", "line": 3}}
```

`type` is one of `UsageError`, `IOError`, `ParseError`, `JSONError`,
`ReifyError`, `FormatError`, `SelftestError`. `line` is omitted when unknown.

## M1 wire format

A flat, tagged JSON node shared with every other Metastatic bridge:

```json
{
  "kind": "BinaryExpression",
  "span": {"line": 1, "col": 1, "end_line": 1, "end_col": 10},
  "name": "operator or identifier or declaration name",
  "value": "<literal payload, JSON scalar>",
  "value_type": "int|double|string|bool|null|symbol",
  "children": [ ...child nodes in source order... ],
  "type_node": { ... }  // optional, declared type node
}
```

Every node carries `kind` and a 1-based `span`. Optional fields are **omitted**
when absent rather than emitted as `null`, so Elixir can match on
`Map.has_key?/2`.

### Kinds

| Area | Kinds |
| --- | --- |
| Root | `CompilationUnit` |
| Declarations | `ClassDeclaration`, `MixinDeclaration`, `EnumDeclaration`, `ExtensionDeclaration`, `FunctionDeclaration`, `MethodDeclaration`, `ConstructorDeclaration`, `FieldDeclaration`, `VariableDeclaration`, `VariableDeclarationStatement`, `FormalParameter`, `EnumConstantDeclaration`, `DeclaredIdentifier`, `FunctionTypeAlias`, `TypeAlias` |
| Statements | `Block`, `ExpressionStatement`, `ReturnStatement`, `IfStatement`, `ForStatement`, `ForEachStatement`, `WhileStatement`, `DoStatement`, `SwitchStatement`, `SwitchCase`, `TryStatement`, `CatchClause`, `BreakStatement`, `ContinueStatement`, `EmptyStatement`, `YieldStatement`, `LabeledStatement`, `AssertStatement`, `FunctionDeclarationStatement` |
| Expressions | `BinaryExpression`, `PrefixExpression`, `PostfixExpression`, `AssignmentExpression`, `ConditionalExpression`, `SimpleIdentifier`, `PrefixedIdentifier`, `PropertyAccess`, `MethodInvocation`, `FunctionExpressionInvocation`, `FunctionExpression`, `ExpressionFunctionBody`, `BlockFunctionBody`, `EmptyFunctionBody`, `ArgumentList`, `NamedExpression`, `ParenthesizedExpression`, `ThrowExpression`, `RethrowExpression`, `IndexExpression`, `IsExpression`, `AsExpression`, `AwaitExpression`, `ThisExpression`, `SuperExpression`, `InstanceCreationExpression`, `CascadeExpression`, `RecordLiteral`, `SwitchExpression`, `SwitchExpressionCase`, `PatternAssignment` |
| Literals | `IntegerLiteral`, `DoubleLiteral`, `SimpleStringLiteral`, `BooleanLiteral`, `NullLiteral`, `SymbolLiteral`, `ListLiteral`, `SetOrMapLiteral`, `MapLiteralEntry`, `SpreadElement`, `StringInterpolation`, `InterpolationString`, `InterpolationExpression`, `AdjacentStrings` |
| Types | `TypeAnnotation` |
| Directives | `ImportDirective`, `ExportDirective`, `PartDirective`, `LibraryDirective` |
| Escape hatch | `Unsupported` (`source` carries the node's text verbatim) |

### Kind-specific conventions

- **`MethodInvocation`** — `name` is the method name. `children` is
  `[target?, ArgumentList]`, and `extra.has_target` says whether a target was
  present. The marker is load-bearing: child count alone cannot distinguish
  `f()` from `o.f()`.
- **`FormalParameter`** — `name` is the parameter name and `value_type` is the
  parameter kind (`required_positional`, `optional_positional`,
  `optional_named`, `required_named`). `extra.field` / `extra.super` mark
  `this.x` / `super.x` parameters, which the M1 `name` field cannot express.
- **`ConstructorDeclaration`** — `name` is the enclosing class name, and
  `extra.constructor_name` is the constructor's own name when it is named
  (`Greeter.named`).
- **`SwitchCase`** — `value: true` marks the `default` case.
- **`FieldDeclaration`** — `name` is the first field name; `children` are the
  `VariableDeclaration`s. The `final`/`const`/`static` modifiers live on the
  field, not on its variable children.
- **`VariableDeclaration`** — `type_node` is the declared type, shared from the
  enclosing `VariableDeclarationList`.
- **`Unsupported`** — `source` carries the node's original text verbatim. The
  Elixir side maps these to `:language_specific`, which is what makes
  unsupported syntax explicit rather than silently discarded.

## Layout

```
priv/parsers/dart/
├── pubspec.yaml          # analyzer ^14.0.0, dart_style ^3.0.0
├── bin/bridge.dart       # entry point: parse / unparse / fmt / selftest
└── lib/
    ├── m1.dart           # the M1 wire format (Node, Span, Response)
    ├── to_json.dart      # analyzer AST → M1
    └── from_json.dart    # M1 → Dart source (recursive printer)
```

## Unparse strategy

`unparse` is a **genuine recursive printer**, not a `source`-field passthrough:
that is what makes edits propagate. A tree the Elixir side rebuilt or mutated
prints from its structure, so a changed identifier or literal shows up in the
output. `Unsupported` nodes are the one exception — they carry their original
text verbatim because the bridge does not model them.

The printed source is then run through `dart_style`:

```dart
DartFormatter(languageVersion: DartFormatter.latestLanguageVersion).format(source)
```

Formatting errors fall back to the unformatted text. The fallback is
load-bearing: a partially-reified tree can print source that is syntactically
invalid, and returning the raw text lets the caller see what the printer
produced instead of a formatter error that hides it.

`unparse` accepts either a bare M1 node or a full `parse` response envelope, so
`parse` output can be piped straight back into `unparse`.

## API notes for analyzer 14.8.0

The bridge is written against the analyzer API as of 14.8.0, which differs from
older releases in ways that matter:

- `ClassDeclaration.namePart.toSource()` gives the class name — there is no
  `.name` getter.
- `SimpleFormalParameter` is renamed to `RegularFormalParameter`; the bridge
  matches on the base type `FormalParameter`.
- Spans come from `node.offset` / `node.end` through
  `ParseStringResult.lineInfo.getLocation(offset)`, which returns a
  `CharacterLocation` with 1-based `lineNumber` / `columnNumber`.
- `node.toSource()` works on any `AstNode`, and is the escape hatch for
  `Unsupported`.
- `NamedExpression` no longer exists; named arguments are `NamedArgument`.
- `BreakStatement.label` / `ContinueStatement.label` are `LabelReference`
  (carrying a `.name` token), not `Label`.

## Verification

```sh
cd priv/parsers/dart
dart pub get --offline          # analyzer 14.8.0 + dart_style 3.1.14 are cached
dart run bin/bridge.dart selftest
dart run bin/bridge.dart parse /tmp/sample.dart
dart run bin/bridge.dart unparse /tmp/sample_ast.json
```

`selftest` parses a sample document, prints it, and asserts the printed source
re-parses with the declarations intact — so it fails loudly on a round-trip
regression rather than just reporting success.
