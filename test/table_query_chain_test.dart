import 'package:loxia/loxia.dart';
import 'package:loxia/src/migrations/schema.dart';
import 'package:test/test.dart';

class _RecordingEngine implements EngineAdapter {
  String? lastSql;
  List<Object?> lastParams = const [];
  final List<String> executedSql = [];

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
    return const [];
  }

  @override
  Future<int> execute(String sql, [List<Object?> params = const []]) async {
    executedSql.add(sql);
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
  group('TableQuery chain', () {
    test('builds filters, columns, ordering and limit', () async {
      final engine = _RecordingEngine();
      await TableQuery(engine, 'tb_packages', alias: 'p')
          .whereEq('index_status', 'ready')
          .whereIn('p.id', [1, 2])
          .orderBy('name')
          .limit(20)
          .columns(['p.id', 'p.name'])
          .get();

      expect(
        engine.lastSql,
        'SELECT "p"."id" AS "id", "p"."name" AS "name" '
        'FROM "tb_packages" AS "p" '
        'WHERE ("p"."index_status" = \$1) AND "p"."id" IN (\$2, \$3) '
        'ORDER BY "p"."name" ASC LIMIT 20',
      );
      expect(engine.lastParams, ['ready', 1, 2]);
    });

    test('count and exists reuse the same filters', () async {
      final engine = _RecordingEngine();
      await TableQuery(
        engine,
        'tb_packages',
        alias: 'p',
      ).whereILike('name', '%http%').count();

      expect(engine.lastSql, contains('COUNT(*)'));
      expect(engine.lastSql, contains('WHERE ("p"."name" ILIKE \$1)'));
      expect(engine.lastParams, ['%http%']);
    });

    test('update and delete use chained filters', () async {
      final engine = _RecordingEngine();
      await TableQuery(
        engine,
        'tb_packages',
      ).whereEq('name', 'http').update({'index_status': 'pending'});
      await TableQuery(engine, 'tb_packages').whereEq('name', 'http').delete();

      expect(engine.executedSql.first, contains('UPDATE "tb_packages"'));
      expect(engine.executedSql.first, contains('WHERE ("t"."name" = \$2)'));
      expect(engine.executedSql.last, contains('DELETE FROM "tb_packages"'));
    });
  });
}
