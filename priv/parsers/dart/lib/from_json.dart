// M1 [Node] tree → Dart source.
//
// This is a genuine recursive printer, not a `source`-field passthrough: that
// is what makes edits propagate. A tree the Elixir side rebuilt (or mutated)
// prints from its structure, so a changed identifier or literal shows up in
// the output. `Unsupported` nodes are the one exception — they carry their
// original text verbatim because the bridge does not model them.
//
// The output is unformatted; `bin/bridge.dart` runs it through `dart_style`
// and falls back to the raw text when formatting fails.
library;

import 'm1.dart';

/// The M1 node kinds this printer knows how to emit.
///
/// Kept in sync with the `switch` in [FromJson._emit]. A kind outside this set
/// is only printable when the node carries its original `source` text.
const Set<String> _knownKinds = {
  'CompilationUnit',
  'FunctionDeclaration',
  'MethodDeclaration',
  'ConstructorDeclaration',
  'FieldDeclaration',
  'ClassDeclaration',
  'MixinDeclaration',
  'EnumDeclaration',
  'ExtensionDeclaration',
  'VariableDeclarationStatement',
  'VariableDeclaration',
  'FormalParameter',
  'Block',
  'ExpressionStatement',
  'ReturnStatement',
  'IfStatement',
  'ForStatement',
  'ForEachStatement',
  'WhileStatement',
  'DoStatement',
  'SwitchStatement',
  'SwitchCase',
  'TryStatement',
  'CatchClause',
  'BinaryExpression',
  'PrefixExpression',
  'PostfixExpression',
  'AssignmentExpression',
  'ConditionalExpression',
  'SimpleIdentifier',
  'PrefixedIdentifier',
  'PropertyAccess',
  'MethodInvocation',
  'FunctionExpressionInvocation',
  'FunctionExpression',
  'ExpressionFunctionBody',
  'BlockFunctionBody',
  'EmptyFunctionBody',
  'IntegerLiteral',
  'DoubleLiteral',
  'SimpleStringLiteral',
  'BooleanLiteral',
  'NullLiteral',
  'ListLiteral',
  'SetOrMapLiteral',
  'MapLiteralEntry',
  'ArgumentList',
  'NamedExpression',
  'StringInterpolation',
  'InterpolationString',
  'InterpolationExpression',
  'AdjacentStrings',
  'ThrowExpression',
  'RethrowExpression',
  'ParenthesizedExpression',
  'InstanceCreationExpression',
  'CascadeExpression',
  'ThisExpression',
  'SuperExpression',
  'IndexExpression',
  'IsExpression',
  'AsExpression',
  'AwaitExpression',
  'SpreadElement',
  'DeclaredIdentifier',
  'ConstructorName',
  'TypeAnnotation',
  'ImportDirective',
  'ExportDirective',
  'PartDirective',
  'LibraryDirective',
  'BreakStatement',
  'ContinueStatement',
  'EmptyStatement',
  'YieldStatement',
  'LabeledStatement',
  'AssertStatement',
  'FunctionDeclarationStatement',
  'RecordLiteral',
  'SwitchExpression',
  'SwitchExpressionCase',
  'EnumConstantDeclaration',
  'FunctionTypeAlias',
  'TypeAlias',
  'PatternAssignment',
  'Unsupported',
};

/// Prints an M1 document back to Dart source.
class FromJson {
  /// The buffer accumulating the printed source.
  final StringBuffer _out = StringBuffer();

  /// The current indentation depth.
  int _depth = 0;

  /// Prints [node] and returns the source.
  ///
  /// Rejects a tree containing a node whose `kind` the printer does not know
  /// and that carries no `source` to fall back on: such a node prints as the
  /// empty string, so an unknown kind would silently vanish from the output
  /// instead of being reported as malformed input.
  String printNode(Node node) {
    _validate(node);
    _emit(node);
    return _out.toString();
  }

  /// Throws [FormatException] when [node] or a descendant is unprintable.
  void _validate(Node node) {
    if (!_knownKinds.contains(node.kind) &&
        node.kind != 'Unsupported' &&
        (node.source == null || node.source!.isEmpty)) {
      throw FormatException(
        'M1 node kind "${node.kind}" is not printable and has no source',
      );
    }
    for (final child in node.children) {
      _validate(child);
    }
    final typeNode = node.typeNode;
    if (typeNode != null) _validate(typeNode);
  }

  // ----- Emission helpers -----

  void _write(String text) => _out.write(text);

  void _newline() {
    _out.write('\n');
    _out.write('  ' * _depth);
  }

  /// Emits a node, choosing the printer by kind.
  void _emit(Node node) {
    switch (node.kind) {
      case 'CompilationUnit':
        _emitCompilationUnit(node);
      case 'FunctionDeclaration':
        _emitFunctionDeclaration(node);
      case 'MethodDeclaration':
        _emitMethodDeclaration(node);
      case 'ConstructorDeclaration':
        _emitConstructorDeclaration(node);
      case 'FieldDeclaration':
        _emitFieldDeclaration(node);
      case 'ClassDeclaration':
        _emitClassDeclaration(node);
      case 'MixinDeclaration':
        _emitMixinDeclaration(node);
      case 'EnumDeclaration':
        _emitEnumDeclaration(node);
      case 'ExtensionDeclaration':
        _emitExtensionDeclaration(node);
      case 'VariableDeclarationStatement':
        _emitVariableDeclarationStatement(node);
      case 'VariableDeclaration':
        _emitVariableDeclaration(node);
      case 'FormalParameter':
        _emitFormalParameter(node);
      case 'Block':
        _emitBlock(node);
      case 'ExpressionStatement':
        _emitExpressionStatement(node);
      case 'ReturnStatement':
        _emitReturnStatement(node);
      case 'IfStatement':
        _emitIfStatement(node);
      case 'ForStatement':
        _emitForStatement(node);
      case 'ForEachStatement':
        _emitForEachStatement(node);
      case 'WhileStatement':
        _emitWhileStatement(node);
      case 'DoStatement':
        _emitDoStatement(node);
      case 'SwitchStatement':
        _emitSwitchStatement(node);
      case 'SwitchCase':
        _emitSwitchCase(node);
      case 'TryStatement':
        _emitTryStatement(node);
      case 'CatchClause':
        _emitCatchClause(node);
      case 'BinaryExpression':
        _emitBinaryExpression(node);
      case 'PrefixExpression':
        _emitPrefixExpression(node);
      case 'PostfixExpression':
        _emitPostfixExpression(node);
      case 'AssignmentExpression':
        _emitAssignmentExpression(node);
      case 'ConditionalExpression':
        _emitConditionalExpression(node);
      case 'SimpleIdentifier':
        _write(node.name ?? '');
      case 'PrefixedIdentifier':
        _emitPrefixedIdentifier(node);
      case 'PropertyAccess':
        _emitPropertyAccess(node);
      case 'MethodInvocation':
        _emitMethodInvocation(node);
      case 'FunctionExpressionInvocation':
        _emitFunctionExpressionInvocation(node);
      case 'FunctionExpression':
        _emitFunctionExpression(node);
      case 'ExpressionFunctionBody':
        _emitExpressionFunctionBody(node);
      case 'BlockFunctionBody':
        _emitBlockFunctionBody(node);
      case 'EmptyFunctionBody':
        _write(';');
      case 'IntegerLiteral':
        _emitIntegerLiteral(node);
      case 'DoubleLiteral':
        _emitDoubleLiteral(node);
      case 'SimpleStringLiteral':
        _write(_quoteString(node.value as String? ?? ''));
      case 'BooleanLiteral':
        _write(node.value == true ? 'true' : 'false');
      case 'NullLiteral':
        _write('null');
      case 'ListLiteral':
        _emitListLiteral(node);
      case 'SetOrMapLiteral':
        _emitSetOrMapLiteral(node);
      case 'MapLiteralEntry':
        _emitMapLiteralEntry(node);
      case 'ArgumentList':
        _emitArgumentList(node);
      case 'NamedExpression':
        _emitNamedExpression(node);
      case 'StringInterpolation':
        _emitStringInterpolation(node);
      case 'InterpolationString':
        _write(_escapeStringBody(node.value as String? ?? ''));
      case 'InterpolationExpression':
        _emitInterpolationExpression(node);
      case 'AdjacentStrings':
        _emitAdjacentStrings(node);
      case 'ThrowExpression':
        _write('throw ');
        _emitChild(node, 0);
      case 'RethrowExpression':
        _write('rethrow');
      case 'ParenthesizedExpression':
        _write('(');
        _emitChild(node, 0);
        _write(')');
      case 'InstanceCreationExpression':
        _emitInstanceCreationExpression(node);
      case 'CascadeExpression':
        _emitCascadeExpression(node);
      case 'ThisExpression':
        _write('this');
      case 'SuperExpression':
        _write('super');
      case 'IndexExpression':
        _emitIndexExpression(node);
      case 'IsExpression':
        _emitIsExpression(node);
      case 'AsExpression':
        _emitAsExpression(node);
      case 'AwaitExpression':
        _write('await ');
        _emitChild(node, 0);
      case 'SpreadElement':
        _write(node.extra['null_aware'] == true ? '...?' : '...');
        _emitChild(node, 0);
      case 'DeclaredIdentifier':
        _emitDeclaredIdentifier(node);
      case 'ConstructorName':
        _write(node.name ?? '');
      case 'TypeAnnotation':
        _write(node.name ?? node.source ?? 'dynamic');
      case 'ImportDirective':
        _write("import '${node.name ?? ''}';");
      case 'ExportDirective':
        _write("export '${node.name ?? ''}';");
      case 'PartDirective':
        _write("part '${node.name ?? ''}';");
      case 'LibraryDirective':
        _write('library;');
      case 'BreakStatement':
        _write('break${_label(node)};');
      case 'ContinueStatement':
        _write('continue${_label(node)};');
      case 'EmptyStatement':
        _write(';');
      case 'YieldStatement':
        _write(node.extra['star'] == true ? 'yield* ' : 'yield ');
        _emitChild(node, 0);
        _write(';');
      case 'LabeledStatement':
        _write('${node.name}: ');
        _emitChild(node, 0);
      case 'AssertStatement':
        _write('assert(');
        _emitChild(node, 0);
        _write(');');
      case 'FunctionDeclarationStatement':
        _emitChild(node, 0);
      case 'RecordLiteral':
        _emitRecordLiteral(node);
      case 'SwitchExpression':
        _emitSwitchExpression(node);
      case 'SwitchExpressionCase':
        _write('');
      case 'EnumConstantDeclaration':
        _write(node.name ?? '');
      case 'FunctionTypeAlias':
        _write(node.source ?? '');
      case 'TypeAlias':
        _write(node.source ?? '');
      case 'PatternAssignment':
        _emitChild(node, 0);
      case 'Unsupported':
        _write(node.source ?? '');
      default:
        // An unknown kind is printed from its `source` when one is available,
        // so a tree that carries kinds this printer does not know still
        // round-trips rather than silently vanishing.
        _write(node.source ?? '');
    }
  }

  String _label(Node node) =>
      (node.name == null || node.name!.isEmpty) ? '' : ' ${node.name}';

  void _emitChild(Node node, int index) {
    if (index < node.children.length) _emit(node.children[index]);
  }

  Node? _child(Node node, int index) =>
      index < node.children.length ? node.children[index] : null;

  // ----- Compilation unit -----

  void _emitCompilationUnit(Node node) {
    for (var i = 0; i < node.children.length; i++) {
      if (i > 0) _newline();
      _emit(node.children[i]);
    }
    if (node.children.isNotEmpty) _write('\n');
  }

  // ----- Declarations -----

  void _emitFunctionDeclaration(Node node) {
    final returnType = node.typeNode;
    if (returnType != null) _write('${_typeSource(returnType)} ');

    // The keyword precedes the name: `String get greeting`, not
    // `String greeting get`.
    final isGetter = node.extra['is_getter'] == true;
    if (isGetter) {
      _write('get ');
    } else if (node.extra['is_setter'] == true) {
      _write('set ');
    }

    _write(node.name ?? '');
    // The trailing child is the body; everything before it is a parameter.
    final bodyIndex = node.children.length - 1;
    if (bodyIndex >= 0 && _isFunctionBody(node.children[bodyIndex])) {
      // A getter has no parameter list: `double get magnitude => ...`.
      // Emitting `()` here makes Dart reject the source with "Getters must
      // be declared without a parameter list".
      if (isGetter) {
        _emit(node.children[bodyIndex]);
      } else {
        _write('(');
        for (var i = 0; i < bodyIndex; i++) {
          if (i > 0) _write(', ');
          _emit(node.children[i]);
        }
        _write(')');
        _emit(node.children[bodyIndex]);
      }
    } else {
      if (!isGetter) _write('()');
      for (final child in node.children) {
        _emit(child);
      }
    }
  }

  bool _isFunctionBody(Node node) =>
      node.kind == 'BlockFunctionBody' ||
      node.kind == 'ExpressionFunctionBody' ||
      node.kind == 'EmptyFunctionBody';

  String _typeSource(Node node) => node.name ?? node.source ?? 'dynamic';

  void _emitMethodDeclaration(Node node) {
    if (node.extra['static'] == true) _write('static ');

    final returnType = node.typeNode;
    if (returnType != null) _write('${_typeSource(returnType)} ');

    // `operator`, `get` and `set` are keywords that precede the member name,
    // not part of it. Without them an operator method prints as
    // `Vector +(Vector other)`, which Dart rejects: "Operator declarations
    // must be preceded by the keyword 'operator'".
    if (node.extra['is_operator'] == true) {
      _write('operator ');
    } else if (node.extra['is_getter'] == true) {
      _write('get ');
    } else if (node.extra['is_setter'] == true) {
      _write('set ');
    }

    _write(node.name ?? '');

    // A getter has no parameter list: `double get magnitude => ...`.
    final isGetter = node.extra['is_getter'] == true;
    final bodyIndex = node.children.length - 1;
    if (bodyIndex >= 0 && _isFunctionBody(node.children[bodyIndex])) {
      if (isGetter) {
        _emit(node.children[bodyIndex]);
      } else {
        _write('(');
        for (var i = 0; i < bodyIndex; i++) {
          if (i > 0) _write(', ');
          _emit(node.children[i]);
        }
        _write(')');
        _emit(node.children[bodyIndex]);
      }
    } else {
      if (!isGetter) _write('()');
      for (final child in node.children) {
        _emit(child);
      }
    }
  }

  void _emitConstructorDeclaration(Node node) {
    if (node.extra['const'] == true) _write('const ');
    if (node.extra['factory'] == true) _write('factory ');

    // `name` is the class name; the constructor's own name (if any) is in
    // `extra.constructor_name`.
    _write(node.name ?? '');
    final constructorName = node.extra['constructor_name'];
    if (constructorName is String && constructorName.isNotEmpty) {
      _write('.$constructorName');
    }

    final bodyIndex = node.children.length - 1;
    if (bodyIndex >= 0 && _isFunctionBody(node.children[bodyIndex])) {
      _write('(');
      for (var i = 0; i < bodyIndex; i++) {
        if (i > 0) _write(', ');
        _emit(node.children[i]);
      }
      _write(')');
      _emit(node.children[bodyIndex]);
    } else {
      _write('()');
      for (final child in node.children) {
        _emit(child);
      }
    }
  }

  void _emitFieldDeclaration(Node node) {
    // The modifiers live on the field declaration, so the variable children
    // print without them — otherwise `final final String name;` is emitted.
    if (node.extra['static'] == true) _write('static ');
    if (node.extra['final'] == true) _write('final ');
    if (node.extra['const'] == true) _write('const ');

    final declaredType = node.children.isEmpty
        ? null
        : node.children.first.typeNode;
    if (declaredType != null) _write('${_typeSource(declaredType)} ');

    for (var i = 0; i < node.children.length; i++) {
      if (i > 0) _write(', ');
      _emitVariableDeclaration(node.children[i], withType: false, withKeyword: false);
    }
    _write(';');
  }

  void _emitClassDeclaration(Node node) {
    if (node.extra['abstract'] == true) _write('abstract ');
    _write('class ${node.name ?? ''}');

    final extendsNode = node.typeNode;
    if (extendsNode != null) {
      _write(' extends ${_typeSource(extendsNode)}');
    }

    _write(' {');
    _depth++;
    for (final member in node.children) {
      _newline();
      _emit(member);
    }
    _depth--;
    if (node.children.isNotEmpty) _newline();
    _write('}');
  }

  void _emitMixinDeclaration(Node node) {
    _write('mixin ${node.name ?? ''} {');
    _depth++;
    for (final member in node.children) {
      _newline();
      _emit(member);
    }
    _depth--;
    if (node.children.isNotEmpty) _newline();
    _write('}');
  }

  void _emitEnumDeclaration(Node node) {
    _write('enum ${node.name ?? ''} {');
    _depth++;
    for (var i = 0; i < node.children.length; i++) {
      final child = node.children[i];
      _newline();
      _emit(child);
      if (child.kind == 'EnumConstantDeclaration') _write(',');
    }
    _depth--;
    if (node.children.isNotEmpty) _newline();
    _write('}');
  }

  void _emitExtensionDeclaration(Node node) {
    final name = node.name ?? '';
    _write('extension');
    if (name.isNotEmpty) _write(' $name');

    // The `on` clause names the extended type: `extension X on String`.
    final onType = node.typeNode;
    if (onType != null) _write(' on ${_typeSource(onType)}');

    _write(' {');
    _depth++;
    for (final member in node.children) {
      _newline();
      _emit(member);
    }
    _depth--;
    if (node.children.isNotEmpty) _newline();
    _write('}');
  }

  void _emitVariableDeclarationStatement(Node node) {
    // Every declaration in the list shares one type, so the first one is the
    // authority for the printed type prefix.
    final first = node.children.isEmpty ? null : node.children.first;
    final declaredType = first?.typeNode;

    // The keyword precedes the type: `final IntPredicate predicate`, not
    // `IntPredicate final predicate`. Both belong to the statement, so the
    // keyword is emitted here and suppressed on each declaration below.
    if (first != null) _emitVariableKeyword(first);
    if (declaredType != null) _write('${_typeSource(declaredType)} ');

    for (var i = 0; i < node.children.length; i++) {
      if (i > 0) _write(', ');
      _emitVariableDeclaration(node.children[i], withType: false, withKeyword: false);
    }
    _write(';');
  }

  /// Writes the `late` / `final` / `const` / `var` prefix of a declaration.
  ///
  /// `keyword` is the full lexeme and already includes the modifier, so it
  /// takes precedence over the individual flags.
  void _emitVariableKeyword(Node node) {
    final keyword = node.extra['keyword'];
    if (keyword is String && keyword.isNotEmpty) {
      _write('$keyword ');
    } else {
      if (node.extra['late'] == true) _write('late ');
      if (node.extra['final'] == true) _write('final ');
      if (node.extra['const'] == true) _write('const ');
    }
  }

  void _emitVariableDeclaration(
    Node node, {
    bool withType = true,
    bool withKeyword = true,
  }) {
    if (withKeyword) _emitVariableKeyword(node);

    if (withType && node.typeNode != null) {
      _write('${_typeSource(node.typeNode!)} ');
    }

    _write(node.name ?? '');

    if (node.children.isNotEmpty) {
      _write(' = ');
      _emit(node.children.first);
    }
  }

  void _emitFormalParameter(Node node) {
    final kind = node.valueType ?? 'required_positional';

    if (node.extra['required'] == true) _write('required ');
    if (node.extra['covariant'] == true) _write('covariant ');
    if (node.extra['final'] == true) _write('final ');
    if (node.extra['const'] == true) _write('const ');

    if (node.typeNode != null) {
      _write('${_typeSource(node.typeNode!)} ');
    }

    // `this.x` and `super.x` parameters carry a qualifier the M1 `name` field
    // cannot express, so it is restored from `extra`.
    if (node.extra['field'] == true) {
      _write('this.');
    } else if (node.extra['super'] == true) {
      _write('super.');
    }

    _write(node.name ?? '');

    if (node.children.isNotEmpty) {
      _write(
        kind == 'optional_named' || kind == 'required_named' ? ': ' : ' = ',
      );
      _emit(node.children.first);
    }
  }

  void _emitBlock(Node node) {
    if (node.children.isEmpty) {
      _write('{}');
      return;
    }

    _write('{');
    _depth++;
    for (final statement in node.children) {
      _newline();
      _emit(statement);
    }
    _depth--;
    _newline();
    _write('}');
  }

  // ----- Statements -----

  void _emitExpressionStatement(Node node) {
    _emitChild(node, 0);
    _write(';');
  }

  void _emitReturnStatement(Node node) {
    _write('return');
    if (node.children.isNotEmpty) {
      _write(' ');
      _emit(node.children.first);
    }
    _write(';');
  }

  void _emitIfStatement(Node node) {
    _write('if (');
    _emitChild(node, 0);
    _write(') ');
    _emitChild(node, 1);

    if (node.children.length > 2) {
      _write(' else ');
      _emit(node.children[2]);
    }
  }

  void _emitForStatement(Node node) {
    // The body is the last child; everything before it is a loop part.
    final bodyIndex = node.children.length - 1;
    final parts = bodyIndex < 0 ? <Node>[] : node.children.sublist(0, bodyIndex);

    _write('for (');
    for (var i = 0; i < parts.length; i++) {
      final part = parts[i];
      if (part.kind == 'VariableDeclaration') {
        _emitVariableDeclaration(part);
      } else {
        _emit(part);
      }
      // A `for` header separates init, condition and updaters with `;`.
      if (i < parts.length - 1) _write('; ');
    }
    _write(') ');
    if (bodyIndex >= 0) _emit(node.children[bodyIndex]);
  }

  void _emitForEachStatement(Node node) {
    _write('for (');
    _emitChild(node, 0);
    _write(' in ');
    _emitChild(node, 1);
    _write(') ');
    _emitChild(node, 2);
  }

  void _emitWhileStatement(Node node) {
    _write('while (');
    _emitChild(node, 0);
    _write(') ');
    _emitChild(node, 1);
  }

  void _emitDoStatement(Node node) {
    _write('do ');
    _emitChild(node, 0);
    _write(' while (');
    _emitChild(node, 1);
    _write(');');
  }

  void _emitSwitchStatement(Node node) {
    _write('switch (');
    _emitChild(node, 0);
    _write(') {');
    _depth++;
    for (var i = 1; i < node.children.length; i++) {
      _newline();
      _emit(node.children[i]);
    }
    _depth--;
    if (node.children.length > 1) _newline();
    _write('}');
  }

  void _emitSwitchCase(Node node) {
    final isDefault = node.value == true;
    if (isDefault) {
      _write('default:');
    } else {
      _write('case ');
      _emitChild(node, 0);
      _write(':');
    }

    final start = isDefault ? 0 : 1;
    _depth++;
    for (var i = start; i < node.children.length; i++) {
      _newline();
      _emit(node.children[i]);
    }
    _depth--;
  }

  void _emitTryStatement(Node node) {
    _write('try ');
    _emitChild(node, 0);

    var index = 1;
    while (index < node.children.length &&
        node.children[index].kind == 'CatchClause') {
      _write(' ');
      _emit(node.children[index]);
      index++;
    }

    if (index < node.children.length) {
      _write(' finally ');
      _emit(node.children[index]);
    }
  }

  void _emitCatchClause(Node node) {
    _write('catch (');
    _write(node.name ?? 'e');
    final stackTrace = node.extra['stack_trace'];
    if (stackTrace is String && stackTrace.isNotEmpty) {
      _write(', $stackTrace');
    }
    _write(') ');
    _emitChild(node, 0);
  }

  // ----- Expressions -----

  void _emitBinaryExpression(Node node) {
    _emitChild(node, 0);
    _write(' ${node.name ?? '+'} ');
    _emitChild(node, 1);
  }

  void _emitPrefixExpression(Node node) {
    _write(node.name ?? '');
    _emitChild(node, 0);
  }

  void _emitPostfixExpression(Node node) {
    _emitChild(node, 0);
    _write(node.name ?? '');
  }

  void _emitAssignmentExpression(Node node) {
    _emitChild(node, 0);
    _write(' ${node.name ?? '='} ');
    _emitChild(node, 1);
  }

  void _emitConditionalExpression(Node node) {
    _emitChild(node, 0);
    _write(' ? ');
    _emitChild(node, 1);
    _write(' : ');
    _emitChild(node, 2);
  }

  void _emitPrefixedIdentifier(Node node) {
    final suffix = node.extra['suffix'];
    if (suffix is String && suffix.isNotEmpty) {
      _emitChild(node, 0);
      _write('.$suffix');
      return;
    }
    _write(node.name ?? '');
  }

  void _emitPropertyAccess(Node node) {
    // A cascade section (`..x = 1`) carries the cascade receiver as its
    // target, but the receiver is already printed by the enclosing
    // `CascadeExpression`. Re-emitting it here produced
    // `Config()..Config().host`. The `..` prefix supplies the receiver, so a
    // cascaded section prints only its own name.
    final cascaded = node.extra['cascaded'] == true;

    if (!cascaded && node.children.isNotEmpty) {
      _emit(node.children.first);
      _write(node.extra['null_aware'] == true ? '?.' : '.');
    }
    _write(node.name ?? '');
  }

  void _emitMethodInvocation(Node node) {
    // Same rule as `_emitPropertyAccess`: a cascaded invocation's target is
    // the cascade receiver, which the enclosing `CascadeExpression` already
    // printed. Emitting it again gave `Config()..Config().withHost('x')`
    // instead of `Config()..withHost('x')`.
    final cascaded = node.extra['cascaded'] == true;
    final hasTarget = node.extra['has_target'] == true;
    var index = 0;

    if (!cascaded && hasTarget && node.children.isNotEmpty) {
      _emit(node.children.first);
      _write(node.extra['null_aware'] == true ? '?.' : '.');
      index = 1;
    } else if (cascaded && hasTarget && node.children.isNotEmpty) {
      // The receiver child is present but not printed; the argument list is
      // still the next child.
      index = 1;
    }

    _write(node.name ?? '');
    if (index < node.children.length) {
      _emit(node.children[index]);
    } else {
      _write('()');
    }
  }

  void _emitFunctionExpressionInvocation(Node node) {
    _emitChild(node, 0);
    _emitChild(node, 1);
  }

  void _emitFunctionExpression(Node node) {
    final bodyIndex = node.children.length - 1;

    _write('(');
    if (bodyIndex >= 0 && _isFunctionBody(node.children[bodyIndex])) {
      for (var i = 0; i < bodyIndex; i++) {
        if (i > 0) _write(', ');
        _emit(node.children[i]);
      }
    }
    _write(')');

    if (bodyIndex >= 0 && _isFunctionBody(node.children[bodyIndex])) {
      final body = node.children[bodyIndex];
      // A lambda body is an expression, not a declaration, so its `=> expr`
      // takes no trailing semicolon.
      if (body.kind == 'ExpressionFunctionBody') {
        _emitExpressionFunctionBody(body, semicolon: false);
      } else {
        _emit(body);
      }
    }
  }

  // `=> expr` takes no semicolon of its own: the `;` belongs to the
  // enclosing declaration. Writing one here made a lambda body print as
  // `(n) => n * n;`, so `list.where((n) => n % 2 == 0).toList()` came back as
  // `list.where((n) => n % 2 == 0;).toList()` -- a parse error.
  void _emitExpressionFunctionBody(Node node, {bool semicolon = true}) {
    // The body follows the parameter list (or, for a getter, the name)
    // directly, so the separator has to be here: without it a getter printed
    // as `String get greeting=> 'Hello'`.
    if (node.extra['async'] == true) _write('async ');
    _write(' => ');
    _emitChild(node, 0);
    if (semicolon) _write(';');
  }

  void _emitBlockFunctionBody(Node node) {
    if (node.extra['async'] == true) {
      _write(node.extra['generator'] == true ? 'async* ' : 'async ');
    } else if (node.extra['generator'] == true) {
      _write('sync* ');
    }
    _emitChild(node, 0);
  }

  void _emitIntegerLiteral(Node node) {
    _write('${node.value ?? 0}');
  }

  void _emitDoubleLiteral(Node node) {
    final value = node.value;
    if (value is double) {
      final text = value.toString();
      _write(text.contains('.') || text.contains('e') ? text : '$text.0');
    } else {
      _write('${value ?? 0.0}');
    }
  }

  void _emitListLiteral(Node node) {
    if (node.extra['const'] == true) _write('const ');
    final typeArguments = node.extra['type_arguments'];
    if (typeArguments is String && typeArguments.isNotEmpty) {
      _write(typeArguments);
    }
    _write('[');
    for (var i = 0; i < node.children.length; i++) {
      if (i > 0) _write(', ');
      _emit(node.children[i]);
    }
    _write(']');
  }

  void _emitSetOrMapLiteral(Node node) {
    if (node.extra['const'] == true) _write('const ');
    final typeArguments = node.extra['type_arguments'];
    if (typeArguments is String && typeArguments.isNotEmpty) {
      _write(typeArguments);
    }
    _write('{');
    for (var i = 0; i < node.children.length; i++) {
      if (i > 0) _write(', ');
      _emit(node.children[i]);
    }
    _write('}');
  }

  void _emitMapLiteralEntry(Node node) {
    _emitChild(node, 0);
    _write(': ');
    _emitChild(node, 1);
  }

  void _emitArgumentList(Node node) {
    _write('(');
    for (var i = 0; i < node.children.length; i++) {
      if (i > 0) _write(', ');
      _emit(node.children[i]);
    }
    _write(')');
  }

  void _emitNamedExpression(Node node) {
    _write('${node.name ?? ''}: ');
    _emitChild(node, 0);
  }

  void _emitStringInterpolation(Node node) {
    _write("'");
    for (final element in node.children) {
      _emit(element);
    }
    _write("'");
  }

  void _emitInterpolationExpression(Node node) {
    if (node.extra['braced'] == true) {
      _write(r'${');
      _emitChild(node, 0);
      _write('}');
    } else {
      _write(r'$');
      _emitChild(node, 0);
    }
  }

  void _emitAdjacentStrings(Node node) {
    for (var i = 0; i < node.children.length; i++) {
      if (i > 0) _write(' ');
      _emit(node.children[i]);
    }
  }

  void _emitInstanceCreationExpression(Node node) {
    final keyword = node.extra['keyword'];
    if (keyword is String && keyword.isNotEmpty) _write('$keyword ');

    // The constructor name is the first child; the argument list is the last.
    if (node.children.isNotEmpty) {
      _emit(node.children.first);
    } else {
      _write(node.name ?? '');
    }

    if (node.children.length > 1) {
      _emit(node.children.last);
    } else {
      _write('()');
    }
  }

  void _emitCascadeExpression(Node node) {
    _emitChild(node, 0);
    for (var i = 1; i < node.children.length; i++) {
      _write('..');
      _emit(node.children[i]);
    }
  }

  void _emitIndexExpression(Node node) {
    final cascaded = node.extra['cascaded'] == true;
    final hasTarget = node.children.length >= 2;
    if (!cascaded && hasTarget) {
      _emitChild(node, 0);
    }
    _write(node.extra['null_aware'] == true ? '?[' : '[');
    _emitChild(node, hasTarget ? 1 : 0);
    _write(']');
  }

  void _emitIsExpression(Node node) {
    _emitChild(node, 0);
    _write(node.extra['negated'] == true ? ' is! ' : ' is ');
    _write(node.typeNode == null ? 'dynamic' : _typeSource(node.typeNode!));
  }

  void _emitAsExpression(Node node) {
    _emitChild(node, 0);
    _write(' as ');
    _write(node.typeNode == null ? 'dynamic' : _typeSource(node.typeNode!));
  }

  void _emitDeclaredIdentifier(Node node) {
    // `keyword` is the full lexeme (`final`, `const`, `var`) and already
    // includes the modifier, so it takes precedence. Emitting the `final`
    // flag *and* the keyword produced `final final x`.
    final keyword = node.extra['keyword'];
    if (keyword is String && keyword.isNotEmpty) {
      _write('$keyword ');
    } else {
      if (node.extra['final'] == true) _write('final ');
      if (node.extra['const'] == true) _write('const ');
    }

    if (node.typeNode != null) _write('${_typeSource(node.typeNode!)} ');
    _write(node.name ?? '');
  }

  void _emitRecordLiteral(Node node) {
    _write('(');
    for (var i = 0; i < node.children.length; i++) {
      if (i > 0) _write(', ');
      _emit(node.children[i]);
    }
    _write(')');
  }

  void _emitSwitchExpression(Node node) {
    _write('switch (');
    _emitChild(node, 0);
    _write(') {');
    for (var i = 1; i < node.children.length; i++) {
      final switchCase = node.children[i];
      _write(' ');
      _emitChild(switchCase, 0);
      _write(' => ');
      _emitChild(switchCase, 1);
      _write(',');
    }
    _write(' }');
  }

  // ----- String quoting -----

  String _quoteString(String value) => "'${_escapeStringBody(value)}'";

  String _escapeStringBody(String value) {
    final buffer = StringBuffer();
    for (final rune in value.runes) {
      switch (rune) {
        case 0x5C: // backslash
          buffer.write(r'\\');
        case 0x27: // single quote
          buffer.write(r"\'");
        case 0x24: // dollar
          buffer.write(r'\$');
        case 0x0A:
          buffer.write(r'\n');
        case 0x0D:
          buffer.write(r'\r');
        case 0x09:
          buffer.write(r'\t');
        default:
          buffer.writeCharCode(rune);
      }
    }
    return buffer.toString();
  }
}

/// Reconstructs a [Node] tree from its JSON form.
///
/// Used by `unparse`, which receives the JSON the Elixir side re-encoded.
///
/// A node without a string `kind` is rejected rather than defaulted: an
/// empty map is not a tree, and defaulting it to `Unsupported` made
/// `unparse(%{})` succeed with empty output instead of reporting the
/// malformed input.
Node nodeFromJson(Map<String, dynamic> json) {
  final kind = json['kind'];
  if (kind is! String || kind.isEmpty) {
    throw FormatException('M1 node is missing a string "kind"');
  }

  final span = json['span'];
  final children = json['children'];

  return Node(
    kind,
    span: span is Map<String, dynamic>
        ? Span(
            (span['line'] as num?)?.toInt() ?? 0,
            (span['col'] as num?)?.toInt() ?? 0,
            (span['end_line'] as num?)?.toInt() ?? 0,
            (span['end_col'] as num?)?.toInt() ?? 0,
          )
        : Span.unknown,
    name: json['name'] as String?,
    value: json['value'],
    valueType: json['value_type'] as String?,
    children: children is List
        ? [
            for (final child in children)
              if (child is Map<String, dynamic>) nodeFromJson(child),
          ]
        : const [],
    typeNode: json['type_node'] is Map<String, dynamic>
        ? nodeFromJson(json['type_node'] as Map<String, dynamic>)
        : null,
    source: json['source'] as String?,
    extra: json['extra'] is Map
        ? Map<String, Object?>.from(json['extra'] as Map)
        : const {},
  );
}
