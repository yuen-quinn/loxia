import 'dart:convert';

/// Encodes a Dart object to a JSON string for storage in JSON columns.
Object? encodeJsonColumn(Object? value) {
  if (value == null) return null;
  return jsonEncode(value);
}

/// Decodes a database value coming from a JSON column into Dart types.
/// If the value is already a Map/List it is returned as-is.
/// Also handles PostgreSQL native array format: {val1,val2,"quoted val"}
Object? decodeJsonColumn(Object? value) {
  if (value == null) return null;
  if (value is List || value is Map) return value;
  if (value is String) {
    final trimmed = value.trim();
    // PostgreSQL array format: {val1,val2,...}
    // Distinguish from JSON object by checking for "key": pattern
    if (trimmed.startsWith('{') && trimmed.endsWith('}')) {
      // JSON objects have "key": patterns, PostgreSQL arrays don't
      if (!RegExp(r'"[^"]*"\s*:').hasMatch(trimmed)) {
        return _parsePostgresArray(trimmed);
      }
    }
    return jsonDecode(value);
  }
  return value;
}

/// Encodes a vector column value as the textual pgvector literal.
///
/// `package:postgres` sends the value to PostgreSQL, which casts it to the
/// column's `vector` type. Keeping this a String also avoids the driver
/// interpreting a `List<double>` as a PostgreSQL array.
Object? encodeVectorColumn(Object? value) {
  if (value == null) return null;
  if (value is String) return value;
  if (value is List) {
    return '[${value.map((item) => item.toString()).join(',')}]';
  }
  throw ArgumentError.value(value, 'value', 'Expected List<num> for a vector');
}

/// Decodes a pgvector value into a `List<double>`.
Object? decodeVectorColumn(Object? value) {
  if (value == null) return null;
  if (value is List) {
    return value.map((item) => (item as num).toDouble()).toList();
  }
  if (value is String) {
    final trimmed = value.trim();
    final inner = trimmed.startsWith('[') && trimmed.endsWith(']')
        ? trimmed.substring(1, trimmed.length - 1)
        : trimmed.startsWith('{') && trimmed.endsWith('}')
        ? trimmed.substring(1, trimmed.length - 1)
        : trimmed;
    if (inner.trim().isEmpty) return <double>[];
    return inner
        .split(',')
        .map((item) => double.parse(item.trim()))
        .toList(growable: false);
  }
  throw ArgumentError.value(value, 'value', 'Unsupported vector value');
}

/// Parses PostgreSQL array format: {val1,val2,"quoted, val"}
List<String> _parsePostgresArray(String value) {
  final inner = value.substring(1, value.length - 1);
  if (inner.isEmpty) return [];

  final result = <String>[];
  final buffer = StringBuffer();
  var inQuotes = false;
  var i = 0;

  while (i < inner.length) {
    final char = inner[i];

    if (char == '"' && !inQuotes) {
      inQuotes = true;
      i++;
      continue;
    }

    if (char == '"' && inQuotes) {
      // Check for escaped quote ""
      if (i + 1 < inner.length && inner[i + 1] == '"') {
        buffer.write('"');
        i += 2;
        continue;
      }
      inQuotes = false;
      i++;
      continue;
    }

    if (char == ',' && !inQuotes) {
      result.add(buffer.toString());
      buffer.clear();
      i++;
      continue;
    }

    buffer.write(char);
    i++;
  }

  // Add last element
  if (buffer.isNotEmpty || inner.endsWith(',')) {
    result.add(buffer.toString());
  }

  return result;
}
