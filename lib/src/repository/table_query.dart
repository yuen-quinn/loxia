import '../datasource/engine_adapter.dart';
import 'query.dart';

/// ORM-style access for tables that do not have a generated entity.
///
/// Use [EntityRepository] whenever an entity exists. This class covers small
/// supporting tables (settings, counters, raw crawl state, ...) where a single
/// surrogate primary key or generated DTO would add noise without value.
///
/// All values are parameterized; [SqlExpression] is used for database-side
/// expressions such as `now()`, JSON encoding and pgvector casts.
class TableQuery {
  TableQuery(this.engine, this.table, {this.alias = 't'});

  /// A `SELECT` without a `FROM` clause, for scalar expressions.
  factory TableQuery.expression(EngineAdapter engine) =>
      TableQuery(engine, '', alias: 't');

  final EngineAdapter engine;
  final String table;
  final String alias;

  String get _tableRef => quoteSqlIdentifier(table);
  String get _aliasRef => quoteSqlIdentifier(alias);

  /// Whether the table (or view) exists. Safe before migrations have run.
  Future<bool> tableExists() async {
    final rows = await engine.query(
      'SELECT to_regclass(?) IS NOT NULL AS present',
      [table],
    );
    return rows.isNotEmpty && rows.first['present'] == true;
  }

  /// Runs a SELECT. When [columns] is empty every column is returned.
  Future<List<Map<String, dynamic>>> select({
    List<SqlColumn> columns = const [],
    List<WhereExpression> where = const [],
    List<QueryJoin> joins = const [],
    List<SqlExpression> groupBy = const [],
    List<WhereExpression> having = const [],
    List<OrderBy> orderBy = const [],
    int? limit,
    int? offset,
    bool distinct = false,
    bool forUpdate = false,
    bool skipLocked = false,
  }) async {
    final params = <Object?>[];
    String placeholder(int index) => engine.placeholderFor(index);

    final selected = columns.isEmpty
        ? '*'
        : columns
              .map((column) => column.toSql(alias, params, placeholder))
              .join(', ');

    final buffer = StringBuffer('SELECT ');
    if (distinct) buffer.write('DISTINCT ');
    buffer.write(selected);
    if (table.isNotEmpty) {
      buffer.write(' FROM $_tableRef AS $_aliasRef');
      for (final join in joins) {
        buffer.write(
          ' ${join.toSql(params: params, placeholderForIndex: placeholder)}',
        );
      }
    }

    final conditions = where
        .map(
          (condition) =>
              condition.toSql(alias, params, placeholderForIndex: placeholder),
        )
        .where((sql) => sql != null && sql.isNotEmpty)
        .cast<String>()
        .toList(growable: false);
    if (conditions.isNotEmpty) {
      buffer.write(' WHERE ${conditions.join(' AND ')}');
    }

    if (groupBy.isNotEmpty) {
      final rendered = groupBy
          .map(
            (expr) =>
                expr.toSql(alias, params, placeholderForIndex: placeholder),
          )
          .join(', ');
      buffer.write(' GROUP BY $rendered');
    }
    if (having.isNotEmpty) {
      final rendered = having
          .map(
            (expr) =>
                expr.toSql(alias, params, placeholderForIndex: placeholder),
          )
          .join(' AND ');
      buffer.write(' HAVING $rendered');
    }
    if (orderBy.isNotEmpty) {
      final rendered = orderBy
          .map((order) {
            final direction = order.ascending ? 'ASC' : 'DESC';
            final nulls = order.nullsLast ? ' NULLS LAST' : '';
            final expression = order.expression;
            if (expression != null) {
              return '${expression.toSql(alias, params, placeholderForIndex: placeholder)} '
                  '$direction$nulls';
            }
            return '${quoteSqlIdentifier(alias)}.${quoteSqlIdentifier(order.field)} '
                '$direction$nulls';
          })
          .join(', ');
      buffer.write(' ORDER BY $rendered');
    }
    if (limit != null) buffer.write(' LIMIT $limit');
    if (offset != null) buffer.write(' OFFSET $offset');
    if (forUpdate) {
      buffer.write(' FOR UPDATE');
      if (skipLocked) buffer.write(' SKIP LOCKED');
    }
    return engine.query(buffer.toString(), params);
  }

  Future<Map<String, dynamic>?> first({
    List<SqlColumn> columns = const [],
    List<WhereExpression> where = const [],
    List<QueryJoin> joins = const [],
    List<OrderBy> orderBy = const [],
    List<SqlExpression> groupBy = const [],
    List<WhereExpression> having = const [],
    int? offset,
    bool distinct = false,
    bool forUpdate = false,
    bool skipLocked = false,
  }) async {
    final rows = await select(
      columns: columns,
      where: where,
      joins: joins,
      groupBy: groupBy,
      having: having,
      orderBy: orderBy,
      limit: 1,
      offset: offset,
      distinct: distinct,
      forUpdate: forUpdate,
      skipLocked: skipLocked,
    );
    return rows.isEmpty ? null : rows.first;
  }

  Future<int> count({
    List<WhereExpression> where = const [],
    List<QueryJoin> joins = const [],
    bool distinct = false,
  }) async {
    final row = await first(
      columns: [SqlExpression.countAll().as('c')],
      where: where,
      joins: joins,
      distinct: distinct,
    );
    return (row?['c'] as num?)?.toInt() ?? 0;
  }

  Future<bool> exists({
    List<WhereExpression> where = const [],
    List<QueryJoin> joins = const [],
  }) async {
    final row = await first(
      columns: [SqlExpression.raw('1').as('present')],
      where: where,
      joins: joins,
    );
    return row != null;
  }

  /// Inserts one row using plain values.
  Future<int> insert(Map<String, Object?> values) => insertExpressions({
    for (final entry in values.entries)
      entry.key: SqlExpression.value(entry.value),
  });

  /// Inserts one row using ORM expressions for JSON/vector/`now()` values.
  Future<int> insertExpressions(Map<String, SqlExpression> values) {
    if (values.isEmpty) {
      throw ArgumentError('Insert on $table has no values');
    }
    final params = <Object?>[];
    String placeholder(int index) => engine.placeholderFor(index);
    final columns = values.keys.map(quoteSqlIdentifier).join(', ');
    final rendered = values.values
        .map(
          (value) =>
              value.toSql(alias, params, placeholderForIndex: placeholder),
        )
        .join(', ');
    final sql = 'INSERT INTO $_tableRef ($columns) VALUES ($rendered)';
    return engine.execute(sql, params);
  }

  /// Inserts one row and returns the requested columns.
  Future<List<Map<String, dynamic>>> insertExpressionsReturning(
    Map<String, SqlExpression> values, {
    List<Object> returning = const [],
  }) {
    final params = <Object?>[];
    String placeholder(int index) => engine.placeholderFor(index);
    final columns = values.keys.map(quoteSqlIdentifier).join(', ');
    final rendered = values.values
        .map(
          (value) =>
              value.toSql(alias, params, placeholderForIndex: placeholder),
        )
        .join(', ');
    final buffer = StringBuffer()
      ..write('INSERT INTO $_tableRef ($columns) VALUES ($rendered)')
      ..write(' RETURNING ')
      ..write(_returningSql(returning, alias, params, placeholder));
    return engine.query(buffer.toString(), params);
  }

  Future<List<Map<String, dynamic>>> insertReturning(
    Map<String, Object?> values, {
    List<Object> returning = const [],
  }) {
    return insertExpressionsReturning({
      for (final entry in values.entries)
        entry.key: SqlExpression.value(entry.value),
    }, returning: returning);
  }

  /// Inserts many rows in one statement. All rows must share the same columns.
  Future<int> insertAll(Iterable<Map<String, Object?>> rows) {
    final list = rows.toList(growable: false);
    if (list.isEmpty) return Future.value(0);
    final columns = list.first.keys.toList(growable: false);
    for (final row in list) {
      if (row.length != columns.length || !columns.every(row.containsKey)) {
        throw ArgumentError('All inserted rows must use the same columns');
      }
    }
    final params = <Object?>[];
    final groups = <String>[];
    for (final row in list) {
      final placeholders = <String>[];
      for (final column in columns) {
        params.add(row[column]);
        placeholders.add(engine.placeholderFor(params.length));
      }
      groups.add('(${placeholders.join(', ')})');
    }
    final sql =
        'INSERT INTO $_tableRef (${columns.map(quoteSqlIdentifier).join(', ')}) '
        'VALUES ${groups.join(', ')}';
    return engine.execute(sql, params);
  }

  /// Inserts one row using expressions and applies `ON CONFLICT DO UPDATE`.
  Future<int> upsertExpressions(
    Map<String, SqlExpression> values, {
    required List<String> conflictColumns,
    Iterable<String>? updateColumns,
    Map<String, SqlExpression>? updateExpressions,
    WhereExpression? where,
  }) {
    if (values.isEmpty) {
      throw ArgumentError('Upsert on $table has no values');
    }
    final params = <Object?>[];
    String placeholder(int index) => engine.placeholderFor(index);
    final columns = values.keys.toList(growable: false);
    final renderedValues = columns
        .map(
          (column) => values[column]!.toSql(
            alias,
            params,
            placeholderForIndex: placeholder,
          ),
        )
        .join(', ');
    final buffer = StringBuffer()
      ..write('INSERT INTO $_tableRef ')
      ..write('(${columns.map(quoteSqlIdentifier).join(', ')}) ')
      ..write('VALUES ($renderedValues) ')
      ..write(
        'ON CONFLICT (${conflictColumns.map(quoteSqlIdentifier).join(', ')}) ',
      );

    final updates = <String, SqlExpression>{...?updateExpressions};
    for (final column
        in updateColumns ??
            columns.where((c) => !conflictColumns.contains(c))) {
      updates.putIfAbsent(
        column,
        () => SqlExpression.raw('EXCLUDED.${quoteSqlIdentifier(column)}'),
      );
    }
    if (updates.isEmpty) {
      buffer.write('DO NOTHING');
    } else {
      buffer.write('DO UPDATE SET ');
      buffer.write(
        updates.entries
            .map(
              (entry) =>
                  '${quoteSqlIdentifier(entry.key)} = '
                  '${entry.value.toSql(alias, params, placeholderForIndex: placeholder)}',
            )
            .join(', '),
      );
      if (where != null) {
        buffer.write(
          ' WHERE ${where.toSql(alias, params, placeholderForIndex: placeholder)}',
        );
      }
    }
    return engine.execute(buffer.toString(), params);
  }

  Future<List<Map<String, dynamic>>> upsertExpressionsReturning(
    Map<String, SqlExpression> values, {
    required List<String> conflictColumns,
    Iterable<String>? updateColumns,
    Map<String, SqlExpression>? updateExpressions,
    WhereExpression? where,
    List<Object> returning = const [],
  }) {
    final params = <Object?>[];
    String placeholder(int index) => engine.placeholderFor(index);
    final columns = values.keys.toList(growable: false);
    final renderedValues = columns
        .map(
          (column) => values[column]!.toSql(
            alias,
            params,
            placeholderForIndex: placeholder,
          ),
        )
        .join(', ');
    final buffer = StringBuffer()
      ..write('INSERT INTO $_tableRef ')
      ..write('(${columns.map(quoteSqlIdentifier).join(', ')}) ')
      ..write('VALUES ($renderedValues) ')
      ..write(
        'ON CONFLICT (${conflictColumns.map(quoteSqlIdentifier).join(', ')}) ',
      );
    final updates = <String, SqlExpression>{...?updateExpressions};
    for (final column
        in updateColumns ??
            columns.where((c) => !conflictColumns.contains(c))) {
      updates.putIfAbsent(
        column,
        () => SqlExpression.raw('EXCLUDED.${quoteSqlIdentifier(column)}'),
      );
    }
    if (updates.isEmpty) {
      buffer.write('DO NOTHING');
    } else {
      buffer.write('DO UPDATE SET ');
      buffer.write(
        updates.entries
            .map(
              (entry) =>
                  '${quoteSqlIdentifier(entry.key)} = '
                  '${entry.value.toSql(alias, params, placeholderForIndex: placeholder)}',
            )
            .join(', '),
      );
      if (where != null) {
        buffer.write(
          ' WHERE ${where.toSql(alias, params, placeholderForIndex: placeholder)}',
        );
      }
    }
    buffer.write(
      ' RETURNING ${_returningSql(returning, alias, params, placeholder)}',
    );
    return engine.query(buffer.toString(), params);
  }

  /// Upsert with plain values (`now()`/JSON/vector values must use
  /// [upsertExpressions]).
  Future<int> upsert(
    Map<String, Object?> values, {
    required List<String> conflictColumns,
    Iterable<String>? updateColumns,
  }) {
    return upsertExpressions(
      {
        for (final entry in values.entries)
          entry.key: SqlExpression.value(entry.value),
      },
      conflictColumns: conflictColumns,
      updateColumns: updateColumns,
    );
  }

  Future<int> update(
    Map<String, Object?> values, {
    List<WhereExpression> where = const [],
  }) {
    return updateExpressions({
      for (final entry in values.entries)
        entry.key: SqlExpression.value(entry.value),
    }, where: where);
  }

  Future<int> updateExpressions(
    Map<String, SqlExpression> values, {
    List<WhereExpression> where = const [],
  }) {
    if (values.isEmpty) return Future.value(0);
    final params = <Object?>[];
    String placeholder(int index) => engine.placeholderFor(index);
    final assignments = values.entries
        .map(
          (entry) =>
              '${quoteSqlIdentifier(entry.key)} = '
              '${entry.value.toSql(alias, params, placeholderForIndex: placeholder)}',
        )
        .join(', ');
    final buffer = StringBuffer(
      'UPDATE $_tableRef AS $_aliasRef SET $assignments',
    );
    final conditions = where
        .map(
          (condition) =>
              condition.toSql(alias, params, placeholderForIndex: placeholder),
        )
        .where((sql) => sql != null && sql.isNotEmpty)
        .cast<String>()
        .toList(growable: false);
    if (conditions.isNotEmpty) {
      buffer.write(' WHERE ${conditions.join(' AND ')}');
    }
    return engine.execute(buffer.toString(), params);
  }

  Future<List<Map<String, dynamic>>> updateExpressionsReturning(
    Map<String, SqlExpression> values, {
    List<WhereExpression> where = const [],
    List<Object> returning = const [],
  }) {
    if (values.isEmpty) return Future.value(const []);
    final params = <Object?>[];
    String placeholder(int index) => engine.placeholderFor(index);
    final assignments = values.entries
        .map(
          (entry) =>
              '${quoteSqlIdentifier(entry.key)} = '
              '${entry.value.toSql(alias, params, placeholderForIndex: placeholder)}',
        )
        .join(', ');
    final buffer = StringBuffer(
      'UPDATE $_tableRef AS $_aliasRef SET $assignments',
    );
    final conditions = where
        .map(
          (condition) =>
              condition.toSql(alias, params, placeholderForIndex: placeholder),
        )
        .where((sql) => sql != null && sql.isNotEmpty)
        .cast<String>()
        .toList(growable: false);
    if (conditions.isNotEmpty) {
      buffer.write(' WHERE ${conditions.join(' AND ')}');
    }
    buffer.write(
      ' RETURNING ${_returningSql(returning, alias, params, placeholder)}',
    );
    return engine.query(buffer.toString(), params);
  }

  String _returningSql(
    List<Object> returning,
    String alias,
    List<Object?> params,
    String Function(int index) placeholder,
  ) {
    if (returning.isEmpty) return '*';
    return returning
        .map((item) {
          if (item is SqlColumn) {
            return item.toSql(alias, params, placeholder);
          }
          return quoteSqlIdentifier(item as String);
        })
        .join(', ');
  }

  Future<int> delete({List<WhereExpression> where = const []}) {
    final params = <Object?>[];
    String placeholder(int index) => engine.placeholderFor(index);
    final buffer = StringBuffer('DELETE FROM $_tableRef AS $_aliasRef');
    final conditions = where
        .map(
          (condition) =>
              condition.toSql(alias, params, placeholderForIndex: placeholder),
        )
        .where((sql) => sql != null && sql.isNotEmpty)
        .cast<String>()
        .toList(growable: false);
    if (conditions.isNotEmpty) {
      buffer.write(' WHERE ${conditions.join(' AND ')}');
    }
    return engine.execute(buffer.toString(), params);
  }
}
