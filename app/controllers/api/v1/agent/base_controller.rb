module Api
  module V1
    module Agent
      class BaseController < ApplicationController
        skip_before_action :require_login
        skip_before_action :verify_authenticity_token
        before_action :set_agent_api_headers
        before_action :authenticate_agent!

        rescue_from AgentApi::Error, with: :render_agent_error
        rescue_from ActiveRecord::RecordInvalid, with: :render_validation_error
        rescue_from ActiveRecord::RecordNotFound, with: :render_not_found
        rescue_from ActionDispatch::Http::Parameters::ParseError, with: :render_malformed_json

        private

        attr_reader :current_agent_token

        def set_agent_api_headers
          response.headers["Cache-Control"] = "no-store"
          response.headers["Pragma"] = "no-cache"
        end

        def authenticate_agent!
          @current_agent_token = AgentApiToken.authenticate(bearer_token)
          return if @current_agent_token

          raise AgentApi::Error.new(
            "unauthorized",
            "缺少或无效的 Agent API Token",
            status: 401
          )
        end

        def bearer_token
          match = request.authorization.to_s.match(/\ABearer\s+(\S+)\z/i)
          match && match[1]
        end

        def require_scope!(scope)
          return if current_agent_token&.allows?(scope)

          raise AgentApi::Error.new(
            "insufficient_scope",
            "当前 Token 没有 #{scope} 权限",
            status: 403,
            details: { required_scope: scope }
          )
        end

        def require_read_scope!
          require_scope!("read")
        end

        def require_write_scope!
          require_scope!("write")
        end

        def json_payload
          return @json_payload if defined?(@json_payload)

          unless request.media_type == "application/json"
            raise AgentApi::Error.new(
              "unsupported_media_type",
              "Content-Type 必须是 application/json",
              status: 415
            )
          end

          if request.content_length.to_i > AgentApi::Limits::MAX_JSON_BODY_BYTES
            raise AgentApi::Error.new(
              "payload_too_large",
              "请求体不能超过 16KB",
              status: 413
            )
          end

          raw_body = request.raw_post
          raise_malformed_json("请求体不能为空") if raw_body.blank?
          if raw_body.bytesize > AgentApi::Limits::MAX_JSON_BODY_BYTES
            raise AgentApi::Error.new(
              "payload_too_large",
              "请求体不能超过 16KB",
              status: 413
            )
          end

          payload = JSON.parse(raw_body)
          unless payload.is_a?(Hash)
            raise_malformed_json("JSON 顶层必须是对象")
          end

          @json_payload = payload
        rescue JSON::ParserError
          raise_malformed_json("请求体不是合法的 JSON")
        end

        def validate_query_params!(allowed)
          unknown = request.query_parameters.keys - allowed
          return if unknown.empty?

          raise AgentApi::Error.new(
            "invalid_request",
            "请求参数无效",
            status: 422,
            details: unknown.map { |key| "#{key}: 不支持的查询参数" }
          )
        end

        def render_agent_error(error)
          if error.status == 401
            response.headers["WWW-Authenticate"] = 'Bearer realm="ledger-agent"'
          end
          render json: { success: false, error: error.as_json }, status: error.status
        end

        def render_validation_error(error)
          render json: {
            success: false,
            error: {
              code: "validation_error",
              message: "数据校验失败",
              details: error.record.errors.full_messages
            }
          }, status: 422
        end

        def render_not_found(_error)
          render json: {
            success: false,
            error: { code: "not_found", message: "找不到指定资源" }
          }, status: 404
        end

        def render_malformed_json(_error = nil)
          render json: {
            success: false,
            error: { code: "invalid_json", message: "请求体不是合法的 JSON 对象" }
          }, status: 400
        end

        def raise_malformed_json(message)
          raise AgentApi::Error.new("invalid_json", message, status: 400)
        end
      end
    end
  end
end
