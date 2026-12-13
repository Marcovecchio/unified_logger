module UnifiedLogger
  class RequestLogger
    LOGGABLE_CONTENT_TYPES = %w[
      application/json
      application/x-www-form-urlencoded
      application/xml
      application/xhtml+xml
      application/graphql
      text/plain
    ].freeze

    def initialize(app)
      @app = app
    end

    def call(env)
      return @app.call(env) unless UnifiedLogger.current_logger.is_a?(UnifiedLogger::Logger)

      UnifiedLogger::Logger.reset_thread_logs
      UnifiedLogger.setup_silencing(env["REQUEST_PATH"])
      started = UnifiedLogger.current_time
      status, headers, response = @app.call(env)
    ensure
      if UnifiedLogger.current_logger.is_a?(UnifiedLogger::Logger) && !UnifiedLogger.silenced?
        begin
          log = build_log(started, env, status, headers, response)
          UnifiedLogger.transform_request_log_callable&.call(log, env)
          UnifiedLogger::Logger.write_log(log)
        rescue StandardError => e
          write_fallback_log(env, status, e)
        end
      end
    end

    private

    def build_log(started, env, status = nil, headers = nil, response = nil)
      status   ||= 500
      headers  ||= {}
      response ||= ""
      path_parameters = env["action_dispatch.request.path_parameters"] || {}
      query_string = env["QUERY_STRING"]
      log = {
        log_type:   :request,
        timestamp:  UnifiedLogger.formatted_time,
        id:         env["action_dispatch.request_id"],
        ip:         env["action_dispatch.remote_ip"].to_s,
        controller: path_parameters[:controller]&.camelize&.concat("Controller"),
        action:     path_parameters[:action],
        request:    {
          path:         env["REQUEST_PATH"],
          method:       env["REQUEST_METHOD"],
          headers:      env.select { |e| e.start_with?("HTTP_") }.reject { |h| h.start_with?("HTTP_SEC_") },
          path_params:  path_parameters.except(:controller, :action),
          query_params: query_string.blank? ? {} : Rack::Utils.parse_nested_query(query_string),
          body:         request_body(env)
        },
        response:   {
          headers: headers,
          status:  status,
          body:    response_body(response, headers["content-type"])
        },
        thread_id:  Thread.current.object_id,
        process_id: Process.pid,
        duration:   started ? UnifiedLogger.current_time - started : 0
      }
      log[:exception] = UnifiedLogger::Logger.format_exception($!) if $!.present?
      log[:logs] = UnifiedLogger::Logger.logs if UnifiedLogger::Logger.logs.any?
      log.merge!(UnifiedLogger::Logger.extra_log_fields) if UnifiedLogger::Logger.extra_log_fields.any?

      log
    end

    def request_body(env)
      return nil unless (input = env["rack.input"])
      return env["rack.request.form_hash"] if env["rack.request.form_hash"]

      input.rewind
      body = input.read
      input.rewind

      parse_body(body, env["CONTENT_TYPE"])
    end

    def response_body(response, content_type)
      return nil if response.nil? || (response.respond_to?(:empty?) && response.empty?)
      return nil unless loggable_content_type?(content_type)
      return response_body(response.body, content_type) if response.respond_to?(:body)

      body = response.respond_to?(:map) ? response.join : response.to_s

      parse_body(body, content_type)
    ensure
      response.close if response.respond_to?(:close)
    end

    def parse_body(body, content_type)
      return nil if body.nil?
      return nil if body.empty?

      main_content_type = content_type&.split(";")&.first&.strip&.downcase

      if main_content_type == "application/json" || main_content_type&.end_with?("+json")
        JSON.parse(body)
      elsif main_content_type == "application/x-www-form-urlencoded"
        Rack::Utils.parse_nested_query(body)
      else
        UnifiedLogger::Logger.trim(body)
      end
    rescue JSON::ParserError, TypeError, ArgumentError
      body
    end

    def loggable_content_type?(content_type)
      return false if content_type.nil?

      media_type = content_type.split(";").first.to_s.strip.downcase
      LOGGABLE_CONTENT_TYPES.any? { |type| media_type.start_with?(type) } ||
        media_type.end_with?("+json", "+xml")
    end

    # A logging failure must never alter the response, so this degrades to a
    # minimal log line (and stderr as a last resort) instead of raising.
    def write_fallback_log(env, status, error)
      UnifiedLogger::Logger.write_log(
        log_type:      :request,
        timestamp:     UnifiedLogger.formatted_time,
        id:            env["action_dispatch.request_id"],
        path:          env["REQUEST_PATH"],
        method:        env["REQUEST_METHOD"],
        status:        status || 500,
        logging_error: "#{error.class}: #{error.message}"
      )
    rescue StandardError
      warn("[UnifiedLogger] logging failed: #{error.class}: #{error.message}")
    end
  end
end
