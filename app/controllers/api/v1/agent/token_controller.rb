module Api
  module V1
    module Agent
      class TokenController < BaseController
        def show
          render json: {
            success: true,
            token: {
              name: current_agent_token.name,
              scopes: current_agent_token.scopes,
              expires_at: current_agent_token.expires_at&.iso8601
            }
          }
        end
      end
    end
  end
end
