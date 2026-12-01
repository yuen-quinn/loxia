import 'package:loxia/loxia.dart';
import 'package:loxia/src/migrations/schema.dart';
import 'package:test/test.dart';

class _RecordingEngine implements EngineAdapter {
  _RecordingEngine();

  final List<Map<String, dynamic>> rows = const [];
  String? lastSql;
  List<Object?> lastParams = const [];
  final List<String> executedSql = [];
  final List<List<Object?>> executedParams = [];

  @override
  bool get supportsAlterTableAddConstraint => true;

  @override
  String placeholderFor(int index) => '\$$index';

  @override
  Future<void> open() async {}

  @override
  Future<void> close() async {}

  @override
  Future<SchemaState> readSchema() async => SchemaState.empty();

  @override
  Future<void> executeBatch(List<ParameterizedQuery> statements) async {}

  @override
  Future<List<Map<String, dynamic>>> query(
    String sql, [
    List<Object?> params = const [],
  ]) async {
    lastSql = sql;
    lastParams = params;
    return rows;
  }

  @override
  Future<int> execute(String sql, [List<Object?> params = const []]) async {
    executedSql.add(sql);
    executedParams.add(params);
    return 1;
  }

  @override
  Future<T> transaction<T>(Future<T> Function(EngineAdapter txEngine) action) {
    return action(this);
  }

  @override
  Future<void> ensureHistoryTable() async {}

  @override
  Future<List<int>> getAppliedVersions() async => const [];

  @override
  Future<void> setVectorSearchEfSearch(int value) async {}
}

void main() {
  group('TableQuery', () {
    test('select renders joins, grouping, ordering and parameters', () async {
      final engine = _RecordingEngine();
      await TableQuery(engine, 'tb_packages', alias: 'p').select(
        columns: [
          SqlExpression.column('p.name').as('name'),
          SqlExpression.countAll().as('total'),
        ],
        joins: const [
          QueryJoin(
            table: 'tb_package_scores',
            alias: 's',
            leftColumn: 's.package_name',
            rightColumn: 'p.name',
            type: QueryJoinType.left,
          ),
        ],
        where: [SqlExpression.column('p.name').ilike('%http%')],
        groupBy: [SqlExpression.column('p.name')],
        orderBy: [OrderBy.expression(SqlExpression.column('p.name'))],
        limit: 10,
        offset: 5,
      );

      expect(
        engine.lastSql,
        contains(
          'SELECT "p"."name" AS "name", COUNT(*) AS "total" '
          'FROM "tb_packages" AS "p" '
          'LEFT JOIN "tb_package_scores" AS "s" '
          'ON "s"."package_name" = "p"."name"',
        ),
      );
      expect(engine.lastSql, contains('WHERE ("p"."name" ILIKE \$1)'));
      expect(engine.lastSql, contains('GROUP BY "p"."name"'));
      expect(engine.lastSql, contains('ORDER BY "p"."name" ASC'));
      expect(engine.lastSql, contains('LIMIT 10 OFFSET 5'));
      expect(engine.lastParams, ['%http%']);
    });

    test('orders by a qualified field without double-qualifying it', () async {
      final engine = _RecordingEngine();
      await TableQuery(engine, 'tb_packages', alias: 'p').select(
        columns: [SqlExpression.column('p.name').as('name')],
        joins: const [
          QueryJoin(
            table: 'tb_package_scores',
            alias: 's',
            leftColumn: 's.package_name',
            rightColumn: 'p.name',
            type: QueryJoinType.left,
          ),
        ],
        orderBy: [
          const OrderBy('s.granted_points', ascending: false),
          const OrderBy('p.name'),
        ],
        limit: 2,
      );

      expect(
        engine.lastSql,
        contains('ORDER BY "s"."granted_points" DESC, "p"."name" ASC'),
      );
      expect(engine.lastSql, isNot(contains('"p"."p".')));
    });

    test('vector distance expression binds the vector literal', () async {
      final engine = _RecordingEngine();
      await TableQuery(engine, 'tb_package_embeddings').select(
        columns: [
          SqlExpression.column('t.package_name').as('package_name'),
          SqlExpression.column(
            't.embedding',
          ).cosineDistance([1, 2, 3]).as('distance'),
        ],
        orderBy: [
          OrderBy.expression(
            SqlExpression.column('t.embedding').cosineDistance([1, 2, 3]),
          ),
        ],
        limit: 5,
      );

      expect(engine.lastSql, contains('"t"."embedding" <=> \$1::vector'));
      expect(engine.lastParams, ['[1.0,2.0,3.0]', '[1.0,2.0,3.0]']);
    });

    test('upsert renders ON CONFLICT with expressions', () async {
      final engine = _RecordingEngine();
      await TableQuery(engine, 'tb_usage_counters').upsertExpressions(
        {
          'user_id': SqlExpression.value('u1'),
          'feature': SqlExpression.value('search'),
          'used': SqlExpression.value(1),
        },
        conflictColumns: const ['user_id', 'feature'],
        updateColumns: const [],
        updateExpressions: {
          'used':
              SqlExpression.column('tb_usage_counters.used') +
              SqlExpression.value(1),
          'updated_at': SqlExpression.function('now', const []),
        },
      );

      final sql = engine.executedSql.single;
      expect(
        sql,
        'INSERT INTO "tb_usage_counters" ("user_id", "feature", "used") '
        'VALUES (\$1, \$2, \$3) '
        'ON CONFLICT ("user_id", "feature") DO UPDATE SET '
        '"used" = ("tb_usage_counters"."used" + \$4), '
        '"updated_at" = now()',
      );
      expect(engine.executedParams.single, ['u1', 'search', 1, 1]);
    });

    test('json and interval helpers bind parameters', () {
      final params = <Object?>[];
      final json = SqlExpression.json({
        'a': 1,
      }).toSql('t', params, placeholderForIndex: (index) => '\$$index');
      final interval = SqlExpression.postgresInterval(
        months: 1,
      ).toSql('t', params, placeholderForIndex: (index) => '\$$index');
      expect(json, '\$1::jsonb');
      expect(interval, "interval '1 months'");
      expect(params, ['{"a":1}']);
    });

    test('jsonContains encodes array values as JSON arrays', () {
      final params = <Object?>[];
      final expression = SqlExpression.column('t.tags')
          .jsonContains(['is:unlisted'])
          .toSql('t', params, placeholderForIndex: (index) => '\$$index');
      expect(expression, '(("t"."tags")::jsonb @> \$1::jsonb)');
      expect(params, ['["is:unlisted"]']);
    });
  });
}
