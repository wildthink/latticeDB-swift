/// Serializing rows back to the JSON text ``Database/matchJSON(_:parameters:)``
/// returns.
///
/// Rows now come from the native cursor, so JSON is no longer on the path of
/// ``Database/match(_:)`` and its relatives. It is written here, once, only for
/// the callers that ask for text.
extension [Row] {
  /// These rows as a JSON array of objects, each column in the order the query
  /// returned it.
  var jsonText: String {
    var text = "["
    for (index, row) in enumerated() {
      if index > 0 { text.append(",") }
      text.append("{")
      for (position, name) in row.columnNames.enumerated() {
        if position > 0 { text.append(",") }
        name.appendAsJSONString(to: &text)
        text.append(":")
        (row.columns[name] ?? .null).appendJSON(to: &text)
      }
      text.append("}")
    }
    text.append("]")
    return text
  }
}

extension JSONValue {
  /// Appends this value's JSON spelling to `text`.
  func appendJSON(to text: inout String) {
    switch self {
    case .null:
      text.append("null")
    case .bool(let value):
      text.append(value ? "true" : "false")
    case .integer(let value):
      text.append(String(value))
    case .double(let value):
      // A non-finite number has no JSON spelling. The engine's cursor is the
      // only source of these and it never yields one, since
      // `JSONValue.init(_:)` already maps them to null; this covers a tree
      // built by hand.
      text.append(value.isFinite ? String(value) : "null")
    case .string(let value):
      value.appendAsJSONString(to: &text)
    case .array(let elements):
      text.append("[")
      for (index, element) in elements.enumerated() {
        if index > 0 { text.append(",") }
        element.appendJSON(to: &text)
      }
      text.append("]")
    case .object(let members):
      text.append("{")
      // A JSON object carries no order, so sort for a stable rendering.
      for (index, name) in members.keys.sorted().enumerated() {
        if index > 0 { text.append(",") }
        name.appendAsJSONString(to: &text)
        text.append(":")
        members[name]!.appendJSON(to: &text)
      }
      text.append("}")
    }
  }
}

extension String {
  /// Appends this string to `text` as a quoted, escaped JSON string.
  fileprivate func appendAsJSONString(to text: inout String) {
    text.append("\"")
    for scalar in unicodeScalars {
      switch scalar {
      case "\"": text.append("\\\"")
      case "\\": text.append("\\\\")
      case "\u{08}": text.append("\\b")
      case "\u{0C}": text.append("\\f")
      case "\n": text.append("\\n")
      case "\r": text.append("\\r")
      case "\t": text.append("\\t")
      default:
        if scalar.value < 0x20 {
          let digits = "0123456789abcdef"
          let high = digits[digits.index(digits.startIndex, offsetBy: Int(scalar.value) / 16)]
          let low = digits[digits.index(digits.startIndex, offsetBy: Int(scalar.value) % 16)]
          text.append("\\u00\(high)\(low)")
        } else {
          text.unicodeScalars.append(scalar)
        }
      }
    }
    text.append("\"")
  }
}
