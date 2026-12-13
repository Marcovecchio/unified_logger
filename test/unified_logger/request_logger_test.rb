require "test_helper"

class UnifiedLogger::RequestLoggerTest < UnifiedLoggerTestCase
  def setup
    super
    @logger, @io = create_test_logger
    UnifiedLogger.stubs(:current_logger).returns(@logger)
  end

  # -- Pass-through --

  test "passes through without logging when current_logger is not UnifiedLogger::Logger" do
    UnifiedLogger.stubs(:current_logger).returns(::Logger.new(StringIO.new))
    app = build_rack_app
    middleware = UnifiedLogger::RequestLogger.new(app)
    env = build_rack_env

    status, = middleware.call(env)

    assert_equal 200, status
    @io.rewind
    assert_empty @io.read
  end

  # -- Basic request logging --

  test "writes a JSON log line after request" do
    middleware = UnifiedLogger::RequestLogger.new(build_rack_app)
    middleware.call(build_rack_env)

    log = parsed_log_from(@io)
    assert_equal "request", log["log_type"]
  end

  test "log includes request path" do
    middleware = UnifiedLogger::RequestLogger.new(build_rack_app)
    middleware.call(build_rack_env(path: "/api/users"))

    log = parsed_log_from(@io)
    assert_equal "/api/users", log["request"]["path"]
  end

  test "log includes request method" do
    middleware = UnifiedLogger::RequestLogger.new(build_rack_app)
    middleware.call(build_rack_env(method: "POST"))

    log = parsed_log_from(@io)
    assert_equal "POST", log["request"]["method"]
  end

  test "log includes response status" do
    middleware = UnifiedLogger::RequestLogger.new(build_rack_app(status: 201))
    middleware.call(build_rack_env)

    log = parsed_log_from(@io)
    assert_equal 201, log["response"]["status"]
  end

  test "log includes response headers" do
    middleware = UnifiedLogger::RequestLogger.new(build_rack_app)
    middleware.call(build_rack_env)

    log = parsed_log_from(@io)
    assert_kind_of Hash, log["response"]["headers"]
  end

  test "log includes thread_id and process_id" do
    middleware = UnifiedLogger::RequestLogger.new(build_rack_app)
    middleware.call(build_rack_env)

    log = parsed_log_from(@io)
    assert log.key?("thread_id")
    assert log.key?("process_id")
  end

  test "log includes duration as a number" do
    middleware = UnifiedLogger::RequestLogger.new(build_rack_app)
    middleware.call(build_rack_env)

    log = parsed_log_from(@io)
    assert_kind_of Numeric, log["duration"]
  end

  test "log includes request_id and ip" do
    middleware = UnifiedLogger::RequestLogger.new(build_rack_app)
    middleware.call(build_rack_env)

    log = parsed_log_from(@io)
    assert_equal "test-request-id", log["id"]
    assert_equal "127.0.0.1", log["ip"]
  end

  # -- Request body parsing --

  test "parses JSON request body" do
    middleware = UnifiedLogger::RequestLogger.new(build_rack_app)
    env = build_rack_env(
      method:       "POST",
      body:         '{"name":"test"}',
      content_type: "application/json"
    )
    middleware.call(env)

    log = parsed_log_from(@io)
    assert_equal({ "name" => "test" }, log["request"]["body"])
  end

  test "parses form-encoded request body" do
    middleware = UnifiedLogger::RequestLogger.new(build_rack_app)
    env = build_rack_env(
      method:       "POST",
      body:         "name=test&age=25",
      content_type: "application/x-www-form-urlencoded"
    )
    middleware.call(env)

    log = parsed_log_from(@io)
    assert_equal "test", log["request"]["body"]["name"]
  end

  test "trims non-JSON non-form request body" do
    middleware = UnifiedLogger::RequestLogger.new(build_rack_app)
    env = build_rack_env(
      method:       "POST",
      body:         "plain text body",
      content_type: "text/plain"
    )
    middleware.call(env)

    log = parsed_log_from(@io)
    assert_kind_of String, log["request"]["body"]
  end

  test "uses form_hash when present in env" do
    middleware = UnifiedLogger::RequestLogger.new(build_rack_app)
    env = build_rack_env(method: "POST", body: "ignored", content_type: "application/x-www-form-urlencoded")
    env["rack.request.form_hash"] = { "from_form" => "yes" }
    middleware.call(env)

    log = parsed_log_from(@io)
    assert_equal({ "from_form" => "yes" }, log["request"]["body"])
  end

  # -- Response body parsing --

  test "parses JSON response body" do
    middleware = UnifiedLogger::RequestLogger.new(build_rack_app(body: ['{"result":"ok"}']))
    middleware.call(build_rack_env)

    log = parsed_log_from(@io)
    assert_equal({ "result" => "ok" }, log["response"]["body"])
  end

  test "returns nil for non-application content types" do
    middleware = UnifiedLogger::RequestLogger.new(
      build_rack_app(headers: { "content-type" => "text/html" }, body: ["<html></html>"])
    )
    middleware.call(build_rack_env)

    log = parsed_log_from(@io)
    assert_nil log["response"]["body"]
  end

  test "allows text/plain response through" do
    middleware = UnifiedLogger::RequestLogger.new(
      build_rack_app(headers: { "content-type" => "text/plain" }, body: ["hello"])
    )
    middleware.call(build_rack_env)

    log = parsed_log_from(@io)
    assert_equal "hello", log["response"]["body"]
  end

  test "returns nil for empty response body" do
    middleware = UnifiedLogger::RequestLogger.new(build_rack_app(body: [""]))
    middleware.call(build_rack_env)

    log = parsed_log_from(@io)
    assert_nil log["response"]["body"]
  end

  test "does not capture binary response bodies and keeps the response intact" do
    pdf = "%PDF-1.4 \xFF\xFE\x00binary".dup.force_encoding(Encoding::ASCII_8BIT)
    middleware = UnifiedLogger::RequestLogger.new(
      build_rack_app(headers: { "content-type" => "application/pdf" }, body: [pdf])
    )

    status, = middleware.call(build_rack_env(path: "/download.pdf"))

    assert_equal 200, status
    log = parsed_log_from(@io)
    assert_nil log["response"]["body"]
  end

  test "returns nil for response without content-type" do
    middleware = UnifiedLogger::RequestLogger.new(build_rack_app(headers: {}, body: ['{"ok":true}']))
    middleware.call(build_rack_env)

    log = parsed_log_from(@io)
    assert_nil log["response"]["body"]
  end

  test "captures vendor +json content types" do
    middleware = UnifiedLogger::RequestLogger.new(
      build_rack_app(headers: { "content-type" => "application/vnd.api+json; charset=utf-8" }, body: ['{"ok":true}'])
    )
    middleware.call(build_rack_env)

    log = parsed_log_from(@io)
    assert_equal({ "ok" => true }, log["response"]["body"])
  end

  test "handles invalid JSON in response gracefully" do
    middleware = UnifiedLogger::RequestLogger.new(build_rack_app(body: ["not{json"]))
    middleware.call(build_rack_env)

    log = parsed_log_from(@io)
    assert_equal "not{json", log["response"]["body"]
  end

  test "a logging failure never breaks the response" do
    UnifiedLogger.transform_request_log = ->(_log, _env) { raise "transform boom" }
    middleware = UnifiedLogger::RequestLogger.new(build_rack_app)

    status, = middleware.call(build_rack_env)

    assert_equal 200, status
    log = parsed_log_from(@io)
    assert_equal "request", log["log_type"]
    assert_includes log["logging_error"], "transform boom"
  end

  # -- Silenced paths --

  test "does not log when path matches a string in silence_paths" do
    UnifiedLogger.configure(silence_paths: ["/health"])
    middleware = UnifiedLogger::RequestLogger.new(build_rack_app)
    middleware.call(build_rack_env(path: "/health"))

    @io.rewind
    assert_empty @io.read
  end

  test "does not log when path matches a Regexp in silence_paths" do
    UnifiedLogger.configure(silence_paths: [%r{^/up}])
    middleware = UnifiedLogger::RequestLogger.new(build_rack_app)
    middleware.call(build_rack_env(path: "/up"))

    @io.rewind
    assert_empty @io.read
  end

  test "silenced path prevents logs from being added" do
    UnifiedLogger.configure(silence_paths: ["/health"])
    logs_during_request = nil
    app = lambda do |_env|
      @logger.info("should not be added")
      logs_during_request = UnifiedLogger::Logger.logs
      [200, { "content-type" => "text/plain" }, ["OK"]]
    end
    middleware = UnifiedLogger::RequestLogger.new(app)
    middleware.call(build_rack_env(path: "/health"))

    assert_empty logs_during_request
  end

  test "silenced path prevents extra log fields from being added" do
    UnifiedLogger.configure(silence_paths: ["/health"])
    fields_during_request = nil
    app = lambda do |_env|
      UnifiedLogger::Logger.add(user_id: 1)
      fields_during_request = UnifiedLogger::Logger.extra_log_fields
      [200, { "content-type" => "text/plain" }, ["OK"]]
    end
    middleware = UnifiedLogger::RequestLogger.new(app)
    middleware.call(build_rack_env(path: "/health"))

    assert_empty fields_during_request
  end

  test "silenced state is reset at start of next request" do
    UnifiedLogger.configure(silence_paths: ["/health"])
    middleware = UnifiedLogger::RequestLogger.new(build_rack_app)
    middleware.call(build_rack_env(path: "/health"))
    middleware.call(build_rack_env(path: "/api/users"))

    assert_not UnifiedLogger.silenced?
    log = parsed_log_from(@io)
    assert_equal "request", log["log_type"]
  end

  test "logs normally when path does not match silence_paths" do
    UnifiedLogger.configure(silence_paths: ["/health"])
    middleware = UnifiedLogger::RequestLogger.new(build_rack_app)
    middleware.call(build_rack_env(path: "/api/users"))

    log = parsed_log_from(@io)
    assert_equal "request", log["log_type"]
  end

  # -- Exception handling --

  test "logs exception info when inner app raises" do
    app = ->(_env) { raise "boom" }
    middleware = UnifiedLogger::RequestLogger.new(app)

    assert_raises(RuntimeError) { middleware.call(build_rack_env) }

    log = parsed_log_from(@io)
    assert_equal "RuntimeError", log["exception"]["class_name"]
    assert_equal "boom", log["exception"]["message"]
  end

  test "defaults status to 500 when app raises" do
    app = ->(_env) { raise "boom" }
    middleware = UnifiedLogger::RequestLogger.new(app)

    assert_raises(RuntimeError) { middleware.call(build_rack_env) }

    log = parsed_log_from(@io)
    assert_equal 500, log["response"]["status"]
  end

  # -- Logs integration --

  test "includes logs when present" do
    app = lambda do |_env|
      @logger.info("inside request")
      [200, { "content-type" => "application/json" }, ['{"ok":true}']]
    end
    middleware = UnifiedLogger::RequestLogger.new(app)
    middleware.call(build_rack_env)

    log = parsed_log_from(@io)
    assert log.key?("logs")
    assert_equal 1, log["logs"].size
  end

  test "logs are included in request log and reset at next request" do
    app = lambda do |_env|
      @logger.info("inside")
      [200, { "content-type" => "application/json" }, ['{"ok":true}']]
    end
    middleware = UnifiedLogger::RequestLogger.new(app)
    middleware.call(build_rack_env)

    log = parsed_log_from(@io)
    assert_equal 1, log["logs"].size

    UnifiedLogger::RequestLogger.new(build_rack_app).call(build_rack_env)
    assert_empty UnifiedLogger::Logger.logs
  end

  test "omits logs key when no logs" do
    middleware = UnifiedLogger::RequestLogger.new(build_rack_app)
    middleware.call(build_rack_env)

    log = parsed_log_from(@io)
    assert_not log.key?("logs")
  end

  # -- Transform request log callable --

  test "calls transform_request_log_callable with log payload" do
    UnifiedLogger.transform_request_log = ->(log, _env) { log[:extra_field] = "hello" }
    middleware = UnifiedLogger::RequestLogger.new(build_rack_app)
    middleware.call(build_rack_env)

    log = parsed_log_from(@io)
    assert_equal "hello", log["extra_field"]
  end

  test "works when transform_request_log_callable is nil" do
    middleware = UnifiedLogger::RequestLogger.new(build_rack_app)
    assert_nothing_raised { middleware.call(build_rack_env) }
  end

  # -- Extra log fields integration --

  test "merges extra_log_fields into request log" do
    app = lambda do |_env|
      UnifiedLogger::Logger.add(user_id: 123, order_id: 456)
      [200, { "content-type" => "application/json" }, ['{"ok":true}']]
    end
    middleware = UnifiedLogger::RequestLogger.new(app)
    middleware.call(build_rack_env)

    log = parsed_log_from(@io)
    assert_equal 123, log["user_id"]
    assert_equal 456, log["order_id"]
  end

  test "extra_log_fields are included in request log and reset at next request" do
    app = lambda do |_env|
      UnifiedLogger::Logger.add(user_id: 123)
      [200, { "content-type" => "application/json" }, ['{"ok":true}']]
    end
    middleware = UnifiedLogger::RequestLogger.new(app)
    middleware.call(build_rack_env)

    log = parsed_log_from(@io)
    assert_equal 123, log["user_id"]

    UnifiedLogger::RequestLogger.new(build_rack_app).call(build_rack_env)
    assert_empty UnifiedLogger::Logger.extra_log_fields
  end

  test "omits extra fields when none set" do
    middleware = UnifiedLogger::RequestLogger.new(build_rack_app)
    middleware.call(build_rack_env)

    log = parsed_log_from(@io)
    assert_not log.key?("user_id")
  end

  # -- Query string parsing --

  test "parses query string into query_params" do
    middleware = UnifiedLogger::RequestLogger.new(build_rack_app)
    middleware.call(build_rack_env(query_string: "foo=bar&baz=1"))

    log = parsed_log_from(@io)
    assert_equal "bar", log["request"]["query_params"]["foo"]
    assert_equal "1", log["request"]["query_params"]["baz"]
  end

  test "query_params is empty hash when no query string" do
    middleware = UnifiedLogger::RequestLogger.new(build_rack_app)
    middleware.call(build_rack_env)

    log = parsed_log_from(@io)
    assert_equal({}, log["request"]["query_params"])
  end

  # -- Headers filtering --

  test "includes HTTP_ headers in request log" do
    middleware = UnifiedLogger::RequestLogger.new(build_rack_app)
    middleware.call(build_rack_env(headers: { "Accept" => "application/json" }))

    log = parsed_log_from(@io)
    assert log["request"]["headers"].key?("HTTP_ACCEPT")
  end

  test "excludes HTTP_SEC_ headers from request log" do
    middleware = UnifiedLogger::RequestLogger.new(build_rack_app)
    env = build_rack_env
    env["HTTP_SEC_FETCH_MODE"] = "navigate"
    middleware.call(env)

    log = parsed_log_from(@io)
    assert_not log["request"]["headers"].key?("HTTP_SEC_FETCH_MODE")
  end

  # -- Path parameters --

  test "extracts controller and action from path_parameters" do
    middleware = UnifiedLogger::RequestLogger.new(build_rack_app)
    env = build_rack_env
    env["action_dispatch.request.path_parameters"] = { controller: "users", action: "index", id: "1" }
    middleware.call(env)

    log = parsed_log_from(@io)
    assert_equal "UsersController", log["controller"]
    assert_equal "index", log["action"]
    assert_equal "1", log["request"]["path_params"]["id"]
  end

  test "resolves namespaced controller to class name" do
    middleware = UnifiedLogger::RequestLogger.new(build_rack_app)
    env = build_rack_env
    env["action_dispatch.request.path_parameters"] = { controller: "api/v1/transactions", action: "charge" }
    middleware.call(env)

    log = parsed_log_from(@io)
    assert_equal "Api::V1::TransactionsController", log["controller"]
    assert_equal "charge", log["action"]
  end

  # -- Log size overflow --

  test "splits large logs into overflow lines" do
    app = lambda do |_env|
      200.times { |i| @logger.info("entry-#{i}-#{"x" * 100}") }
      [200, { "content-type" => "application/json" }, ['{"ok":true}']]
    end
    middleware = UnifiedLogger::RequestLogger.new(app)
    middleware.call(build_rack_env)

    @io.rewind
    lines = @io.readlines
    assert lines.size > 1, "Expected overflow lines"

    main = JSON.parse(lines.first)
    assert_not main.key?("logs")
    assert_equal "request", main["log_type"]

    overflow = JSON.parse(lines[1])
    assert_equal main["id"], overflow["id"]
    assert_equal "request", overflow["log_type"]
    assert_equal 1, overflow["overflow"]
    assert overflow.key?("timestamp"), "Overflow should include timestamp"
    assert overflow.key?("thread_id"), "Overflow should include thread_id"
    assert overflow.key?("process_id"), "Overflow should include process_id"
    assert overflow.key?("duration"), "Overflow should include duration"
    assert_not overflow.key?("request"), "Overflow should not include request"
    assert_not overflow.key?("response"), "Overflow should not include response"
  end
end
