///|
/// Compiled LogQL RE2-compatible regular expression backed by MoonBit's linear-time `@string.Regex`.
pub struct CompiledRegex {
  source : String
  translated : String
  group_names : Array[String]
  re : @string.Regex
}

///|
/// Result of translating an RE2 pattern string into MoonBit `lexmatch` regex syntax.
#derive(Eq, Debug)
pub(all) struct TranslatedPattern {
  pattern : String
  group_names : Array[String]
}

///|
/// Translate Grafana Loki RE2 regular expression syntax into MoonBit `@string.Regex` syntax:
/// - Named capture groups `(?P<name>...)` -> `(?<name>...)` (collecting group names)
/// - Shorthand classes `\d`, `\D`, `\w`, `\W`, `\s`, `\S` -> POSIX classes `[[:digit:]]`, etc.
/// - Leading inline case-insensitive flag `(?i)...` -> `(?i:...)`
/// - Leading/trailing literal `-` inside `[...]` -> `\-` (required by MoonBit `lexmatch` spec)
pub fn translate_re2(pattern : String) -> TranslatedPattern {
  let chars : Array[Char] = []
  for ch in pattern {
    chars.push(ch)
  }
  let n = chars.length()
  let buf = StringBuilder()
  let group_names : Array[String] = []
  let mut i = 0
  let mut in_class = false
  let mut class_start = -1
  let mut wrapped_ci = false

  // Handle leading `(?i)` inline flag by wrapping the remainder in `(?i:...)`
  if n >= 4 &&
    chars[0] == '(' &&
    chars[1] == '?' &&
    chars[2] == 'i' &&
    chars[3] == ')' {
    buf.write_string("(?i:")
    wrapped_ci = true
    i = 4
  }

  while i < n {
    let ch = chars[i]
    if ch == '\\' && i + 1 < n {
      let nxt = chars[i + 1]
      if in_class {
        match nxt {
          'd' => buf.write_string("[:digit:]")
          'w' => buf.write_string("[:word:]")
          's' => buf.write_string("[:space:]")
          _ => {
            buf.write_char('\\')
            buf.write_char(nxt)
          }
        }
      } else {
        match nxt {
          'd' => buf.write_string("[[:digit:]]")
          'D' => buf.write_string("[^[:digit:]]")
          'w' => buf.write_string("[[:word:]]")
          'W' => buf.write_string("[^[:word:]]")
          's' => buf.write_string("[[:space:]]")
          'S' => buf.write_string("[^[:space:]]")
          _ => {
            buf.write_char('\\')
            buf.write_char(nxt)
          }
        }
      }
      i = i + 2
      continue
    }

    if !in_class && ch == '[' {
      in_class = true
      class_start = i
      buf.write_char('[')
      i = i + 1
      if i < n && chars[i] == '^' {
        buf.write_char('^')
        class_start = i
        i = i + 1
      }
      continue
    }

    if in_class {
      if ch == ']' && i > class_start + 1 {
        in_class = false
        buf.write_char(']')
        i = i + 1
        continue
      }
      // Escape leading or trailing literal `-` inside `[...]` per MoonBit lexmatch spec
      if ch == '-' {
        let is_first = i == class_start + 1
        let is_last = i + 1 < n && chars[i + 1] == ']'
        if is_first || is_last {
          buf.write_string("\\-")
          i = i + 1
          continue
        }
      }
      buf.write_char(ch)
      i = i + 1
      continue
    }

    // Named capture groups: `(?P<name>...)` or `(?<name>...)`
    if ch == '(' && i + 2 < n && chars[i + 1] == '?' {
      let name_start = if chars[i + 2] == 'P' &&
        i + 3 < n &&
        chars[i + 3] == '<' {
        i + 4
      } else if chars[i + 2] == '<' {
        i + 3
      } else {
        -1
      }
      if name_start != -1 {
        let mut j = name_start
        let name_buf = StringBuilder()
        while j < n && chars[j] != '>' {
          name_buf.write_char(chars[j])
          j = j + 1
        }
        if j < n && chars[j] == '>' {
          let gname = name_buf.to_string()
          if !gname.is_empty() {
            group_names.push(gname)
          }
          buf.write_string("(?<\{gname}>")
          i = j + 1
          continue
        }
      }
    }

    buf.write_char(ch)
    i = i + 1
  }

  if wrapped_ci {
    buf.write_char(')')
  }
  { pattern: buf.to_string(), group_names, }
}

///|
/// Compile an RE2 pattern for substring matching (used by `|~`, `!~`, and `| regexp`).
pub fn compile_re2(pattern : String) -> Result[CompiledRegex, String] {
  let tr = translate_re2(pattern)
  try {
    let re = @string.Regex(tr.pattern)
    Ok({
      source: pattern,
      translated: tr.pattern,
      group_names: tr.group_names,
      re,
    })
  } catch {
    err => Err("invalid regex `\{pattern}`: \{err}")
  }
}

///|
/// Compile an RE2 pattern anchored for full-string matching (used by Loki stream/label `=~` / `!~`).
pub fn compile_re2_full(pattern : String) -> Result[CompiledRegex, String] {
  let tr = translate_re2(pattern)
  let anchored = "^(?:\{tr.pattern})$"
  try {
    let re = @string.Regex(anchored)
    Ok({
      source: pattern,
      translated: anchored,
      group_names: tr.group_names,
      re,
    })
  } catch {
    err => Err("invalid regex `\{pattern}`: \{err}")
  }
}

///|
/// Return true if `text` matches this compiled regex.
pub fn CompiledRegex::is_match(self : CompiledRegex, text : String) -> Bool {
  self.re.execute(text) is Some(_)
}

///|
/// Execute this regex against `text` and return all matched named capture groups `(name, value)`.
pub fn CompiledRegex::extract_named(
  self : CompiledRegex,
  text : String,
) -> Array[(String, String)]? {
  match self.re.execute(text) {
    None => None
    Some(m) => {
      let out : Array[(String, String)] = []
      for name in self.group_names {
        match m.named_group(name) {
          Some(view) => out.push((name, view.to_owned()))
          None => ()
        }
      }
      Some(out)
    }
  }
}

///|
fn expand_replacement(m : @string.MatchResult, replacement : String) -> String {
  let chars : Array[Char] = []
  for ch in replacement {
    chars.push(ch)
  }
  let n = chars.length()
  let buf = StringBuilder()
  let mut i = 0
  while i < n {
    if chars[i] == '$' && i + 1 < n {
      let nxt = chars[i + 1]
      if nxt == '$' {
        buf.write_char('$')
        i = i + 2
        continue
      }
      if nxt == '{' {
        let mut j = i + 2
        let key_buf = StringBuilder()
        while j < n && chars[j] != '}' {
          key_buf.write_char(chars[j])
          j = j + 1
        }
        if j < n && chars[j] == '}' {
          let key = key_buf.to_string()
          match parse_group_index(key) {
            Some(idx) =>
              match m.group(idx) {
                Some(v) => buf.write_string(v.to_owned())
                None => ()
              }
            None =>
              match m.named_group(key) {
                Some(v) => buf.write_string(v.to_owned())
                None => ()
              }
          }
          i = j + 1
          continue
        }
      }
      if nxt >= '0' && nxt <= '9' {
        let mut j = i + 1
        let mut idx = 0
        while j < n && chars[j] >= '0' && chars[j] <= '9' {
          idx = idx * 10 + (chars[j].to_int() - 48)
          j = j + 1
        }
        match m.group(idx) {
          Some(v) => buf.write_string(v.to_owned())
          None => ()
        }
        i = j
        continue
      }
      if (nxt >= 'a' && nxt <= 'z') || (nxt >= 'A' && nxt <= 'Z') || nxt == '_' {
        let mut j = i + 1
        let name_buf = StringBuilder()
        while j < n &&
              (
                (chars[j] >= 'a' && chars[j] <= 'z') ||
                (chars[j] >= 'A' && chars[j] <= 'Z') ||
                (chars[j] >= '0' && chars[j] <= '9') ||
                chars[j] == '_'
              ) {
          name_buf.write_char(chars[j])
          j = j + 1
        }
        match m.named_group(name_buf.to_string()) {
          Some(v) => buf.write_string(v.to_owned())
          None => ()
        }
        i = j
        continue
      }
    }
    buf.write_char(chars[i])
    i = i + 1
  }
  buf.to_string()
}

///|
fn parse_group_index(s : String) -> Int32? {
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
/// Match `text` and expand `$1` / `${1}` / `$name` / `$$` captures in `replacement`.
/// Returns `None` if `text` does not match this regex (used by `label_replace`).
pub fn CompiledRegex::expand_match(
  self : CompiledRegex,
  text : String,
  replacement : String,
) -> String? {
  match self.re.execute(text) {
    None => None
    Some(m) => Some(expand_replacement(m, replacement))
  }
}

///|
/// Replace all regex matches in `text` expanding `$1` / `${name}` capture variables
/// (implements Loki template function `regexReplaceAll`).
pub fn CompiledRegex::replace_all(
  self : CompiledRegex,
  text : String,
  replacement : String,
) -> String {
  self.re
  .replace_by(text, fn(m) { expand_replacement(m, replacement) })
  .to_owned()
}

///|
/// Replace all regex matches in `text` with literal `replacement` without `$` expansion
/// (implements Loki template function `regexReplaceAllLiteral`).
pub fn CompiledRegex::replace_all_literal(
  self : CompiledRegex,
  text : String,
  replacement : String,
) -> String {
  self.re.replace_by(text, fn(_) { replacement }).to_owned()
}
