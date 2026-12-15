///|
test "web_api: version and demo_dataset" {
  assert_true(!@web_api.version().is_empty())
  let ds = @web_api.demo_dataset()
  assert_true(ds.contains("checkout"))
  assert_true(ds.contains("trace_id"))
}

///|
test "web_api: validate_query reports log, metric, and diagnostic errors" {
  let v1 = @web_api.validate_query("{env=\"prod\"} |= \"ERROR\" | json")
  assert_true(v1.contains("\"ok\":true"))
  assert_true(v1.contains("\"is_metric\":false"))

  let v2 = @web_api.validate_query(
    "sum by (service) (rate({env=\"prod\"} [5m]))",
  )
  assert_true(v2.contains("\"ok\":true"))
  assert_true(v2.contains("\"is_metric\":true"))

  let v3 = @web_api.validate_query(
    "quantile_over_time(1.5, {env=\"prod\"} [5m])",
  )
  assert_true(v3.contains("\"ok\":false"))
  assert_true(v3.contains("\"phase\":\"validator\""))
}

///|
test "web_api: run_query executes log, metric, scalar, and error paths" {
  let ds = @web_api.demo_dataset()
  let r1 = @web_api.run_query(
    ds, "{env=\"prod\", service=\"checkout\"} |= \"ERROR\" | json | client_ip == ip(\"10.0.0.0/8\") | line_format \"[{{.trace_id}}] {{.status}} {{.msg}}\"",
    "",
  )
  assert_true(r1.contains("\"ok\":true"))
  assert_true(r1.contains("\"result_type\":\"streams\""))
  assert_true(r1.contains("tr-902"))

  let r2 = @web_api.run_query(
    ds, "sum by (region) (count_over_time({env=\"prod\"} |= \"ERROR\" [5m]))", "1700000120000000000",
  )
  assert_true(r2.contains("\"ok\":true"))
  assert_true(r2.contains("\"result_type\":\"vector\""))
  assert_true(r2.contains("us-east"))

  let r3 = @web_api.run_query(ds, "42", "")
  assert_true(r3.contains("\"result_type\":\"scalar\""))

  let bad_json = @web_api.run_query("{bad", "{env=\"prod\"}", "")
  assert_true(bad_json.contains("\"ok\":false"))
  let bad_q = @web_api.run_query(ds, "{env=", "")
  assert_true(bad_q.contains("\"ok\":false"))
}

///|
test "web_api: run_query_range executes matrix query and validates timestamps" {
  let ds = @web_api.demo_dataset()
  let rm = @web_api.run_query_range(
    ds, "sum by (service) (count_over_time({env=\"prod\"} |= \"ERROR\" [1m]))", "1700000060000000000",
    "1700000120000000000", "30000000000",
  )
  assert_true(rm.contains("\"ok\":true"))
  assert_true(rm.contains("\"result_type\":\"matrix\""))
  assert_true(rm.contains("checkout"))

  assert_true(
    @web_api.run_query_range(ds, "1", "bad", "10", "5").contains("\"ok\":false"),
  )
  assert_true(
    @web_api.run_query_range(ds, "1", "0", "bad", "5").contains("\"ok\":false"),
  )
  assert_true(
    @web_api.run_query_range(ds, "1", "0", "10", "bad").contains("\"ok\":false"),
  )
  assert_true(
    @web_api.run_query_range("{bad", "1", "0", "10", "5").contains(
      "\"ok\":false",
    ),
  )
  assert_true(
    @web_api.run_query_range(ds, "{bad=", "0", "10", "5").contains(
      "\"ok\":false",
    ),
  )
}
