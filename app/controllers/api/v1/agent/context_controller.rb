module Api
  module V1
    module Agent
      class ContextController < BaseController
        before_action :require_read_scope!

        def show
          validate_query_params!([])
          render json: AgentApi::Serializer.context
        end
      end
    end
  end
end
