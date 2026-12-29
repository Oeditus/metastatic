// M1 wire format: the flat, tagged JSON node shared by every Metastatic
// bridge.
//
// The shape is deliberately a flat tagged record rather than a mirror of
// `package:analyzer`'s AST:
//
//   * every node carries a `kind` discriminant, so the Elixir side never has
//     to know Dart's type names;
//   * every node carries a `span` (1-based line/column), so MetaAST nodes can
//     be given source positions;
//   * optional fields are omitted from the JSON rather than emitted as null,
//     which keeps payloads small and lets Elixir match on `Map.has_key?/2`.
//
// This is the same shape `priv/parsers/go/ast.go` documents, so both
// adapters are readable with the same mental model.
library;

/// A source position, 1-based on both axes, end-exclusive in columns.
///
/// `LineInfo.getLocation` reports 1-based lines and 1-based columns, so no
/// normalisation is needed.
class Span {
  /// The 1-based line of the first character.
  final int line;

  /// The 1-based column of the first character.
  final int col;

  /// The 1-based line just past the last character.
  final int endLine;

  /// The 1-based column just past the last character.
  final int endCol;

  const Span(this.line, this.col, this.endLine, this.endCol);

  /// The span used for synthesised nodes that have no source text to point at.
  static const Span unknown = Span(0, 0, 0, 0);

  Map<String, dynamic> toJson() => {
    'line': line,
    'col': col,
    'end_line': endLine,
    'end_col': endCol,
  };
}

/// One M1 node.
///
/// `kind` is the discriminant the Elixir adapter matches on. Every other
/// field is kind-specific and optional; absent fields are omitted from the
/// JSON so "absent" stays distinguishable from "empty".
class Node {
  /// The Dart AST node kind, e.g. `BinaryExpression`, `FunctionDeclaration`.
  final String kind;

  /// The source position, or [Span.unknown].
  final Span span;

  /// The operator, identifier, declaration name or property name, depending
  /// on [kind].
  final String? name;

  /// The literal payload (a JSON scalar) for literal nodes.
  final Object? value;

  /// The literal subtype: `int`, `double`, `string`, `bool`, `null`, or the
  /// parameter kind (`required_positional`, `optional_positional`, `named`).
  final String? valueType;

  /// The sub-nodes, in source order.
  final List<Node> children;

  /// The declared type of a parameter, field, variable or function result.
  final Node? typeNode;

  /// The original text of a construct the bridge does not model
  /// (`kind == "Unsupported"`).
  final String? source;

  /// Kind-specific scalars that do not deserve a top-level field (e.g. the
  /// `has_target` marker of a `MethodInvocation`, the `default` marker of a
  /// switch case).
  final Map<String, Object?> extra;

  const Node(
    this.kind, {
    this.span = Span.unknown,
    this.name,
    this.value,
    this.valueType,
    this.children = const [],
    this.typeNode,
    this.source,
    this.extra = const {},
  });

  /// Builds a node of [kind] with no children.
  factory Node.of(String kind, {Span span = Span.unknown}) =>
      Node(kind, span: span);

  /// Builds a node of [kind] carrying [children].
  factory Node.withChildren(
    String kind, {
    Span span = Span.unknown,
    List<Node> children = const [],
  }) => Node(kind, span: span, children: children);

  /// Builds an opaque node carrying source text verbatim.
  factory Node.unsupported(Span span, String source) =>
      Node('Unsupported', span: span, source: source);

  /// Returns a copy with [children] replaced.
  Node withChildren(List<Node> children) => Node(
    kind,
    span: span,
    name: name,
    value: value,
    valueType: valueType,
    children: children,
    typeNode: typeNode,
    source: source,
    extra: extra,
  );

  /// Returns a copy with [typeNode] set.
  Node withTypeNode(Node? typeNode) => Node(
    kind,
    span: span,
    name: name,
    value: value,
    valueType: valueType,
    children: children,
    typeNode: typeNode,
    source: source,
    extra: extra,
  );

  /// Returns a copy with [name] set.
  Node withName(String? name) => Node(
    kind,
    span: span,
    name: name,
    value: value,
    valueType: valueType,
    children: children,
    typeNode: typeNode,
    source: source,
    extra: extra,
  );

  /// Serialises the node, omitting absent optional fields.
  Map<String, dynamic> toJson() {
    final json = <String, dynamic>{'kind': kind, 'span': span.toJson()};

    if (name != null) json['name'] = name;
    if (value != null) json['value'] = value;
    if (valueType != null) json['value_type'] = valueType;
    if (children.isNotEmpty) {
      json['children'] = [for (final child in children) child.toJson()];
    }
    if (typeNode != null) json['type_node'] = typeNode!.toJson();
    if (source != null) json['source'] = source;
    if (extra.isNotEmpty) json['extra'] = extra;

    return json;
  }
}

/// The single JSON object the bridge writes to stdout.
///
/// A *reported* failure (bad syntax, bad JSON) is `{"ok": false, ...}` on exit
/// status 0, because the Elixir side treats a non-zero exit as "the bridge
/// could not run". Only usage errors and unreadable input exit non-zero.
class Response {
  final bool ok;
  final Object? ast;
  final String? source;
  final Map<String, Object?>? meta;
  final ResponseError? error;

  const Response._({
    required this.ok,
    this.ast,
    this.source,
    this.meta,
    this.error,
  });

  /// Reports a successful parse.
  factory Response.ast(Object ast) => Response._(ok: true, ast: ast);

  /// Reports a successful print, with optional metadata.
  factory Response.source(String source, {Map<String, Object?>? meta}) =>
      Response._(ok: true, source: source, meta: meta);

  /// Reports a failure the caller can act on.
  factory Response.error(String type, String msg, {int line = 0}) =>
      Response._(
        ok: false,
        error: ResponseError(type: type, msg: msg, line: line),
      );

  Map<String, dynamic> toJson() {
    final json = <String, dynamic>{'ok': ok};
    if (ast != null) json['ast'] = ast;
    if (source != null) json['source'] = source;
    if (meta != null) json['meta'] = meta;
    if (error != null) json['error'] = error!.toJson();
    return json;
  }
}

/// The structured error payload.
class ResponseError {
  final String type;
  final String msg;
  final int line;

  const ResponseError({required this.type, required this.msg, this.line = 0});

  Map<String, dynamic> toJson() => {
    'type': type,
    'msg': msg,
    if (line > 0) 'line': line,
  };
}
