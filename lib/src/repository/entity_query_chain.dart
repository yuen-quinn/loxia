import '../entity.dart';
import '../repository/dtos.dart';
import 'entity_repository.dart';
import 'query.dart';

/// Fluent helpers for [EntityRepository].
///
/// ```dart
/// final package = await packages
///     .where(PackageQuery((q) => q.name.equals('http')))
///     .first();
/// ```
extension EntityRepositoryFluent<T extends Entity, P extends PartialEntity<T>>
    on EntityRepository<T, P> {
  EntityQueryChain<T, P> where(QueryBuilder<T> condition) =>
      EntityQueryChain<T, P>(this).where(condition);

  EntityQueryChain<T, P> orderBy(
    String field, {
    bool ascending = true,
    bool nullsLast = false,
  }) => EntityQueryChain<T, P>(
    this,
  ).orderBy(field, ascending: ascending, nullsLast: nullsLast);

  EntityQueryChain<T, P> orderByDesc(String field, {bool nullsLast = false}) =>
      EntityQueryChain<T, P>(this).orderByDesc(field, nullsLast: nullsLast);

  EntityQueryChain<T, P> limit(int count) =>
      EntityQueryChain<T, P>(this).limit(count);

  EntityQueryChain<T, P> offset(int count) =>
      EntityQueryChain<T, P>(this).offset(count);

  EntityQueryChain<T, P> includeDeleted() =>
      EntityQueryChain<T, P>(this).includeDeleted();
}

/// Chain state for entity queries.
///
/// Terminals map to the existing repository methods:
/// [get] -> `findBy`, [first] -> `findOneBy`, [paginate] -> `paginate`.
class EntityQueryChain<T extends Entity, P extends PartialEntity<T>> {
  EntityQueryChain(this._repository);

  final EntityRepository<T, P> _repository;
  QueryBuilder<T>? _where;
  final List<OrderBy> _orderBy = [];
  int? _limit;
  int? _offset;
  bool _includeDeleted = false;

  EntityQueryChain<T, P> where(QueryBuilder<T> condition) {
    _where = condition;
    return this;
  }

  EntityQueryChain<T, P> and(QueryBuilder<T> condition) {
    final current = _where;
    _where = current == null
        ? condition
        : QueryBuilder<T>.from(
            (context) => current.build(context).and(condition.build(context)),
          );
    return this;
  }

  EntityQueryChain<T, P> orderBy(
    String field, {
    bool ascending = true,
    bool nullsLast = false,
  }) {
    _orderBy.add(OrderBy(field, ascending: ascending, nullsLast: nullsLast));
    return this;
  }

  EntityQueryChain<T, P> orderByDesc(String field, {bool nullsLast = false}) =>
      orderBy(field, ascending: false, nullsLast: nullsLast);

  EntityQueryChain<T, P> limit(int count) {
    _limit = count;
    return this;
  }

  EntityQueryChain<T, P> offset(int count) {
    _offset = count;
    return this;
  }

  EntityQueryChain<T, P> includeDeleted() {
    _includeDeleted = true;
    return this;
  }

  Future<List<T>> get() => _repository.findBy(
    where: _where,
    orderBy: _orderBy,
    limit: _limit,
    offset: _offset,
    includeDeleted: _includeDeleted,
  );

  Future<T?> first() => _repository.findOneBy(
    where: _where,
    orderBy: _orderBy,
    offset: _offset,
    includeDeleted: _includeDeleted,
  );

  Future<PaginatedResult<P>> paginate({int page = 1, int pageSize = 10}) =>
      _repository.paginate(
        where: _where,
        orderBy: _orderBy,
        page: page,
        pageSize: pageSize,
      );

  Future<int> count() =>
      _repository.count(where: _where, includeDeleted: _includeDeleted);

  Future<bool> exists() async => await count() > 0;

  Future<int> delete() {
    final where = _where;
    if (where == null) {
      throw StateError('delete() requires a where() condition');
    }
    return _repository.delete(where);
  }
}
