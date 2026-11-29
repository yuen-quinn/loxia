import 'dart:convert';

class OrderBy {
  final String field;
  final bool ascending;

  /// Optional expression ordering, for example a vector distance or
  /// `similarity(...)`. When present, [field] is empty.
  final SqlExpression? expression;

  final bool nullsLast;

  const OrderBy(this.field, {this.ascending = true, this.nullsLast = false})
    : expression = null;

  const OrderBy.expression(
    SqlExpression this.expression, {
    this.ascending = true,
    this.nullsLast = false,
  }) : field = '';
}

/// Quotes an ORDER BY field, qualifying bare column names with [alias].
///
/// Fields that already carry a table alias (`p.name`) are used as-is;
/// prefixing them again would produce an invalid `"p"."p"."name"` reference.
String quoteOrderByField(String alias, String field) {
  final trimmed = field.trim();
  if (trimmed.contains('.')) return quoteSqlIdentifier(trimmed);
  return '${quoteSqlIdentifier(alias)}.${quoteSqlIdentifier(trimmed)}';
}

/// Quotes a SQL identifier, preserving `table.column` and `*` forms.
String quoteSqlIdentifier(String identifier) {
  final trimmed = identifier.trim();
  if (trimmed.isEmpty) return trimmed;
  if (trimmed == '*') return '*';
  if (trimmed.endsWith('.*')) {
    final table = trimmed.substring(0, trimmed.length - 2);
    return '${quoteSqlIdentifier(table)}.*';
  }
  final dot = trimmed.lastIndexOf('.');
  if (dot > 0) {
    return '${quoteSqlIdentifier(trimmed.substring(0, dot))}.'
        '${quoteSqlIdentifier(trimmed.substring(dot + 1))}';
  }
  return '"${trimmed.replaceAll('"', '""')}"';
}

/// A SQL expression that can be used in SELECT, WHERE, HAVING, ORDER BY and
/// UPDATE assignments.
///
/// Expressions are rendered by the ORM; application code never concatenates
/// values into SQL. Values are always bound as parameters.
class SqlExpression implements WhereExpression {
  const SqlExpression(this._render);

  final String Function(
    String alias,
    List<Object?> params,
    String Function(int index) placeholderForIndex,
  )
  _render;

  /// A quoted column, optionally qualified with a table alias.
  factory SqlExpression.column(String column) {
    return SqlExpression((_, __, ___) => quoteSqlIdentifier(column));
  }

  /// A bound literal value.
  factory SqlExpression.value(Object? value) {
    return SqlExpression((_, params, placeholderForIndex) {
      params.add(value);
      return placeholderForIndex(params.length);
    });
  }

  /// A function call, for example `lower(...)` or `COALESCE(...)`.
  factory SqlExpression.function(String name, List<SqlExpression> arguments) {
    return SqlExpression((alias, params, placeholderForIndex) {
      final rendered = arguments
          .map(
            (arg) => arg.toSql(
              alias,
              params,
              placeholderForIndex: placeholderForIndex,
            ),
          )
          .join(', ');
      return '$name($rendered)';
    });
  }

  /// A function call with named SQL arguments, for example
  /// `make_interval(secs => 30)`.
  factory SqlExpression.namedFunction(
    String name,
    Map<String, SqlExpression> arguments,
  ) {
    return SqlExpression((alias, params, placeholderForIndex) {
      final rendered = arguments.entries
          .map(
            (entry) =>
                '${entry.key} => '
                '${entry.value.toSql(alias, params, placeholderForIndex: placeholderForIndex)}',
          )
          .join(', ');
      return '$name($rendered)';
    });
  }

  /// `CASE WHEN condition THEN then [ELSE otherwise] END`.
  factory SqlExpression.caseWhen({
    required WhereExpression condition,
    required SqlExpression then,
    SqlExpression? otherwise,
  }) {
    return SqlExpression((alias, params, placeholderForIndex) {
      final when = condition.toSql(
        alias,
        params,
        placeholderForIndex: placeholderForIndex,
      );
      final thenSql = then.toSql(
        alias,
        params,
        placeholderForIndex: placeholderForIndex,
      );
      final elseSql = otherwise?.toSql(
        alias,
        params,
        placeholderForIndex: placeholderForIndex,
      );
      return 'CASE WHEN $when THEN $thenSql'
          '${elseSql == null ? '' : ' ELSE $elseSql'} END';
    });
  }

  /// `EXTRACT(part FROM expression)`.
  factory SqlExpression.extract(String part, SqlExpression expression) {
    return SqlExpression((alias, params, placeholderForIndex) {
      final value = expression.toSql(
        alias,
        params,
        placeholderForIndex: placeholderForIndex,
      );
      return 'EXTRACT($part FROM $value)';
    });
  }

  /// A PostgreSQL interval literal.
  factory SqlExpression.interval(Duration duration) {
    final seconds = duration.inSeconds;
    return SqlExpression.raw("interval '$seconds seconds'");
  }

  /// A PostgreSQL interval with explicit integer fields.
  factory SqlExpression.postgresInterval({
    int years = 0,
    int months = 0,
    int days = 0,
    int hours = 0,
    int minutes = 0,
    int seconds = 0,
  }) {
    final parts = <String>[
      if (years != 0) '$years years',
      if (months != 0) '$months months',
      if (days != 0) '$days days',
      if (hours != 0) '$hours hours',
      if (minutes != 0) '$minutes minutes',
      if (seconds != 0) '$seconds seconds',
    ];
    return SqlExpression.raw("interval '${parts.join(' ')}'");
  }

  /// A binary operation, for example `a + b` or `a LIKE b`.
  factory SqlExpression.binary(
    SqlExpression left,
    String operator,
    SqlExpression right,
  ) {
    return SqlExpression((alias, params, placeholderForIndex) {
      final leftSql = left.toSql(
        alias,
        params,
        placeholderForIndex: placeholderForIndex,
      );
      final rightSql = right.toSql(
        alias,
        params,
        placeholderForIndex: placeholderForIndex,
      );
      return '($leftSql $operator $rightSql)';
    });
  }

  /// Raw SQL with `?` markers for the supplied values.
  ///
  /// This is an ORM-level escape hatch for database features the typed helpers
  /// do not cover yet (full-text search, JSONB operators, ...). Values are still
  /// bound as parameters, never interpolated.
  factory SqlExpression.raw(String sql, [List<Object?> values = const []]) {
    return SqlExpression((_, params, placeholderForIndex) {
      var index = 0;
      return sql.replaceAllMapped(RegExp(r'\?'), (match) {
        if (index >= values.length) {
          throw StateError('Not enough values for SQL expression: $sql');
        }
        params.add(values[index++]);
        return placeholderForIndex(params.length);
      });
    });
  }

  /// The `EXCLUDED` row available in `ON CONFLICT DO UPDATE`.
  factory SqlExpression.excluded(String column) =>
      SqlExpression.raw('EXCLUDED.${quoteSqlIdentifier(column)}');

  /// `COUNT(*)`.
  factory SqlExpression.countAll() => SqlExpression.raw('COUNT(*)');

  /// `COUNT(expression)`.
  factory SqlExpression.countOf(SqlExpression expression) =>
      SqlExpression.function('COUNT', [expression]);

  /// A JSONB parameter. Maps and lists are JSON encoded by the ORM.
  factory SqlExpression.json(Object? value) => SqlExpression.raw('?::jsonb', [
    value is String ? value : jsonEncode(value),
  ]);

  /// A pgvector parameter encoded as its textual literal.
  factory SqlExpression.vector(List<double> value) => SqlExpression.raw(
    '?::vector',
    ['[${value.map((item) => item.toString()).join(',')}]'],
  );

  /// Renders this expression and assigns it [alias] in a SELECT list.
  SqlColumn as(String alias) => SqlColumn(this, alias: alias);

  SqlExpression eq(Object? value) => value == null
      ? isNull()
      : SqlExpression.binary(this, '=', SqlExpression.value(value));

  SqlExpression neq(Object? value) => value == null
      ? isNotNull()
      : SqlExpression.binary(this, '<>', SqlExpression.value(value));

  SqlExpression gt(Object? value) =>
      SqlExpression.binary(this, '>', SqlExpression.value(value));

  SqlExpression gte(Object? value) =>
      SqlExpression.binary(this, '>=', SqlExpression.value(value));

  SqlExpression lt(Object? value) =>
      SqlExpression.binary(this, '<', SqlExpression.value(value));

  SqlExpression lte(Object? value) =>
      SqlExpression.binary(this, '<=', SqlExpression.value(value));

  SqlExpression eqExpr(SqlExpression other) =>
      SqlExpression.binary(this, '=', other);

  SqlExpression neqExpr(SqlExpression other) =>
      SqlExpression.binary(this, '<>', other);

  SqlExpression isDistinctFrom(SqlExpression other) =>
      SqlExpression.binary(this, 'IS DISTINCT FROM', other);

  SqlExpression gtExpr(SqlExpression other) =>
      SqlExpression.binary(this, '>', other);

  SqlExpression gteExpr(SqlExpression other) =>
      SqlExpression.binary(this, '>=', other);

  SqlExpression ltExpr(SqlExpression other) =>
      SqlExpression.binary(this, '<', other);

  SqlExpression lteExpr(SqlExpression other) =>
      SqlExpression.binary(this, '<=', other);

  SqlExpression like(Object? value) =>
      SqlExpression.binary(this, 'LIKE', SqlExpression.value(value));

  SqlExpression ilike(Object? value) =>
      SqlExpression.binary(this, 'ILIKE', SqlExpression.value(value));

  SqlExpression isNull() => SqlExpression((alias, params, ph) {
    final sql = toSql(alias, params, placeholderForIndex: ph);
    return '($sql) IS NULL';
  });

  SqlExpression isNotNull() => SqlExpression((alias, params, ph) {
    final sql = toSql(alias, params, placeholderForIndex: ph);
    return '($sql) IS NOT NULL';
  });

  SqlExpression inList(Iterable<Object?> values) {
    final list = values.toList(growable: false);
    return SqlExpression((alias, params, ph) {
      if (list.isEmpty) return '1 = 0';
      final column = toSql(alias, params, placeholderForIndex: ph);
      final bound = list
          .map((value) {
            params.add(value);
            return ph(params.length);
          })
          .join(', ');
      return '$column IN ($bound)';
    });
  }

  SqlExpression notInList(Iterable<Object?> values) => inList(values).not();

  SqlExpression and(WhereExpression other) =>
      SqlExpression((alias, params, ph) {
        final left = toSql(alias, params, placeholderForIndex: ph);
        final right = other.toSql(alias, params, placeholderForIndex: ph);
        return '($left) AND ($right)';
      });

  SqlExpression or(WhereExpression other) => SqlExpression((alias, params, ph) {
    final left = toSql(alias, params, placeholderForIndex: ph);
    final right = other.toSql(alias, params, placeholderForIndex: ph);
    return '($left) OR ($right)';
  });

  SqlExpression not() => SqlExpression((alias, params, ph) {
    return 'NOT (${toSql(alias, params, placeholderForIndex: ph)})';
  });

  /// `expression -> key` (JSONB field).
  SqlExpression jsonGet(String key) =>
      SqlExpression.binary(this, '->', SqlExpression.value(key));

  /// `expression ->> key` (JSONB field as text).
  SqlExpression jsonGetText(String key) =>
      SqlExpression.binary(this, '->>', SqlExpression.value(key));

  /// `expression::jsonb @> value::jsonb`.
  SqlExpression jsonContains(Object? value) =>
      SqlExpression.binary(cast('jsonb'), '@>', SqlExpression.json(value));

  /// Vector distance (`cosine`, `l2` or inner product).
  SqlExpression distance(
    List<double> vector, {
    VectorDistance metric = VectorDistance.cosine,
  }) {
    final literal = '[${vector.map((value) => value.toString()).join(',')}]';
    return SqlExpression((alias, params, placeholderForIndex) {
      final column = toSql(
        alias,
        params,
        placeholderForIndex: placeholderForIndex,
      );
      params.add(literal);
      final placeholder = placeholderForIndex(params.length);
      return '($column ${metric.operator} $placeholder::vector)';
    });
  }

  SqlExpression cosineDistance(List<double> vector) =>
      distance(vector, metric: VectorDistance.cosine);

  SqlExpression l2Distance(List<double> vector) =>
      distance(vector, metric: VectorDistance.l2);

  SqlExpression innerProduct(List<double> vector) =>
      distance(vector, metric: VectorDistance.innerProduct);

  /// Casts the expression, e.g. `.cast('float8')`.
  SqlExpression cast(String type) => SqlExpression((alias, params, ph) {
    return '(${toSql(alias, params, placeholderForIndex: ph)})::$type';
  });

  SqlExpression operator +(SqlExpression other) =>
      SqlExpression.binary(this, '+', other);

  SqlExpression operator -(SqlExpression other) =>
      SqlExpression.binary(this, '-', other);

  SqlExpression operator *(SqlExpression other) =>
      SqlExpression.binary(this, '*', other);

  SqlExpression operator /(SqlExpression other) =>
      SqlExpression.binary(this, '/', other);

  @override
  String toSql(
    String alias,
    List<Object?> params, {
    String Function(int index)? placeholderForIndex,
  }) {
    return _render(alias, params, placeholderForIndex ?? ((_) => '?'));
  }
}

/// A projected expression with an optional output alias.
class SqlColumn {
  const SqlColumn(this.expression, {this.alias});

  final SqlExpression expression;
  final String? alias;

  String toSql(
    String alias,
    List<Object?> params,
    String Function(int index) placeholderForIndex,
  ) {
    final sql = expression.toSql(
      alias,
      params,
      placeholderForIndex: placeholderForIndex,
    );
    final outputAlias = this.alias;
    if (outputAlias == null || outputAlias.isEmpty) return sql;
    return '$sql AS ${quoteSqlIdentifier(outputAlias)}';
  }
}

enum QueryJoinType { inner, left }

/// An explicit join between two tables.
class QueryJoin {
  const QueryJoin({
    required this.table,
    required this.alias,
    required this.leftColumn,
    required this.rightColumn,
    this.type = QueryJoinType.inner,
  });

  final String table;
  final String alias;

  /// Qualified column on either side, for example `t.id` or `s.package_name`.
  final String leftColumn;
  final String rightColumn;
  final QueryJoinType type;

  String toSql({
    List<Object?>? params,
    String Function(int index)? placeholderForIndex,
  }) {
    final keyword = type == QueryJoinType.left ? 'LEFT JOIN' : 'INNER JOIN';
    return '$keyword ${quoteSqlIdentifier(table)} AS ${quoteSqlIdentifier(alias)} '
        'ON ${quoteSqlIdentifier(leftColumn)} = ${quoteSqlIdentifier(rightColumn)}';
  }
}

/// Base interface for any WHERE fragment.
abstract class WhereExpression {
  /// Returns the SQL fragment or `null` if no conditions were provided.
  String? toSql(
    String alias,
    List<Object?> params, {
    String Function(int index)? placeholderForIndex,
  });
}

class RelationJoinSpec {
  const RelationJoinSpec({
    required this.alias,
    required this.tableName,
    required this.localAlias,
    required this.localColumn,
    required this.foreignColumn,
    required this.joinType,
  });

  final String alias;
  final String tableName;
  final String localAlias;
  final String localColumn;
  final String foreignColumn;
  final JoinType joinType;
}

enum JoinType { left, inner }

class QueryRuntimeContext {
  QueryRuntimeContext({required this.rootAlias});

  final String rootAlias;
  final Map<String, RelationJoinSpec> _joins = {};

  void ensureJoin(RelationJoinSpec spec) {
    _joins.putIfAbsent(spec.alias, () => spec);
  }

  List<RelationJoinSpec> get joins => _joins.values.toList(growable: false);
}

abstract class QueryFieldsContext<E> {
  const QueryFieldsContext([this.runtimeContext, this.alias]);

  final QueryRuntimeContext? runtimeContext;
  final String? alias;

  QueryFieldsContext<E> bind(QueryRuntimeContext runtime, String alias);

  String get currentAlias {
    final resolved = alias ?? runtimeContext?.rootAlias;
    if (resolved == null) {
      throw StateError('QueryFieldsContext is not bound to a runtime.');
    }
    return resolved;
  }

  QueryRuntimeContext get runtimeOrThrow {
    final value = runtimeContext;
    if (value == null) {
      throw StateError('QueryFieldsContext is not bound to a runtime.');
    }
    return value;
  }

  QueryField<T> field<T>(String name) => QueryField<T>(name, currentAlias);

  String ensureRelationJoin({
    required String relationName,
    required String targetTableName,
    required String localColumn,
    required String foreignColumn,
    JoinType joinType = JoinType.left,
  }) {
    final runtime = runtimeOrThrow;
    final parentAlias = currentAlias;
    final alias = _composeRelationAlias(parentAlias, relationName);
    runtime.ensureJoin(
      RelationJoinSpec(
        alias: alias,
        tableName: targetTableName,
        localAlias: parentAlias,
        localColumn: localColumn,
        foreignColumn: foreignColumn,
        joinType: joinType,
      ),
    );
    return alias;
  }

  /// Ensures a join from a specific alias (e.g., a join table) to a target table.
  /// Used for ManyToMany relations where we need to join through an intermediate table.
  String ensureRelationJoinFrom({
    required String fromAlias,
    required String relationName,
    required String targetTableName,
    required String localColumn,
    required String foreignColumn,
    JoinType joinType = JoinType.left,
  }) {
    final runtime = runtimeOrThrow;
    final alias = _composeRelationAlias(currentAlias, relationName);
    runtime.ensureJoin(
      RelationJoinSpec(
        alias: alias,
        tableName: targetTableName,
        localAlias: fromAlias,
        localColumn: localColumn,
        foreignColumn: foreignColumn,
        joinType: joinType,
      ),
    );
    return alias;
  }

  String _composeRelationAlias(String parentAlias, String relationName) =>
      '${parentAlias}_$relationName';
}

typedef QueryPredicate<E> =
    WhereExpression Function(QueryFieldsContext<E> context);

abstract class QueryBuilder<E> {
  const QueryBuilder();

  factory QueryBuilder.from(QueryPredicate<E> builder) = _LambdaQueryBuilder<E>;

  WhereExpression build(QueryFieldsContext<E> context);

  WhereExpression call(QueryFieldsContext<E> context) => build(context);

  String? toSql(
    QueryFieldsContext<E> context,
    List<Object?> params, {
    String Function(int index)? placeholderForIndex,
  }) => build(context).toSql(
    context.currentAlias,
    params,
    placeholderForIndex: placeholderForIndex,
  );
}

class _LambdaQueryBuilder<E> extends QueryBuilder<E> {
  const _LambdaQueryBuilder(this._builder);

  final QueryPredicate<E> _builder;

  @override
  WhereExpression build(QueryFieldsContext<E> context) => _builder(context);
}

QueryBuilder<E> queryWhere<E>(QueryPredicate<E> builder) =>
    QueryBuilder<E>.from(builder);

extension WhereExpressionComposer on WhereExpression {
  WhereExpression and(WhereExpression other) =>
      _CompositeWhere._from(_LogicalOperator.and, this, other);

  WhereExpression or(WhereExpression other) =>
      _CompositeWhere._from(_LogicalOperator.or, this, other);

  WhereExpression not() => _NotWhere(this);
}

enum _LogicalOperator { and, or }

class _CompositeWhere implements WhereExpression {
  const _CompositeWhere(this._operator, this._expressions);

  final _LogicalOperator _operator;
  final List<WhereExpression> _expressions;

  static WhereExpression _from(
    _LogicalOperator op,
    WhereExpression left,
    WhereExpression right,
  ) {
    final parts = <WhereExpression>[];

    void collect(WhereExpression expr) {
      if (expr is _CompositeWhere && expr._operator == op) {
        parts.addAll(expr._expressions);
        return;
      }
      parts.add(expr);
    }

    collect(left);
    collect(right);
    return _CompositeWhere(op, parts);
  }

  @override
  String? toSql(
    String alias,
    List<Object?> params, {
    String Function(int index)? placeholderForIndex,
  }) {
    final clauses = <String>[];
    for (final expr in _expressions) {
      final sql = expr.toSql(
        alias,
        params,
        placeholderForIndex: placeholderForIndex,
      );
      if (sql != null && sql.isNotEmpty) {
        clauses.add(sql);
      }
    }
    if (clauses.isEmpty) return null;
    if (clauses.length == 1) return clauses.single;
    final joiner = _operator == _LogicalOperator.and ? ' AND ' : ' OR ';
    return clauses.map((c) => '($c)').join(joiner);
  }
}

class _NotWhere implements WhereExpression {
  const _NotWhere(this._inner);

  final WhereExpression _inner;

  @override
  String? toSql(
    String alias,
    List<Object?> params, {
    String Function(int index)? placeholderForIndex,
  }) {
    final sql = _inner.toSql(
      alias,
      params,
      placeholderForIndex: placeholderForIndex,
    );
    if (sql == null || sql.isEmpty) return null;
    return 'NOT ($sql)';
  }
}

class QueryField<T> {
  const QueryField(this._column, this._alias);

  final String _column;
  final String _alias;

  ColumnPredicate<T> equals(T value) => ColumnPredicate<T>._(
    _alias,
    _column,
    WhereCondition<T>._(_WhereConditionKind.equals, value: value),
  );

  WhereExpression equalsField<S>(QueryField<S> other) =>
      _compareWith(other, '=');

  WhereExpression differsFromField<S>(QueryField<S> other) =>
      _compareWith(other, '<>');

  WhereExpression isSmallerThan<S>(QueryField<S> other) =>
      _compareWith(other, '<');

  WhereExpression isSmallerOrEqualThan<S>(QueryField<S> other) =>
      _compareWith(other, '<=');

  WhereExpression isGreaterThan<S>(QueryField<S> other) =>
      _compareWith(other, '>');

  WhereExpression isGreaterOrEqualThan<S>(QueryField<S> other) =>
      _compareWith(other, '>=');

  ColumnPredicate<T> notEquals(T value) => ColumnPredicate<T>._(
    _alias,
    _column,
    WhereCondition<T>._(_WhereConditionKind.notEquals, value: value),
  );

  ColumnPredicate<T> greaterThan(T value) => ColumnPredicate<T>._(
    _alias,
    _column,
    WhereCondition<T>._(_WhereConditionKind.greaterThan, value: value),
  );

  ColumnPredicate<T> greaterOrEqual(T value) => ColumnPredicate<T>._(
    _alias,
    _column,
    WhereCondition<T>._(_WhereConditionKind.greaterOrEqual, value: value),
  );

  ColumnPredicate<T> lessThan(T value) => ColumnPredicate<T>._(
    _alias,
    _column,
    WhereCondition<T>._(_WhereConditionKind.lessThan, value: value),
  );

  ColumnPredicate<T> lessOrEqual(T value) => ColumnPredicate<T>._(
    _alias,
    _column,
    WhereCondition<T>._(_WhereConditionKind.lessOrEqual, value: value),
  );

  ColumnPredicate<T> isNull() => ColumnPredicate<T>._(
    _alias,
    _column,
    WhereCondition<T>._(_WhereConditionKind.isNull),
  );

  ColumnPredicate<T> isNotNull() => ColumnPredicate<T>._(
    _alias,
    _column,
    WhereCondition<T>._(_WhereConditionKind.isNotNull),
  );

  ColumnPredicate<T> inList(List<T?> values) => ColumnPredicate<T>._(
    _alias,
    _column,
    WhereCondition<T>._(_WhereConditionKind.inList, values: values),
  );

  WhereExpression _compareWith<S>(QueryField<S> other, String operator) =>
      _ColumnComparisonPredicate(
        _alias,
        _column,
        other._alias,
        other._column,
        operator,
      );

  /// The quoted reference for this field, including the table alias.
  String get columnRef =>
      '${quoteSqlIdentifier(_alias)}.'
      '${quoteSqlIdentifier(_column)}';

  /// This field as a projection expression.
  SqlExpression get asExpression => SqlExpression.column('$_alias.$_column');

  SqlExpression cast(String type) => asExpression.cast(type);

  SqlExpression count() => SqlExpression.function('COUNT', [asExpression]);

  SqlExpression countDistinct() => SqlExpression.raw(
    'COUNT(DISTINCT ${quoteSqlIdentifier(_alias)}.'
    '${quoteSqlIdentifier(_column)})',
  );

  /// `COALESCE(field, value)`.
  SqlExpression coalesce(Object? fallback) => SqlExpression.function(
    'COALESCE',
    [asExpression, SqlExpression.value(fallback)],
  );

  /// Compares this field with an expression instead of a literal.
  SqlExpression equalsExpression(SqlExpression other) =>
      SqlExpression.binary(asExpression, '=', other);
}

extension QueryFieldNumAggregates<T extends num> on QueryField<T> {
  SqlExpression get sum => SqlExpression.function('SUM', [asExpression]);

  SqlExpression get avg => SqlExpression.function('AVG', [asExpression]);

  SqlExpression get min => SqlExpression.function('MIN', [asExpression]);

  SqlExpression get max => SqlExpression.function('MAX', [asExpression]);
}

extension QueryFieldNullableNumAggregates<T extends num> on QueryField<T?> {
  SqlExpression get sum => SqlExpression.function('SUM', [asExpression]);

  SqlExpression get avg => SqlExpression.function('AVG', [asExpression]);

  SqlExpression get min => SqlExpression.function('MIN', [asExpression]);

  SqlExpression get max => SqlExpression.function('MAX', [asExpression]);
}

extension QueryFieldStringExpressions on QueryField<String> {
  SqlExpression get lower => SqlExpression.function('LOWER', [asExpression]);

  SqlExpression get upper => SqlExpression.function('UPPER', [asExpression]);

  SqlExpression get trim => SqlExpression.function('TRIM', [asExpression]);

  SqlExpression get length =>
      SqlExpression.function('CHAR_LENGTH', [asExpression]);
}

extension QueryFieldNullableStringExpressions on QueryField<String?> {
  SqlExpression get lower => SqlExpression.function('LOWER', [asExpression]);

  SqlExpression get upper => SqlExpression.function('UPPER', [asExpression]);

  SqlExpression get trim => SqlExpression.function('TRIM', [asExpression]);

  SqlExpression get length =>
      SqlExpression.function('CHAR_LENGTH', [asExpression]);
}

/// Vector comparison operators supported by pgvector.
enum VectorDistance {
  /// Cosine distance (`<=>`): `0` means identical direction.
  cosine('<=>'),

  /// Euclidean distance (`<->`).
  l2('<->'),

  /// Negative inner product (`<#>`); smaller is more similar.
  innerProduct('<#>');

  const VectorDistance(this.operator);

  final String operator;
}

extension QueryFieldVectorExpressions on QueryField<List<double>> {
  SqlExpression distance(
    List<double> vector, {
    VectorDistance metric = VectorDistance.cosine,
  }) {
    final literal = _vectorLiteral(vector);
    return SqlExpression.raw('($columnRef ${metric.operator} ?::vector)', [
      literal,
    ]);
  }

  SqlExpression cosineDistance(List<double> vector) =>
      distance(vector, metric: VectorDistance.cosine);

  SqlExpression l2Distance(List<double> vector) =>
      distance(vector, metric: VectorDistance.l2);

  SqlExpression innerProduct(List<double> vector) =>
      distance(vector, metric: VectorDistance.innerProduct);
}

extension QueryFieldNullableVectorExpressions on QueryField<List<double>?> {
  SqlExpression distance(
    List<double> vector, {
    VectorDistance metric = VectorDistance.cosine,
  }) {
    final literal = _vectorLiteral(vector);
    return SqlExpression.raw('($columnRef ${metric.operator} ?::vector)', [
      literal,
    ]);
  }

  SqlExpression cosineDistance(List<double> vector) =>
      distance(vector, metric: VectorDistance.cosine);

  SqlExpression l2Distance(List<double> vector) =>
      distance(vector, metric: VectorDistance.l2);

  SqlExpression innerProduct(List<double> vector) =>
      distance(vector, metric: VectorDistance.innerProduct);
}

String _vectorLiteral(List<double> vector) =>
    '[${vector.map((value) => value.toString()).join(',')}]';

extension QueryFieldNumShortcuts<T extends num> on QueryField<T> {
  ColumnPredicate<T> gt(T value) => this.greaterThan(value);
  ColumnPredicate<T> gte(T value) => this.greaterOrEqual(value);
  ColumnPredicate<T> lt(T value) => this.lessThan(value);
  ColumnPredicate<T> lte(T value) => this.lessOrEqual(value);
}

extension QueryFieldNullableNumShortcuts<T extends num> on QueryField<T?> {
  ColumnPredicate<T?> gt(T value) => this.greaterThan(value);
  ColumnPredicate<T?> gte(T value) => this.greaterOrEqual(value);
  ColumnPredicate<T?> lt(T value) => this.lessThan(value);
  ColumnPredicate<T?> lte(T value) => this.lessOrEqual(value);
}

extension QueryFieldStringOps on QueryField<String> {
  ColumnPredicate<String> like(String pattern) => ColumnPredicate<String>._(
    _alias,
    _column,
    WhereCondition<String>._(_WhereConditionKind.like, value: pattern),
  );
}

extension QueryFieldNullableStringOps on QueryField<String?> {
  ColumnPredicate<String?> like(String pattern) => ColumnPredicate<String?>._(
    _alias,
    _column,
    WhereCondition<String?>._(_WhereConditionKind.like, value: pattern),
  );
}

class ColumnPredicate<T> implements WhereExpression {
  const ColumnPredicate._(this._alias, this._column, this._condition);

  final String _alias;
  final String _column;
  final WhereCondition<T> _condition;

  @override
  String? toSql(
    String alias,
    List<Object?> params, {
    String Function(int index)? placeholderForIndex,
  }) {
    return _condition.toSql(
      _alias,
      _column,
      params,
      placeholderForIndex: placeholderForIndex,
    );
  }
}

/// Represents a typed comparison against a single column.
class WhereCondition<T> {
  const WhereCondition._(this._kind, {this.value, this.values});

  final _WhereConditionKind _kind;
  final T? value;
  final List<T?>? values;

  String toSql(
    String alias,
    String column,
    List<Object?> params, {
    String Function(int index)? placeholderForIndex,
  }) {
    final colRef = '"$alias"."$column"';
    final placeholder = placeholderForIndex ?? (_) => '?';

    String bindValue(Object? value) {
      params.add(value);
      return placeholder(params.length);
    }

    switch (_kind) {
      case _WhereConditionKind.equals:
        if (value == null) return '$colRef IS NULL';
        return '$colRef = ${bindValue(value)}';
      case _WhereConditionKind.notEquals:
        if (value == null) return '$colRef IS NOT NULL';
        return '$colRef <> ${bindValue(value)}';
      case _WhereConditionKind.greaterThan:
        return '$colRef > ${bindValue(value)}';
      case _WhereConditionKind.greaterOrEqual:
        return '$colRef >= ${bindValue(value)}';
      case _WhereConditionKind.lessThan:
        return '$colRef < ${bindValue(value)}';
      case _WhereConditionKind.lessOrEqual:
        return '$colRef <= ${bindValue(value)}';
      case _WhereConditionKind.like:
        return '$colRef LIKE ${bindValue(value)}';
      case _WhereConditionKind.isNull:
        return '$colRef IS NULL';
      case _WhereConditionKind.isNotNull:
        return '$colRef IS NOT NULL';
      case _WhereConditionKind.inList:
        final items = values ?? const [];
        if (items.isEmpty) {
          return '1 = 0';
        }
        final placeholders = items.map(bindValue).join(', ');
        return '$colRef IN ($placeholders)';
    }
  }
}

class _ColumnComparisonPredicate implements WhereExpression {
  const _ColumnComparisonPredicate(
    this._leftAlias,
    this._leftColumn,
    this._rightAlias,
    this._rightColumn,
    this._operator,
  );

  final String _leftAlias;
  final String _leftColumn;
  final String _rightAlias;
  final String _rightColumn;
  final String _operator;

  @override
  String? toSql(
    String alias,
    List<Object?> params, {
    String Function(int index)? placeholderForIndex,
  }) {
    final left = '"$_leftAlias"."$_leftColumn"';
    final right = '"$_rightAlias"."$_rightColumn"';
    return '$left $_operator $right';
  }
}

enum _WhereConditionKind {
  equals,
  notEquals,
  greaterThan,
  greaterOrEqual,
  lessThan,
  lessOrEqual,
  like,
  isNull,
  isNotNull,
  inList,
}

// Condition builders with type inference support.
WhereCondition<T> equals<T>(T? value) =>
    WhereCondition<T>._(_WhereConditionKind.equals, value: value);

WhereCondition<T> notEquals<T>(T? value) =>
    WhereCondition<T>._(_WhereConditionKind.notEquals, value: value);

WhereCondition<T> greaterThan<T>(T value) =>
    WhereCondition<T>._(_WhereConditionKind.greaterThan, value: value);

WhereCondition<T> greaterOrEqual<T>(T value) =>
    WhereCondition<T>._(_WhereConditionKind.greaterOrEqual, value: value);

WhereCondition<T> lessThan<T>(T value) =>
    WhereCondition<T>._(_WhereConditionKind.lessThan, value: value);

WhereCondition<T> lessOrEqual<T>(T value) =>
    WhereCondition<T>._(_WhereConditionKind.lessOrEqual, value: value);

WhereCondition<String> like(String pattern) =>
    WhereCondition<String>._(_WhereConditionKind.like, value: pattern);

WhereCondition<T> isNull<T>() =>
    WhereCondition<T>._(_WhereConditionKind.isNull);

WhereCondition<T> isNotNull<T>() =>
    WhereCondition<T>._(_WhereConditionKind.isNotNull);

WhereCondition<T> inList<T>(List<T?> values) =>
    WhereCondition<T>._(_WhereConditionKind.inList, values: values);

/// Simple literal condition for raw SQL (escape responsibly).
class RawWhere implements WhereExpression {
  const RawWhere(this.sql, [this.parameters = const []]);

  final String sql;
  final List<Object?> parameters;

  @override
  String? toSql(
    String alias,
    List<Object?> params, {
    String Function(int index)? placeholderForIndex,
  }) {
    params.addAll(parameters);
    return sql;
  }
}

/// Projection result containing the SQL columns and a mapper function.
class SelectProjection<P> {
  const SelectProjection({
    required this.sql,
    required this.mapper,
    this.aggregator,
  });

  final String sql;
  final P Function(Map<String, dynamic> row) mapper;

  /// Optional aggregator for collection relations. If provided, the repository
  /// should use this to aggregate rows instead of mapping each row individually.
  final List<P> Function(List<Map<String, dynamic>> rows)? aggregator;
}

/// Base class for select options that define which columns to retrieve.
///
/// [T] is the entity type, [P] is the partial entity type that will be returned.
abstract class SelectOptions<T, P> {
  const SelectOptions();

  /// Returns a new select options instance with [relations] applied.
  ///
  /// Generated selects override this to return a properly typed clone.
  /// Base implementation throws to make unsupported custom selects explicit.
  SelectOptions<T, P> withRelations(RelationsOptions<T, P>? relations) {
    throw UnsupportedError(
      '$runtimeType does not support relation injection. '
      'Override withRelations in this select class.',
    );
  }

  /// Whether this selection exposes at least one column or relation.
  bool get hasSelections;

  /// Whether this selection includes any collection relations that require row aggregation.
  bool get hasCollectionRelations => false;

  /// The name of the primary key column for aggregation purposes.
  String? get primaryKeyColumn => null;

  /// Collects the list of fields that should appear in the SELECT clause.
  void collect(
    QueryFieldsContext<T> context,
    List<SelectField> out, {
    String? path,
  });

  /// Hydrates a partial entity from a row, using the path prefix for aliased columns.
  P hydrate(Map<String, dynamic> row, {String? path});

  /// Aggregates multiple rows into a list of partial entities, grouping by primary key
  /// and collecting collection relation items.
  ///
  /// Override this in generated code to handle collection relations properly.
  List<P> aggregateRows(List<Map<String, dynamic>> rows, {String? path}) {
    // Default implementation: just hydrate each row (no aggregation)
    return rows.map((row) => hydrate(row, path: path)).toList();
  }

  /// Compiles this selection into a projection with SQL and mapper.
  SelectProjection<P> compile(QueryFieldsContext<T> context) {
    if (!hasSelections) {
      throw StateError(
        '$runtimeType does not have any selections. Enable at least one field.',
      );
    }
    final fields = <SelectField>[];
    collect(context, fields, path: null);
    final visible = fields.where((f) => f.visible).toList(growable: false);
    if (visible.isEmpty) {
      throw StateError('$runtimeType did not yield any visible columns.');
    }
    final sql = visible.map((f) => f.toSql()).join(', ');
    return SelectProjection<P>(
      sql: sql,
      mapper: (row) => hydrate(row),
      aggregator: hasCollectionRelations ? (rows) => aggregateRows(rows) : null,
    );
  }

  /// Helper to compose a column alias with a path prefix.
  String? composeAlias(String? path, String column) {
    if (path == null || path.isEmpty) return null;
    return '${path}_$column';
  }

  /// Helper to extend a path with a new segment.
  String extendPath(String? path, String segment) {
    if (path == null || path.isEmpty) return segment;
    return '${path}_$segment';
  }

  /// Helper to read a value from a row, handling aliased columns.
  Object? readValue(Map<String, dynamic> row, String column, {String? path}) {
    final key = composeAlias(path, column) ?? column;
    return row[key];
  }
}

class SelectField {
  SelectField(this.name, {this.alias, this.tableAlias, this.visible = true});

  final String name;
  final String? alias;
  final String? tableAlias;
  bool visible;

  String toSql() {
    final buffer = StringBuffer();
    final table = tableAlias;
    if (table != null && table.isNotEmpty) {
      buffer.write('"$table"."$name"');
    } else {
      buffer.write('"$name"');
    }
    final aliasName = alias;
    if (aliasName != null && aliasName.isNotEmpty && aliasName != name) {
      buffer.write(' AS "$aliasName"');
    }
    return buffer.toString();
  }
}

abstract class RelationsOptions<T, P> {
  const RelationsOptions();

  bool get hasSelections;

  void collect(
    QueryFieldsContext<T> context,
    List<SelectField> out, {
    String? path,
  });
}
