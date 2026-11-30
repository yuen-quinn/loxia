import 'query.dart';
import 'table_query.dart';

/// Fluent helpers for [TableQuery].
///
/// Add them to an existing table query:
///
/// ```dart
/// final rows = await dataSource
///     .table('tb_packages', alias: 'p')
///     .whereEq('index_status', 'ready')
///     .orderBy('name')
///     .limit(20)
///     .get(columns: ['p.id', 'p.name']);
/// ```
extension TableQueryFluent on TableQuery {
  TableQueryChain where(WhereExpression condition) =>
      TableQueryChain(this).where(condition);

  TableQueryChain whereEq(String column, Object? value) =>
      TableQueryChain(this).whereEq(column, value);

  TableQueryChain whereNeq(String column, Object? value) =>
      TableQueryChain(this).whereNeq(column, value);

  TableQueryChain whereIn(String column, Iterable<Object?> values) =>
      TableQueryChain(this).whereIn(column, values);

  TableQueryChain whereNull(String column) =>
      TableQueryChain(this).whereNull(column);

  TableQueryChain whereNotNull(String column) =>
      TableQueryChain(this).whereNotNull(column);

  TableQueryChain whereLike(String column, Object? value) =>
      TableQueryChain(this).whereLike(column, value);

  TableQueryChain whereILike(String column, Object? value) =>
      TableQueryChain(this).whereILike(column, value);

  TableQueryChain orderBy(
    String field, {
    bool ascending = true,
    bool nullsLast = false,
  }) => TableQueryChain(
    this,
  ).orderBy(field, ascending: ascending, nullsLast: nullsLast);

  TableQueryChain orderByDesc(String field, {bool nullsLast = false}) =>
      TableQueryChain(this).orderByDesc(field, nullsLast: nullsLast);

  TableQueryChain limit(int count) => TableQueryChain(this).limit(count);

  TableQueryChain offset(int count) => TableQueryChain(this).offset(count);

  TableQueryChain columns(Iterable<String> columns) =>
      TableQueryChain(this).columns(columns);

  TableQueryChain join(QueryJoin join) => TableQueryChain(this).join(join);

  TableQueryChain distinct() => TableQueryChain(this).distinct();

  TableQueryChain forUpdate({bool skipLocked = false}) =>
      TableQueryChain(this).forUpdate(skipLocked: skipLocked);
}

/// Immutable-ish builder that keeps [TableQuery]'s terminal methods.
///
/// Every method returns the same mutable builder for concise chains. Call one
/// of [get], [first], [count], [exists], [update], [updateExpressions] or
/// [delete] to execute the query.
class TableQueryChain {
  TableQueryChain(this._query);

  final TableQuery _query;
  final List<WhereExpression> _where = [];
  final List<OrderBy> _orderBy = [];
  final List<QueryJoin> _joins = [];
  final List<SqlExpression> _groupBy = [];
  final List<WhereExpression> _having = [];
  List<SqlColumn> _columns = const [];
  int? _limit;
  int? _offset;
  bool _distinct = false;
  bool _forUpdate = false;
  bool _skipLocked = false;

  TableQuery get query => _query;

  TableQueryChain where(WhereExpression condition) {
    _where.add(condition);
    return this;
  }

  TableQueryChain whereEq(String column, Object? value) =>
      where(_column(column).eq(value));

  TableQueryChain whereNeq(String column, Object? value) =>
      where(_column(column).neq(value));

  TableQueryChain whereIn(String column, Iterable<Object?> values) =>
      where(_column(column).inList(values));

  TableQueryChain whereNull(String column) => where(_column(column).isNull());

  TableQueryChain whereNotNull(String column) =>
      where(_column(column).isNotNull());

  TableQueryChain whereLike(String column, Object? value) =>
      where(_column(column).like(value));

  TableQueryChain whereILike(String column, Object? value) =>
      where(_column(column).ilike(value));

  TableQueryChain orderBy(
    String field, {
    bool ascending = true,
    bool nullsLast = false,
  }) {
    _orderBy.add(OrderBy(field, ascending: ascending, nullsLast: nullsLast));
    return this;
  }

  TableQueryChain orderByDesc(String field, {bool nullsLast = false}) =>
      orderBy(field, ascending: false, nullsLast: nullsLast);

  TableQueryChain limit(int count) {
    _limit = count;
    return this;
  }

  TableQueryChain offset(int count) {
    _offset = count;
    return this;
  }

  TableQueryChain columns(Iterable<String> columns) {
    _columns = [
      for (final column in columns) _column(column).as(_outputName(column)),
    ];
    return this;
  }

  TableQueryChain join(QueryJoin join) {
    _joins.add(join);
    return this;
  }

  TableQueryChain groupBy(SqlExpression expression) {
    _groupBy.add(expression);
    return this;
  }

  TableQueryChain having(WhereExpression condition) {
    _having.add(condition);
    return this;
  }

  TableQueryChain distinct() {
    _distinct = true;
    return this;
  }

  TableQueryChain forUpdate({bool skipLocked = false}) {
    _forUpdate = true;
    _skipLocked = skipLocked;
    return this;
  }

  Future<List<Map<String, dynamic>>> get({List<SqlColumn>? columns}) {
    return _query.select(
      columns: columns ?? _columns,
      where: _where,
      joins: _joins,
      groupBy: _groupBy,
      having: _having,
      orderBy: _orderBy,
      limit: _limit,
      offset: _offset,
      distinct: _distinct,
      forUpdate: _forUpdate,
      skipLocked: _skipLocked,
    );
  }

  Future<Map<String, dynamic>?> first({List<SqlColumn>? columns}) {
    return _query.first(
      columns: columns ?? _columns,
      where: _where,
      joins: _joins,
      groupBy: _groupBy,
      having: _having,
      orderBy: _orderBy,
      offset: _offset,
      distinct: _distinct,
      forUpdate: _forUpdate,
      skipLocked: _skipLocked,
    );
  }

  Future<int> count() =>
      _query.count(where: _where, joins: _joins, distinct: _distinct);

  Future<bool> exists() => _query.exists(where: _where, joins: _joins);

  Future<int> update(Map<String, Object?> values) =>
      _query.update(values, where: _where);

  Future<int> updateExpressions(Map<String, SqlExpression> values) =>
      _query.updateExpressions(values, where: _where);

  Future<int> delete() => _query.delete(where: _where);

  SqlExpression _column(String column) => SqlExpression.column(
    column.contains('.') ? column : '${_query.alias}.$column',
  );

  String _outputName(String column) {
    final dot = column.lastIndexOf('.');
    return dot == -1 ? column : column.substring(dot + 1);
  }
}
