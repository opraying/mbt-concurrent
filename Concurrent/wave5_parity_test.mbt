///|
priv struct DefaultReportErr {
  msg : String
}

///|
impl Show for DefaultReportErr with fn output(self, logger) {
  logger.write_string(self.msg)
}

///|
impl @Concurrent.Reportable for DefaultReportErr

///|
priv struct CustomReportErr {
  msg : String
  ignored : Bool
  severity : @Concurrent.ConsoleLevel
  attrs : Map[String, String]
}

///|
impl Show for CustomReportErr with fn output(self, logger) {
  logger.write_string(self.msg)
}

///|
impl @Concurrent.Reportable for CustomReportErr with fn is_ignored(self) {
  self.ignored
}

///|
impl @Concurrent.Reportable for CustomReportErr with fn get_severity(self) {
  self.severity
}

///|
impl @Concurrent.Reportable for CustomReportErr with fn get_attributes(self) {
  self.attrs
}

///|
test "Wave5 ErrorReporter: static Reportable helpers use trait defaults" {
  let err : DefaultReportErr = { msg: "boom", }
  assert_false(@Concurrent.ErrorReporter::is_ignored(err))
  assert_eq(@Concurrent.ErrorReporter::get_severity(err), @Concurrent.Info)
  assert_eq(@Concurrent.ErrorReporter::get_attributes(err).length(), 0)
  let (reporter, snapshot) = @Concurrent.ErrorReporter::in_memory()
  reporter.report_reportable(@Concurrent.Cause::fail(err))
  assert_eq(reporter.count(), 1L)
  assert_eq(snapshot()[0].0, "INFO")
}

///|
test "Wave5 ErrorReporter: static Reportable helpers delegate to custom impls" {
  let ignored_err : CustomReportErr = {
    msg: "expected 404",
    ignored: true,
    severity: @Concurrent.Warn,
    attrs: Map([("code", "404")]),
  }
  assert_true(@Concurrent.ErrorReporter::is_ignored(ignored_err))
  assert_eq(
    @Concurrent.ErrorReporter::get_severity(ignored_err),
    @Concurrent.Warn,
  )
  assert_eq(
    @Concurrent.ErrorReporter::get_attributes(ignored_err).get("code"),
    Some("404"),
  )

  let fatal_err : CustomReportErr = {
    msg: "db unreachable",
    ignored: false,
    severity: @Concurrent.Error,
    attrs: Map([("service", "pg"), ("region", "us-east")]),
  }
  assert_false(@Concurrent.ErrorReporter::is_ignored(fatal_err))
  assert_eq(
    @Concurrent.ErrorReporter::get_severity(fatal_err),
    @Concurrent.Error,
  )
  let attrs = @Concurrent.ErrorReporter::get_attributes(fatal_err)
  assert_eq(attrs.get("service"), Some("pg"))
  assert_eq(attrs.get("region"), Some("us-east"))

  // Verify alignment with report_reportable
  let (reporter, snapshot) = @Concurrent.ErrorReporter::in_memory()
  reporter.report_reportable(@Concurrent.Cause::fail(ignored_err))
  assert_eq(reporter.count(), 0L)
  reporter.report_reportable(@Concurrent.Cause::fail(fatal_err))
  assert_eq(reporter.count(), 1L)
  let entries = snapshot()
  assert_eq(entries.length(), 1)
  assert_eq(entries[0].0, "ERROR")
  assert_true(entries[0].1.contains("db unreachable"))
  assert_true(entries[0].1.contains("service=pg"))
}
