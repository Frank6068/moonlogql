///|
fn sanitize_label_name(name : String) -> String {
  let buf = StringBuilder()
  for ch in name {
    let ok = (ch >= 'a' && ch <= 'z') ||
      (ch >= 'A' && ch <= 'Z') ||
      (ch >= '0' && ch <= '9') ||
      ch == '_'
    if ok {
      buf.write_char(ch)
    } else {
      buf.write_char('_')
    }
  }
  buf.to_string()
}

///|
fn json_scalar_to_string(v : Json) -> String? {
  match v {
    String(s) => Some(s)
    Number(n, ..) => Some(format_metric_value(n))
    True => Some("true")
    False => Some("false")
    Null | Array(_) | Object(_) => None
  }
}

///|
fn flatten_json_object(
  obj : Map[String, Json],
  prefix : String,
  out : Map[String, String],
) -> Unit {
  for k, v in obj {
    let raw_key = if prefix.is_empty() { k } else { "\{prefix}_\{k}" }
    let key = sanitize_label_name(raw_key)
    match v {
      Object(sub) => flatten_json_object(sub, key, out)
      Array(_) | Null => ()
      _ =>
        match json_scalar_to_string(v) {
          Some(s) => out[key] = s
          None => ()
        }
    }
  }
}

///|
fn split_json_path(path : String) -> Array[String] {
  let parts : Array[String] = []
  let buf = StringBuilder()
  let chars : Array[Char] = []
  for ch in path {
    chars.push(ch)
  }
  let n = chars.length()
  let mut i = 0
  while i < n {
    let ch = chars[i]
    if ch == '.' {
      let seg = buf.to_string()
      if !seg.is_empty() {
        parts.push(seg)
        buf.reset()
      }
      i = i + 1
    } else if ch == '[' {
      let seg = buf.to_string()
      if !seg.is_empty() {
        parts.push(seg)
        buf.reset()
      }
      i = i + 1
      let idx_buf = StringBuilder()
      while i < n && chars[i] != ']' {
        if chars[i] != '"' && chars[i] != '\'' {
          idx_buf.write_char(chars[i])
        }
        i = i + 1
      }
      if i < n && chars[i] == ']' {
        i = i + 1
      }
      let idx_seg = idx_buf.to_string()
      if !idx_seg.is_empty() {
        parts.push(idx_seg)
      }
    } else {
      buf.write_char(ch)
      i = i + 1
    }
  }
  let tail = buf.to_string()
  if !tail.is_empty() {
    parts.push(tail)
  }
  parts
}

///|
fn parse_nonneg_int(s : String) -> Int32? {
  if s.is_empty() {
    return None
  }
  let mut acc = 0
  for ch in s {
    if ch >= '0' && ch <= '9' {
      acc = acc * 10 + (ch.to_int() - 48)
    } else {
      return None
    }
  }
  Some(acc)
}

///|
fn lookup_json_path(root : Json, path : String) -> Json? {
  let segs = split_json_path(path)
  let mut cur = root
  for seg in segs {
    match cur {
      Object(obj) =>
        match obj.get(seg) {
          Some(next) => cur = next
          None => return None
        }
      Array(arr) =>
        match parse_nonneg_int(seg) {
          Some(idx) if idx >= 0 && idx < arr.length() => cur = arr[idx]
          _ => return None
        }
      _ => return None
    }
  }
  Some(cur)
}

///|
/// Execute the `| json` LogQL pipeline stage against a log line.
pub fn apply_json_parser(
  line : String,
  mappings : Array[@ast.LabelMapping],
  labels : Map[String, String],
) -> Unit {
  let parsed : Json = @json.parse(line) catch {
    _ => {
      labels["__error__"] = "JSONParserErr"
      return
    }
  }
  match parsed {
    Object(obj) =>
      if mappings.is_empty() {
        flatten_json_object(obj, "", labels)
      } else {
        for m in mappings {
          match lookup_json_path(parsed, m.source) {
            Some(v) =>
              match json_scalar_to_string(v) {
                Some(s) => labels[m.target] = s
                None => ()
              }
            None => ()
          }
        }
      }
    _ => labels["__error__"] = "JSONParserErr"
  }
}

///|
/// Execute the `| logfmt` LogQL pipeline stage against a log line.
pub fn apply_logfmt_parser(
  line : String,
  mappings : Array[@ast.LabelMapping],
  labels : Map[String, String],
) -> Unit {
  let chars : Array[Char] = []
  for ch in line {
    chars.push(ch)
  }
  let n = chars.length()
  let mut i = 0
  let extracted : Map[String, String] = Map([])

  while i < n {
    // Skip whitespace
    while i < n &&
          (
            chars[i] == ' ' ||
            chars[i] == '\t' ||
            chars[i] == '\r' ||
            chars[i] == '\n'
          ) {
      i = i + 1
    }
    if i >= n {
      break
    }
    // Read key
    let key_buf = StringBuilder()
    while i < n &&
          chars[i] != '=' &&
          chars[i] != ' ' &&
          chars[i] != '\t' &&
          chars[i] != '\r' &&
          chars[i] != '\n' {
      if chars[i] == '"' {
        labels["__error__"] = "LogfmtParserErr"
        return
      }
      key_buf.write_char(chars[i])
      i = i + 1
    }
    let key = key_buf.to_string()
    if key.is_empty() {
      labels["__error__"] = "LogfmtParserErr"
      return
    }
    if i < n && chars[i] == '=' {
      i = i + 1 // consume `=`
      if i < n && chars[i] == '"' {
        i = i + 1 // opening `"`
        let val_buf = StringBuilder()
        let mut closed = false
        while i < n {
          let ch = chars[i]
          if ch == '"' {
            i = i + 1
            closed = true
            break
          } else if ch == '\\' && i + 1 < n {
            let nxt = chars[i + 1]
            match nxt {
              '"' => val_buf.write_char('"')
              '\\' => val_buf.write_char('\\')
              'n' => val_buf.write_char('\n')
              'r' => val_buf.write_char('\r')
              't' => val_buf.write_char('\t')
              _ => {
                val_buf.write_char('\\')
                val_buf.write_char(nxt)
              }
            }
            i = i + 2
          } else {
            val_buf.write_char(ch)
            i = i + 1
          }
        }
        if !closed {
          labels["__error__"] = "LogfmtParserErr"
          return
        }
        extracted[key] = val_buf.to_string()
      } else {
        let val_buf = StringBuilder()
        while i < n &&
              chars[i] != ' ' &&
              chars[i] != '\t' &&
              chars[i] != '\r' &&
              chars[i] != '\n' {
          val_buf.write_char(chars[i])
          i = i + 1
        }
        extracted[key] = val_buf.to_string()
      }
    } else {
      // Bare logfmt flag key without `=`
      extracted[key] = "true"
    }
  }

  if mappings.is_empty() {
    for k, v in extracted {
      labels[sanitize_label_name(k)] = v
    }
  } else {
    for m in mappings {
      match extracted.get(m.source) {
        Some(v) => labels[m.target] = v
        None => ()
      }
    }
  }
}

///|
priv enum PatternPart {
  Lit(Array[Char])
  Cap(String)
}

///|
fn compile_pattern(pat : String) -> Array[PatternPart] {
  let chars : Array[Char] = []
  for ch in pat {
    chars.push(ch)
  }
  let n = chars.length()
  let parts : Array[PatternPart] = []
  let lit : Array[Char] = []
  let mut i = 0

  while i < n {
    if chars[i] == '<' {
      let mut j = i + 1
      let name_buf = StringBuilder()
      let mut valid_name = true
      while j < n && chars[j] != '>' {
        let c = chars[j]
        let ok = (c >= 'a' && c <= 'z') ||
          (c >= 'A' && c <= 'Z') ||
          (c >= '0' && c <= '9') ||
          c == '_'
        if !ok {
          valid_name = false
          break
        }
        name_buf.write_char(c)
        j = j + 1
      }
      if valid_name && j < n && chars[j] == '>' && j > i + 1 {
        if !lit.is_empty() {
          parts.push(Lit(lit.copy()))
          lit.clear()
        }
        parts.push(Cap(name_buf.to_string()))
        i = j + 1
        continue
      }
    }
    lit.push(chars[i])
    i = i + 1
  }
  if !lit.is_empty() {
    parts.push(Lit(lit))
  }
  parts
}

///|
fn chars_match_at(
  haystack : Array[Char],
  offset : Int32,
  needle : Array[Char],
) -> Bool {
  if offset + needle.length() > haystack.length() {
    return false
  }
  for k = 0; k < needle.length(); k = k + 1 {
    if haystack[offset + k] != needle[k] {
      return false
    }
  }
  true
}

///|
fn chars_find_from(
  haystack : Array[Char],
  start : Int32,
  needle : Array[Char],
) -> Int32 {
  let limit = haystack.length() - needle.length()
  for pos = start; pos <= limit; pos = pos + 1 {
    if chars_match_at(haystack, pos, needle) {
      return pos
    }
  }
  -1
}

///|
fn chars_slice_to_string(
  chars : Array[Char],
  start : Int32,
  end : Int32,
) -> String {
  let buf = StringBuilder()
  for i = start; i < end; i = i + 1 {
    buf.write_char(chars[i])
  }
  buf.to_string()
}

///|
/// Execute the `| pattern "<ip> - <user> ..."` LogQL pipeline stage against a log line.
pub fn apply_pattern_parser(
  line : String,
  pattern : String,
  labels : Map[String, String],
) -> Unit {
  let parts = compile_pattern(pattern)
  if parts.is_empty() {
    return
  }
  let line_chars : Array[Char] = []
  for ch in line {
    line_chars.push(ch)
  }
  let n = line_chars.length()
  let mut pos = 0
  let captured : Array[(String, String)] = []

  for idx = 0; idx < parts.length(); idx = idx + 1 {
    match parts[idx] {
      Lit(lit_chars) => {
        if !chars_match_at(line_chars, pos, lit_chars) {
          return
        }
        pos = pos + lit_chars.length()
      }
      Cap(name) =>
        if idx + 1 >= parts.length() {
          // Trailing capture takes remainder of line
          let val = chars_slice_to_string(line_chars, pos, n)
          if name != "_" {
            captured.push((name, val))
          }
          pos = n
        } else {
          match parts[idx + 1] {
            Lit(next_lit) => {
              let found = chars_find_from(line_chars, pos, next_lit)
              if found < 0 {
                return
              }
              let val = chars_slice_to_string(line_chars, pos, found)
              if name != "_" {
                captured.push((name, val))
              }
              pos = found
            }
            Cap(_) =>
              // Two adjacent captures without a literal delimiter cannot be disambiguated
              return
          }
        }
    }
  }

  for pair in captured {
    labels[pair.0] = pair.1
  }
}

///|
/// Strip ANSI CSI/escape color sequences (implements LogQL `| decolorize`).
pub fn strip_ansi(line : String) -> String {
  let chars : Array[Char] = []
  for ch in line {
    chars.push(ch)
  }
  let n = chars.length()
  let buf = StringBuilder()
  let mut i = 0
  while i < n {
    if chars[i].to_int() == 27 {
      // ESC
      i = i + 1
      if i < n && chars[i] == '[' {
        i = i + 1
        // Skip CSI parameter & intermediate bytes until final byte in 0x40..0x7E
        while i < n {
          let code = chars[i].to_int()
          i = i + 1
          if code >= 0x40 && code <= 0x7E {
            break
          }
        }
      } else if i < n {
        i = i + 1
      }
    } else {
      buf.write_char(chars[i])
      i = i + 1
    }
  }
  buf.to_string()
}

///|
fn trim_ascii(s : String) -> String {
  let chars : Array[Char] = []
  for ch in s {
    chars.push(ch)
  }
  let mut start = 0
  let mut end = chars.length()
  while start < end &&
        (
          chars[start] == ' ' ||
          chars[start] == '\t' ||
          chars[start] == '\r' ||
          chars[start] == '\n'
        ) {
    start = start + 1
  }
  while end > start &&
        (
          chars[end - 1] == ' ' ||
          chars[end - 1] == '\t' ||
          chars[end - 1] == '\r' ||
          chars[end - 1] == '\n'
        ) {
    end = end - 1
  }
  chars_slice_to_string(chars, start, end)
}

///|
fn eval_template_expr(
  expr : String,
  line : String,
  labels : Map[String, String],
) -> String {
  // Support `{{ .label }}`, `{{ .__line__ }}`, and optional pipe modifiers `| upper`, `| lower`, `| trim`
  let chars : Array[Char] = []
  for ch in expr {
    chars.push(ch)
  }
  let segments : Array[String] = []
  let seg_buf = StringBuilder()
  for ch in chars {
    if ch == '|' {
      segments.push(trim_ascii(seg_buf.to_string()))
      seg_buf.reset()
    } else {
      seg_buf.write_char(ch)
    }
  }
  segments.push(trim_ascii(seg_buf.to_string()))
  if segments.is_empty() {
    return ""
  }
  let first = segments[0]
  let mut val = if first == ".__line__" || first == "__line__" {
    line
  } else {
    let key = if first.has_prefix(".") {
      let kc : Array[Char] = []
      for ch in first {
        kc.push(ch)
      }
      chars_slice_to_string(kc, 1, kc.length())
    } else {
      first
    }
    labels.get(key).unwrap_or("")
  }
  for idx = 1; idx < segments.length(); idx = idx + 1 {
    match segments[idx] {
      "upper" | "ToUpper" => val = val.to_upper()
      "lower" | "ToLower" => val = val.to_lower()
      "trim" | "trimSpace" => val = trim_ascii(val)
      _ => ()
    }
  }
  val
}

///|
/// Render a Loki Go-template-style formatting string (`| line_format` and `| label_format`).
pub fn render_template(
  tmpl : String,
  line : String,
  labels : Map[String, String],
) -> String {
  let chars : Array[Char] = []
  for ch in tmpl {
    chars.push(ch)
  }
  let n = chars.length()
  let buf = StringBuilder()
  let mut i = 0
  while i < n {
    if chars[i] == '{' && i + 1 < n && chars[i + 1] == '{' {
      let mut j = i + 2
      let mut found = -1
      while j + 1 < n {
        if chars[j] == '}' && chars[j + 1] == '}' {
          found = j
          break
        }
        j = j + 1
      }
      if found >= 0 {
        let expr = chars_slice_to_string(chars, i + 2, found)
        buf.write_string(eval_template_expr(expr, line, labels))
        i = found + 2
        continue
      }
    }
    buf.write_char(chars[i])
    i = i + 1
  }
  buf.to_string()
}
