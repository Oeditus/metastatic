// `package:analyzer` AST → M1 [Node] tree.
//
// Every construct the Elixir `ToMeta` module maps is converted here; anything
// else becomes an `Unsupported` node carrying its original source text, which
// the Elixir side maps to `:language_specific`. That escape hatch is what
// makes unsupported syntax explicit rather than silently discarding it.
library;

import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/token.dart';
import 'package:analyzer/source/line_info.dart';

import 'm1.dart';

/// Converts a parsed compilation unit into the M1 tree.
///
/// Holds the [LineInfo] (for spans) and the source text (for the
/// `Unsupported` escape hatch).
class ToJson {
  final LineInfo _lineInfo;

  /// Offsets reported by [_lineInfo] are shifted by this much before being
  /// turned into a [Span].
  ///
  /// A bare expression is parsed by wrapping it in a synthetic statement, so
  /// every offset in the resulting tree is larger than the corresponding
  /// offset in the caller's input. Subtracting the length of the synthetic
  /// prefix here keeps every span a *physical* input position, which is what
  /// the Elixir side and its diagnostics expect.
  final int _offsetBias;

  ToJson(this._lineInfo, {int offsetBias = 0}) : _offsetBias = offsetBias;

  /// The span of [node], or [Span.unknown] when it has no position.
  Span span(AstNode? node) {
    if (node == null) return Span.unknown;

    final start = _lineInfo.getLocation(_physical(node.offset));
    final end = _lineInfo.getLocation(_physical(node.end));

    return Span(
      start.lineNumber,
      start.columnNumber,
      end.lineNumber,
      end.columnNumber,
    );
  }

  /// Translates a parser offset into a physical input offset, clamped at the
  /// start of the input so a synthetic node never reports a negative offset.
  int _physical(int offset) {
    final adjusted = offset - _offsetBias;
    return adjusted < 0 ? 0 : adjusted;
  }

  /// Wraps a node the converter does not model.
  Node unsupported(AstNode node) =>
      Node.unsupported(span(node), node.toSource());

  /// Converts a whole compilation unit.
  Node unit(CompilationUnit unit) {
    final children = <Node>[
      for (final directive in unit.directives) directive_(directive),
      for (final declaration in unit.declarations) declaration_(declaration),
    ];

    return Node(
      'CompilationUnit',
      span: span(unit),
      name: '',
      children: children,
    );
  }

  // ----- Directives -----

  /// Converts a `library`, `import`, `export` or `part` directive.
  Node directive_(Directive directive) {
    switch (directive) {
      case ImportDirective():
        return Node(
          'ImportDirective',
          span: span(directive),
          name: _uriOf(directive.uri),
          extra: {
            if (directive.prefix != null) 'prefix': directive.prefix!.name,
          },
        );
      case ExportDirective():
        return Node(
          'ExportDirective',
          span: span(directive),
          name: _uriOf(directive.uri),
        );
      case PartDirective():
        return Node(
          'PartDirective',
          span: span(directive),
          name: _uriOf(directive.uri),
        );
      case LibraryDirective():
        return Node('LibraryDirective', span: span(directive));
      default:
        return unsupported(directive);
    }
  }

  String _uriOf(StringLiteral uri) => uri.stringValue ?? uri.toSource();

  // ----- Declarations -----

  /// Converts a top-level declaration.
  Node declaration_(CompilationUnitMember declaration) {
    switch (declaration) {
      case FunctionDeclaration():
        return functionDeclaration(declaration);
      case ClassDeclaration():
        return classDeclaration(declaration);
      case MixinDeclaration():
        return mixinDeclaration(declaration);
      case EnumDeclaration():
        return enumDeclaration(declaration);
      case ExtensionDeclaration():
        return extensionDeclaration(declaration);
      case TopLevelVariableDeclaration():
        return topLevelVariableDeclaration(declaration);
      // Typedefs are printed verbatim from `source`. The printer has no
      // structured emitter for either alias form, so without `source` they
      // printed as the empty string and vanished from the output -- and the
      // re-parsed document no longer matched. `source` is the escape hatch
      // the printer already honours for these two kinds.
      case FunctionTypeAlias():
        return Node(
          'FunctionTypeAlias',
          span: span(declaration),
          name: declaration.name.lexeme,
          source: declaration.toSource(),
        );
      case GenericTypeAlias():
        return Node(
          'TypeAlias',
          span: span(declaration),
          name: declaration.name.lexeme,
          source: declaration.toSource(),
        );
      default:
        return unsupported(declaration);
    }
  }

  /// Converts `int add(int a, int b) { ... }`.
  ///
  /// Parameters and the body are attached as children *before* the body so
  /// the Elixir side can split them positionally.
  Node functionDeclaration(FunctionDeclaration fn) {
    final children = <Node>[];

    final parameters = fn.functionExpression.parameters;
    if (parameters != null) {
      for (final parameter in parameters.parameters) {
        children.add(formalParameter(parameter));
      }
    }

    children.add(functionBody(fn.functionExpression.body));

    return Node(
      'FunctionDeclaration',
      span: span(fn),
      name: fn.name.lexeme,
      children: children,
      typeNode: fn.returnType == null ? null : typeNode(fn.returnType!),
      extra: {
        if (fn.isGetter) 'is_getter': true,
        if (fn.isSetter) 'is_setter': true,
        if (fn.externalKeyword != null) 'external': true,
      },
    );
  }

  /// Converts a class declaration.
  Node classDeclaration(ClassDeclaration declaration) {
    final children = <Node>[
      for (final member in declaration.body.members) classMember(member),
    ];

    return Node(
      'ClassDeclaration',
      span: span(declaration),
      name: declaration.namePart.toSource(),
      children: children,
      typeNode: declaration.extendsClause == null
          ? null
          : Node(
              'TypeAnnotation',
              span: span(declaration.extendsClause),
              name: declaration.extendsClause!.superclass.toSource(),
              source: declaration.extendsClause!.toSource(),
            ),
      extra: {
        if (declaration.abstractKeyword != null) 'abstract': true,
        if (declaration.extendsClause != null) 'extends': true,
        if (declaration.withClause != null) 'with': true,
        if (declaration.implementsClause != null) 'implements': true,
      },
    );
  }

  /// Converts a mixin declaration.
  Node mixinDeclaration(MixinDeclaration declaration) => Node(
    'MixinDeclaration',
    span: span(declaration),
    name: declaration.name.lexeme,
    children: [
      for (final member in declaration.body.members) classMember(member),
    ],
  );

  /// Converts an enum declaration.
  Node enumDeclaration(EnumDeclaration declaration) {
    final children = <Node>[
      for (final constant in declaration.body.constants)
        Node(
          'EnumConstantDeclaration',
          span: span(constant),
          name: constant.name.lexeme,
        ),
      for (final member in declaration.body.members) classMember(member),
    ];

    return Node(
      'EnumDeclaration',
      span: span(declaration),
      name: declaration.namePart.toSource(),
      children: children,
    );
  }

  /// Converts an extension declaration.
  Node extensionDeclaration(ExtensionDeclaration declaration) => Node(
    'ExtensionDeclaration',
    span: span(declaration),
    name: declaration.name?.lexeme ?? '',
    // `extension X on T` -- the `on` clause names the extended type. It is
    // stored as `typeNode`, the same slot a class's `extends` clause uses,
    // so the printer can emit `on T`.
    typeNode: declaration.onClause == null
        ? null
        : Node(
            'TypeAnnotation',
            span: span(declaration.onClause),
            name: declaration.onClause!.extendedType.toSource(),
            source: declaration.onClause!.extendedType.toSource(),
          ),
    children: [
      for (final member in declaration.body.members) classMember(member),
    ],
  );

  /// Converts a top-level `var`/`final`/`const` declaration.
  Node topLevelVariableDeclaration(TopLevelVariableDeclaration declaration) =>
      Node(
        'VariableDeclarationStatement',
        span: span(declaration),
        children: variableDeclarationList(declaration.variables),
        extra: {'top_level': true},
      );

  /// Converts a class member.
  Node classMember(ClassMember member) {
    switch (member) {
      case MethodDeclaration():
        return methodDeclaration(member);
      case ConstructorDeclaration():
        return constructorDeclaration(member);
      case FieldDeclaration():
        return fieldDeclaration(member);
      default:
        return unsupported(member);
    }
  }

  /// Converts a method declaration.
  Node methodDeclaration(MethodDeclaration method) {
    final children = <Node>[];

    final parameters = method.parameters;
    if (parameters != null) {
      for (final parameter in parameters.parameters) {
        children.add(formalParameter(parameter));
      }
    }

    children.add(functionBody(method.body));

    return Node(
      'MethodDeclaration',
      span: span(method),
      name: method.name.lexeme,
      children: children,
      typeNode: method.returnType == null ? null : typeNode(method.returnType!),
      extra: {
        if (method.isStatic) 'static': true,
        if (method.isGetter) 'is_getter': true,
        if (method.isSetter) 'is_setter': true,
        if (method.isOperator) 'is_operator': true,
      },
    );
  }

  /// Converts a constructor declaration.
  ///
  /// `name` is the class name (`Greeter` in `Greeter.named()`), which the
  /// printer needs because a constructor declaration carries no name of its
  /// own when it is unnamed.
  Node constructorDeclaration(ConstructorDeclaration constructor) {
    final children = <Node>[
      for (final parameter in constructor.parameters.parameters)
        formalParameter(parameter),
      functionBody(constructor.body),
    ];

    final typeName = constructor.typeName?.name;

    return Node(
      'ConstructorDeclaration',
      span: span(constructor),
      name: typeName ?? '',
      children: children,
      extra: {
        if (constructor.constKeyword != null) 'const': true,
        if (constructor.factoryKeyword != null) 'factory': true,
        if (constructor.name != null) 'constructor_name': constructor.name!.lexeme,
      },
    );
  }

  /// Converts a field declaration.
  Node fieldDeclaration(FieldDeclaration field) {
    final list = variableDeclarationList(field.fields);

    return Node(
      'FieldDeclaration',
      span: span(field),
      name: list.isEmpty ? '' : (list.first.name ?? ''),
      children: list,
      extra: {
        if (field.isStatic) 'static': true,
        if (field.fields.isFinal) 'final': true,
        if (field.fields.isConst) 'const': true,
      },
    );
  }

  /// Converts a `VariableDeclarationList` into its individual
  /// `VariableDeclaration` nodes, each carrying the shared declared type.
  List<Node> variableDeclarationList(VariableDeclarationList list) {
    final declaredType = list.type == null ? null : typeNode(list.type!);

    return [
      for (final variable in list.variables)
        Node(
          'VariableDeclaration',
          span: span(variable),
          name: variable.name.lexeme,
          children: [
            if (variable.initializer != null) expression(variable.initializer!),
          ],
          typeNode: declaredType,
          extra: {
            if (list.isFinal) 'final': true,
            if (list.isConst) 'const': true,
            if (list.isLate) 'late': true,
            if (list.keyword != null) 'keyword': list.keyword!.lexeme,
          },
        ),
    ];
  }

  /// Converts a formal parameter.
  ///
  /// The parameter kind (`required_positional`, `optional_positional`,
  /// `named`) is carried in `value_type`, because the M1 `name` field is
  /// already taken by the parameter name. `this.x` and `super.x` parameters
  /// are marked in `extra` so the printer can restore the qualifier.
  Node formalParameter(FormalParameter parameter) {
    final children = <Node>[];

    final defaultClause = parameter.defaultClause;
    if (defaultClause != null) {
      children.add(expression(defaultClause.value));
    }

    return Node(
      'FormalParameter',
      span: span(parameter),
      name: parameter.name?.lexeme,
      valueType: _parameterKind(parameter),
      children: children,
      typeNode: parameter.type == null ? null : typeNode(parameter.type!),
      extra: {
        if (parameter.isRequiredNamed) 'required': true,
        if (parameter.isFinal) 'final': true,
        if (parameter.isConst) 'const': true,
        if (parameter.isNamed) 'named': true,
        if (parameter.covariantKeyword != null) 'covariant': true,
        if (parameter is FieldFormalParameter) 'field': true,
        if (parameter is SuperFormalParameter) 'super': true,
      },
    );
  }

  String _parameterKind(FormalParameter parameter) {
    if (parameter.isNamed) {
      return parameter.isRequiredNamed
          ? 'required_named'
          : 'optional_named';
    }
    if (parameter.isOptionalPositional) return 'optional_positional';
    return 'required_positional';
  }

  /// Converts a function body, normalising `=>` and `{ ... }` forms.
  Node functionBody(FunctionBody body) {
    switch (body) {
      case BlockFunctionBody():
        return Node(
          'BlockFunctionBody',
          span: span(body),
          children: [block(body.block)],
          extra: {
            if (body.isAsynchronous) 'async': true,
            if (body.isGenerator) 'generator': true,
            if (body.keyword != null) 'keyword': body.keyword!.lexeme,
          },
        );
      case ExpressionFunctionBody():
        return Node(
          'ExpressionFunctionBody',
          span: span(body),
          children: [expression(body.expression)],
          extra: {
            if (body.isAsynchronous) 'async': true,
            if (body.keyword != null) 'keyword': body.keyword!.lexeme,
          },
        );
      case EmptyFunctionBody():
        return Node('EmptyFunctionBody', span: span(body));
      default:
        return unsupported(body);
    }
  }

  // ----- Statements -----

  /// Converts a block.
  Node block(Block block) => Node(
    'Block',
    span: span(block),
    children: [for (final statement in block.statements) statement_(statement)],
  );

  /// Converts a statement.
  Node statement_(Statement statement) {
    switch (statement) {
      case Block():
        return block(statement);
      case ExpressionStatement():
        return Node(
          'ExpressionStatement',
          span: span(statement),
          children: [expression(statement.expression)],
        );
      case ReturnStatement():
        return Node(
          'ReturnStatement',
          span: span(statement),
          children: [
            if (statement.expression != null) expression(statement.expression!),
          ],
        );
      case IfStatement():
        return Node(
          'IfStatement',
          span: span(statement),
          children: [
            expression(statement.expression),
            statement_(statement.thenStatement),
            if (statement.elseStatement != null)
              statement_(statement.elseStatement!),
          ],
          extra: {
            if (statement.elseStatement != null) 'has_else': true,
            if (statement.caseClause != null) 'pattern': true,
          },
        );
      case ForStatement():
        return forStatement(statement);
      case WhileStatement():
        return Node(
          'WhileStatement',
          span: span(statement),
          children: [
            expression(statement.condition),
            statement_(statement.body),
          ],
        );
      case DoStatement():
        return Node(
          'DoStatement',
          span: span(statement),
          children: [statement_(statement.body), expression(statement.condition)],
        );
      case SwitchStatement():
        return Node(
          'SwitchStatement',
          span: span(statement),
          children: [
            expression(statement.expression),
            for (final member in statement.members) switchMember(member),
          ],
        );
      case TryStatement():
        return Node(
          'TryStatement',
          span: span(statement),
          children: [
            block(statement.body),
            for (final clause in statement.catchClauses) catchClause(clause),
            if (statement.finallyBlock != null)
              block(statement.finallyBlock!),
          ],
          extra: {
            if (statement.finallyBlock != null) 'has_finally': true,
          },
        );
      case VariableDeclarationStatement():
        return Node(
          'VariableDeclarationStatement',
          span: span(statement),
          children: variableDeclarationList(statement.variables),
        );
      case FunctionDeclarationStatement():
        return Node(
          'FunctionDeclarationStatement',
          span: span(statement),
          children: [functionDeclaration(statement.functionDeclaration)],
        );
      case BreakStatement():
        return Node(
          'BreakStatement',
          span: span(statement),
          name: statement.label?.name.lexeme ?? '',
        );
      case ContinueStatement():
        return Node(
          'ContinueStatement',
          span: span(statement),
          name: statement.label?.name.lexeme ?? '',
        );
      case EmptyStatement():
        return Node('EmptyStatement', span: span(statement));
      case YieldStatement():
        return Node(
          'YieldStatement',
          span: span(statement),
          children: [expression(statement.expression)],
          extra: {if (statement.star != null) 'star': true},
        );
      case LabeledStatement():
        return Node(
          'LabeledStatement',
          span: span(statement),
          name: statement.labels.isEmpty
              ? ''
              : statement.labels.first.name.lexeme,
          children: [statement_(statement.statement)],
        );
      case AssertStatement():
        return Node(
          'AssertStatement',
          span: span(statement),
          children: [expression(statement.condition)],
        );
      default:
        return unsupported(statement);
    }
  }

  /// Converts `for (var i = 0; i < n; i++) { ... }` and `for (x in xs) { ... }`.
  Node forStatement(ForStatement statement) {
    final parts = statement.forLoopParts;
    final children = <Node>[];

    switch (parts) {
      case ForPartsWithDeclarations():
        children.addAll(variableDeclarationList(parts.variables));
        if (parts.condition != null) children.add(expression(parts.condition!));
        for (final updater in parts.updaters) {
          children.add(expression(updater));
        }
        children.add(statement_(statement.body));
        return Node(
          'ForStatement',
          span: span(statement),
          children: children,
          extra: {
            if (statement.awaitKeyword != null) 'await': true,
            'has_condition': parts.condition != null,
          },
        );

      case ForPartsWithExpression():
        if (parts.initialization != null) {
          children.add(expression(parts.initialization!));
        }
        if (parts.condition != null) children.add(expression(parts.condition!));
        for (final updater in parts.updaters) {
          children.add(expression(updater));
        }
        children.add(statement_(statement.body));
        return Node(
          'ForStatement',
          span: span(statement),
          children: children,
          extra: {
            if (statement.awaitKeyword != null) 'await': true,
            'has_condition': parts.condition != null,
          },
        );

      case ForEachPartsWithDeclaration():
        return Node(
          'ForEachStatement',
          span: span(statement),
          children: [
            declaredIdentifier(parts.loopVariable),
            expression(parts.iterable),
            statement_(statement.body),
          ],
          extra: {if (statement.awaitKeyword != null) 'await': true},
        );

      case ForEachPartsWithIdentifier():
        return Node(
          'ForEachStatement',
          span: span(statement),
          children: [
            expression(parts.identifier),
            expression(parts.iterable),
            statement_(statement.body),
          ],
          extra: {if (statement.awaitKeyword != null) 'await': true},
        );

      default:
        return unsupported(statement);
    }
  }

  /// Converts a `for (var x in xs)` loop variable.
  Node declaredIdentifier(DeclaredIdentifier identifier) => Node(
    'DeclaredIdentifier',
    span: span(identifier),
    name: identifier.name.lexeme,
    typeNode: identifier.type == null ? null : typeNode(identifier.type!),
    extra: {
      if (identifier.isFinal) 'final': true,
      if (identifier.isConst) 'const': true,
      if (identifier.keyword != null) 'keyword': identifier.keyword!.lexeme,
    },
  );

  /// Converts a `case` or `default` switch member.
  ///
  /// Dart 3 turned `case` clauses into patterns, so the analyzer reports a
  /// `SwitchPatternCase` (a `guardedPattern` plus statements) rather than the
  /// pre-3 `SwitchCase` (an expression plus statements). Both are the same
  /// construct for our purposes: a pattern and a body. Without the
  /// `SwitchPatternCase` arm every `case` in a Dart 3 file fell through to
  /// `Unsupported`, which made the whole switch statement unprintable.
  Node switchMember(SwitchMember member) {
    switch (member) {
      case SwitchPatternCase():
        return Node(
          'SwitchCase',
          span: span(member),
          children: [
            Node(
              'Pattern',
              span: span(member.guardedPattern.pattern),
              source: member.guardedPattern.pattern.toSource(),
            ),
            for (final statement in member.statements)
              statement_(statement),
          ],
        );
      case SwitchCase():
        return Node(
          'SwitchCase',
          span: span(member),
          children: [
            expression(member.expression),
            for (final statement in member.statements)
              statement_(statement),
          ],
        );
      case SwitchDefault():
        return Node(
          'SwitchCase',
          span: span(member),
          value: true,
          children: [
            for (final statement in member.statements) statement_(statement),
          ],
        );
      default:
        return unsupported(member);
    }
  }

  /// Converts a `catch` clause.
  Node catchClause(CatchClause clause) => Node(
    'CatchClause',
    span: span(clause),
    name: clause.exceptionParameter?.name.lexeme,
    children: [block(clause.body)],
    typeNode: clause.exceptionType == null
        ? null
        : typeNode(clause.exceptionType!),
    extra: {
      if (clause.stackTraceParameter != null)
        'stack_trace': clause.stackTraceParameter!.name.lexeme,
    },
  );

  // ----- Expressions -----

  /// Converts an expression.
  Node expression(Expression expression) {
    switch (expression) {
      case SimpleIdentifier():
        return Node(
          'SimpleIdentifier',
          span: span(expression),
          name: expression.name,
        );

      case PrefixedIdentifier():
        // `name` is the *suffix* (`b` in `a.b`), matching `PropertyAccess`.
        // Emitting `toSource()` here would put the whole `a.b` text in
        // `name`, and the Elixir side reads `name` as the attribute — so
        // `a.b.c` round-tripped as `a.a.b.c`. The full text is redundant:
        // the prefix is the child and the suffix is both `name` and
        // `extra.suffix` (kept for the printer's benefit).
        return Node(
          'PrefixedIdentifier',
          span: span(expression),
          name: expression.identifier.name,
          children: [
            Node(
              'SimpleIdentifier',
              span: span(expression.prefix),
              name: expression.prefix.name,
            ),
          ],
          extra: {'suffix': expression.identifier.name},
        );

      case PropertyAccess():
        return Node(
          'PropertyAccess',
          span: span(expression),
          name: expression.propertyName.name,
          children: [
            if (expression.target != null) expression_(expression.target!),
          ],
          extra: {
            if (expression.target != null) 'has_target': true,
            if (expression.isNullAware) 'null_aware': true,
            if (expression.isCascaded) 'cascaded': true,
          },
        );

      case MethodInvocation():
        return methodInvocation(expression);

      case FunctionExpressionInvocation():
        return Node(
          'FunctionExpressionInvocation',
          span: span(expression),
          children: [
            expression_(expression.function),
            argumentList(expression.argumentList),
          ],
        );

      case IntegerLiteral():
        return Node(
          'IntegerLiteral',
          span: span(expression),
          value: expression.value,
          valueType: 'int',
          extra: {'raw': expression.literal.lexeme},
        );

      case DoubleLiteral():
        return Node(
          'DoubleLiteral',
          span: span(expression),
          value: expression.value,
          valueType: 'double',
          extra: {'raw': expression.literal.lexeme},
        );

      case BooleanLiteral():
        return Node(
          'BooleanLiteral',
          span: span(expression),
          value: expression.value,
          valueType: 'bool',
        );

      case NullLiteral():
        return Node('NullLiteral', span: span(expression), valueType: 'null');

      case SimpleStringLiteral():
        return Node(
          'SimpleStringLiteral',
          span: span(expression),
          value: expression.value,
          valueType: 'string',
          extra: {
            if (expression.isRaw) 'raw': true,
            if (expression.isMultiline) 'multiline': true,
            if (expression.isSingleQuoted) 'single_quoted': true,
          },
        );

      case StringInterpolation():
        return Node(
          'StringInterpolation',
          span: span(expression),
          children: [
            for (final element in expression.elements) interpolationElement(element),
          ],
        );

      case AdjacentStrings():
        return Node(
          'AdjacentStrings',
          span: span(expression),
          children: [for (final string in expression.strings) expression_(string)],
        );

      case SymbolLiteral():
        return Node(
          'SymbolLiteral',
          span: span(expression),
          name: expression.toSource(),
          valueType: 'symbol',
        );

      case BinaryExpression():
        return Node(
          'BinaryExpression',
          span: span(expression),
          name: expression.operator.lexeme,
          children: [
            expression_(expression.leftOperand),
            expression_(expression.rightOperand),
          ],
        );

      case PrefixExpression():
        return Node(
          'PrefixExpression',
          span: span(expression),
          name: expression.operator.lexeme,
          children: [expression_(expression.operand)],
        );

      case PostfixExpression():
        return Node(
          'PostfixExpression',
          span: span(expression),
          name: expression.operator.lexeme,
          children: [expression_(expression.operand)],
        );

      case AssignmentExpression():
        return Node(
          'AssignmentExpression',
          span: span(expression),
          name: expression.operator.lexeme,
          children: [
            expression_(expression.leftHandSide),
            expression_(expression.rightHandSide),
          ],
        );

      case ConditionalExpression():
        return Node(
          'ConditionalExpression',
          span: span(expression),
          children: [
            expression_(expression.condition),
            expression_(expression.thenExpression),
            expression_(expression.elseExpression),
          ],
        );

      case ParenthesizedExpression():
        return Node(
          'ParenthesizedExpression',
          span: span(expression),
          children: [expression_(expression.expression)],
        );

      case ThrowExpression():
        return Node(
          'ThrowExpression',
          span: span(expression),
          children: [expression_(expression.expression)],
        );

      case RethrowExpression():
        return Node('RethrowExpression', span: span(expression));

      case ListLiteral():
        return Node(
          'ListLiteral',
          span: span(expression),
          children: [
            for (final element in expression.elements) collectionElement(element),
          ],
          extra: {
            if (expression.constKeyword != null) 'const': true,
            if (expression.typeArguments != null)
              'type_arguments': expression.typeArguments!.toSource(),
          },
        );

      case SetOrMapLiteral():
        return Node(
          'SetOrMapLiteral',
          span: span(expression),
          children: [
            for (final element in expression.elements) collectionElement(element),
          ],
          extra: {
            if (expression.isMap) 'is_map': true,
            if (expression.isSet) 'is_set': true,
            if (expression.constKeyword != null) 'const': true,
            if (expression.typeArguments != null)
              'type_arguments': expression.typeArguments!.toSource(),
          },
        );

      case RecordLiteral():
        return Node(
          'RecordLiteral',
          span: span(expression),
          children: [
            for (final field in expression.fields)
              expression_(field.fieldExpression),
          ],
          extra: {if (expression.isConst) 'const': true},
        );

      case InstanceCreationExpression():
        return Node(
          'InstanceCreationExpression',
          span: span(expression),
          name: expression.constructorName.toSource(),
          children: [
            Node(
              'ConstructorName',
              span: span(expression.constructorName),
              name: expression.constructorName.toSource(),
            ),
            argumentList(expression.argumentList),
          ],
          extra: {
            if (expression.keyword != null) 'keyword': expression.keyword!.lexeme,
          },
        );

      case CascadeExpression():
        return Node(
          'CascadeExpression',
          span: span(expression),
          children: [
            expression_(expression.target),
            for (final section in expression.cascadeSections)
              expression_(section),
          ],
        );

      case FunctionExpression():
        return Node(
          'FunctionExpression',
          span: span(expression),
          children: [
            if (expression.parameters != null)
              for (final parameter in expression.parameters!.parameters)
                formalParameter(parameter),
            functionBody(expression.body),
          ],
        );

      case ThisExpression():
        return Node('ThisExpression', span: span(expression));

      case SuperExpression():
        return Node('SuperExpression', span: span(expression));

      case IndexExpression():
        final target = expression.target;
        return Node(
          'IndexExpression',
          span: span(expression),
          children: [
            if (target != null) expression_(target),
            expression_(expression.index),
          ],
          extra: {
            if (target != null) 'has_target': true,
            if (expression.isNullAware) 'null_aware': true,
            if (expression.isCascaded) 'cascaded': true,
          },
        );

      case IsExpression():
        return Node(
          'IsExpression',
          span: span(expression),
          children: [expression_(expression.expression)],
          typeNode: typeNode(expression.type),
          extra: {if (expression.notOperator != null) 'negated': true},
        );

      case AsExpression():
        return Node(
          'AsExpression',
          span: span(expression),
          children: [expression_(expression.expression)],
          typeNode: typeNode(expression.type),
        );

      case AwaitExpression():
        return Node(
          'AwaitExpression',
          span: span(expression),
          children: [expression_(expression.expression)],
        );

      case SwitchExpression():
        return Node(
          'SwitchExpression',
          span: span(expression),
          children: [
            expression_(expression.expression),
            for (final switchCase in expression.cases)
              Node(
                'SwitchExpressionCase',
                span: span(switchCase),
                children: [
                  Node(
                    'Pattern',
                    span: span(switchCase.guardedPattern.pattern),
                    source: switchCase.guardedPattern.pattern.toSource(),
                  ),
                  expression_(switchCase.expression),
                ],
              ),
          ],
        );

      case PatternAssignment():
        return Node(
          'PatternAssignment',
          span: span(expression),
          children: [expression_(expression.expression)],
        );

      default:
        return unsupported(expression);
    }
  }

  /// Converts a method invocation.
  ///
  /// The target is the first child when present; `extra.has_target` lets the
  /// Elixir side tell `f(x)` from `o.f(x)` without relying on child count
  /// (which is ambiguous when there are no arguments).
  Node methodInvocation(MethodInvocation invocation) {
    final target = invocation.target;
    final children = <Node>[
      if (target != null) expression_(target),
      argumentList(invocation.argumentList),
    ];

    return Node(
      'MethodInvocation',
      span: span(invocation),
      name: invocation.methodName.name,
      children: children,
      extra: {
        'has_target': target != null,
        if (invocation.isNullAware) 'null_aware': true,
        if (invocation.isCascaded) 'cascaded': true,
        if (invocation.typeArguments != null)
          'type_arguments': invocation.typeArguments!.toSource(),
      },
    );
  }

  /// Converts an argument list.
  Node argumentList(ArgumentList list) => Node(
    'ArgumentList',
    span: span(list),
    children: [for (final argument in list.arguments) argument_(argument)],
  );

  /// Converts one argument.
  Node argument_(Argument argument) {
    switch (argument) {
      case NamedArgument():
        return Node(
          'NamedExpression',
          span: span(argument),
          name: argument.name.lexeme,
          children: [expression_(argument.argumentExpression)],
        );
      default:
        return expression_(argument as Expression);
    }
  }

  /// Converts a collection element.
  Node collectionElement(CollectionElement element) {
    switch (element) {
      case MapLiteralEntry():
        return Node(
          'MapLiteralEntry',
          span: span(element),
          children: [
            expression_(element.key),
            expression_(element.value),
          ],
        );
      case SpreadElement():
        return Node(
          'SpreadElement',
          span: span(element),
          children: [expression_(element.expression)],
          extra: {if (element.isNullAware) 'null_aware': true},
        );
      case IfElement():
        return Node(
          'IfElement',
          span: span(element),
          children: [
            expression_(element.expression),
            collectionElement(element.thenElement),
            if (element.elseElement != null)
              collectionElement(element.elseElement!),
          ],
        );
      case ForElement():
        return Node(
          'ForElement',
          span: span(element),
          children: [
            collectionElement(element.body),
          ],
        );
      case Expression():
        return expression_(element);
      default:
        return unsupported(element as AstNode);
    }
  }

  /// Converts an interpolation element.
  Node interpolationElement(InterpolationElement element) {
    switch (element) {
      case InterpolationString():
        return Node(
          'InterpolationString',
          span: span(element),
          value: element.value,
          valueType: 'string',
        );
      case InterpolationExpression():
        return Node(
          'InterpolationExpression',
          span: span(element),
          children: [expression_(element.expression)],
          extra: {
            if (element.rightBracket != null) 'braced': true,
          },
        );
      default:
        return unsupported(element as AstNode);
    }
  }

  /// Converts a type annotation into a node.
  ///
  /// Type annotations are kept opaque (`source` carries the printed type)
  /// because the Elixir side treats declared types as metadata rather than
  /// structure.
  Node typeNode(TypeAnnotation type) => Node(
    'TypeAnnotation',
    span: span(type),
    name: type.toSource(),
    source: type.toSource(),
  );

  /// Alias so the recursive calls read uniformly.
  Node expression_(Expression expression) => this.expression(expression);
}

/// A token's lexeme, or the empty string for a null token.
String lexemeOf(Token? token) => token?.lexeme ?? '';
